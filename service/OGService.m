#import "OGService.h"
#import "OGBypassMonitor.h"
#import "OGConnectionLog.h"
#import "OGGateway.h"
#import "OGJournal.h"
#import "OGHistory.h"
#import "OGLiveIcon.h"
#import "OGNetworkWatcher.h"
#import "OGSafeStart.h"
#import "OGSharingServer.h"
#import "OGStatusIcon.h"
#import "OGCoreSeal.h"
#import "OGRuleBook.h"
#import "OGSpeedTest.h"
#import "OGSystemBridge.h"
#import "OGTunnelController.h"

#import "OGAppStatus.h"
#import "OGCoreSupport.h"
#import "OGNetworkAccess.h"
#import "OGPublicServers.h"
#import "../shared/OGNetworkRules.h"
#import "../shared/OGRules.h"
#import "../shared/OGSecureLookup.h"
#import "../shared/OGServiceChannel.h"
#import "../shared/OGSharedSettings.h"
#import "VLESSSubscriptions.h"

#import <SystemConfiguration/SystemConfiguration.h>
#import <netinet/in.h>
#import <signal.h>
#import <sys/resource.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <unistd.h>

static const NSTimeInterval OGServiceStatusInterval = 1.0;
static const NSTimeInterval OGServiceAccessDelay = 12.0;
static const NSTimeInterval OGServiceUpdateInterval = 600.0;
static const rlim_t OGServiceDescriptorLimit = 1000;
static const int OGServiceSendTimeout = 5;
static const useconds_t OGServiceAcceptDelay = 100000;
static const NSTimeInterval OGServiceKeyWait = 10.0;
static const NSUInteger OGServiceNoteLimit = 400;
static NSString *const OGServiceAdoptedKey = @"OGService.adoptedSettings";

@interface OGServiceClient : NSObject

@property (nonatomic, readonly) int descriptor;
@property (nonatomic, readonly) dispatch_queue_t queue;
- (instancetype)initWithDescriptor:(int)descriptor;
- (void)send:(NSDictionary *)message;
- (void)sendStatus:(NSDictionary *)message;

@end

@interface OGServiceClient ()
{
    NSDictionary *_status;
}

@end

@implementation OGServiceClient

