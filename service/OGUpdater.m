#import "OGUpdater.h"
#import "OGCommandLine.h"
#import "OGDirectNetwork.h"

#import "../shared/OGNetworkRules.h"
#import "../shared/OGSecureLookup.h"
#import "../shared/OGServiceChannel.h"
#import "../shared/OGTunnelProtocol.h"
#import "../shared/OGUpdateManifest.h"
#import "../shared/OGUpdateState.h"
#import "../shared/OGWakeHold.h"
#import "OGCoreHTTPSFetch.h"
#import "OGCoreSocket.h"
#import "OGOnegramCore.h"

#import <SystemConfiguration/SystemConfiguration.h>
#import <arpa/inet.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <net/if.h>
#import <notify.h>
#import <signal.h>
#import <sys/mount.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/time.h>
#import <sys/un.h>
#import <unistd.h>

typedef struct {
    const char *host;
    const char *manifest;
    const char *packages;
} OGUpdaterSource;

static const OGUpdaterSource OGUpdaterSources[] = {
    {"github.com", "/IllyaGIF/Core/releases/latest/download/core-update.txt", "/IllyaGIF/Core/releases/latest/download/"},
    {"illyagif-repo.pages.dev", "/core-update.txt", "/debs/"}
};

enum {
    OGUpdaterSourceCount = sizeof(OGUpdaterSources) / sizeof(OGUpdaterSources[0]),
    OGUpdaterRouteCount = OGUpdaterSourceCount * 2,
    OGUpdaterRedirectLimit = 5,
    OGUpdaterStallLimit = 8,
    OGUpdaterRestartStalls = 4,
    OGUpdaterRunLimit = 5,
    OGUpdaterLaunchLimit = 20,
    OGUpdaterInstallLimit = 3,
    OGUpdaterIdleSeconds = 15,
    OGUpdaterReplySeconds = 1800,
    OGUpdaterPauseLimit = 15,
    OGUpdaterSpaceFactor = 4
};

static const NSTimeInterval OGUpdaterCheckPause = 300.0;
static const NSTimeInterval OGUpdaterNetworkWait = 60.0;
static const NSTimeInterval OGUpdaterSpeedWindow = 20.0;
static const uint64_t OGUpdaterSpeedMinimum = 4096;
static const uint64_t OGUpdaterProgressStep = 64 * 1024;
static const NSTimeInterval OGUpdaterProgressPause = 1.0;
static const NSTimeInterval OGUpdaterRestWait = 1740.0;
static const NSTimeInterval OGUpdaterRestLimit = 259200.0;
static const NSTimeInterval OGUpdaterDownloadLimit = 2700.0;
static const NSTimeInterval OGUpdaterRequestLifetime = 600.0;
static const NSTimeInterval OGUpdaterRestStep = 2.0;
static const NSTimeInterval OGUpdaterLaunchStep = 0.5;
static const char OGUpdaterSpringBoardServices[] = "/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices";
static NSString *const OGUpdaterFormerSettings = @"/var/mobile/Library/Preferences/dev.IllyaGIF.OnegramCore.plist";
static NSString *const OGUpdaterFormerKey = @"OGUpdate.disabled";

@class OGUpdater;

typedef struct {
    OGCoreFetchHead *head;
    __unsafe_unretained OGUpdater *updater;
    __unsafe_unretained NSMutableData *text;
    int file;
    BOOL started;
    BOOL mayRestart;
    uint64_t size;
    uint64_t received;
    uint64_t rangeStart;
    uint64_t windowReceived;
    NSTimeInterval windowStart;
} OGUpdaterTransfer;

@interface OGUpdater : NSObject
{
    NSMutableDictionary *_values;
    NSString *_architecture;
    NSString *_identifier;
    NSUInteger _installedBuild;
    OGUpdateManifest _manifest;
    NSData *_manifestText;
    BOOL _direct;
    NSTimeInterval _progressAt;
}

