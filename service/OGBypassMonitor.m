#import "OGBypassMonitor.h"
#import "OGBypassGuide.h"
#import "OGBypassRelay.h"
#import "OGSecureNames.h"

#import "MTOnegramCoreTLSRoots.h"
#import "OGCoreStream.h"
#import "OGCoreTLS.h"
#import "OGCoreTLSRoots.h"
#import "OGOnegramCore.h"

#import <SystemConfiguration/SystemConfiguration.h>
#import <arpa/inet.h>
#import <netinet/in.h>
#import <poll.h>
#import <unistd.h>

static NSString *const OGMonitorErrorDomain = @"OGBypass";
static const NSTimeInterval OGMonitorRetryDelays[] = {10.0, 30.0, 90.0, 300.0};
static const NSTimeInterval OGMonitorRepeatInterval = 120.0;
static const int OGMonitorAttemptLimit = 4500;
static const NSUInteger OGMonitorVerifiedLimit = 4;
static const size_t OGMonitorPageLength = 48 * 1024;
static const NSTimeInterval OGMonitorPageLimit = 9.0;
static NSString *const OGMonitorVideoName = @"redirector.googlevideo.com";
static const NSUInteger OGMonitorVideoRequests = 40;
static const long OGMonitorVideoWidth = 4;
static const NSTimeInterval OGMonitorVideoSlowShare = 3.0;
static const NSTimeInterval OGMonitorVideoSlowRest = 1.0;

@interface OGBypassMonitor ()
{
    dispatch_queue_t _queue;
    NSUInteger _generation;
    BOOL _checking;
    NSTimeInterval _checkedAt;
    SCNetworkReachabilityRef _reachability;
    SCNetworkReachabilityFlags _flags;
}

- (void)networkDidChange:(SCNetworkReachabilityFlags)flags;

@end

static void OGMonitorNetworkChanged(SCNetworkReachabilityRef __unused reachability, SCNetworkReachabilityFlags flags, void *context)
{
    [(__bridge OGBypassMonitor *)context networkDidChange:flags];
}

static NSData *OGMonitorGreeting(NSString *name)
{
    OGCoreTLSHelloPlan plan;
    uint8_t share[32];
    uint8_t point[65];
    arc4random_buf(share, sizeof(share));
    memset(point, 0, sizeof(point));
    OGCoreTLSHelloKeys keys;
    memset(&keys, 0, sizeof(keys));
    static const char *const protocols[] = {"http/1.1"};
    keys.serverName = [name UTF8String];
    keys.names = protocols;
    keys.nameCount = 1;
    keys.x25519 = share;
    keys.p256 = point;
    size_t length = 0;
    size_t sessionOffset = 0;
    uint8_t *bytes = OGCoreTLSHelloPlanCreate(&plan, OGCoreTLSProfileIOS) ? OGCoreTLSHelloBuild(&plan, &keys, &length, &sessionOffset) : NULL;
    if (bytes == NULL)
        return nil;
    NSMutableData *greeting = [NSMutableData dataWithBytes:(uint8_t[]){22, 3, 1, (uint8_t)(length >> 8), (uint8_t)length} length:5];
    [greeting appendBytes:bytes length:length];
    free(bytes);
    return greeting;
}

@implementation OGBypassMonitor

+ (OGBypassMonitor *)sharedMonitor
{
    static OGBypassMonitor *monitor = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        monitor = [[OGBypassMonitor alloc] init];
    });
    return monitor;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.bypass", DISPATCH_QUEUE_SERIAL);
    return self;
}

- (void)start
{
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(coreDidChange) name:OGOnegramCoreDidChangeNotification object:nil];
    struct sockaddr_in route = {.sin_len = sizeof(route), .sin_family = AF_INET};
    _reachability = SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&route);
    if (_reachability != NULL)
    {
        SCNetworkReachabilityContext context = {0, (__bridge void *)self, NULL, NULL, NULL};
        SCNetworkReachabilityGetFlags(_reachability, &_flags);
        SCNetworkReachabilitySetCallback(_reachability, OGMonitorNetworkChanged, &context);
        SCNetworkReachabilityScheduleWithRunLoop(_reachability, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    }
    [OGBypassGuide sharedGuide].needsCheck = ^
    {
        dispatch_async(dispatch_get_main_queue(), ^{ [[OGBypassMonitor sharedMonitor] repeatCheck]; });
    };
    [self coreDidChange];
}

