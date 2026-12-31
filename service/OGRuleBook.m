#import "OGRuleBook.h"
#import "OGAddressMemory.h"
#import "OGCountryTable.h"
#import "OGDirectNetwork.h"
#import "OGFakeNames.h"
#import "OGFlowMeter.h"
#import "OGProcessSockets.h"
#import "OGProgramFinder.h"
#import "OGRuleLists.h"
#import "OGRuleTier.h"
#import "OGSafeStart.h"

#import "../shared/OGRoutingProfile.h"
#import "../shared/OGSiteName.h"
#import "OGCoreSocket.h"
#import "OGCoreSupport.h"
#import "VLESSSubscriptions.h"

#import <netinet/in.h>

enum {
    OGRuleProcessLimit = 1024,
    OGRuleAddressLimit = 32,
    OGRuleAnswerLimit = 4096,
    OGRuleQueryAddress = 1,
    OGRuleQueryAddressIPv6 = 28,
    OGRuleQueryService = 65,
    OGRuleNameMissing = 3,
    OGRuleSecurePort = 443,
    OGRuleWebPort = 80
};

static const NSTimeInterval OGRuleProcessInterval = 2.0;
static const NSTimeInterval OGRulePortInterval = 20.0;
static NSString *const OGRuleAdvertisingList = @"geosite:category-ads-all";

@interface OGRuleBook ()
{
    NSObject *_lock;
    BOOL _russian;
    BOOL _local;
    BOOL _onlyChosen;
    BOOL _atOnce;
    OGRuleTier *_own;
    OGRuleTier *_preset;
    OGRuleTier *_profile;
    NSString *_profileName;
    OGCountryTable *_countries;
    NSDictionary *_processes;
    NSTimeInterval _processesAt;
    NSMutableDictionary *_ports;
    dispatch_queue_t _nameQueue;
}

@property (atomic) BOOL watchesNames;
@property (atomic, strong) NSString *nameServer;

@end

@implementation OGRuleBook

+ (OGRuleBook *)sharedBook
{
    static OGRuleBook *book = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        book = [[OGRuleBook alloc] init];
    });
    return book;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _lock = [[NSObject alloc] init];
        _ports = [NSMutableDictionary dictionary];
        _nameQueue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.names", DISPATCH_QUEUE_CONCURRENT);
        [self reload];
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(sourcesDidChange) name:OGRuleListsDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(sourcesDidChange) name:VLESSSubscriptionsInfoDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(sourcesDidChange) name:VLESSSubscriptionsDidChangeNotification object:nil];
    }
    return self;
}

- (void)sourcesDidChange
{
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{ [self reload]; });
}

- (void)reload
{
    @synchronized (self)
    {
        [self applyRules];
    }
}

- (void)applyRules
{
    BOOL safe = [OGSafeStart active];
    BOOL russian = !safe && [OGRules russianSitesGoDirectly];
    OGRoutingProfile *active = safe ? nil : [OGRoutingProfile activeProfile];
    OGRuleTier *own = [[OGRuleTier alloc] initWithItems:safe ? @[] : [OGRules items]];
    NSArray *advertising = !safe && [OGRules blocksAdvertising] ? @[[OGRules itemWithAction:OGRuleActionBlock kind:OGRuleKindList value:OGRuleAdvertisingList]] : @[];
    OGRuleTier *preset = [[OGRuleTier alloc] initWithItems:advertising];
    OGRuleTier *profile = [[OGRuleTier alloc] initWithItems:active.items ?: @[]];
    BOOL needsCountries;
    @synchronized (_lock)
    {
        needsCountries = russian && _countries == NULL;
    }
    OGCountryTable *countries = needsCountries ? OGCountryTableCreate([[OGCoreResourceBundle() pathForResource:@"geoip" ofType:nil inDirectory:@"Tor"] fileSystemRepresentation], "RU") : NULL;
    @synchronized (_lock)
    {
        _russian = russian;
        _local = [OGRules localNetworkGoesDirectly];
        _onlyChosen = (!safe && [OGRules tunnelsOnlyChosen]) || active.tunnelsOnlyChosen;
        _atOnce = (!safe && [OGRules answersNamesAtOnce]) || active.answersNamesAtOnce;
        _own = own;
        _preset = preset;
        _profile = profile;
        _profileName = active.name;
        _processes = nil;
        _processesAt = 0.0;
        [_ports removeAllObjects];
        if (_countries == NULL)
            _countries = countries;
        else
            OGCountryTableDestroy(countries);
        OGAddressMemoryClear();
        self.watchesNames = russian || _onlyChosen || _atOnce || own.watchesNames || preset.watchesNames || profile.watchesNames;
    }
    self.nameServer = safe ? nil : [OGRules nameServer] ?: active.nameServer;
    NSMutableSet *lists = [NSMutableSet setWithSet:own.lists];
    [lists unionSet:preset.lists];
    [lists unionSet:profile.lists];
    [lists removeObject:@"geoip:private"];
    [[OGRuleLists sharedLists] keepListsNamed:lists];
    [self learnNames:[own namesToLearn]];
}