- (instancetype)initWithDescriptor:(int)descriptor
{
    self = [super init];
    if (self != nil)
    {
        _descriptor = descriptor;
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.service.client", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)dealloc
{
    close(_descriptor);
}

- (void)send:(NSDictionary *)message
{
    dispatch_async(_queue, ^{ [self deliver:message]; });
}

- (void)deliver:(NSDictionary *)message
{
    if (!OGServiceSend(_descriptor, message))
        shutdown(_descriptor, SHUT_RDWR);
}

- (void)sendStatus:(NSDictionary *)message
{
    @synchronized (self)
    {
        BOOL planned = _status != nil;
        _status = message;
        if (planned)
            return;
    }
    dispatch_async(_queue, ^
    {
        NSDictionary *status = nil;
        @synchronized (self)
        {
            status = self->_status;
            self->_status = nil;
        }
        [self deliver:status];
    });
}

@end

@interface OGService : NSObject
{
    NSMutableArray *_clients;
    NSTimer *_timer;
    OGAppStatus _status;
    NSTimeInterval _connectedAt;
    BOOL _accessPlanned;
    BOOL _restricted;
}

@end

@implementation OGService

- (instancetype)init
{
    self = [super init];
    if (self != nil)
        _clients = [NSMutableArray array];
    return self;
}

- (BOOL)start
{
    int listener = [self openListener];
    if (listener < 0)
    {
        NSLog(@"Service socket is unavailable: %s", strerror(errno));
        return NO;
    }
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(coreDidChange) name:OGOnegramCoreDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(tunnelDidChange) name:OGTunnelDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(rulesDidChange) name:OGRulesDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(serversDidChange) name:VLESSSubscriptionsDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(serversDidChange) name:VLESSSubscriptionsInfoDidChangeNotification object:nil];
    [[OGJournal sharedJournal] start];
    [[OGHistory sharedHistory] start];
    [[OGConnectionLog sharedLog] start];
    __unsafe_unretained OGService *service = self;
    [OGJournal sharedJournal].suggestionChanged = ^{ [service sendStatus]; };
    [[OGTunnelController sharedController] start];
    [[OGBypassMonitor sharedMonitor] start];
    [center addObserver:self selector:@selector(sendStatus) name:OGNetworkDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(sendStatus) name:OGSharingStateDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(showStatusIcon) name:OGStatusBarSettingDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(homeIconSettingDidChange) name:OGHomeIconSettingDidChangeNotification object:nil];
    [[OGNetworkWatcher sharedWatcher] start];
    [[OGSharingServer sharedServer] start];
    [center addObserver:self selector:@selector(updatePublicServers) name:OGPublicServersDidChangeNotification object:nil];
    [NSTimer scheduledTimerWithTimeInterval:OGServiceUpdateInterval target:self selector:@selector(updatePublicServers) userInfo:nil repeats:YES];
    [self updatePublicServers];
    [self coreDidChange];
    [NSThread detachNewThreadSelector:@selector(acceptClients:) toTarget:self withObject:@(listener)];
    [OGSystemBridge sharedBridge].commandReceived = ^(NSDictionary *message) { [service handleMessage:message client:nil]; };
    [OGSystemBridge sharedBridge].tunnelWanted = ^BOOL{ return [OGOnegramCore sharedCore].mode != OGOnegramCoreModeNone; };
    [[OGSystemBridge sharedBridge] start];
    return YES;
}

- (int)openListener
{
    NSString *path = OGServiceSocketPath();
    NSString *directory = [path stringByDeletingLastPathComponent];
    NSError *error = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:&error])
        NSLog(@"Service directory was not created: %@", error);
    struct sockaddr_un address;
    if (!OGServiceAddress(&address))
        return -1;
    unlink(address.sun_path);
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor < 0 || bind(descriptor, (struct sockaddr *)&address, sizeof(address)) != 0 || chmod(address.sun_path, 0600) != 0 || listen(descriptor, 8) != 0)
        return -1;
    return descriptor;
}

- (void)acceptClients:(NSNumber *)listener
{
    for (;;)
    {
        @autoreleasepool
        {
            int descriptor = accept([listener intValue], NULL, NULL);
            int enabled = 1;
            struct timeval timeout = {OGServiceSendTimeout, 0};
            if (descriptor < 0)
            {
                usleep(OGServiceAcceptDelay);
                continue;
            }
            if (setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) != 0 ||
                setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) != 0)
            {
                close(descriptor);
                continue;
            }
            OGServiceClient *client = [[OGServiceClient alloc] initWithDescriptor:descriptor];
            [NSThread detachNewThreadSelector:@selector(serveClient:) toTarget:self withObject:client];
        }
    }
}

- (void)serveClient:(OGServiceClient *)client
{
    @autoreleasepool
    {
        dispatch_async(dispatch_get_main_queue(), ^{ [self addClient:client]; });
        NSDictionary *message = nil;
        do
        {
            @autoreleasepool
            {
                message = OGServiceReceive(client.descriptor);
                NSDictionary *received = message;
                if (received != nil)
                    dispatch_async(dispatch_get_main_queue(), ^{ [self handleMessage:received client:client]; });
            }
        }
        while (message != nil);
        dispatch_async(dispatch_get_main_queue(), ^{ [self removeClient:client]; });
    }
}

- (void)addClient:(OGServiceClient *)client
{
    [_clients addObject:client];
    if (_timer == nil)
        _timer = [NSTimer scheduledTimerWithTimeInterval:OGServiceStatusInterval target:self selector:@selector(sendStatus) userInfo:nil repeats:YES];
    [self sendStatus];
}

- (void)removeClient:(OGServiceClient *)client
{
    [_clients removeObject:client];
    if (_clients.count != 0)
        return;
    [_timer invalidate];
    _timer = nil;
}

