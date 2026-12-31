#import "OGCoreClient.h"

#import "../service/OGDirectNetwork.h"
#import "../shared/OGNetworkRules.h"
#import "../shared/OGRules.h"
#import "../shared/OGServiceChannel.h"
#import "../shared/OGSharedSettings.h"
#import "../shared/OGTunnelProtocol.h"
#import "OGTorSettings.h"
#import "OGPublicServers.h"
#import "VLESSSubscriptions.h"

#import <arpa/inet.h>
#import <sys/socket.h>
#import <unistd.h>

NSString *const OGCoreServiceErrorDomain = @"OnegramCore.Service";

static const NSTimeInterval OGClientRetryDelay = 1.0;
static const NSTimeInterval OGClientReplyLimit = 20.0;
static const NSTimeInterval OGClientSpeedReplyLimit = 60.0;
static const NSUInteger OGClientQuietAttempts = 4;
static const NSUInteger OGClientStartAttempts = 45;

@interface OGCoreClient ()
{
    NSCondition *_replyCondition;
    NSMutableDictionary *_replies;
    NSMutableSet *_awaited;
    NSUInteger _nextIdentifier;
    int _descriptor;
    dispatch_queue_t _sendQueue;
    NSUInteger _failedAttempts;
}

@property (atomic, copy) NSDictionary *status;
@property (atomic) BOOL connected;

@end

@implementation OGCoreClient

+ (OGCoreClient *)sharedClient
{
    static OGCoreClient *client = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        client = [[OGCoreClient alloc] initWithoutConnection];
        [OGOnegramCore setSharedCore:client];
    });
    return client;
}

- (id)initWithoutConnection
{
    self = [super initWithoutConnection];
    if (self != nil)
    {
        _replyCondition = [[NSCondition alloc] init];
        _replies = [NSMutableDictionary dictionary];
        _awaited = [NSMutableSet set];
        _sendQueue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.client", DISPATCH_QUEUE_SERIAL);
        _descriptor = -1;
        self.status = @{};
    }
    return self;
}

- (void)start
{
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(sendSettings) name:VLESSSubscriptionsDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(sendSettings) name:VLESSSubscriptionsInfoDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(sendSettings) name:OGRulesDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(sendSettings) name:OGPublicServersDidChangeNotification object:nil];
    for (NSString *name in @[OGNetworkRulesDidChangeNotification, OGProtectionDidChangeNotification, OGSharingDidChangeNotification, OGStatusBarSettingDidChangeNotification, OGHomeIconSettingDidChangeNotification])
        [center addObserver:self selector:@selector(sendSettings) name:name object:nil];
    [center addObserver:self selector:@selector(sendSettings) name:OGTorSettingsDidChangeNotification object:nil];
    [NSThread detachNewThreadSelector:@selector(run) toTarget:self withObject:nil];
}

- (int)openConnection
{
    struct sockaddr_un address;
    int descriptor = OGServiceAddress(&address) ? socket(AF_UNIX, SOCK_STREAM, 0) : -1;
    int enabled = 1;
    if (descriptor >= 0 && setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) == 0 &&
        connect(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0)
        return descriptor;
    if (descriptor >= 0)
        close(descriptor);
    return -1;
}

- (void)run
{
    for (;;)
    {
        @autoreleasepool
        {
            int descriptor = [self openConnection];
            if (descriptor >= 0)
            {
                _failedAttempts = 0;
                [self setConnection:descriptor];
                [self receiveFromConnection:descriptor];
                [self setConnection:-1];
                close(descriptor);
            }
            else if (++_failedAttempts >= OGClientQuietAttempts)
                [self showUnavailableService];
            [NSThread sleepForTimeInterval:OGClientRetryDelay];
        }
    }
}

- (void)setConnection:(int)descriptor
{
    dispatch_sync(_sendQueue, ^{ self->_descriptor = descriptor; });
    self.connected = descriptor >= 0;
    if (descriptor >= 0)
    {
        [self sendSettings];
        return;
    }
    NSMutableDictionary *status = [self.status mutableCopy];
    [status removeObjectForKey:OGStatusInterface];
    self.status = status;
    [_replyCondition lock];
    [_awaited removeAllObjects];
    [_replyCondition broadcast];
    [_replyCondition unlock];
}

