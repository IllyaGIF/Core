#import "OGSystemTunnel.h"

#import "OGStyle.h"
#import "OGToast.h"

#import "../client/OGCoreClient.h"
#import "../shared/OGNetworkRules.h"
#import "../shared/OGSystemLink.h"
#import "OGPlatformVersion.h"

#import <UIKit/UIKit.h>
#import <dlfcn.h>

NSString *const OGSystemTunnelDidChangeNotification = @"OGSystemTunnelDidChangeNotification";

#ifdef __LP64__

#import <NetworkExtension/NetworkExtension.h>

static NSString *const OGSystemTunnelEnabledKey = @"OGSystemTunnel.enabled";
static NSString *const OGSystemTunnelChoiceKey = @"OGSystemTunnel.choice";
static NSString *const OGSystemTunnelBuildKey = @"OGSystemTunnel.build";
static NSString *const OGSystemTunnelProvider = @"dev.IllyaGIF.OnegramCore.tunnel";

@protocol OGDisconnectReason <NSObject>

- (void)fetchLastDisconnectErrorWithCompletionHandler:(void (^)(NSError *error))handler;

@end

static const char *OGSystemTunnelFramework = "/System/Library/Frameworks/NetworkExtension.framework/NetworkExtension";
static const NSTimeInterval OGSystemTunnelCheckDelay = 2.0;
static const NSTimeInterval OGSystemTunnelCheckLimit = 6.0;
static const NSTimeInterval OGSystemTunnelSteadyTime = 30.0;
static const NSTimeInterval OGSystemTunnelRemovalDelay = 0.5;
static const NSUInteger OGSystemTunnelStartLimit = 3;
static const NSInteger OGSystemTunnelNeededVersion = 12;

@interface OGSystemTunnel ()
{
    NETunnelProviderManager *_manager;
    BOOL _busy;
    BOOL _searched;
    BOOL _prepared;
    BOOL _warned;
    NSUInteger _starts;
    NSTimeInterval _startedAt;
    NSTimeInterval _unwantedAt;
    NSTimeInterval _connectedAt;
    NSTimeInterval _checkPlannedAt;
    NSString *_failure;
}

@end

#endif

@implementation OGSystemTunnel

+ (OGSystemTunnel *)sharedTunnel
{
    static OGSystemTunnel *tunnel = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        tunnel = [[OGSystemTunnel alloc] init];
    });
    return tunnel;
}

#ifdef __LP64__

- (BOOL)available
{
    static BOOL available = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        NSString *extension = [[[NSBundle mainBundle] builtInPlugInsPath] stringByAppendingPathComponent:@"OnegramCoreTunnel.appex"];
        available = OGPlatformMajorVersion() >= 9 && [[NSFileManager defaultManager] fileExistsAtPath:extension] &&
            dlopen(OGSystemTunnelFramework, RTLD_LAZY) != NULL && NSClassFromString(@"NETunnelProviderManager") != Nil;
    });
    return available;
}

- (BOOL)enabled
{
    if (!self.available)
        return NO;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:OGSystemTunnelChoiceKey] != nil)
        return [defaults boolForKey:OGSystemTunnelChoiceKey];
    return OGPlatformMajorVersion() >= OGSystemTunnelNeededVersion || [defaults boolForKey:OGSystemTunnelEnabledKey];
}

- (void)start
{
    if (!self.available)
        return;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(checkLater) name:OGOnegramCoreDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(checkAfterReturn) name:UIApplicationDidBecomeActiveNotification object:nil];
    NSString *const __unsafe_unretained *statusName = (NSString *const __unsafe_unretained *)dlsym(RTLD_DEFAULT, "NEVPNStatusDidChangeNotification");
    if (statusName != NULL)
        [center addObserver:self selector:@selector(checkLater) name:*statusName object:nil];
}

+ (NSString *)build
{
    return [[NSBundle mainBundle] infoDictionary][@"CFBundleVersion"];
}

static NSTimeInterval OGSystemTunnelNow(void)
{
    return [NSProcessInfo processInfo].systemUptime;
}

static BOOL OGSystemTunnelIsActive(NEVPNStatus status)
{
    return status == NEVPNStatusConnected || status == NEVPNStatusConnecting || status == NEVPNStatusReasserting;
}

- (void)checkLater
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        if (self->_checkPlannedAt == 0.0)
            self->_checkPlannedAt = OGSystemTunnelNow();
        else if (OGSystemTunnelNow() - self->_checkPlannedAt >= OGSystemTunnelCheckLimit)
            return;
        [self planCheck];
    });
}

- (void)checkAfterReturn
{
    _checkPlannedAt = OGSystemTunnelNow();
    [self planCheck];
}

- (void)planCheck
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(coreDidChange) object:nil];
    [self performSelector:@selector(coreDidChange) withObject:nil afterDelay:OGSystemTunnelCheckDelay];
}

- (void)retryAfterFailure:(NSString *)failure
{
    _failure = failure;
    NSLog(@"System VPN is not ready: %@", failure);
    if (++_starts < OGSystemTunnelStartLimit)
        [self checkLater];
    else if (!_warned)
    {
        _warned = YES;
        [OGToast showText:[NSString stringWithFormat:OGLocalized(@"System.Failed"), failure]];
    }
}