- (instancetype)initWithApplication:(NSBundle *)application;
- (void)run;
- (void)packageReached:(uint64_t)received;

@end

static NSTimeInterval OGUpdaterNow(void)
{
    return [NSDate timeIntervalSinceReferenceDate];
}

static NSTimeInterval OGUpdaterUptime(void)
{
    return [NSProcessInfo processInfo].systemUptime;
}

static int OGUpdaterTransferIsSlow(void *context)
{
    OGUpdaterTransfer *transfer = context;
    NSTimeInterval now = OGUpdaterUptime();
    if (transfer->text != nil || now - transfer->windowStart < OGUpdaterSpeedWindow)
        return 0;
    BOOL slow = transfer->received < transfer->windowReceived + OGUpdaterSpeedMinimum * (uint64_t)OGUpdaterSpeedWindow;
    transfer->windowStart = now;
    transfer->windowReceived = transfer->received;
    return slow;
}

static void OGUpdaterReceiveHeader(void *context, const char *name, const char *value)
{
    OGUpdaterTransfer *transfer = context;
    unsigned long long start = 0;
    if (strcasecmp(name, "Content-Range") == 0 && sscanf(value, "bytes %llu-", &start) == 1)
        transfer->rangeStart = start;
}

static BOOL OGUpdaterBeginFile(OGUpdaterTransfer *transfer)
{
    transfer->started = YES;
    if (transfer->head->statusCode == 206)
        return transfer->rangeStart == transfer->received;
    if (transfer->received != 0 && !transfer->mayRestart)
        return NO;
    transfer->received = 0;
    transfer->windowReceived = 0;
    return ftruncate(transfer->file, 0) == 0 && lseek(transfer->file, 0, SEEK_SET) == 0;
}

static int OGUpdaterReceiveBody(void *context, const uint8_t *bytes, size_t length, __unused int64_t expected)
{
    OGUpdaterTransfer *transfer = context;
    if (transfer->text != nil)
    {
        [transfer->text appendBytes:bytes length:length];
        transfer->received += length;
        return 0;
    }
    if ((!transfer->started && !OGUpdaterBeginFile(transfer)) || length > transfer->size - transfer->received)
        return 1;
    while (length != 0)
    {
        ssize_t count = write(transfer->file, bytes, length);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return 1;
        bytes += count;
        length -= (size_t)count;
        transfer->received += (uint64_t)count;
    }
    [transfer->updater packageReached:transfer->received];
    return 0;
}

@implementation OGUpdater

- (instancetype)initWithApplication:(NSBundle *)application
{
    self = [super init];
    if (self != nil)
    {
        NSString *path = application.bundlePath;
        _architecture = [path hasPrefix:@"/var/jb/"] || [path hasPrefix:@"/private/preboot/"] ? @"iphoneos-arm64" : @"iphoneos-arm";
        _installedBuild = (NSUInteger)[[application infoDictionary][@"CFBundleVersion"] integerValue];
        _identifier = application.bundleIdentifier;
        _values = [[OGUpdateState values] mutableCopy];
    }
    return self;
}

#pragma mark - State

- (void)save
{
    _values[OGUpdateChangedKey] = @(OGUpdaterNow());
    [OGUpdateState saveValues:_values];
}

- (void)enterPhase:(OGUpdatePhase)phase failure:(OGUpdateFailure)failure
{
    _values[OGUpdatePhaseKey] = @(phase);
    _values[OGUpdateFailureKey] = @(failure);
    if (phase != OGUpdatePhaseDownloading)
        [_values removeObjectForKey:OGUpdateProgressKey];
    [self save];
}

- (void)note:(NSString *)detail
{
    _values[OGUpdateDetailKey] = detail;
    NSLog(@"Update: %@", detail);
}