- (void)rememberAnswer:(const uint8_t *)bytes length:(size_t)length action:(OGRuleAction)action
{
    OGAddress addresses[OGRuleAddressLimit];
    size_t count = OGSiteAddressesFromAnswer(bytes, length, addresses, OGRuleAddressLimit);
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    for (size_t index = 0; index < count; index++)
        OGAddressMemoryAdd(addresses[index], action, now);
}

- (void)rememberAnswer:(const uint8_t *)bytes length:(size_t)length query:(NSData *)query
{
    char name[OGSiteNameCapacity];
    OGRuleAction action = OGSiteNameFromQuery(query.bytes, query.length, name, sizeof(name)) ? [self actionForName:[NSString stringWithUTF8String:name]] : OGRuleActionNone;
    if (action != OGRuleActionNone)
        [self rememberAnswer:bytes length:length action:action];
}

- (void)learnNames:(NSDictionary *)names
{
    for (NSString *name in names)
    {
        OGRuleAction action = (OGRuleAction)[names[name] integerValue];
        dispatch_async(_nameQueue, ^
        {
            OGCoreSocketAddress resolved[OGRuleAddressLimit];
            int count = OGDirectNetworkResolve([name UTF8String], resolved, OGRuleAddressLimit);
            for (int index = 0; index < count; index++)
            {
                uint32_t address = ntohl(((const struct sockaddr_in *)&resolved[index].storage)->sin_addr.s_addr);
                OGAddressMemoryAdd(OGAddressMakeIPv4(address), action, [NSProcessInfo processInfo].systemUptime);
            }
        });
    }
}

- (NSDictionary *)programs
{
    NSMutableDictionary *programs = [NSMutableDictionary dictionaryWithDictionary:_profile.programs];
    [programs addEntriesFromDictionary:_own.programs];
    return programs;
}

- (NSDictionary *)ruledProcessesAt:(NSTimeInterval)now
{
    if (_processes != nil && now - _processesAt < OGRuleProcessInterval)
        return _processes;
    NSDictionary *programs = [self programs];
    NSMutableDictionary *ruled = [NSMutableDictionary dictionary];
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    pid_t *list = malloc(OGRuleProcessLimit * sizeof(*list));
    size_t count = list == NULL ? 0 : OGProcessList(list, OGRuleProcessLimit);
    for (int pass = 0; pass < 2; pass++)
    {
        for (size_t index = 0; index < count; index++)
        {
            NSNumber *process = @(list[index]);
            if (list[index] <= 0 || ruled[process] != nil || (pass == 1 && groups.count == 0))
                continue;
            NSString *identifier = [[OGProgramFinder sharedFinder] identifierOfProcess:list[index]];
            uint64_t group = pass == 0 && programs[identifier ?: @""] == nil ? 0 : OGProcessGroup(list[index]);
            NSNumber *action = pass == 0 ? programs[identifier ?: @""] : identifier == nil && group != 0 ? groups[@(group)] : nil;
            if (action == nil)
                continue;
            ruled[process] = action;
            if (pass == 0 && group != 0)
                groups[@(group)] = action;
        }
    }
    free(list);
    _processes = ruled;
    _processesAt = now;
    return ruled;
}

- (OGRuleAction)actionOfProgramAtPort:(uint16_t)port protocol:(int)protocol
{
    if (_own.programs.count == 0 && _profile.programs.count == 0)
        return OGRuleActionNone;
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    NSNumber *key = @((uint32_t)protocol << 16 | port);
    NSArray *known = protocol == IPPROTO_UDP ? _ports[key] : nil;
    if (known != nil && now - [known[1] doubleValue] < OGRulePortInterval)
        return (OGRuleAction)[known[0] integerValue];
    OGRuleAction action = OGRuleActionNone;
    NSDictionary *processes = [self ruledProcessesAt:now];
    for (NSNumber *process in processes)
    {
        if (OGProcessOwnsPort([process intValue], protocol, port))
        {
            action = (OGRuleAction)[processes[process] integerValue];
            break;
        }
    }
    if (protocol == IPPROTO_UDP)
    {
        if (_ports.count > OGRuleProcessLimit)
            [_ports removeAllObjects];
        _ports[key] = @[@(action), @(now)];
    }
    return action;
}