- (void)coreDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        OGAppStatus status = OGAppStatusCurrent();
        if (status.state != OGOnegramCoreStateConnected)
            self->_connectedAt = 0.0;
        else if (self->_connectedAt == 0.0 || status.mode != self->_status.mode)
            self->_connectedAt = [NSProcessInfo processInfo].systemUptime;
        self->_status = status;
        if (status.mode == OGOnegramCoreModeNone)
            [[OGSystemBridge sharedBridge] modeDidTurnOff];
        [self planAccessCheck];
        [[OGLiveIcon sharedIcon] showStatus:status];
        [self showStatusIcon];
        [self sendStatus];
    });
}

- (void)homeIconSettingDidChange
{
    [[OGLiveIcon sharedIcon] showStatus:_status];
}

- (void)showStatusIcon
{
    OGTunnelController *tunnel = [OGTunnelController sharedController];
    OGStatusBarMode mode = [OGNetworkRules showsModeInStatusBar] ? (OGStatusBarMode)_status.mode : OGStatusBarModeNone;
    [[OGStatusIcon sharedIcon] showMode:mode visible:_status.state == OGOnegramCoreStateConnected && tunnel.error == nil && !tunnel.managedBySystem];
}

- (void)tunnelDidChange
{
    [self showStatusIcon];
    [self sendStatus];
}

- (void)updatePublicServers
{
    if (![OGPublicServers enabled])
        return;
    struct sockaddr_in address = {.sin_len = sizeof(address), .sin_family = AF_INET};
    SCNetworkReachabilityRef reachability = SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&address);
    SCNetworkReachabilityFlags flags = 0;
    BOOL known = reachability != NULL && SCNetworkReachabilityGetFlags(reachability, &flags);
    if (reachability != NULL)
        CFRelease(reachability);
    if (known && (flags & kSCNetworkReachabilityFlagsReachable) != 0)
        [[OGPublicServers shared] updateListsOnMobileNetwork:(flags & kSCNetworkReachabilityFlagsIsWWAN) != 0];
}

- (BOOL)awaitsConnection
{
    return _status.mode != OGOnegramCoreModeNone && _status.state != OGOnegramCoreStateConnected;
}

- (void)planAccessCheck
{
    if (![self awaitsConnection])
        _restricted = NO;
    else if (!_accessPlanned)
    {
        _accessPlanned = YES;
        [self performSelector:@selector(checkAccess) withObject:nil afterDelay:OGServiceAccessDelay];
    }
}

- (void)checkAccess
{
    _accessPlanned = NO;
    if (![self awaitsConnection])
        return;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        BOOL restricted = [OGNetworkAccessCheck currentAccess] == OGNetworkAccessRestricted;
        dispatch_async(dispatch_get_main_queue(), ^
        {
            self->_restricted = restricted && [self awaitsConnection];
            [self sendStatus];
        });
    });
}

- (void)serversDidChange
{
    for (OGServiceClient *client in _clients)
        [client send:@{OGServiceServersChangedKey: @YES}];
}