- (void)receiveFromConnection:(int)descriptor
{
    for (;;)
    {
        @autoreleasepool
        {
            NSDictionary *message = OGServiceReceive(descriptor);
            if (message == nil)
                return;
            NSDictionary *status = message[OGServiceStatusKey];
            if (status != nil)
                [self applyStatus:status];
            if (message[OGServiceServersChangedKey] != nil)
                dispatch_async(dispatch_get_main_queue(), ^{ [self reloadStoredSettings]; });
            NSNumber *identifier = message[OGServiceIdentifierKey];
            if (identifier != nil)
                [self acceptReply:message identifier:identifier];
        }
    }
}

- (void)reloadStoredSettings
{
    [[VLESSSubscriptions shared] reloadStoredState];
}

- (void)applyStatus:(NSDictionary *)status
{
    NSArray *addresses = status[OGStatusResolvers];
    struct in_addr resolvers[4];
    uint32_t count = 0;
    for (NSString *address in addresses)
    {
        if (count < 4 && inet_pton(AF_INET, [address UTF8String], &resolvers[count]) == 1)
            count++;
    }
    OGDirectNetworkUpdate([status[OGStatusInterface] unsignedIntValue], resolvers, count);
    BOOL changed = ![[self lastingValuesOfStatus:status] isEqual:[self lastingValuesOfStatus:self.status]];
    self.status = status;
    if (changed)
        [self postChange];
}

- (NSDictionary *)lastingValuesOfStatus:(NSDictionary *)status
{
    NSMutableDictionary *values = [status mutableCopy];
    [values removeObjectForKey:OGStatusTestedSpeed];
    return values;
}

- (void)postChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        [[NSNotificationCenter defaultCenter] postNotificationName:OGOnegramCoreDidChangeNotification object:self];
    });
}

+ (NSString *)installPrefix
{
    NSString *path = [NSBundle mainBundle].bundlePath;
    NSString *ending = @"/Applications/OnegramCore.app";
    return [path hasSuffix:ending] && [path rangeOfString:@"/var/stash/"].location == NSNotFound ? [path substringToIndex:path.length - ending.length] : @"";
}

- (NSString *)unavailableServiceReason
{
    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *prefix = [OGCoreClient installPrefix];
    BOOL program = [manager fileExistsAtPath:[prefix stringByAppendingString:@"/usr/libexec/onegram-core-service"]];
    BOOL job = [manager fileExistsAtPath:[prefix stringByAppendingString:@"/Library/LaunchDaemons/dev.IllyaGIF.OnegramCore.service.plist"]];
    BOOL helper = [manager fileExistsAtPath:@OGTunnelSocketPath];
    NSString *key = !program || !job ? @"Service.Incomplete" : prefix.length != 0 ? @"Error.Service" : @"Service.NeedsRestart";
    return [NSString stringWithFormat:@"%@ (%d%d%d)", NSLocalizedString(key, nil), program ? 1 : 0, job ? 1 : 0, helper ? 1 : 0];
}

- (void)showUnavailableService
{
    BOOL starting = _failedAttempts < OGClientStartAttempts;
    self.status = @{OGStatusMode: @(self.mode), OGStatusPreferredMode: @(self.preferredMode), OGStatusState: @(starting ? OGOnegramCoreStateConnecting : OGOnegramCoreStateFailed),
        OGStatusErrorDomain: OGCoreServiceErrorDomain, OGStatusErrorCode: @1, OGStatusErrorText: starting ? NSLocalizedString(@"Service.Starting", nil) : [self unavailableServiceReason]};
    [self postChange];
}

- (void)acceptReply:(NSDictionary *)message identifier:(NSNumber *)identifier
{
    [_replyCondition lock];
    if ([_awaited containsObject:identifier])
        _replies[identifier] = message[OGServiceResultKey] ?: [NSNull null];
    [_replyCondition broadcast];
    [_replyCondition unlock];
}