- (void)networkDidChange:(SCNetworkReachabilityFlags)flags
{
    if (flags == _flags)
        return;
    _flags = flags;
    [self beginCheck];
}

- (void)coreDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        OGOnegramCore *core = [OGOnegramCore sharedCore];
        if (core.mode != OGOnegramCoreModeBypass)
        {
            self->_generation++;
            self->_checking = NO;
        }
        else if (core.state == OGOnegramCoreStateConnecting && !self->_checking)
            [self beginCheck];
    });
}

- (void)repeatCheck
{
    if ([NSProcessInfo processInfo].systemUptime - _checkedAt >= OGMonitorRepeatInterval)
        [self beginCheck];
}

- (void)beginCheck
{
    [self checkAttempt:0 generation:++_generation];
}

- (void)checkAttempt:(NSUInteger)attempt generation:(NSUInteger)generation
{
    if ([OGOnegramCore sharedCore].mode != OGOnegramCoreModeBypass)
        return;
    if (attempt == 0 && [[OGBypassGuide sharedGuide] knowsNetwork])
        [[OGOnegramCore sharedCore] bypassDidFinishCheckWithError:nil];
    _checking = YES;
    _checkedAt = [NSProcessInfo processInfo].systemUptime;
    dispatch_async(_queue, ^
    {
        if (generation != self->_generation)
            return;
        BOOL available = [self checkNetwork];
        dispatch_async(dispatch_get_main_queue(), ^{ [self finishAttempt:attempt generation:generation available:available]; });
        if (available && generation == self->_generation)
            [self checkVideo];
    });
}

- (void)finishAttempt:(NSUInteger)attempt generation:(NSUInteger)generation available:(BOOL)available
{
    if (generation != _generation)
        return;
    _checking = NO;
    NSError *error = available ? nil : [NSError errorWithDomain:OGMonitorErrorDomain code:1 userInfo:nil];
    [[OGOnegramCore sharedCore] bypassDidFinishCheckWithError:error];
    if (available)
        return;
    NSUInteger last = sizeof(OGMonitorRetryDelays) / sizeof(OGMonitorRetryDelays[0]) - 1;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGMonitorRetryDelays[MIN(attempt, last)] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^
    {
        if (generation == self->_generation)
            [self checkAttempt:attempt + 1 generation:generation];
    });
}

- (BOOL)method:(OGBypassMethod)method opensName:(NSString *)name address:(NSString *)address greeting:(NSData *)bytes
{
    OGBypassGreeting greeting = OGBypassReadGreeting(bytes.bytes, bytes.length);
    OGBypassRequest request;
    memset(&request, 0, sizeof(request));
    if (!OGBypassAddress(address, 443, &request.address))
        return NO;
    request.methods[0] = method;
    request.methodCount = 1;
    request.hedgeMilliseconds = OGMonitorAttemptLimit;
    request.limitMilliseconds = OGMonitorAttemptLimit;
    OGBypassResult result;
    BOOL opened = OGBypassOpen(&request, bytes.bytes, bytes.length, &greeting, &result);
    if (opened)
        close(result.descriptor);
    return opened && !result.refused;
}

- (NSArray *)workingMethodsForAddresses:(NSDictionary *)addresses
{
    NSUInteger scores[OGBypassMethodCount] = {0};
    NSUInteger *counted = scores;
    NSMutableSet *reachable = [NSMutableSet set];
    NSLock *lock = [[NSLock alloc] init];
    dispatch_group_t group = dispatch_group_create();
    for (NSString *name in addresses)
    {
        NSData *greeting = OGMonitorGreeting(name);
        for (NSUInteger method = 0; greeting != nil && method < OGBypassMethodCount; method++)
        {
            dispatch_group_enter(group);
            NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(performWork:) object:[^
            {
                if ([self method:(OGBypassMethod)method opensName:name address:addresses[name] greeting:greeting])
                {
                    [lock lock];
                    counted[method]++;
                    [reachable addObject:name];
                    [lock unlock];
                }
                dispatch_group_leave(group);
            } copy]];
            thread.stackSize = 256 * 1024;
            [thread start];
        }
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    NSMutableArray *methods = [NSMutableArray array];
    OGCoreNote(@"[bypass] sites that answer: %@", [[reachable allObjects] componentsJoinedByString:@" "]);
    if (reachable.count != 0 && scores[OGBypassPlain] == reachable.count)
        [methods addObject:@(OGBypassPlain)];
    for (NSUInteger score = addresses.count; score > 0; score--)
    {
        for (NSNumber *method in [OGBypassGuide usualOrder])
        {
            if (scores[[method unsignedIntegerValue]] == score && ![methods containsObject:method])
                [methods addObject:method];
        }
    }
    return methods;
}

