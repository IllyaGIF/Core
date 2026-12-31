#include "OGHelperProcess.h"
#include "OGInstallPath.h"
#include "OGNetworkState.h"
#include "OGRemoval.h"
#include "OGRouteTable.h"
#include "OGTunnelInterface.h"
#include "OGUpdateInstaller.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <sys/param.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <syslog.h>
#include <unistd.h>

enum {
    OGMobileUser = 501,
    OGMemoryTaskLimitCommand = 6
};

static int OGClient = -1;
static int OGTunnel = -1;
static OGTunnelScope OGScope = OGTunnelScopeNone;
static int OGSystemTunnel = -1;
static int OGSystemClient = -1;
static CFFileDescriptorRef OGSystemSource = NULL;
static CFFileDescriptorRef OGClientSource = NULL;
static bool OGHolds = false;

#define OGHoldPath OGHelperFolder "/hold"

static bool OGSendMessage(OGTunnelMessage *message, int descriptor)
{
    message->mark = OGTunnelProtocolMark;
    struct iovec part = {message, sizeof(*message)};
    union {
        struct cmsghdr header;
        char bytes[CMSG_SPACE(sizeof(int))];
    } control;
    struct msghdr envelope;
    memset(&envelope, 0, sizeof(envelope));
    envelope.msg_iov = &part;
    envelope.msg_iovlen = 1;
    if (descriptor >= 0)
    {
        memset(&control, 0, sizeof(control));
        envelope.msg_control = control.bytes;
        envelope.msg_controllen = sizeof(control.bytes);
        struct cmsghdr *header = CMSG_FIRSTHDR(&envelope);
        header->cmsg_level = SOL_SOCKET;
        header->cmsg_type = SCM_RIGHTS;
        header->cmsg_len = CMSG_LEN(sizeof(int));
        memcpy(CMSG_DATA(header), &descriptor, sizeof(descriptor));
    }
    return sendmsg(OGClient, &envelope, 0) == (ssize_t)sizeof(*message);
}

static void OGSendFailure(int failure)
{
    OGTunnelMessage message;
    memset(&message, 0, sizeof(message));
    message.type = OGTunnelMessageFailure;
    message.failure = failure;
    OGSendMessage(&message, -1);
}

static void OGSendNetwork(void)
{
    if (OGClient < 0)
        return;
    OGNetworkSummary summary = OGNetworkStateSummary();
    if (summary.interfaceIndex != 0 && summary.router.s_addr != 0 && OGScope != OGTunnelScopeNone)
    {
        int failure = OGRouteTableAddScopedDefault(summary.router, summary.interfaceIndex);
        if (failure != 0)
            syslog(LOG_ERR, "direct route was not added: %s", strerror(failure));
    }
    OGTunnelMessage message;
    memset(&message, 0, sizeof(message));
    message.type = OGTunnelMessageNetwork;
    message.scope = OGScope;
    message.interfaceIndex = summary.interfaceIndex;
    message.managedBySystem = OGSystemTunnel >= 0;
    OGNetworkStateFindOtherTunnel(message.otherTunnel);
    message.resolverCount = summary.resolverCount;
    memcpy(message.resolvers, summary.resolvers, sizeof(message.resolvers));
    OGSendMessage(&message, -1);
}

static int OGApplyScope(OGTunnelScope scope)
{
    if (scope != OGTunnelScopeEverything)
        OGNetworkStateOverrideResolvers(false);
    OGNetworkSummary summary = OGNetworkStateSummary();
    if (scope != OGTunnelScopeNone && summary.interfaceIndex != 0 && summary.router.s_addr != 0)
    {
        int direct = OGRouteTableAddScopedDefault(summary.router, summary.interfaceIndex);
        if (direct != 0)
            syslog(LOG_ERR, "direct route was not added: %s", strerror(direct));
    }
    bool managed = OGSystemTunnel >= 0;
    int failure = OGRouteTableApply(managed ? OGTunnelScopeNone : scope);
    OGScope = failure == 0 ? scope : OGTunnelScopeNone;
    if (OGScope == OGTunnelScopeEverything && !managed)
        OGNetworkStateOverrideResolvers(true);
    return failure;
}