- (void)sendCommand:(NSString *)command argument:(id)argument identifier:(NSNumber *)identifier
{
    NSMutableDictionary *message = [NSMutableDictionary dictionaryWithObject:command forKey:OGServiceCommandKey];
    if (argument != nil)
        message[OGServiceArgumentKey] = argument;
    if (identifier != nil)
        message[OGServiceIdentifierKey] = identifier;
    dispatch_async(_sendQueue, ^
    {
        if ((self->_descriptor >= 0 && OGServiceSend(self->_descriptor, message)) || identifier == nil)
            return;
        [self->_replyCondition lock];
        [self->_awaited removeObject:identifier];
        [self->_replyCondition broadcast];
        [self->_replyCondition unlock];
    });
}

- (id)resultOfCommand:(NSString *)command
{
    return [self resultOfCommand:command limit:OGClientReplyLimit];
}

- (id)resultOfCommand:(NSString *)command limit:(NSTimeInterval)limit
{
    [_replyCondition lock];
    NSNumber *identifier = @(++_nextIdentifier);
    [_awaited addObject:identifier];
    [_replyCondition unlock];
    [self sendCommand:command argument:nil identifier:identifier];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:limit];
    [_replyCondition lock];
    while (_replies[identifier] == nil && [_awaited containsObject:identifier] && [_replyCondition waitUntilDate:deadline])
        continue;
    id result = _replies[identifier];
    [_replies removeObjectForKey:identifier];
    [_awaited removeObject:identifier];
    [_replyCondition unlock];
    return result == [NSNull null] ? nil : result;
}

- (void)sendSettings
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        if (self.connected)
            [self sendCommand:OGServiceCommandSettings argument:[OGSharedSettings snapshot] identifier:nil];
    });
}

- (OGOnegramCoreMode)mode
{
    return [self.status[OGStatusMode] integerValue];
}

- (OGOnegramCoreMode)preferredMode
{
    NSNumber *mode = self.status[OGStatusPreferredMode];
    return mode == nil ? OGOnegramCoreModeWARP : [mode integerValue];
}

- (OGOnegramCoreState)state
{
    return [self.status[OGStatusState] integerValue];
}

- (NSError *)lastError
{
    NSDictionary *status = self.status;
    if (status[OGStatusErrorDomain] == nil)
        return nil;
    NSMutableDictionary *details = [NSMutableDictionary dictionary];
    details[NSLocalizedDescriptionKey] = status[OGStatusErrorText];
    if (status[OGStatusErrorStage] != nil)
        details[@"OGWarpStage"] = status[OGStatusErrorStage];
    return [NSError errorWithDomain:status[OGStatusErrorDomain] code:[status[OGStatusErrorCode] integerValue] userInfo:details];
}

- (NSError *)tunnelError
{
    NSNumber *code = self.status[OGStatusTunnelError];
    return code == nil ? nil : [NSError errorWithDomain:NSPOSIXErrorDomain code:[code integerValue] userInfo:nil];
}

- (void)dismissSystemTunnel
{
    [self sendCommand:OGServiceCommandDismissSystem argument:nil identifier:nil];
}

- (BOOL)knowsStatus
{
    return self.status[OGStatusInterface] != nil;
}

- (NSString *)otherTunnel
{
    return self.status[OGStatusOtherTunnel];
}

- (uint16_t)socksPort
{
    return 0;
}

- (uint16_t)datagramProxyPort
{
    return 0;
}

- (uint16_t)streamProxyPort
{
    return [self.status[OGStatusStreamPort] unsignedShortValue];
}

- (NSUInteger)torProgress
{
    return [self.status[OGStatusTorProgress] unsignedIntegerValue];
}

- (NSString *)torRoute
{
    return self.status[OGStatusTorRoute];
}

- (NSString *)torPhase
{
    return self.status[OGStatusTorPhase];
}