- (void)packageReached:(uint64_t)received
{
    NSTimeInterval now = OGUpdaterUptime();
    if (now - _progressAt < OGUpdaterProgressPause)
        return;
    _progressAt = now;
    _values[OGUpdateProgressKey] = @((double)received / (double)_manifest.size);
    [self save];
}

- (OGUpdateRequest)takeRequest
{
    NSTimeInterval time = 0.0;
    OGUpdateRequest request = [OGUpdateState requestSentAt:&time];
    if (request == OGUpdateRequestNone || [_values[OGUpdateSeenKey] doubleValue] == time)
        return OGUpdateRequestNone;
    _values[OGUpdateSeenKey] = @(time);
    [self save];
    NSTimeInterval age = [[NSDate date] timeIntervalSince1970] - time;
    return request == OGUpdateRequestInstall && (age < 0.0 || age > OGUpdaterRequestLifetime) ? OGUpdateRequestCheck : request;
}

- (BOOL)hasNewRequest
{
    NSTimeInterval time = 0.0;
    return [OGUpdateState requestSentAt:&time] != OGUpdateRequestNone && [_values[OGUpdateSeenKey] doubleValue] != time;
}

- (void)answerRequest
{
    if (_values[OGUpdateSeenKey] != nil)
        _values[OGUpdateAnsweredKey] = _values[OGUpdateSeenKey];
}

- (void)forgetRelease
{
    for (NSString *key in @[OGUpdateVersionKey, OGUpdateBuildKey, OGUpdateSizeKey, OGUpdateReadyKey, OGUpdateAttemptsKey])
        [_values removeObjectForKey:key];
    [self removePackagesExcept:nil];
    unlink(OGUpdateManifestPath);
    unlink(OGUpdatePackagePath);
}

- (void)rememberRelease
{
    if ([_values[OGUpdateBuildKey] unsignedIntegerValue] != _manifest.build || ![_values[OGUpdateSizeKey] isEqual:@(_manifest.size)])
        [self forgetRelease];
    _values[OGUpdateVersionKey] = @(_manifest.version);
    _values[OGUpdateBuildKey] = @(_manifest.build);
    _values[OGUpdateSizeKey] = @(_manifest.size);
}

#pragma mark - Network

- (BOOL)chooseDirectRoute:(BOOL)direct
{
    if (!direct)
    {
        if (_direct)
            OGDirectNetworkUpdate(0, NULL, 0);
        _direct = NO;
        return YES;
    }
    if ([OGNetworkRules blocksUnprotected])
        return NO;
    NSDictionary *status = OGCommandLineStatus();
    unsigned interface = [status[OGStatusInterface] unsignedIntValue];
    if (interface == 0 || [status[OGStatusMode] integerValue] == OGOnegramCoreModeNone)
        return NO;
    struct in_addr resolvers[OGTunnelResolverLimit];
    uint32_t count = 0;
    for (NSString *address in status[OGStatusResolvers])
    {
        if (count < OGTunnelResolverLimit && inet_pton(AF_INET, [address UTF8String], &resolvers[count]) == 1)
            count++;
    }
    OGDirectNetworkUpdate(interface, resolvers, count);
    _direct = YES;
    return YES;
}

- (BOOL)networkIsMobile
{
    char name[IF_NAMESIZE];
    unsigned interface = [OGCommandLineStatus()[OGStatusInterface] unsignedIntValue];
    if (interface != 0 && if_indextoname(interface, name) != NULL)
        return strncmp(name, "pdp_ip", 6) == 0;
    struct sockaddr_in address = {.sin_len = sizeof(address), .sin_family = AF_INET};
    SCNetworkReachabilityRef reachability = SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&address);
    SCNetworkReachabilityFlags flags = 0;
    BOOL known = reachability != NULL && SCNetworkReachabilityGetFlags(reachability, &flags);
    if (reachability != NULL)
        CFRelease(reachability);
    return known && (flags & kSCNetworkReachabilityFlagsIsWWAN) != 0;
}