static OGFlowRoute OGRouteOfAction(OGRuleAction action, OGFlowRoute otherwise)
{
    switch (action)
    {
        case OGRuleActionTunnel: return OGFlowRouteTunnel;
        case OGRuleActionDirect: return OGFlowRouteDirect;
        case OGRuleActionBlock: return OGFlowRouteBlock;
        default: return otherwise;
    }
}

- (OGFlowRoute)routeForAddress:(OGAddress)address protocol:(int)protocol localPort:(uint16_t)localPort port:(uint16_t)port
{
    @synchronized (_lock)
    {
        OGRuleAction action = [self actionOfProgramAtPort:localPort protocol:protocol];
        if (action == OGRuleActionNone)
            action = [_own actionForPort:port];
        if (action == OGRuleActionNone)
            action = [_own actionForAddress:address];
        if (action != OGRuleActionNone)
            return OGRouteOfAction(action, OGFlowRouteTunnel);
        if (_local && OGAddressIsLocal(address))
            return OGFlowRouteDirect;
        BOOL web = port == OGRuleSecurePort || port == OGRuleWebPort;
        OGRuleAction remembered = OGAddressMemoryFind(address, [NSProcessInfo processInfo].systemUptime);
        if (remembered != OGRuleActionNone)
        {
            if (!web)
                return OGRouteOfAction(remembered, OGFlowRouteTunnel);
            return _onlyChosen ? OGFlowRouteDirectByName : OGFlowRouteTunnelByName;
        }
        action = [_profile actionForAddress:address];
        if (action == OGRuleActionBlock)
            return OGFlowRouteBlock;
        if (action != OGRuleActionNone)
            return !web ? OGRouteOfAction(action, OGFlowRouteTunnel) : action == OGRuleActionDirect ? OGFlowRouteDirectByName : OGFlowRouteTunnelByName;
        if (_russian && OGAddressIsIPv4(address) && OGCountryTableContains(_countries, OGAddressIPv4(address)))
            return web && protocol == IPPROTO_TCP ? OGFlowRouteTunnelByName : OGFlowRouteDirect;
        if (_onlyChosen)
            return web ? OGFlowRouteDirectByName : OGFlowRouteDirect;
        return web && self.watchesNames ? OGFlowRouteTunnelIfUnnamed : OGFlowRouteTunnel;
    }
}

static BOOL OGNameAlwaysTunnels(const char *name)
{
    static const char *const sites[] = {
        "googlevideo.com", "ytimg.com", "ggpht.com",
        "youtube.com", "youtu.be", "youtubei.googleapis.com", "youtube-nocookie.com"
    };
    for (size_t index = 0; index < sizeof(sites) / sizeof(sites[0]); index++)
        if (OGSiteNameBelongs(name, sites[index]))
            return YES;
    return NO;
}

- (OGRuleAction)actionForName:(NSString *)name
{
    const char *text = [name UTF8String];
    if (text == NULL)
        return OGRuleActionNone;
    @synchronized (_lock)
    {
        OGRuleAction action = [_own actionForName:name];
        if (action == OGRuleActionNone)
            action = [_preset actionForName:name];
        if (action == OGRuleActionNone)
            action = [_profile actionForName:name];
        if (action == OGRuleActionNone && (_russian || _onlyChosen) && OGNameAlwaysTunnels(text))
            action = _onlyChosen ? OGRuleActionNone : OGRuleActionTunnel;
        if (action == OGRuleActionNone && _russian && OGSiteNameIsRussian(text))
            action = OGRuleActionDirect;
        return action;
    }
}

- (OGFlowRoute)routeForName:(NSString *)name route:(OGFlowRoute)route
{
    OGFlowRoute otherwise = route == OGFlowRouteDirectByName ? OGFlowRouteDirect : OGFlowRouteTunnel;
    return name == nil ? otherwise : OGRouteOfAction([self actionForName:name], otherwise);
}