static void OGApplyHold(void)
{
    OGRouteTableHold(OGHolds && OGSystemTunnel < 0);
}

static void OGSetHold(bool holds)
{
    if (holds != OGHolds)
    {
        OGHolds = holds;
        if (holds)
        {
            OGHelperMakeFolder();
            int file = open(OGHoldPath, O_WRONLY | O_CREAT | O_NOFOLLOW, 0600);
            if (file < 0)
                syslog(LOG_ERR, "protection was not saved: %s", strerror(errno));
            else
                close(file);
        }
        else
            unlink(OGHoldPath);
    }
    OGApplyHold();
}

static void OGDropClient(void)
{
    OGApplyScope(OGTunnelScopeNone);
    if (OGClientSource != NULL)
    {
        CFFileDescriptorInvalidate(OGClientSource);
        CFRelease(OGClientSource);
        OGClientSource = NULL;
    }
    if (OGTunnel >= 0)
        close(OGTunnel);
    if (OGClient >= 0)
        close(OGClient);
    OGTunnel = -1;
    OGClient = -1;
}

static void OGClientReady(CFFileDescriptorRef source, CFOptionFlags types, void *info)
{
    (void)types;
    (void)info;
    OGTunnelMessage message;
    ssize_t length = recv(OGClient, &message, sizeof(message), MSG_WAITALL);
    if (length != (ssize_t)sizeof(message) || message.mark != OGTunnelProtocolMark || message.type != OGTunnelMessageConfigure || message.scope > OGTunnelScopeEverything)
    {
        OGDropClient();
        return;
    }
    OGSetHold(message.holds != 0);
    int failure = OGApplyScope((OGTunnelScope)message.scope);
    if (failure != 0)
        OGSendFailure(failure);
    OGSendNetwork();
    CFFileDescriptorEnableCallBacks(source, kCFFileDescriptorReadCallBack);
}

static bool OGWatchDescriptor(int descriptor, CFFileDescriptorCallBack callback, CFFileDescriptorRef *source)
{
    CFFileDescriptorRef reference = CFFileDescriptorCreate(NULL, descriptor, false, callback, NULL);
    if (reference == NULL)
        return false;
    CFRunLoopSourceRef loopSource = CFFileDescriptorCreateRunLoopSource(NULL, reference, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), loopSource, kCFRunLoopCommonModes);
    CFRelease(loopSource);
    CFFileDescriptorEnableCallBacks(reference, kCFFileDescriptorReadCallBack);
    *source = reference;
    return true;
}

static void OGRemoveMemoryLimit(int client)
{
    int (*control)(uint32_t, int32_t, uint32_t, void *, size_t) = (int (*)(uint32_t, int32_t, uint32_t, void *, size_t))dlsym(RTLD_DEFAULT, "memorystatus_control");
    pid_t process = 0;
    socklen_t length = sizeof(process);
    if (control == NULL || getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &process, &length) != 0 || process <= 0)
        return;
    if (control(OGMemoryTaskLimitCommand, process, (uint32_t)-1, NULL, 0) != 0)
        syslog(LOG_NOTICE, "memory limit was not removed: %s", strerror(errno));
}

static void OGDropSystemTunnel(void)
{
    OGDropClient();
    if (OGSystemSource != NULL)
    {
        CFFileDescriptorInvalidate(OGSystemSource);
        CFRelease(OGSystemSource);
        OGSystemSource = NULL;
    }
    if (OGSystemTunnel >= 0)
        close(OGSystemTunnel);
    if (OGSystemClient >= 0)
        close(OGSystemClient);
    OGSystemTunnel = -1;
    OGSystemClient = -1;
    OGApplyHold();
}