- (BOOL)waitForNetwork
{
    NSTimeInterval deadline = OGUpdaterUptime() + OGUpdaterNetworkWait;
    while (!OGCoreSocketHasNetwork())
    {
        if (OGUpdaterUptime() >= deadline)
            return NO;
        sleep(1);
    }
    return YES;
}

- (BOOL)fetchPath:(NSString *)path fromHost:(const char *)host transfer:(OGUpdaterTransfer *)transfer
{
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://%s%@", host, path]];
    NSString *range = [NSString stringWithFormat:@"Range: bytes=%llu-", transfer->received];
    const char *const headers[] = {"User-Agent: Core", transfer->received == 0 ? NULL : [range UTF8String], NULL};
    for (int hop = 0; hop <= OGUpdaterRedirectLimit; hop++)
    {
        if (![[[url scheme] lowercaseString] isEqualToString:@"https"] || [url host].length == 0)
            break;
        NSString *resource = CFBridgingRelease(CFURLCopyPath((__bridge CFURLRef)url));
        NSString *query = CFBridgingRelease(CFURLCopyQueryString((__bridge CFURLRef)url, NULL));
        if (query.length != 0)
            resource = [resource stringByAppendingFormat:@"?%@", query];
        OGCoreFetchRequest request;
        OGCoreFetchHead head;
        memset(&request, 0, sizeof(request));
        memset(&head, 0, sizeof(head));
        request.host = [[url host] UTF8String];
        request.port = [[url port] unsignedShortValue];
        request.path = resource.length == 0 ? "/" : [resource UTF8String];
        request.headers = headers;
        request.idleTimeoutSeconds = OGUpdaterIdleSeconds;
        request.maximumBodyLength = transfer->size;
        request.isCancelled = OGUpdaterTransferIsSlow;
        request.receiveBody = OGUpdaterReceiveBody;
        request.receiveHeader = OGUpdaterReceiveHeader;
        request.context = transfer;
        transfer->head = &head;
        transfer->rangeStart = UINT64_MAX;
        transfer->windowStart = OGUpdaterUptime();
        transfer->windowReceived = transfer->received;
        OGCoreFetchStatus status = OGCoreHTTPSFetch(&request, &head);
        transfer->head = NULL;
        if (status == OGCoreFetchStatusOK && (head.statusCode == 200 || head.statusCode == 206))
            return YES;
        BOOL moved = status == OGCoreFetchStatusOK && head.statusCode >= 301 && head.statusCode <= 308 && head.location[0] != '\0';
        if (!moved)
        {
            [self note:[NSString stringWithFormat:@"%@%@: status %d, HTTP %d", [url host], _direct ? @" directly" : @"", (int)status, head.statusCode]];
            return NO;
        }
        NSString *location = [NSString stringWithUTF8String:head.location];
        url = location == nil ? nil : [[NSURL URLWithString:location relativeToURL:url] absoluteURL];
    }
    [self note:[NSString stringWithFormat:@"%s: wrong redirect", host]];
    return NO;
}

- (BOOL)fetchManifest
{
    for (NSUInteger route = 0; route < OGUpdaterRouteCount; route++)
    {
        @autoreleasepool
        {
            const OGUpdaterSource *source = &OGUpdaterSources[route % OGUpdaterSourceCount];
            if (![self chooseDirectRoute:route >= OGUpdaterSourceCount])
                return NO;
            NSMutableData *text = [NSMutableData data];
            OGUpdaterTransfer transfer = {.text = text, .file = -1, .size = OGUpdateManifestLimit};
            if (![self fetchPath:@(source->manifest) fromHost:source->host transfer:&transfer])
                continue;
            if (OGUpdateManifestRead(text.bytes, text.length, [_architecture UTF8String], &_manifest))
            {
                _manifestText = text;
                return YES;
            }
            [self note:[NSString stringWithFormat:@"%s: release description is not genuine", source->host]];
        }
    }
    return NO;
}

#pragma mark - Package