- (OGFlowRoute)routeForHost:(NSString *)host port:(uint16_t)port
{
    OGAddress address;
    char name[OGSiteNameCapacity];
    const char *text = [host UTF8String];
    if (text == NULL)
        return OGFlowRouteBlock;
    if (OGAddressRead(text, &address))
    {
        OGFlowRoute route = [self routeForAddress:address protocol:IPPROTO_TCP localPort:0 port:port];
        return route == OGFlowRouteDirectByName ? OGFlowRouteDirect : route == OGFlowRouteTunnelByName || route == OGFlowRouteTunnelIfUnnamed ? OGFlowRouteTunnel : route;
    }
    BOOL onlyChosen;
    OGRuleAction action;
    @synchronized (_lock)
    {
        onlyChosen = _onlyChosen;
        action = [_own actionForPort:port];
    }
    if (action == OGRuleActionNone)
        action = [self actionForName:[[NSString stringWithUTF8String:text] lowercaseString]];
    if (action == OGRuleActionNone && OGSiteNameNormalize(text, name, sizeof(name)))
        action = [self actionForName:[NSString stringWithUTF8String:name]];
    return OGRouteOfAction(action, onlyChosen ? OGFlowRouteDirect : OGFlowRouteTunnel);
}

- (OGFlowRoute)routeForGreeting:(NSData *)greeting route:(OGFlowRoute)route
{
    char name[OGSiteNameCapacity];
    BOOL named = OGSiteNameFromHello(greeting.bytes, greeting.length, name, sizeof(name)) || OGSiteNameFromRequest(greeting.bytes, greeting.length, name, sizeof(name));
    return [self routeForName:named ? [NSString stringWithUTF8String:name] : nil route:route];
}

- (BOOL)inventAnswerForQuery:(NSData *)query name:(const char *)name receiver:(OGNameAnswer)receiver
{
    uint8_t answer[OGRuleAnswerLimit];
    size_t length = 0;
    uint16_t type = OGSiteQueryType(query.bytes, query.length);
    if (type == OGRuleQueryAddress)
    {
        uint32_t address = OGFakeNamesAddress(name);
        length = address == 0 ? 0 : OGSiteAnswerWithAddress(query.bytes, query.length, address, answer, sizeof(answer));
    }
    else if (type == OGRuleQueryAddressIPv6 || type == OGRuleQueryService)
        length = OGSiteAnswerWithoutAddress(query.bytes, query.length, 0, answer, sizeof(answer));
    if (length == 0)
        return NO;
    receiver(answer, length);
    return YES;
}

- (OGNameDecision)answerQuery:(NSData *)query invents:(BOOL)invents receiver:(OGNameAnswer)receiver
{
    char name[OGSiteNameCapacity];
    if (!self.watchesNames || !OGSiteNameFromQuery(query.bytes, query.length, name, sizeof(name)))
        return OGNameDecisionPass;
    BOOL onlyChosen, atOnce;
    @synchronized (_lock)
    {
        onlyChosen = _onlyChosen;
        atOnce = _atOnce;
    }
    OGRuleAction action = [self actionForName:[NSString stringWithUTF8String:name]];
    if (action == OGRuleActionBlock)
    {
        OGFlowMeterBlockName(name, OGFlowRouteBlock);
        uint8_t answer[OGRuleAnswerLimit];
        size_t length = OGSiteAnswerWithoutAddress(query.bytes, query.length, OGRuleNameMissing, answer, sizeof(answer));
        if (length != 0)
            receiver(answer, length);
        return OGNameDecisionHandled;
    }
    BOOL direct = action == OGRuleActionDirect || (action == OGRuleActionNone && onlyChosen);
    if (direct && OGDirectNetworkInterface() != 0)
    {
        dispatch_async(_nameQueue, ^
        {
            uint8_t answer[OGRuleAnswerLimit];
            size_t length = OGDirectNetworkExchange(query.bytes, query.length, answer, sizeof(answer));
            if (length == 0)
                return;
            if (action != OGRuleActionNone)
                [self rememberAnswer:answer length:length action:action];
            receiver(answer, length);
        });
        return OGNameDecisionHandled;
    }
    if (!direct && atOnce && invents && [self inventAnswerForQuery:query name:name receiver:receiver])
        return OGNameDecisionHandled;
    return action == OGRuleActionTunnel ? OGNameDecisionTunnel : OGNameDecisionPass;
}

- (NSString *)summary
{
    @synchronized (_lock)
    {
        return [NSString stringWithFormat:@"own %lu, Russian %d, ads %d, local %d, only chosen %d, at once %d, profile %@ (%lu), own DNS %d, lists %@", (unsigned long)_own.count,
            _russian ? 1 : 0, _preset.count != 0 ? 1 : 0, _local ? 1 : 0, _onlyChosen ? 1 : 0, _atOnce ? 1 : 0, _profileName ?: @"-", (unsigned long)_profile.count, self.nameServer == nil ? 0 : 1, [[OGRuleLists sharedLists] summary]];
    }
}

@end