static void OGSystemClientReady(CFFileDescriptorRef source, CFOptionFlags types, void *info)
{
    (void)types;
    (void)info;
    uint8_t byte;
    ssize_t length = recv(OGSystemClient, &byte, sizeof(byte), MSG_DONTWAIT);
    if (length == 0 || (length < 0 && errno != EAGAIN && errno != EINTR))
        OGDropSystemTunnel();
    else
        CFFileDescriptorEnableCallBacks(source, kCFFileDescriptorReadCallBack);
}

static int OGReceiveDescriptor(int client)
{
    uint8_t byte;
    struct iovec part = {&byte, sizeof(byte)};
    union {
        struct cmsghdr header;
        char bytes[CMSG_SPACE(sizeof(int))];
    } control;
    struct msghdr envelope;
    memset(&envelope, 0, sizeof(envelope));
    envelope.msg_iov = &part;
    envelope.msg_iovlen = 1;
    envelope.msg_control = control.bytes;
    envelope.msg_controllen = sizeof(control.bytes);
    if (recvmsg(client, &envelope, MSG_WAITALL) != (ssize_t)sizeof(byte))
        return -1;
    struct cmsghdr *header = envelope.msg_controllen == 0 ? NULL : CMSG_FIRSTHDR(&envelope);
    int descriptor = -1;
    if (header != NULL && header->cmsg_level == SOL_SOCKET && header->cmsg_type == SCM_RIGHTS)
        memcpy(&descriptor, CMSG_DATA(header), sizeof(descriptor));
    return descriptor;
}

static bool OGAcceptSystemTunnel(int client)
{
    int tunnel = OGReceiveDescriptor(client);
    if (tunnel < 0)
        return false;
    OGDropSystemTunnel();
    if (fcntl(tunnel, F_SETFD, FD_CLOEXEC) != 0 || fcntl(tunnel, F_SETFL, O_NONBLOCK) != 0 || !OGWatchDescriptor(client, OGSystemClientReady, &OGSystemSource))
    {
        close(tunnel);
        return false;
    }
    OGSystemTunnel = tunnel;
    OGSystemClient = client;
    OGApplyHold();
    syslog(LOG_NOTICE, "system VPN carries the traffic");
    return true;
}

static void OGListenerReady(CFFileDescriptorRef source, CFOptionFlags types, void *info)
{
    (void)types;
    (void)info;
    int client = accept(CFFileDescriptorGetNativeDescriptor(source), NULL, NULL);
    CFFileDescriptorEnableCallBacks(source, kCFFileDescriptorReadCallBack);
    if (client < 0)
        return;
    uid_t user = 0;
    gid_t group = 0;
    int enabled = 1;
    struct timeval timeout = {5, 0};
    if (getpeereid(client, &user, &group) != 0 || (user != 0 && user != OGMobileUser) ||
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) != 0 ||
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) != 0 ||
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) != 0)
    {
        close(client);
        return;
    }
    OGDropClient();
    OGClient = client;
    OGRemoveMemoryLimit(client);
    OGTunnel = OGSystemTunnel >= 0 ? dup(OGSystemTunnel) : OGTunnelInterfaceOpen();
    if (OGTunnel < 0)
    {
        OGSendFailure(errno);
        OGDropClient();
        return;
    }
    OGTunnelMessage message;
    memset(&message, 0, sizeof(message));
    message.type = OGTunnelMessageInterface;
    message.managedBySystem = OGSystemTunnel >= 0;
    if (!OGSendMessage(&message, OGTunnel) || !OGWatchDescriptor(client, OGClientReady, &OGClientSource))
    {
        OGDropClient();
        return;
    }
    OGSendNetwork();
}