- (void)storeEnabled:(BOOL)enabled
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:enabled forKey:OGSystemTunnelChoiceKey];
    [defaults synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:OGSystemTunnelDidChangeNotification object:self];
}

- (void)loadManager:(void (^)(NETunnelProviderManager *manager, NSError *error))completion
{
    [NSClassFromString(@"NETunnelProviderManager") loadAllFromPreferencesWithCompletionHandler:^(NSArray *managers, NSError *error)
    {
        dispatch_async(dispatch_get_main_queue(), ^
        {
            NETunnelProviderManager *found = nil;
            for (NETunnelProviderManager *manager in managers)
            {
                NETunnelProviderProtocol *protocol = (NETunnelProviderProtocol *)manager.protocolConfiguration;
                if ([protocol respondsToSelector:@selector(providerBundleIdentifier)] && [protocol.providerBundleIdentifier isEqualToString:OGSystemTunnelProvider])
                    found = manager;
            }
            completion(found, error);
        });
    }];
}

- (void)finishWithError:(NSError *)error enabled:(BOOL)enabled completion:(void (^)(NSError *error))completion
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        self->_busy = NO;
        if (error == nil)
        {
            self->_failure = nil;
            [self storeEnabled:enabled];
        }
        completion(error);
        if (error == nil)
            [self checkLater];
    });
}

- (void)saveManager:(NETunnelProviderManager *)manager completion:(void (^)(NSError *error))completion
{
    NETunnelProviderProtocol *protocol = [[NSClassFromString(@"NETunnelProviderProtocol") alloc] init];
    protocol.providerBundleIdentifier = OGSystemTunnelProvider;
    protocol.serverAddress = @"Core";
    manager.protocolConfiguration = protocol;
    manager.localizedDescription = @"Core";
    manager.enabled = YES;
    [manager saveToPreferencesWithCompletionHandler:^(NSError *error)
    {
        if (error != nil)
        {
            [self finishWithError:error enabled:NO completion:completion];
            return;
        }
        [manager loadFromPreferencesWithCompletionHandler:^(NSError *loadError)
        {
            dispatch_async(dispatch_get_main_queue(), ^
            {
                self->_manager = manager;
                if (loadError == nil)
                    [[NSUserDefaults standardUserDefaults] setObject:[OGSystemTunnel build] forKey:OGSystemTunnelBuildKey];
            });
            [self finishWithError:loadError enabled:YES completion:completion];
        }];
    }];
}

- (void)setEnabled:(BOOL)enabled completion:(void (^)(NSError *error))completion
{
    _busy = YES;
    _prepared = NO;
    _warned = NO;
    _starts = 0;
    [self loadManager:^(NETunnelProviderManager *manager, NSError *error)
    {
        if (error != nil)
            [self finishWithError:error enabled:NO completion:completion];
        else if (enabled)
            [self saveManager:manager ?: [[NSClassFromString(@"NETunnelProviderManager") alloc] init] completion:completion];
        else if (manager == nil)
            [self finishWithError:nil enabled:NO completion:completion];
        else
        {
            self->_manager = nil;
            [[OGCoreClient sharedClient] dismissSystemTunnel];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGSystemTunnelRemovalDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^
            {
                [manager.connection stopVPNTunnel];
                [manager removeFromPreferencesWithCompletionHandler:^(NSError *removalError) { [self finishWithError:removalError enabled:NO completion:completion]; }];
            });
        }
    }];
}

static NSString *OGSystemTunnelErrorText(NSError *error)
{
    NSError *inner = error.userInfo[NSUnderlyingErrorKey];
    NSString *text = [NSString stringWithFormat:@"%@ (%@ %ld)", error.localizedDescription, error.domain, (long)error.code];
    return [inner isKindOfClass:[NSError class]] ? [NSString stringWithFormat:@"%@, %@ %ld", text, inner.domain, (long)inner.code] : text;
}

- (void)learnStopReason
{
    id<OGDisconnectReason> connection = (id<OGDisconnectReason>)_manager.connection;
    if (![connection respondsToSelector:@selector(fetchLastDisconnectErrorWithCompletionHandler:)])
        return;
    [connection fetchLastDisconnectErrorWithCompletionHandler:^(NSError *error)
    {
        dispatch_async(dispatch_get_main_queue(), ^
        {
            if (error != nil)
                self->_failure = OGSystemTunnelErrorText(error);
        });
    }];
}

- (void)coreDidChange
{
    _checkPlannedAt = 0.0;
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive)
        return;
    if (!self.enabled || _busy || ![OGCoreClient sharedClient].knowsStatus)
        return;
    BOOL wanted = [OGOnegramCore sharedCore].mode != OGOnegramCoreModeNone;
    if (!wanted)
    {
        _prepared = NO;
        _warned = NO;
        _starts = 0;
    }
    if (wanted ? !_prepared && _starts < OGSystemTunnelStartLimit : _manager == nil && !_searched)
        [self prepareManagerForStart:wanted];
    else if (_manager != nil)
        [self followCore];
}

