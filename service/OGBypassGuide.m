#import "OGBypassGuide.h"

#import "../shared/OGSiteName.h"
#import "OGCoreSupport.h"

#import <SystemConfiguration/SystemConfiguration.h>
#import <netinet/in.h>

static const OGBypassMethod OGGuideOrder[OGBypassMethodCount] = {
    OGBypassUrgentRecords, OGBypassMixed, OGBypassLateRecords, OGBypassRecords, OGBypassShreds,
    OGBypassLateStart, OGBypassScatter, OGBypassManyRecords, OGBypassUrgent, OGBypassLate, OGBypassWindow, OGBypassSegments, OGBypassPlain
};

static NSString *const OGGuideNetworksKey = @"OGBypass.networks";
static NSString *const OGGuideRankingKey = @"ranking";
static NSString *const OGGuideSitesKey = @"sites";
static NSString *const OGGuideVideoKey = @"video";
static NSString *const OGGuideVideoSite = @"googlevideo.com";
static NSString *const OGGuideTimeKey = @"time";
static const NSUInteger OGGuideNetworkLimit = 8;
static const NSUInteger OGGuideSiteLimit = 96;
static const NSUInteger OGGuideStallLimit = 2;
static const NSUInteger OGGuideVideoStallLimit = 1;
static const NSUInteger OGGuideFailureLimit = 3;
static const NSTimeInterval OGGuideFailurePeriod = 60.0;
static const NSTimeInterval OGGuideSaveDelay = 5.0;

@interface OGBypassGuide ()
{
    NSString *_network;
    unsigned long _networkGeneration;
    NSMutableArray *_ranking;
    NSArray *_video;
    NSMutableDictionary *_sites;
    NSMutableDictionary *_stalls;
    NSMutableDictionary *_failures;
    BOOL _mobile;
    BOOL _savePlanned;
    dispatch_queue_t _queue;
}

@end

static NSString *OGGuideSite(NSString *name)
{
    NSArray *labels = [name componentsSeparatedByString:@"."];
    if (labels.count <= 2)
        return name;
    NSUInteger count = [labels[labels.count - 2] length] <= 3 ? 3 : 2;
    return [[labels subarrayWithRange:NSMakeRange(labels.count - count, count)] componentsJoinedByString:@"."];
}

static NSString *OGGuideMethodNames(NSArray *methods)
{
    NSMutableArray *names = [NSMutableArray array];
    for (NSNumber *method in methods)
        [names addObject:[NSString stringWithUTF8String:OGBypassMethodName((OGBypassMethod)[method integerValue])]];
    return names.count == 0 ? @"not checked" : [names componentsJoinedByString:@" > "];
}

static BOOL OGGuideNetworkIsMobile(void)
{
    struct sockaddr_in address = {.sin_len = sizeof(address), .sin_family = AF_INET};
    SCNetworkReachabilityRef reachability = SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&address);
    SCNetworkReachabilityFlags flags = 0;
    BOOL known = reachability != NULL && SCNetworkReachabilityGetFlags(reachability, &flags);
    if (reachability != NULL)
        CFRelease(reachability);
    return known && (flags & kSCNetworkReachabilityFlagsIsWWAN) != 0;
}

@implementation OGBypassGuide

+ (OGBypassGuide *)sharedGuide
{
    static OGBypassGuide *guide = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        guide = [[OGBypassGuide alloc] init];
    });
    return guide;
}

+ (BOOL)nameServesVideo:(NSString *)name
{
    return [OGGuideSite(name) isEqualToString:OGGuideVideoSite];
}

+ (NSArray *)usualOrder
{
    NSMutableArray *order = [NSMutableArray array];
    for (NSUInteger index = 0; index < OGBypassMethodCount; index++)
        [order addObject:@(OGGuideOrder[index])];
    return order;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.guide", DISPATCH_QUEUE_SERIAL);
        dispatch_sync(_queue, ^{ [self loadNetwork]; });
    }
    return self;
}

- (void)loadNetwork
{
    unsigned long generation = OGCoreSocketNetworkGeneration();
    if (_network != nil && generation == _networkGeneration)
        return;
    _networkGeneration = generation;
    BOOL mobile = OGGuideNetworkIsMobile();
    NSString *network = OGCoreNetworkKey(mobile);
    if ([network isEqualToString:_network])
        return;
    if (_savePlanned)
        [self save];
    _network = network;
    _mobile = mobile;
    NSDictionary *networks = [[NSUserDefaults standardUserDefaults] dictionaryForKey:OGGuideNetworksKey];
    NSDictionary *stored = networks[network];
    _ranking = [NSMutableArray arrayWithArray:stored[OGGuideRankingKey]];
    _sites = [NSMutableDictionary dictionaryWithDictionary:stored[OGGuideSitesKey]];
    _video = [NSArray arrayWithArray:stored[OGGuideVideoKey]];
    _stalls = [NSMutableDictionary dictionary];
    _failures = [NSMutableDictionary dictionary];
}

- (void)save
{
    _savePlanned = NO;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *networks = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:OGGuideNetworksKey]];
    networks[_network] = @{OGGuideRankingKey: [_ranking copy], OGGuideSitesKey: [_sites copy], OGGuideVideoKey: _video, OGGuideTimeKey: @([NSDate timeIntervalSinceReferenceDate])};
    while (networks.count > OGGuideNetworkLimit)
    {
        NSArray *oldest = [networks keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary *first, NSDictionary *second)
        {
            return [first[OGGuideTimeKey] compare:second[OGGuideTimeKey]];
        }];
        [networks removeObjectForKey:oldest[0]];
    }
    [defaults setObject:networks forKey:OGGuideNetworksKey];
    [defaults synchronize];
}