static int OGOpenListener(void)
{
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_len = sizeof(address);
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, OGTunnelSocketPath, sizeof(address.sun_path));
    unlink(address.sun_path);
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor < 0 || bind(descriptor, (struct sockaddr *)&address, sizeof(address)) != 0 ||
        chown(address.sun_path, 0, OGMobileUser) != 0 || chmod(address.sun_path, 0660) != 0 || listen(descriptor, 4) != 0)
        return -1;
    return descriptor;
}

static const char *OGImportPathForSelector(uint8_t selector)
{
    if (selector == OGImportSenkoConfig)
        return "/var/root/Library/Preferences/senko.cfg";
    if (selector == OGImportVlessCoreKey)
        return "/private/var/root/Library/Preferences/vless-core/store.key";
    if (selector == OGImportVlessCoreStore)
        return "/private/var/mobile/Library/Application Support/vless-core/configs.dat";
    return NULL;
}

static bool OGImportWriteAll(int descriptor, const uint8_t *bytes, size_t length)
{
    while (length != 0)
    {
        ssize_t written = write(descriptor, bytes, length);
        if (written > 0) { bytes += written; length -= (size_t)written; continue; }
        if (written < 0 && errno == EINTR) continue;
        return false;
    }
    return true;
}

#define OGSealKeyPath OGHelperFolder "/seal.key"

static void OGSealEnsureFile(void)
{
    struct stat info;
    if (stat(OGSealKeyPath, &info) == 0 && S_ISREG(info.st_mode) && info.st_size == 32)
        return;
    OGHelperMakeFolder();
    int random = open("/dev/urandom", O_RDONLY);
    if (random < 0)
        return;
    uint8_t key[32];
    ssize_t got = read(random, key, sizeof(key));
    close(random);
    if (got != (ssize_t)sizeof(key))
        return;
    int file = open(OGSealKeyPath, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    if (file >= 0)
    {
        fchmod(file, 0600);
        OGImportWriteAll(file, key, sizeof(key));
        close(file);
    }
    memset(key, 0, sizeof(key));
}

static bool OGSealPeerIsCore(int client)
{
    pid_t pid = 0;
    socklen_t length = sizeof(pid);
    if (getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) != 0 || pid <= 0)
        return true;
    char path[MAXPATHLEN];
    if (!OGProcessPath(pid, path, sizeof(path)))
        return true;
    static const char *const clients[] = {"/Applications/OnegramCore.app/OnegramCore", "/usr/libexec/onegram-core-service", "/usr/libexec/onegram-core-tunnel"};
    for (size_t index = 0; index < sizeof(clients) / sizeof(clients[0]); index++)
    {
        if (OGInstallIsSameFile(path, clients[index]))
            return true;
    }
    syslog(LOG_ERR, "key was not given to %s", path);
    return false;
}

static void OGImportServeFile(int client, const char *path)
{
    uint8_t header[4] = {0, 0, 0, 0};
    uint8_t *bytes = NULL;
    size_t length = 0;
    int file = path == NULL ? -1 : open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    struct stat info;
    if (file >= 0 && fstat(file, &info) == 0 && S_ISREG(info.st_mode) && info.st_size > 0 && info.st_size <= OGImportSizeLimit)
    {
        size_t capacity = (size_t)info.st_size;
        bytes = malloc(capacity);
        while (bytes != NULL && length < capacity)
        {
            ssize_t count = read(file, bytes + length, capacity - length);
            if (count > 0) { length += (size_t)count; continue; }
            if (count < 0 && errno == EINTR) continue;
            break;
        }
    }
    if (file >= 0)
        close(file);
    header[0] = (uint8_t)(length >> 24);
    header[1] = (uint8_t)(length >> 16);
    header[2] = (uint8_t)(length >> 8);
    header[3] = (uint8_t)length;
    if (OGImportWriteAll(client, header, sizeof(header)) && length != 0)
        OGImportWriteAll(client, bytes, length);
    free(bytes);
}