- (NSString *)partialName
{
    return [NSString stringWithFormat:@"package-%u-%02x%02x%02x%02x", _manifest.build, _manifest.digest[0], _manifest.digest[1], _manifest.digest[2], _manifest.digest[3]];
}

- (void)removePackagesExcept:(NSString *)kept
{
    NSFileManager *manager = [NSFileManager defaultManager];
    for (NSString *name in [manager contentsOfDirectoryAtPath:@OGUpdateDirectory error:NULL])
    {
        if ([name hasPrefix:@"package-"] && ![name isEqualToString:kept])
            [manager removeItemAtPath:[@OGUpdateDirectory stringByAppendingPathComponent:name] error:NULL];
    }
}

- (BOOL)hasSpaceAfter:(uint64_t)received
{
    struct statfs volume;
    if (statfs(OGUpdateDirectory, &volume) != 0)
        return YES;
    return (uint64_t)volume.f_bavail * (uint64_t)volume.f_bsize >= _manifest.size - received + _manifest.size * OGUpdaterSpaceFactor;
}

- (OGUpdateFailure)fillFile:(int)file allowsMobile:(BOOL)allowsMobile
{
    BOOL restarted = NO, replaced = NO;
    NSUInteger stalls = 0, route = 0;
    NSTimeInterval deadline = OGUpdaterUptime() + OGUpdaterDownloadLimit;
    while (stalls < OGUpdaterStallLimit && OGUpdaterUptime() < deadline)
    {
        @autoreleasepool
        {
            struct stat info;
            if (fstat(file, &info) != 0)
                return OGUpdateFailureSpace;
            uint64_t received = (uint64_t)info.st_size;
            if (received == _manifest.size && OGUpdateFileMatches(file, &_manifest))
                return fsync(file) == 0 ? OGUpdateFailureNone : OGUpdateFailureSpace;
            if (received >= _manifest.size)
            {
                [self note:@"package does not match its description"];
                if (restarted)
                    return OGUpdateFailurePackage;
                restarted = YES;
                received = 0;
                route++;
                if (ftruncate(file, 0) != 0)
                    return OGUpdateFailureSpace;
            }
            if (![self hasSpaceAfter:received])
                return OGUpdateFailureSpace;
            if (![self waitForNetwork])
                return OGUpdateFailureNetwork;
            if (!allowsMobile && [self networkIsMobile])
                return OGUpdateFailureMobile;
            const OGUpdaterSource *source = &OGUpdaterSources[route % OGUpdaterSourceCount];
            BOOL available = [self chooseDirectRoute:route % OGUpdaterRouteCount >= OGUpdaterSourceCount];
            if (!available)
            {
                route = 0;
                [self chooseDirectRoute:NO];
                source = &OGUpdaterSources[0];
            }
            if (stalls != 0)
                sleep((unsigned)MIN(1U << stalls, (unsigned)OGUpdaterPauseLimit));
            if (lseek(file, (off_t)received, SEEK_SET) < 0)
                return OGUpdateFailureSpace;
            OGUpdaterTransfer transfer = {.updater = self, .file = file, .size = _manifest.size, .received = received, .mayRestart = !replaced && stalls >= OGUpdaterRestartStalls};
            NSString *path = [@(source->packages) stringByAppendingString:@(_manifest.file)];
            if ([self fetchPath:path fromHost:source->host transfer:&transfer] && transfer.received == _manifest.size)
                continue;
            if (transfer.received < received)
                replaced = YES;
            if (transfer.received >= received + OGUpdaterProgressStep)
                stalls = 0;
            else
            {
                stalls++;
                route++;
            }
        }
    }
    return OGUpdateFailureNetwork;
}