- (void)planSave
{
    if (_savePlanned)
        return;
    _savePlanned = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGGuideSaveDelay * NSEC_PER_SEC)), _queue, ^
    {
        if (self->_savePlanned)
            [self save];
    });
}

- (BOOL)method:(NSNumber *)method isWeakForSite:(NSString *)site
{
    return [_stalls[site][method] unsignedIntegerValue] >= ([site isEqualToString:OGGuideVideoSite] ? OGGuideVideoStallLimit : OGGuideStallLimit);
}

- (NSArray *)orderedMethodsForName:(NSString *)name
{
    NSString *site = OGGuideSite(name);
    NSMutableArray *candidates = [NSMutableArray array];
    if ([site isEqualToString:OGGuideVideoSite])
        [candidates addObjectsFromArray:_video];
    if (_sites[site] != nil)
        [candidates addObject:_sites[site]];
    if (OGSiteNameIsRussian([name UTF8String]))
        [candidates addObject:@(OGBypassPlain)];
    [candidates addObjectsFromArray:_ranking];
    [candidates addObjectsFromArray:[OGBypassGuide usualOrder]];
    NSMutableArray *methods = [NSMutableArray array];
    NSMutableArray *weak = [NSMutableArray array];
    for (NSNumber *method in candidates)
    {
        NSMutableArray *chosen = [self method:method isWeakForSite:site] ? weak : methods;
        if (![chosen containsObject:method])
            [chosen addObject:method];
    }
    [methods addObjectsFromArray:weak];
    return methods;
}

- (size_t)copyMethods:(OGBypassMethod *)methods forName:(NSString *)name
{
    __block NSArray *ordered = nil;
    dispatch_sync(_queue, ^
    {
        [self loadNetwork];
        ordered = [self orderedMethodsForName:name];
    });
    size_t count = 0;
    for (NSNumber *method in ordered)
        methods[count++] = (OGBypassMethod)[method integerValue];
    return count;
}

- (void)method:(OGBypassMethod)method openedName:(NSString *)name
{
    dispatch_async(_queue, ^
    {
        NSString *site = OGGuideSite(name);
        [self->_failures removeObjectForKey:site];
        if ([self->_sites[site] isEqual:@(method)])
            return;
        if (self->_sites.count >= OGGuideSiteLimit)
            [self->_sites removeObjectForKey:[[self->_sites allKeys] lastObject]];
        self->_sites[site] = @(method);
        [self planSave];
    });
}

- (void)method:(OGBypassMethod)method stalledOnName:(NSString *)name
{
    dispatch_async(_queue, ^
    {
        NSString *site = OGGuideSite(name);
        NSMutableDictionary *stalls = self->_stalls[site] ?: [NSMutableDictionary dictionary];
        stalls[@(method)] = @([stalls[@(method)] unsignedIntegerValue] + 1);
        self->_stalls[site] = stalls;
        BOOL video = [site isEqualToString:OGGuideVideoSite];
        OGCoreNote(@"[bypass] %@ with %s stopped halfway, %@ times", video ? @"video" : @"site", OGBypassMethodName(method), stalls[@(method)]);
        void (^needsCheck)(void) = self.needsCheck;
        if (video && needsCheck != nil)
            needsCheck();
        if (![self method:@(method) isWeakForSite:site] || ![self->_sites[site] isEqual:@(method)])
            return;
        [self->_sites removeObjectForKey:site];
        [self planSave];
    });
}

- (void)nameDidNotOpen:(NSString *)name
{
    dispatch_async(_queue, ^
    {
        NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
        for (NSString *site in [self->_failures allKeys])
        {
            if (now - [self->_failures[site] doubleValue] > OGGuideFailurePeriod)
                [self->_failures removeObjectForKey:site];
        }
        self->_failures[OGGuideSite(name)] = @(now);
        if (self->_failures.count < OGGuideFailureLimit && ![OGBypassGuide nameServesVideo:name])
            return;
        [self->_failures removeAllObjects];
        void (^needsCheck)(void) = self.needsCheck;
        if (needsCheck != nil)
            needsCheck();
    });
}

- (void)setRanking:(NSArray *)ranking
{
    dispatch_async(_queue, ^
    {
        [self loadNetwork];
        [self->_stalls removeAllObjects];
        if ([ranking isEqualToArray:self->_ranking])
            return;
        self->_ranking = [ranking mutableCopy];
        [self->_sites removeAllObjects];
        [self planSave];
    });
}

- (void)setVideoRanking:(NSArray *)ranking
{
    dispatch_async(_queue, ^
    {
        [self loadNetwork];
        self->_video = [ranking copy];
        [self->_sites removeObjectForKey:OGGuideVideoSite];
        [self->_stalls removeObjectForKey:OGGuideVideoSite];
        [self planSave];
    });
}

- (BOOL)knowsNetwork
{
    __block BOOL known = NO;
    dispatch_sync(_queue, ^
    {
        [self loadNetwork];
        known = self->_ranking.count != 0;
    });
    return known;
}

- (int)hedgeMilliseconds
{
    __block BOOL mobile = NO;
    dispatch_sync(_queue, ^{ mobile = self->_mobile; });
    return mobile ? 2200 : 1300;
}

- (NSString *)summary
{
    __block NSString *summary = nil;
    dispatch_sync(_queue, ^
    {
        summary = [NSString stringWithFormat:@"%@, video %@, remembered sites %lu", OGGuideMethodNames(self->_ranking), OGGuideMethodNames(self->_video), (unsigned long)self->_sites.count];
    });
    return summary;
}

@end