static void OGImportReady(CFFileDescriptorRef source, CFOptionFlags types, void *info)
{
    (void)types;
    (void)info;
    int client = accept(CFFileDescriptorGetNativeDescriptor(source), NULL, NULL);
    CFFileDescriptorEnableCallBacks(source, kCFFileDescriptorReadCallBack);
    if (client < 0)
        return;
    uid_t user = 0;
    gid_t group = 0;
    int enabled = 1;
    struct timeval timeout = {5, 0};
    if (getpeereid(client, &user, &group) == 0 && (user == 0 || user == OGMobileUser) &&
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) == 0 &&
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) == 0 &&
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) == 0)
    {
        uint8_t selector = 0;
        if (recv(client, &selector, sizeof(selector), MSG_WAITALL) == (ssize_t)sizeof(selector))
        {
            if (selector == OGImportSystemTunnel)
            {
                if (OGAcceptSystemTunnel(client))
                    return;
            }
            else if (selector == OGImportReleaseHold)
                OGSetHold(false);
            else if (selector == OGImportInstallUpdate)
                OGHelperProcessStart("update", client);
            else if (selector == OGImportCoreSeal)
            {
                if (OGSealPeerIsCore(client))
                {
                    OGSealEnsureFile();
                    OGImportServeFile(client, OGSealKeyPath);
                }
                else
                    OGImportServeFile(client, NULL);
            }
            else
                OGImportServeFile(client, OGImportPathForSelector(selector));
        }
    }
    close(client);
}

static int OGImportOpenListener(void)
{
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_len = sizeof(address);
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, OGImportSocketPath, sizeof(address.sun_path));
    unlink(address.sun_path);
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor < 0 || bind(descriptor, (struct sockaddr *)&address, sizeof(address)) != 0 ||
        chown(address.sun_path, 0, OGMobileUser) != 0 || chmod(address.sun_path, 0660) != 0 || listen(descriptor, 4) != 0)
        return -1;
    return descriptor;
}

static void OGStopOnSignal(int number)
{
    signal(number, SIG_IGN);
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)number, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^{ CFRunLoopStop(CFRunLoopGetMain()); });
    dispatch_resume(source);
}

static int OGRunCommand(const char *command)
{
    if (strcmp(command, "remove") == 0)
        return OGRemovalRun();
    if (strcmp(command, "update") == 0)
        return OGUpdateInstallerRun(false);
    if (strcmp(command, "resume-update") == 0)
        return OGUpdateInstallerRun(true);
    return 1;
}

int main(int argc, char *argv[])
{
    openlog("onegram-core-tunnel", LOG_PID, LOG_DAEMON);
    if (argc > 1)
        return OGRunCommand(argv[1]);
    signal(SIGPIPE, SIG_IGN);
    OGStopOnSignal(SIGTERM);
    OGStopOnSignal(SIGINT);
    umask(027);
    int listener = OGOpenListener();
    int importListener = OGImportOpenListener();
    OGSealEnsureFile();
    OGSetHold(access(OGHoldPath, F_OK) == 0);
    CFFileDescriptorRef source = NULL;
    CFFileDescriptorRef importSource = NULL;
    if (listener < 0 || !OGNetworkStateStart(OGSendNetwork) || !OGWatchDescriptor(listener, OGListenerReady, &source))
    {
        syslog(LOG_ERR, "unable to start: %s", strerror(errno));
        return 1;
    }
    if (importListener < 0 || !OGWatchDescriptor(importListener, OGImportReady, &importSource))
        syslog(LOG_ERR, "import channel unavailable: %s", strerror(errno));
    OGRemovalWatchApplication();
    OGUpdateInstallerResumeIfNeeded();
    CFRunLoopRun();
    OGDropClient();
    OGRouteTableHold(false);
    unlink(OGTunnelSocketPath);
    unlink(OGImportSocketPath);
    return 0;
}