- (OGUpdateFailure)downloadAllowingMobile:(BOOL)allowsMobile
{
    NSString *name = [self partialName];
    NSString *path = [@OGUpdateDirectory stringByAppendingPathComponent:name];
    [self removePackagesExcept:name];
    if (access([path fileSystemRepresentation], F_OK) != 0)
        rename(OGUpdatePackagePath, [path fileSystemRepresentation]);
    int file = open([path fileSystemRepresentation], O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
    if (file < 0)
        return OGUpdateFailureSpace;
    OGUpdateFailure failure = [self fillFile:file allowsMobile:allowsMobile];
    close(file);
    if (failure == OGUpdateFailurePackage)
        unlink([path fileSystemRepresentation]);
    return failure;
}

#pragma mark - Installation

- (BOOL)phoneRests
{
    static int token = 0;
    static BOOL registered = NO;
    uint64_t lit = 0;
    if (!registered)
        registered = notify_register_check("com.apple.iokit.hid.displayStatus", &token) == NOTIFY_STATUS_OK;
    return !registered || notify_get_state(token, &lit) != NOTIFY_STATUS_OK || lit == 0;
}

- (BOOL)waitForRest
{
    NSTimeInterval deadline = OGUpdaterUptime() + OGUpdaterRestWait;
    NSTimeInterval waited = OGUpdaterNow() - [_values[OGUpdateReadyKey] doubleValue];
    if (waited >= OGUpdaterRestLimit)
        return YES;
    for (;;)
    {
        @autoreleasepool
        {
            if (OGUpdaterUptime() >= deadline || ![OGUpdateState automatic])
                return NO;
            if ([self phoneRests])
                return YES;
            OGUpdateRequest request = [self takeRequest];
            if (request == OGUpdateRequestInstall)
                return YES;
            if (request != OGUpdateRequestNone)
            {
                [self answerRequest];
                [self save];
            }
            [NSThread sleepForTimeInterval:OGUpdaterRestStep];
        }
    }
}

- (void)reopenApplication
{
    void *library = dlopen(OGUpdaterSpringBoardServices, RTLD_LAZY);
    int (*launch)(CFStringRef, Boolean) = library == NULL ? NULL : (int (*)(CFStringRef, Boolean))dlsym(library, "SBSLaunchApplicationWithIdentifier");
    int failure = -1;
    for (int attempt = 0; launch != NULL && failure != 0 && attempt < OGUpdaterLaunchLimit; attempt++)
    {
        [NSThread sleepForTimeInterval:OGUpdaterLaunchStep];
        failure = launch((__bridge CFStringRef)_identifier, false);
    }
    if (failure != 0)
        [self note:[NSString stringWithFormat:@"application was not reopened: %d", failure]];
}

- (void)closeApplication
{
    int request[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t size = 0;
    if (sysctl(request, 4, NULL, &size, NULL, 0) != 0)
        return;
    size += size / 4;
    NSMutableData *storage = [NSMutableData dataWithLength:size];
    struct kinfo_proc *processes = storage.mutableBytes;
    if (sysctl(request, 4, processes, &size, NULL, 0) != 0)
        return;
    for (size_t index = 0; index < size / sizeof(*processes); index++)
    {
        if (strcmp(processes[index].kp_proc.p_comm, "OnegramCore") == 0)
            kill(processes[index].kp_proc.p_pid, SIGKILL);
    }
}

- (int)openHelper
{
    struct sockaddr_un address;
    struct timeval limit = {OGUpdaterReplySeconds, 0};
    int enabled = 1;
    uint8_t selector = OGImportInstallUpdate;
    memset(&address, 0, sizeof(address));
    address.sun_len = sizeof(address);
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, OGImportSocketPath, sizeof(address.sun_path));
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor >= 0 && setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) == 0 &&
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit)) == 0 &&
        connect(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0 && send(descriptor, &selector, sizeof(selector), 0) == (ssize_t)sizeof(selector))
        return descriptor;
    if (descriptor >= 0)
        close(descriptor);
    return -1;
}