- (NSDictionary *)addressesOfNames:(NSArray *)names
{
    NSMutableDictionary *addresses = [NSMutableDictionary dictionary];
    dispatch_group_t group = dispatch_group_create();
    for (NSString *name in names)
    {
        dispatch_group_enter(group);
        [NSThread detachNewThreadSelector:@selector(performWork:) toTarget:self withObject:[^
        {
            NSString *address = OGSecureNameResolve(name);
            @synchronized (addresses)
            {
                if (address != nil)
                    addresses[name] = address;
            }
            dispatch_group_leave(group);
        } copy]];
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    return addresses;
}

- (void)performWork:(void (^)(void))work
{
    @autoreleasepool
    {
        work();
    }
}

- (NSData *)answerOfName:(NSString *)name address:(NSString *)address method:(NSNumber *)method request:(NSString *)request limit:(size_t)limit trust:(const OGCoreTLSTrust *)trust ended:(BOOL *)ended
{
    static const char *const protocols[] = {"http/1.1"};
    NSMutableData *answer = [NSMutableData data];
    int descriptor = [OGBypassRelay openConnectionToHost:address port:443 methods:@[method]];
    if (descriptor < 0)
        return answer;
    OGCoreTLSOptions options;
    OGCoreTLSReport report;
    memset(&options, 0, sizeof(options));
    memset(&report, 0, sizeof(report));
    options.serverName = [name UTF8String];
    options.names = protocols;
    options.nameCount = 1;
    options.profile = OGCoreTLSProfileIOS;
    options.trust = trust;
    options.timeoutSeconds = (int)OGMonitorPageLimit;
    NSTimeInterval deadline = [NSProcessInfo processInfo].systemUptime + OGMonitorPageLimit;
    OGCoreTLS *tls = OGCoreTLSConnect(descriptor, &options, &report);
    NSData *bytesToSend = [request dataUsingEncoding:NSASCIIStringEncoding];
    if (tls != NULL && report.verified && OGCoreTLSWrite(tls, bytesToSend.bytes, bytesToSend.length))
    {
        uint8_t bytes[8192];
        while (answer.length < limit && [NSProcessInfo processInfo].systemUptime < deadline)
        {
            struct pollfd item = {descriptor, POLLIN, 0};
            int left = (int)((deadline - [NSProcessInfo processInfo].systemUptime) * 1000.0);
            if (!OGCoreTLSPending(tls) && (left <= 0 || poll(&item, 1, left) <= 0))
                break;
            ssize_t count = OGCoreTLSRead(tls, bytes, sizeof(bytes));
            if (count > 0)
                [answer appendBytes:bytes length:(size_t)count];
            else if (count != OGCoreStreamAgain)
            {
                if (ended != NULL)
                    *ended = YES;
                break;
            }
        }
    }
    OGCoreTLSClose(tls);
    close(descriptor);
    return answer;
}

- (NSString *)requestForPath:(NSString *)path name:(NSString *)name closes:(BOOL)closes
{
    return [NSString stringWithFormat:@"GET %@ HTTP/1.1\r\nHost: %@\r\nUser-Agent: Mozilla/5.0\r\nAccept: */*\r\n%@\r\n", path, name, closes ? @"Connection: close\r\n" : @""];
}

- (BOOL)method:(NSNumber *)method loadsPageOfName:(NSString *)name address:(NSString *)address trust:(const OGCoreTLSTrust *)trust
{
    BOOL ended = NO;
    NSData *answer = [self answerOfName:name address:address method:method request:[self requestForPath:@"/" name:name closes:YES] limit:OGMonitorPageLength trust:trust ended:&ended];
    BOOL redirected = answer.length > 9 && memcmp(answer.bytes, "HTTP/1.1 3", 10) == 0;
    BOOL loaded = answer.length >= OGMonitorPageLength || (ended && redirected);
    OGCoreNote(@"[bypass] page with %s: %lu bytes, %@", OGBypassMethodName((OGBypassMethod)[method integerValue]), (unsigned long)answer.length, loaded ? @"loaded" : @"stopped");
    return loaded;
}

- (NSString *)nearestVideoNameInAnswer:(NSData *)answer
{
    static const char plain[] = "0123456789abcdefghijklmnopqrstuvwxyz";
    static const char coded[] = "uzpkfa50vqlgb61wrmhc72xsnid83ytoje94";
    NSString *text = [[NSString alloc] initWithData:answer encoding:NSISOLatin1StringEncoding];
    NSRange arrow = [text rangeOfString:@"=> "];
    if (arrow.location == NSNotFound)
        return nil;
    NSMutableString *place = [NSMutableString string];
    for (NSUInteger index = NSMaxRange(arrow); index < text.length && place.length < 40; index++)
    {
        unichar letter = [text characterAtIndex:index];
        const char *found = letter != 0 && letter < 0x80 ? strchr(coded, letter) : NULL;
        if (found == NULL && letter != '-')
            break;
        [place appendFormat:@"%c", found == NULL ? '-' : plain[found - coded]];
    }
    return place.length == 0 ? nil : [NSString stringWithFormat:@"rr1---sn-%@.googlevideo.com", place];
}

- (void)tryMethods:(NSArray *)methods work:(void (^)(NSNumber *method))work
{
    dispatch_group_t group = dispatch_group_create();
    dispatch_semaphore_t places = dispatch_semaphore_create(OGMonitorVideoWidth);
    unsigned long network = OGCoreSocketNetworkGeneration();
    for (NSNumber *method in methods)
    {
        dispatch_semaphore_wait(places, DISPATCH_TIME_FOREVER);
        if ([OGOnegramCore sharedCore].mode != OGOnegramCoreModeBypass || network != OGCoreSocketNetworkGeneration())
        {
            dispatch_semaphore_signal(places);
            break;
        }
        dispatch_group_enter(group);
        [NSThread detachNewThreadSelector:@selector(performWork:) toTarget:self withObject:[^
        {
            work(method);
            dispatch_semaphore_signal(places);
            dispatch_group_leave(group);
        } copy]];
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
#if !OS_OBJECT_USE_OBJC
    dispatch_release(places);
#endif
}

- (NSDictionary *)videoTimesOfMethods:(NSArray *)methods address:(NSString *)address trust:(const OGCoreTLSTrust *)trust nearestName:(NSString **)nearestName
{
    NSMutableString *request = [NSMutableString stringWithString:[self requestForPath:@"/report_mapping" name:OGMonitorVideoName closes:NO]];
    for (NSUInteger index = 0; index < OGMonitorVideoRequests; index++)
        [request appendString:[self requestForPath:@"/" name:OGMonitorVideoName closes:NO]];
    NSMutableDictionary *times = [NSMutableDictionary dictionary];
    __block NSString *nearest = nil;
    [self tryMethods:methods work:^(NSNumber *method)
    {
        NSTimeInterval started = [NSProcessInfo processInfo].systemUptime;
        NSData *answer = [self answerOfName:OGMonitorVideoName address:address method:method request:request limit:OGMonitorPageLength trust:trust ended:NULL];
        NSTimeInterval taken = [NSProcessInfo processInfo].systemUptime - started;
        BOOL loaded = answer.length >= OGMonitorPageLength;
        OGCoreNote(@"[bypass] video data with %s: %lu bytes in %.1fs, %@", OGBypassMethodName((OGBypassMethod)[method integerValue]), (unsigned long)answer.length, taken, loaded ? @"loaded" : @"stopped");
        NSString *found = [self nearestVideoNameInAnswer:answer];
        @synchronized (times)
        {
            if (loaded)
                times[method] = @(taken);
            if (nearest == nil)
                nearest = found;
        }
    }];
    *nearestName = nearest;
    return times;
}

- (NSSet *)methods:(NSArray *)methods openingVideoServer:(NSString *)name trust:(const OGCoreTLSTrust *)trust
{
    NSMutableSet *opened = [NSMutableSet set];
    NSString *address = name == nil ? nil : OGSecureNameResolve(name);
    if (address == nil)
    {
        OGCoreNote(@"[bypass] nearest video server is unknown");
        return opened;
    }
    NSString *request = [self requestForPath:@"/generate_204" name:name closes:YES];
    [self tryMethods:methods work:^(NSNumber *method)
    {
        NSData *answer = [self answerOfName:name address:address method:method request:request limit:12 trust:trust ended:NULL];
        BOOL answered = answer.length >= 12 && memcmp(answer.bytes, "HTTP/1.", 7) == 0;
        OGCoreNote(@"[bypass] nearest video server with %s: %@", OGBypassMethodName((OGBypassMethod)[method integerValue]), answered ? @"answers" : @"silent");
        @synchronized (opened)
        {
            if (answered)
                [opened addObject:method];
        }
    }];
    return opened;
}

- (void)checkVideo
{
    @autoreleasepool
    {
        unsigned long network = OGCoreSocketNetworkGeneration();
        NSString *address = OGSecureNameResolve(OGMonitorVideoName);
        if (address == nil)
            return;
        const char *roots[] = {MTOnegramCoreTLSRoots, OGCoreTLSRoots};
        OGCoreTLSTrust *trust = OGCoreTLSTrustCreate(roots, 2);
        NSArray *usual = [OGBypassGuide usualOrder];
        NSString *nearest = nil;
        NSDictionary *times = [self videoTimesOfMethods:usual address:address trust:trust nearestName:&nearest];
        NSSet *opened = [self methods:usual openingVideoServer:nearest trust:trust];
        OGCoreTLSTrustDestroy(trust);
        if ([OGOnegramCore sharedCore].mode != OGOnegramCoreModeBypass || network != OGCoreSocketNetworkGeneration())
            return;
        if (times.count == 0 && opened.count == 0)
        {
            OGCoreNote(@"[bypass] no method carried video, the earlier order stays");
            return;
        }
        NSTimeInterval fastest = [[[times allValues] valueForKeyPath:@"@min.self"] doubleValue];
        NSMutableArray *ranking = [NSMutableArray array];
        for (NSUInteger place = 0; place < 4; place++)
        {
            for (NSNumber *method in usual)
            {
                NSNumber *taken = times[method];
                BOOL quick = taken != nil && [taken doubleValue] <= fastest * OGMonitorVideoSlowShare + OGMonitorVideoSlowRest;
                BOOL answers = [opened containsObject:method];
                NSUInteger rank = answers ? (quick ? 0 : taken != nil ? 1 : 2) : taken != nil ? 3 : 4;
                if (rank == place)
                    [ranking addObject:method];
            }
        }
        [[OGBypassGuide sharedGuide] setVideoRanking:ranking];
        OGCoreNote(@"[bypass] video check finished: %@", [[OGBypassGuide sharedGuide] summary]);
    }
}

- (BOOL)checkNetwork
{
    @autoreleasepool
    {
        NSString *mainName = @"www.youtube.com";
        unsigned long network = OGCoreSocketNetworkGeneration();
        NSMutableDictionary *addresses = [NSMutableDictionary dictionary];
        NSString *mainAddress = OGSecureNameResolve(mainName);
        if (mainAddress != nil)
        {
            addresses[mainName] = mainAddress;
            [addresses addEntriesFromDictionary:[self addressesOfNames:@[@"discord.com", @"x.com", @"www.instagram.com", @"soundcloud.com"]]];
        }
        if (addresses[mainName] == nil)
        {
            OGCoreLog(@"[bypass] protected DNS does not answer");
            return NO;
        }
        NSMutableArray *methods = [[self workingMethodsForAddresses:addresses] mutableCopy];
        const char *roots[] = {MTOnegramCoreTLSRoots, OGCoreTLSRoots};
        OGCoreTLSTrust *trust = OGCoreTLSTrustCreate(roots, 2);
        NSMutableArray *stopped = [NSMutableArray array];
        while (methods.count != 0 && stopped.count < OGMonitorVerifiedLimit && ![self method:methods[0] loadsPageOfName:mainName address:addresses[mainName] trust:trust])
        {
            [stopped addObject:methods[0]];
            [methods removeObjectAtIndex:0];
        }
        OGCoreTLSTrustDestroy(trust);
        BOOL available = methods.count != 0 && stopped.count < OGMonitorVerifiedLimit;
        [methods addObjectsFromArray:stopped];
        if (available && network == OGCoreSocketNetworkGeneration())
            [[OGBypassGuide sharedGuide] setRanking:methods];
        OGCoreNote(@"[bypass] check finished: %@", [[OGBypassGuide sharedGuide] summary]);
        return available;
    }
}

@end