- (OGWarpMetrics)connectionMetrics
{
    OGWarpMetrics metrics = {0};
    metrics.attempt = [self.status[OGStatusAttempt] unsignedIntegerValue];
    metrics.offline = [self.status[OGStatusOffline] boolValue];
    return metrics;
}

- (NSTimeInterval)connectedAt
{
    return [self.status[OGStatusConnectedAt] doubleValue];
}

- (BOOL)reportSuggested
{
    return [self.status[OGStatusReportSuggested] boolValue];
}

- (BOOL)restricted
{
    return [self.status[OGStatusRestricted] boolValue];
}

- (void)changeStatusValues:(NSDictionary *)values
{
    NSMutableDictionary *status = [self.status mutableCopy];
    [status addEntriesFromDictionary:values];
    self.status = status;
    [self postChange];
}

- (void)setMode:(OGOnegramCoreMode)mode
{
    NSMutableDictionary *status = [self.status mutableCopy];
    [status removeObjectForKey:OGStatusErrorDomain];
    status[OGStatusMode] = @(mode);
    status[OGStatusState] = @(mode == OGOnegramCoreModeNone ? OGOnegramCoreStateDisabled : OGOnegramCoreStateConnecting);
    if (mode != OGOnegramCoreModeNone)
        status[OGStatusPreferredMode] = @(mode);
    self.status = status;
    [self postChange];
    [self sendCommand:OGServiceCommandMode argument:@(mode) identifier:nil];
}

- (void)setPreferredMode:(OGOnegramCoreMode)mode
{
    [self changeStatusValues:@{OGStatusPreferredMode: @(mode)}];
    [self sendCommand:OGServiceCommandPreferredMode argument:@(mode) identifier:nil];
}

- (void)reconnect
{
    [self sendCommand:OGServiceCommandReconnect argument:nil identifier:nil];
}

- (NSArray *)torCircuits
{
    return [self resultOfCommand:OGServiceCommandCircuits];
}

- (BOOL)torNewIdentity
{
    return [[self resultOfCommand:OGServiceCommandIdentity] boolValue];
}

- (NSInteger)measureLatency
{
    NSNumber *latency = [self resultOfCommand:OGServiceCommandLatency];
    return latency == nil ? -1 : [latency integerValue];
}

- (double)measureSpeed
{
    return [[self resultOfCommand:OGServiceCommandSpeed limit:OGClientSpeedReplyLimit] doubleValue];
}

- (double)testedSpeed
{
    return [self.status[OGStatusTestedSpeed] doubleValue];
}

- (NSUInteger)publicServerCount
{
    return [self.status[OGStatusPublicCount] unsignedIntegerValue];
}

- (NSTimeInterval)publicServerTime
{
    return [self.status[OGStatusPublicTime] doubleValue];
}

- (NSString *)report
{
    return [self resultOfCommand:OGServiceCommandReport];
}

- (BOOL)startedSafely
{
    return [self.status[OGStatusSafeStart] boolValue];
}

- (NSString *)networkName
{
    return self.status[OGStatusNetworkName];
}

- (NSArray *)sharingAddresses
{
    return self.status[OGStatusSharingAddresses];
}

- (NSError *)sharingError
{
    int code = [self.status[OGStatusSharingError] intValue];
    return code == 0 ? nil : [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
}

- (void)leaveSafeStart
{
    [self sendCommand:OGServiceCommandLeaveSafeStart argument:nil identifier:nil];
}

- (NSArray *)connections
{
    NSArray *connections = [self resultOfCommand:OGServiceCommandConnections];
    return [connections isKindOfClass:[NSArray class]] ? connections : nil;
}

- (NSDictionary *)usage
{
    NSDictionary *usage = [self resultOfCommand:OGServiceCommandUsage];
    return [usage isKindOfClass:[NSDictionary class]] ? usage : nil;
}

- (void)clearUsage
{
    [self sendCommand:OGServiceCommandClearUsage argument:nil identifier:nil];
}

- (NSArray *)history
{
    NSArray *entries = [self resultOfCommand:OGServiceCommandHistory];
    return [entries isKindOfClass:[NSArray class]] ? entries : nil;
}

@end
