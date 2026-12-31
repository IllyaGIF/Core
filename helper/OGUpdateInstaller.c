#include "OGUpdateInstaller.h"
#include "OGHelperProcess.h"
#include "OGInstallPath.h"
#include "../shared/OGUpdateManifest.h"
#include "../shared/OGWakeHold.h"

#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <string.h>
#include <sys/file.h>
#include <sys/param.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <syslog.h>
#include <unistd.h>

#define OGStoredPackage OGHelperFolder "/update.deb"
#define OGStoredManifest OGHelperFolder "/update.manifest"
#define OGStoredAttempts OGHelperFolder "/update.attempts"
#define OGStoredLock OGHelperFolder "/update.lock"
#define OGInstallerLog "/var/run/onegram-core-update.log"

enum {
    OGInstallerTimedOut = -2,
    OGInstallerAttemptLimit = 3,
    OGInstallerManagerWait = 900,
    OGInstallerCommandLimit = 900,
    OGInstallerRepairDelay = 5,
    OGInstallerResumeDelay = 30
};

extern char **environ;

static const char *OGInstallerArchitecture(void)
{
    char prefix[MAXPATHLEN];
    return OGInstallPath("", prefix, sizeof(prefix)) && prefix[0] != '\0' ? "iphoneos-arm64" : "iphoneos-arm";
}

static int OGInstallerOpen(const char *path)
{
    struct stat info;
    int file = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (file >= 0 && fstat(file, &info) == 0 && S_ISREG(info.st_mode))
        return file;
    if (file >= 0)
        close(file);
    return -1;
}

static size_t OGInstallerRead(const char *path, uint8_t *bytes, size_t capacity)
{
    int file = OGInstallerOpen(path);
    size_t length = 0;
    while (file >= 0 && length < capacity)
    {
        ssize_t count = read(file, bytes + length, capacity - length);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            break;
        length += (size_t)count;
    }
    if (file >= 0)
        close(file);
    return length;
}

static bool OGInstallerWriteAll(int file, const uint8_t *bytes, size_t length)
{
    while (length != 0)
    {
        ssize_t count = write(file, bytes, length);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return false;
        bytes += count;
        length -= (size_t)count;
    }
    return true;
}

static bool OGInstallerStore(const char *path, const uint8_t *bytes, size_t length)
{
    int file = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    bool stored = file >= 0 && OGInstallerWriteAll(file, bytes, length) && fsync(file) == 0;
    if (file >= 0)
        close(file);
    return stored;
}