- (NSDictionary *)statusValues
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    OGTunnelController *tunnel = [OGTunnelController sharedController];
    OGWarpMetrics metrics = core.connectionMetrics;
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    values[OGStatusMode] = @(_status.mode);
    values[OGStatusState] = @(_status.state);
    values[OGStatusPreferredMode] = @(core.preferredMode);
    values[OGStatusTorProgress] = @(core.torProgress);
    values[OGStatusAttempt] = @(metrics.attempt);
    values[OGStatusOffline] = @(metrics.offline);
    values[OGStatusConnectedAt] = @(_connectedAt);
    values[OGStatusReportSuggested] = @([OGJournal sharedJournal].reportSuggested);
    if ([OGPublicServers enabled])
    {
        values[OGStatusPublicCount] = @([OGPublicServers shared].listCount);
        values[OGStatusPublicTime] = @([OGPublicServers shared].listTime);
    }
    values[OGStatusTestedSpeed] = @([OGSpeedTest currentAverage]);
    values[OGStatusRestricted] = @(_restricted);
    values[OGStatusStreamPort] = @(core.streamProxyPort);
    values[OGStatusSafeStart] = @([OGSafeStart active]);
    if ([OGNetworkWatcher sharedWatcher].networkName != nil)
        values[OGStatusNetworkName] = [OGNetworkWatcher sharedWatcher].networkName;
    if ([OGNetworkRules sharesConnection])
    {
        values[OGStatusSharingAddresses] = [[OGSharingServer sharedServer] addresses];
        values[OGStatusSharingError] = @([OGSharingServer sharedServer].failure);
    }
    values[OGStatusInterface] = @(tunnel.interfaceIndex);
    values[OGStatusManagedBySystem] = @(tunnel.managedBySystem);
    if (tunnel.otherTunnel != nil)
        values[OGStatusOtherTunnel] = tunnel.otherTunnel;
    values[OGStatusResolvers] = tunnel.resolvers ?: @[];
    if (core.torRoute != nil)
        values[OGStatusTorRoute] = core.torRoute;
    if (core.torPhase != nil)
        values[OGStatusTorPhase] = core.torPhase;
    if (tunnel.error != nil)
        values[OGStatusTunnelError] = @(tunnel.error.code);
    NSError *error = core.lastError;
    if (error != nil)
    {
        values[OGStatusErrorDomain] = error.domain;
        values[OGStatusErrorCode] = @(error.code);
        values[OGStatusErrorText] = error.localizedDescription ?: error.domain;
        if ([error.userInfo[@"OGWarpStage"] isKindOfClass:[NSString class]])
            values[OGStatusErrorStage] = error.userInfo[@"OGWarpStage"];
    }
    return values;
}

- (void)sendStatus
{
    if (_clients.count == 0)
        return;
    NSDictionary *message = @{OGServiceStatusKey: [self statusValues]};
    for (OGServiceClient *client in _clients)
        [client sendStatus:message];
}

- (void)applySettings:(NSDictionary *)settings
{
    if ([settings isKindOfClass:[NSDictionary class]])
        [OGSharedSettings applySnapshot:settings];
    [[VLESSSubscriptions shared] reloadStoredState];
}

- (void)rulesDidChange
{
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{ [[OGRuleBook sharedBook] reload]; });
}

- (id)resultOfCommand:(NSString *)command
{
    if ([command isEqualToString:OGServiceCommandLatency])
        return @([[OGGateway sharedGateway] measureLatency]);
    if ([command isEqualToString:OGServiceCommandCircuits])
        return [[OGOnegramCore sharedCore] torCircuits];
    if ([command isEqualToString:OGServiceCommandIdentity])
        return @([[OGOnegramCore sharedCore] torNewIdentity]);
    if ([command isEqualToString:OGServiceCommandSpeed])
        return @([OGSpeedTest measureDownload]);
    if ([command isEqualToString:OGServiceCommandHistory])
        return [[OGHistory sharedHistory] entries];
    if ([command isEqualToString:OGServiceCommandConnections])
        return [[OGConnectionLog sharedLog] connections];
    if ([command isEqualToString:OGServiceCommandUsage])
        return [[OGConnectionLog sharedLog] usage];
    if ([command isEqualToString:OGServiceCommandReport])
        return [[OGJournal sharedJournal] report];
    return nil;
}

- (void)handleMessage:(NSDictionary *)message client:(OGServiceClient *)client
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    NSString *command = message[OGServiceCommandKey];
    id argument = message[OGServiceArgumentKey];
    NSNumber *identifier = message[OGServiceIdentifierKey];
    if (identifier != nil)
    {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
        {
            id result = [self resultOfCommand:command];
            [client send:result == nil ? @{OGServiceIdentifierKey: identifier} : @{OGServiceIdentifierKey: identifier, OGServiceResultKey: result}];
        });
    }
    else if ([command isEqual:OGServiceCommandMode])
        [core setMode:[argument integerValue]];
    else if ([command isEqual:OGServiceCommandPower])
    {
        BOOL enabled = [argument boolValue];
        if (enabled != (core.mode != OGOnegramCoreModeNone))
            [core setMode:enabled ? core.preferredMode : OGOnegramCoreModeNone];
    }
    else if ([command isEqual:OGServiceCommandDismissSystem])
        [[OGSystemBridge sharedBridge] dismiss];
    else if ([command isEqual:OGServiceCommandNote] && [argument isKindOfClass:[NSString class]])
        OGCoreNote(@"[system] %@", [argument length] <= OGServiceNoteLimit ? argument : [argument substringToIndex:OGServiceNoteLimit]);
    else if ([command isEqual:OGServiceCommandPreferredMode])
    {
        if (core.mode == OGOnegramCoreModeNone)
            [core setPreferredMode:[argument integerValue]];
    }
    else if ([command isEqual:OGServiceCommandReconnect])
        [core reconnect];
    else if ([command isEqual:OGServiceCommandClearUsage])
        [[OGConnectionLog sharedLog] clearUsage];
    else if ([command isEqual:OGServiceCommandLeaveSafeStart])
    {
        [OGSafeStart leave];
        [self rulesDidChange];
        [[NSNotificationCenter defaultCenter] postNotificationName:OGSharingDidChangeNotification object:nil];
        [self sendStatus];
    }
    else if ([command isEqual:OGServiceCommandSettings])
        [self applySettings:argument];
}