- (OGUpdateReply)installPackage
{
    NSString *path = [@OGUpdateDirectory stringByAppendingPathComponent:[self partialName]];
    if (![_manifestText writeToFile:@OGUpdateManifestPath options:NSDataWritingAtomic error:NULL] || rename([path fileSystemRepresentation], OGUpdatePackagePath) != 0)
        return OGUpdateReplyRefused;
    int helper = [self openHelper];
    uint8_t reply = OGUpdateReplyNone;
    while (helper >= 0)
    {
        uint8_t byte = 0;
        ssize_t count = recv(helper, &byte, sizeof(byte), 0);
        if (count < 0 && errno == EINTR)
            continue;
        if (count != (ssize_t)sizeof(byte))
            break;
        reply = byte;
    }
    if (helper >= 0)
        close(helper);
    rename(OGUpdatePackagePath, [path fileSystemRepresentation]);
    return (OGUpdateReply)reply;
}

- (void)install
{
    NSUInteger attempts = [_values[OGUpdateAttemptsKey] unsignedIntegerValue];
    _values[OGUpdateAttemptsKey] = @(attempts + 1);
    [self enterPhase:OGUpdatePhaseInstalling failure:OGUpdateFailureNone];
    OGUpdateReply reply = [self installPackage];
    [self note:[NSString stringWithFormat:@"installer answered %d", (int)reply]];
    if (reply == OGUpdateReplyBusy || reply == OGUpdateReplyNone)
        _values[OGUpdateAttemptsKey] = @(attempts);
    if (reply == OGUpdateReplyBusy)
    {
        [self enterPhase:OGUpdatePhaseReady failure:OGUpdateFailureBusy];
    }
    else if (reply != OGUpdateReplyInstalled)
        [self enterPhase:OGUpdatePhaseFailed failure:reply == OGUpdateReplyRefused ? OGUpdateFailurePackage : OGUpdateFailureInstall];
}

#pragma mark - Order of work

- (void)adoptFormerSetting
{
    if (_values.count != 0)
        return;
    if ([[NSDictionary dictionaryWithContentsOfFile:OGUpdaterFormerSettings][OGUpdaterFormerKey] boolValue])
        [OGUpdateState setAutomatic:NO];
    [self save];
}

- (void)finishPreviousRun
{
    NSUInteger build = [_values[OGUpdateBuildKey] unsignedIntegerValue];
    OGUpdatePhase phase = [_values[OGUpdatePhaseKey] integerValue];
    if (build != 0 && build <= _installedBuild)
    {
        BOOL reopens = phase == OGUpdatePhaseInstalling && [OGUpdateState takeReopening];
        [_values removeObjectForKey:OGUpdateDetailKey];
        [self forgetRelease];
        [self enterPhase:OGUpdatePhaseIdle failure:OGUpdateFailureNone];
        if (reopens)
            [self reopenApplication];
    }
    else if (phase == OGUpdatePhaseInstalling)
        [self enterPhase:OGUpdatePhaseFailed failure:OGUpdateFailureInstall];
    else if (phase == OGUpdatePhaseDownloading)
        [self enterPhase:OGUpdatePhaseIdle failure:OGUpdateFailureNone];
}

- (BOOL)checkForRequest:(OGUpdateRequest)request
{
    BOOL known = [self waitForNetwork] && [self fetchManifest];
    [self answerRequest];
    if (!known)
    {
        if (request != OGUpdateRequestNone)
            [self enterPhase:OGUpdatePhaseFailed failure:OGUpdateFailureNetwork];
        else
            [self save];
        return NO;
    }
    [_values removeObjectForKey:OGUpdateDetailKey];
    _values[OGUpdateCheckedKey] = @(OGUpdaterNow());
    if (_manifest.build <= _installedBuild)
    {
        [self forgetRelease];
        [self enterPhase:OGUpdatePhaseIdle failure:OGUpdateFailureNone];
        return NO;
    }
    [self rememberRelease];
    if ([_values[OGUpdatePhaseKey] integerValue] == OGUpdatePhaseFailed && request == OGUpdateRequestNone)
        [self save];
    else
        [self enterPhase:OGUpdatePhaseIdle failure:OGUpdateFailureNone];
    return YES;
}