static bool OGInstallerCopyPackage(void)
{
    int source = OGInstallerOpen(OGUpdatePackagePath);
    int target = source < 0 ? -1 : open(OGStoredPackage, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    uint8_t buffer[32768];
    uint64_t copied = 0;
    bool complete = false;
    while (target >= 0 && copied <= OGUpdatePackageLimit)
    {
        ssize_t count = read(source, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR)
            continue;
        complete = count == 0;
        if (count <= 0 || !OGInstallerWriteAll(target, buffer, (size_t)count))
            break;
        copied += (uint64_t)count;
    }
    if (source >= 0)
        close(source);
    if (target >= 0)
    {
        complete = complete && fsync(target) == 0;
        close(target);
    }
    return complete;
}

static bool OGInstallerStoredPackageMatches(const OGUpdateManifest *manifest)
{
    int file = OGInstallerOpen(OGStoredPackage);
    bool matches = file >= 0 && OGUpdateFileMatches(file, manifest);
    if (file >= 0)
        close(file);
    return matches;
}

static void OGInstallerForget(void)
{
    unlink(OGStoredManifest);
    unlink(OGStoredAttempts);
    unlink(OGStoredPackage);
}

static bool OGInstallerTake(OGUpdateManifest *manifest)
{
    uint8_t text[OGUpdateManifestLimit];
    size_t length = OGInstallerRead(OGUpdateManifestPath, text, sizeof(text));
    OGInstallerForget();
    if (OGUpdateManifestRead(text, length, OGInstallerArchitecture(), manifest) && manifest->build > OGInstalledBuild &&
        OGInstallerCopyPackage() && OGInstallerStoredPackageMatches(manifest) && OGInstallerStore(OGStoredManifest, text, length))
        return true;
    OGInstallerForget();
    return false;
}

static bool OGInstallerRestore(OGUpdateManifest *manifest)
{
    uint8_t text[OGUpdateManifestLimit];
    size_t length = OGInstallerRead(OGStoredManifest, text, sizeof(text));
    return OGUpdateManifestRead(text, length, OGInstallerArchitecture(), manifest) && OGInstallerStoredPackageMatches(manifest);
}

static bool OGInstallerCountAttempt(void)
{
    uint8_t attempts = 0;
    OGInstallerRead(OGStoredAttempts, &attempts, sizeof(attempts));
    attempts++;
    return attempts <= OGInstallerAttemptLimit && OGInstallerStore(OGStoredAttempts, &attempts, sizeof(attempts));
}

static bool OGInstallerWaitForManager(void)
{
    for (int second = 0; second < OGInstallerManagerWait; second++)
    {
        if (!OGHelperPackagesAreChanging())
            return true;
        sleep(1);
    }
    return false;
}

static int OGInstallerCommand(const char *program, const char *const *arguments)
{
    posix_spawn_file_actions_t actions;
    if (posix_spawn_file_actions_init(&actions) != 0)
        return -1;
    pid_t process = 0;
    int failure = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    if (failure == 0)
        failure = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, OGInstallerLog, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (failure == 0)
        failure = posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO);
    if (failure == 0)
        failure = posix_spawnp(&process, program, &actions, NULL, (char *const *)arguments, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (failure != 0)
    {
        syslog(LOG_ERR, "%s was not started: %s", program, strerror(failure));
        return -1;
    }
    for (int second = 0; second < OGInstallerCommandLimit; second++)
    {
        int status = 0;
        pid_t finished = waitpid(process, &status, WNOHANG);
        if (finished == process)
            return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
        if (finished < 0 && errno != EINTR)
            return -1;
        sleep(1);
    }
    syslog(LOG_ERR, "%s did not finish", program);
    return OGInstallerTimedOut;
}

static int OGInstallerManager(const char *action, const char *subject)
{
    char manager[MAXPATHLEN];
    if (!OGInstallPath("/usr/bin/dpkg", manager, sizeof(manager)))
        return -1;
    const char *arguments[] = {"dpkg", action, subject, NULL};
    int status = OGInstallerCommand(manager, arguments);
    syslog(LOG_NOTICE, "dpkg %s finished: %d", action, status);
    return status;
}

static void OGInstallerStartDaemons(void)
{
    static const char *const names[] = {"tunnel", "service", "update"};
    for (size_t index = 0; index < sizeof(names) / sizeof(names[0]); index++)
    {
        char suffix[128], path[MAXPATHLEN];
        strlcpy(suffix, "/Library/LaunchDaemons/dev.IllyaGIF.OnegramCore.", sizeof(suffix));
        strlcat(suffix, names[index], sizeof(suffix));
        strlcat(suffix, ".plist", sizeof(suffix));
        if (!OGInstallPath(suffix, path, sizeof(path)))
            continue;
        const char *arguments[] = {"launchctl", "load", path, NULL};
        OGInstallerCommand("launchctl", arguments);
    }
}

static OGUpdateReply OGInstallerApply(const OGUpdateManifest *manifest)
{
    if (!OGInstallerWaitForManager())
        return OGUpdateReplyBusy;
    unlink(OGInstallerLog);
    if (manifest->build <= OGInstalledBuild && OGInstallerManager("--configure", OGHelperPackage) == 0)
        return OGUpdateReplyInstalled;
    if (!OGInstallerCountAttempt())
        return OGUpdateReplyFailed;
    sync();
    int status = OGInstallerManager("-i", OGStoredPackage);
    if (status == 0)
        return OGUpdateReplyInstalled;
    if (status == OGInstallerTimedOut)
    {
        OGInstallerStartDaemons();
        return OGUpdateReplyFailed;
    }
    sleep(OGInstallerRepairDelay);
    OGInstallerManager("--configure", OGHelperPackage);
    if (OGInstallerWaitForManager() && OGInstallerManager("-i", OGStoredPackage) == 0)
        return OGUpdateReplyInstalled;
    OGInstallerStartDaemons();
    return OGUpdateReplyFailed;
}

static int OGInstallerLock(void)
{
    OGHelperMakeFolder();
    int file = open(OGStoredLock, O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
    if (file >= 0 && fcntl(file, F_SETFD, FD_CLOEXEC) == 0 && flock(file, LOCK_EX | LOCK_NB) == 0)
        return file;
    if (file >= 0)
        close(file);
    return -1;
}

static void OGInstallerReply(int client, OGUpdateReply reply)
{
    uint8_t byte = (uint8_t)reply;
    if (client >= 0)
        send(client, &byte, sizeof(byte), MSG_DONTWAIT);
}

int OGUpdateInstallerRun(bool resumes)
{
    OGHelperProcessPrepare();
    openlog("onegram-core-update", LOG_PID, LOG_DAEMON);
    int client = resumes ? -1 : dup(STDOUT_FILENO);
    int silence = open("/dev/null", O_RDWR);
    if (client >= 0)
        fcntl(client, F_SETFD, FD_CLOEXEC);
    if (silence >= 0)
    {
        dup2(silence, STDOUT_FILENO);
        close(silence);
    }
    if (OGInstallerLock() < 0)
    {
        OGInstallerReply(client, OGUpdateReplyBusy);
        return 1;
    }
    OGWakeHoldBegin();
    OGUpdateManifest manifest;
    if (!(resumes ? OGInstallerRestore(&manifest) : OGInstallerTake(&manifest)))
    {
        syslog(LOG_ERR, "update was refused");
        OGInstallerForget();
        OGInstallerReply(client, OGUpdateReplyRefused);
        return 1;
    }
    syslog(LOG_NOTICE, "installing Core %s (%u) over build %u", manifest.version, manifest.build, (unsigned)OGInstalledBuild);
    OGInstallerReply(client, OGUpdateReplyAccepted);
    OGUpdateReply reply = OGInstallerApply(&manifest);
    OGInstallerForget();
    OGInstallerReply(client, reply);
    return reply == OGUpdateReplyInstalled ? 0 : 1;
}

void OGUpdateInstallerResumeIfNeeded(void)
{
    if (access(OGStoredManifest, F_OK) != 0)
        return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)OGInstallerResumeDelay * (int64_t)NSEC_PER_SEC), dispatch_get_main_queue(), ^
    {
        if (access(OGStoredManifest, F_OK) == 0)
            OGHelperProcessStart("resume-update", -1);
    });
}