- (void)prepareManagerForStart:(BOOL)starts
{
    _busy = YES;
    [self loadManager:^(NETunnelProviderManager *manager, NSError *error)
    {
        self->_busy = NO;
        self->_searched = YES;
        if (!self.enabled)
            return;
        if (error != nil)
        {
            [self retryAfterFailure:error.localizedDescription];
            return;
        }
        self->_manager = manager;
        BOOL current = [[[NSUserDefaults standardUserDefaults] stringForKey:OGSystemTunnelBuildKey] isEqualToString:[OGSystemTunnel build]];
        if (manager != nil && (!starts || OGSystemTunnelIsActive(manager.connection.status) || (manager.enabled && current)))
        {
            self->_prepared = starts;
            [self followCore];
        }
        else if (starts && (manager != nil || [UIApplication sharedApplication].applicationState == UIApplicationStateActive))
            [self restoreManager:manager];
    }];
}

- (void)restoreManager:(NETunnelProviderManager *)manager
{
    _busy = YES;
    [self saveManager:manager ?: [[NSClassFromString(@"NETunnelProviderManager") alloc] init] completion:^(NSError *error)
    {
        self->_prepared = error == nil;
        if (error == nil)
            return;
        if (manager == nil && error.code == NEVPNErrorConfigurationReadWriteFailed)
        {
            self->_failure = error.localizedDescription;
            [self storeEnabled:NO];
            [OGToast showText:OGLocalized(@"System.Refused")];
            return;
        }
        [self retryAfterFailure:error.localizedDescription];
    }];
}

- (void)stopUnwantedConnection:(NETunnelProviderManager *)manager
{
    if (!OGSystemTunnelIsActive(manager.connection.status))
    {
        _unwantedAt = 0.0;
        return;
    }
    NSTimeInterval now = OGSystemTunnelNow();
    if (_unwantedAt == 0.0)
        _unwantedAt = now;
    else if (now - _unwantedAt >= OGSystemTunnelCheckDelay)
    {
        _unwantedAt = 0.0;
        [manager.connection stopVPNTunnel];
        return;
    }
    [self checkLater];
}

- (void)followCore
{
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    if (core.mode == OGOnegramCoreModeNone)
    {
        [self stopUnwantedConnection:_manager];
        return;
    }
    _unwantedAt = 0.0;
    NEVPNStatus status = _manager.connection.status;
    NSTimeInterval now = OGSystemTunnelNow();
    if (status == NEVPNStatusConnected)
    {
        _failure = nil;
        if (_connectedAt == 0.0)
            _connectedAt = now;
    }
    if (status != NEVPNStatusDisconnected && status != NEVPNStatusInvalid)
        return;
    if (_connectedAt != 0.0 && now - _connectedAt >= OGSystemTunnelSteadyTime)
        _starts = 0;
    _connectedAt = 0.0;
    if (_starts != 0)
        [self learnStopReason];
    if (core.state != OGOnegramCoreStateConnected && ![OGNetworkRules blocksUnprotected])
        return;
    if (_startedAt != 0.0 && now - _startedAt < OGSystemTunnelCheckDelay)
    {
        [self checkLater];
        return;
    }
    if (_starts >= OGSystemTunnelStartLimit)
    {
        if (!_warned)
            [self retryAfterFailure:_failure ?: OGLocalized(@"System.Lost")];
        return;
    }
    NSError *error = nil;
    _startedAt = now;
    if (status == NEVPNStatusInvalid || ![_manager.connection startVPNTunnelWithOptions:@{@OGSystemLinkStartedByApp: @YES} andReturnError:&error])
    {
        _prepared = NO;
        [self retryAfterFailure:error == nil ? OGLocalized(@"System.Lost") : OGSystemTunnelErrorText(error)];
    }
    else
    {
        _starts++;
        [self checkLater];
    }
}

- (NSString *)reportWithState:(NSString *)report
{
    NSRange place = [report rangeOfString:@"System DNS:"];
    if (!self.available || place.location == NSNotFound)
        return report;
    NSString *state = [NSString stringWithFormat:@"System VPN: %@, found %d, chosen %d, status %d, starts %lu, error %@\n", self.enabled ? @"on" : @"off", _manager == nil ? 0 : 1,
        _manager.enabled ? 1 : 0, (int)_manager.connection.status, (unsigned long)_starts, _failure ?: @"-"];
    return [report stringByReplacingCharactersInRange:NSMakeRange(place.location, 0) withString:state];
}

#else

- (BOOL)available
{
    return NO;
}

- (BOOL)enabled
{
    return NO;
}

- (void)start
{
}

- (NSString *)reportWithState:(NSString *)report
{
    return report;
}

- (void)setEnabled:(__unused BOOL)enabled completion:(void (^)(NSError *error))completion
{
    completion([NSError errorWithDomain:NSPOSIXErrorDomain code:ENOTSUP userInfo:nil]);
}

#endif

@end