- (void)runOnce
{
    [self finishPreviousRun];
    OGUpdateRequest request = [self takeRequest];
    BOOL wanted = request == OGUpdateRequestInstall, automatic = [OGUpdateState automatic];
    NSTimeInterval passed = OGUpdaterNow() - [_values[OGUpdateCheckedKey] doubleValue];
    if (request == OGUpdateRequestNone && (!automatic || (passed >= 0.0 && passed < OGUpdaterCheckPause)))
        return;
    OGWakeHoldBegin();
    if (![self checkForRequest:request] || !(wanted || automatic))
        return;
    if (!wanted && [_values[OGUpdateAttemptsKey] unsignedIntegerValue] >= OGUpdaterInstallLimit)
        return;
    if (!wanted && [self networkIsMobile])
        return;
    [self enterPhase:OGUpdatePhaseDownloading failure:OGUpdateFailureNone];
    OGUpdateFailure failure = [self downloadAllowingMobile:wanted];
    if (failure != OGUpdateFailureNone)
    {
        BOOL postponed = failure == OGUpdateFailureMobile;
        [self enterPhase:postponed ? OGUpdatePhaseIdle : OGUpdatePhaseFailed failure:postponed ? OGUpdateFailureNone : failure];
        return;
    }
    OGUpdateRequest late = [self takeRequest];
    wanted = wanted || late == OGUpdateRequestInstall;
    if (late != OGUpdateRequestNone)
        [self answerRequest];
    if (_values[OGUpdateReadyKey] == nil)
        _values[OGUpdateReadyKey] = @(OGUpdaterNow());
    [self enterPhase:OGUpdatePhaseReady failure:OGUpdateFailureNone];
    if (!wanted && ![self waitForRest])
    {
        if (![OGUpdateState automatic])
            [self enterPhase:OGUpdatePhaseIdle failure:OGUpdateFailureNone];
        return;
    }
    if (!wanted && [self phoneRests])
        [self closeApplication];
    [self install];
}

- (void)run
{
    [self adoptFormerSetting];
    NSUInteger count = 0;
    do
    {
        @autoreleasepool
        {
            [self runOnce];
        }
    }
    while (++count < OGUpdaterRunLimit && [_values[OGUpdatePhaseKey] integerValue] != OGUpdatePhaseInstalling && [self hasNewRequest]);
}

@end

int OGUpdaterRun(NSString *applicationPath)
{
    NSBundle *application = [NSBundle bundleWithPath:applicationPath];
    if (application == nil)
        return 1;
    [OGUpdateState prepare];
    OGSecureLookupInstall();
    [[[OGUpdater alloc] initWithApplication:application] run];
    return 0;
}

NSString *OGUpdaterSummary(void)
{
    NSDictionary *values = [OGUpdateState values];
    NSString *log = [NSString stringWithContentsOfFile:@"/var/run/onegram-core-update.log" encoding:NSUTF8StringEncoding error:NULL];
    NSTimeInterval checked = [values[OGUpdateCheckedKey] doubleValue];
    return [NSString stringWithFormat:@"automatic %d, phase %@, failure %@, found %@ (%@), checked %@, %@%@", [OGUpdateState automatic] ? 1 : 0, values[OGUpdatePhaseKey] ?: @"-",
        values[OGUpdateFailureKey] ?: @"-", values[OGUpdateVersionKey] ?: @"-", values[OGUpdateBuildKey] ?: @"-",
        checked == 0.0 ? @"never" : [NSDate dateWithTimeIntervalSinceReferenceDate:checked], values[OGUpdateDetailKey] ?: @"-", log.length == 0 ? @"" : [@"\n" stringByAppendingString:log]];
}