@end

static void OGServiceAdoptPreviousSettings(void)
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:OGServiceAdoptedKey] != nil)
        return;
    NSString *library = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) lastObject];
    NSString *file = [NSString stringWithFormat:@"Preferences/%@.plist", [OGCoreResourceBundle() bundleIdentifier]];
    NSDictionary *previous = [NSDictionary dictionaryWithContentsOfFile:[library stringByAppendingPathComponent:file]];
    for (NSString *key in previous)
    {
        if (![key hasPrefix:@"Apple"] && ![key hasPrefix:@"NS"])
            [defaults setObject:previous[key] forKey:key];
    }
    [defaults setBool:YES forKey:OGServiceAdoptedKey];
    [defaults synchronize];
}

static dispatch_source_t OGServiceSignalSources[NSIG];

static void OGServiceStopOnSignal(int number)
{
    signal(number, SIG_IGN);
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)number, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^
    {
        [[OGStatusIcon sharedIcon] showMode:OGStatusBarModeNone visible:NO];
        [[OGStatusIcon sharedIcon] clearMode];
        [[OGHistory sharedHistory] finish];
        [[OGConnectionLog sharedLog] finish];
        [OGSafeStart noteFinish];
        [[OGJournal sharedJournal] finish];
        exit(0);
    });
    OGServiceSignalSources[number] = source;
    dispatch_resume(source);
}

static void OGServiceWaitForKey(void)
{
    NSTimeInterval deadline = [NSProcessInfo processInfo].systemUptime + OGServiceKeyWait;
    while (!OGCoreSealHelperAnswers() && [NSProcessInfo processInfo].systemUptime < deadline)
        usleep(200000);
}

int OGServiceMain(NSString *applicationPath)
{
    NSBundle *application = [NSBundle bundleWithPath:applicationPath];
    if (application == nil)
    {
        NSLog(@"Application is missing: %@", applicationPath);
        return 1;
    }
    OGCoreSetResourceBundle(application);
    OGServiceAdoptPreviousSettings();
    struct rlimit limit;
    if (getrlimit(RLIMIT_NOFILE, &limit) == 0 && limit.rlim_cur < OGServiceDescriptorLimit)
    {
        limit.rlim_cur = MIN(OGServiceDescriptorLimit, limit.rlim_max);
        if (setrlimit(RLIMIT_NOFILE, &limit) != 0)
            NSLog(@"Descriptor limit was not raised: %s", strerror(errno));
    }
    OGServiceStopOnSignal(SIGTERM);
    OGServiceStopOnSignal(SIGINT);
    [[NSFileManager defaultManager] createDirectoryAtPath:[OGServiceSocketPath() stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:NULL];
    [OGSafeStart noteStart];
    OGSecureLookupInstall();
    OGServiceWaitForKey();
    if ([OGSafeStart hopeless] && ![OGNetworkRules blocksUnprotected])
        [[OGOnegramCore sharedCore] setMode:OGOnegramCoreModeNone];
    OGService *service = [[OGService alloc] init];
    if (![service start])
        return 1;
    CFRunLoopRun();
    return 0;
}
