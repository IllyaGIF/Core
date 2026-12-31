#import "OGRuleTier.h"
#import "OGRuleLists.h"

typedef struct {
    OGAddress first;
    OGAddress last;
    int prefix;
    OGRuleAction action;
} OGRuleNetwork;

typedef struct {
    uint16_t first;
    uint16_t last;
    OGRuleAction action;
} OGRulePorts;

@interface OGRuleTier ()
{
    NSMutableDictionary *_exact;
    NSMutableDictionary *_sites;
    NSMutableArray *_words;
    NSMutableArray *_patterns;
    NSMutableArray *_named;
    NSMutableData *_networks;
    NSMutableData *_ports;
}

@end

@implementation OGRuleTier

- (instancetype)initWithItems:(NSArray *)items
{
    self = [super init];
    if (self != nil)
    {
        NSMutableDictionary *programs = [NSMutableDictionary dictionary];
        NSMutableSet *lists = [NSMutableSet set];
        _exact = [NSMutableDictionary dictionary];
        _sites = [NSMutableDictionary dictionary];
        _words = [NSMutableArray array];
        _patterns = [NSMutableArray array];
        _named = [NSMutableArray array];
        _networks = [NSMutableData data];
        _ports = [NSMutableData data];
        for (NSDictionary *item in items)
            [self addItem:item programs:programs lists:lists];
        _programs = programs;
        _lists = lists;
        _count = items.count;
        _watchesNames = _exact.count != 0 || _sites.count != 0 || _words.count != 0 || _patterns.count != 0 || _named.count != 0;
    }
    return self;
}

static void OGRuleSetStrongest(NSMutableDictionary *values, NSString *key, NSNumber *action)
{
    if ([action integerValue] > [values[key] integerValue])
        values[key] = action;
}

- (void)addItem:(NSDictionary *)item programs:(NSMutableDictionary *)programs lists:(NSMutableSet *)lists
{
    NSNumber *action = item[OGRuleActionKey];
    NSString *value = item[OGRuleValueKey];
    switch ((OGRuleKind)[item[OGRuleKindKey] integerValue])
    {
        case OGRuleKindSite:
            OGRuleSetStrongest(_sites, value, action);
            break;
        case OGRuleKindExactSite:
            OGRuleSetStrongest(_exact, value, action);
            break;
        case OGRuleKindWord:
            [_words addObject:@[value, action]];
            break;
        case OGRuleKindPattern:
        {
            NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:value options:NSRegularExpressionCaseInsensitive error:NULL];
            if (pattern != nil)
                [_patterns addObject:@[pattern, action]];
            break;
        }
        case OGRuleKindNetwork:
        {
            OGRuleNetwork network;
            memset(&network, 0, sizeof(network));
            network.action = (OGRuleAction)[action integerValue];
            if (OGAddressReadNetwork([value UTF8String], &network.first, &network.last, &network.prefix))
                [_networks appendBytes:&network length:sizeof(network)];
            break;
        }
        case OGRuleKindPort:
        {
            NSArray *parts = [value componentsSeparatedByString:@"-"];
            OGRulePorts ports = {(uint16_t)[parts[0] integerValue], (uint16_t)[[parts lastObject] integerValue], (OGRuleAction)[action integerValue]};
            [_ports appendBytes:&ports length:sizeof(ports)];
            break;
        }
        case OGRuleKindProgram:
            programs[value] = action;
            break;
        case OGRuleKindList:
            [lists addObject:value];
            [_named addObject:@[value, action]];
            break;
    }
}

- (OGRuleAction)actionForName:(NSString *)name
{
    NSNumber *exact = _exact[name];
    if (exact != nil)
        return (OGRuleAction)[exact integerValue];
    for (NSString *site = name; _sites.count != 0 && site.length != 0;)
    {
        NSNumber *action = _sites[site];
        if (action != nil)
            return (OGRuleAction)[action integerValue];
        NSRange dot = [site rangeOfString:@"."];
        site = dot.location == NSNotFound ? nil : [site substringFromIndex:NSMaxRange(dot)];
    }
    OGRuleAction found = OGRuleActionNone;
    for (NSArray *word in _words)
    {
        if ([name rangeOfString:word[0]].location != NSNotFound)
            found = MAX(found, (OGRuleAction)[word[1] integerValue]);
    }
    for (NSArray *pattern in _patterns)
    {
        if ([(NSRegularExpression *)pattern[0] numberOfMatchesInString:name options:0 range:NSMakeRange(0, name.length)] != 0)
            found = MAX(found, (OGRuleAction)[pattern[1] integerValue]);
    }
    if (found != OGRuleActionNone)
        return found;
    const char *text = [name UTF8String];
    for (NSArray *entry in text == NULL ? @[] : _named)
    {
        OGRuleList *list = [[OGRuleLists sharedLists] listNamed:entry[0]];
        if (OGNameSetContainsName(list.set, text))
            found = MAX(found, (OGRuleAction)[entry[1] integerValue]);
    }
    return found;
}

- (OGRuleAction)actionForAddress:(OGAddress)address
{
    const OGRuleNetwork *networks = _networks.bytes;
    int longest = -1;
    OGRuleAction found = OGRuleActionNone;
    for (NSUInteger index = 0; index < _networks.length / sizeof(*networks); index++)
    {
        const OGRuleNetwork *network = &networks[index];
        if (memcmp(address.bytes, network->first.bytes, OGAddressLength) < 0 || memcmp(address.bytes, network->last.bytes, OGAddressLength) > 0)
            continue;
        if (network->prefix > longest || (network->prefix == longest && network->action > found))
        {
            longest = network->prefix;
            found = network->action;
        }
    }
    if (found != OGRuleActionNone)
        return found;
    for (NSArray *entry in _named)
    {
        if (![entry[0] hasPrefix:@"geoip:"])
            continue;
        BOOL contains = [entry[0] isEqualToString:@"geoip:private"] ? OGAddressIsLocal(address) : OGNameSetContainsAddress([[OGRuleLists sharedLists] listNamed:entry[0]].set, address);
        if (contains)
            found = MAX(found, (OGRuleAction)[entry[1] integerValue]);
    }
    return found;
}

- (OGRuleAction)actionForPort:(uint16_t)port
{
    const OGRulePorts *ports = _ports.bytes;
    NSUInteger narrowest = NSUIntegerMax;
    OGRuleAction found = OGRuleActionNone;
    for (NSUInteger index = 0; index < _ports.length / sizeof(*ports); index++)
    {
        NSUInteger width = (NSUInteger)(ports[index].last - ports[index].first);
        if (port < ports[index].first || port > ports[index].last || width > narrowest || (width == narrowest && ports[index].action <= found))
            continue;
        narrowest = width;
        found = ports[index].action;
    }
    return found;
}

- (NSDictionary *)namesToLearn
{
    NSMutableDictionary *names = [NSMutableDictionary dictionaryWithDictionary:_exact];
    for (NSString *site in _sites)
    {
        names[site] = _sites[site];
        if (names[[@"www." stringByAppendingString:site]] == nil)
            names[[@"www." stringByAppendingString:site]] = _sites[site];
    }
    return names;
}

@end
