#import "OGRules.h"
#import "OGAddress.h"
#import "OGSiteName.h"

#import "OGCoreSupport.h"

NSString *const OGRulesDidChangeNotification = @"OGRulesDidChangeNotification";
NSString *const OGRuleActionKey = @"action";
NSString *const OGRuleKindKey = @"kind";
NSString *const OGRuleValueKey = @"value";

static NSString *const OGRulesItemsKey = @"OGRules.items";
static NSString *const OGRulesRussianKey = @"OGRules.russianSites";
static NSString *const OGRulesSitesKey = @"OGRules.sites";
static NSString *const OGRulesProgramsKey = @"OGRules.programs";
static NSString *const OGRulesLocalKey = @"OGRules.localNetwork";
static NSString *const OGRulesAdvertisingKey = @"OGRules.advertising";
static NSString *const OGRulesOnlyChosenKey = @"OGRules.onlyChosen";
static NSString *const OGRulesAtOnceKey = @"OGRules.namesAtOnce";
static NSString *const OGRulesNameServerKey = @"OGRules.nameServer";
static NSString *const OGRulesProfileKey = @"OGRules.profile";
static NSString *const OGRulesSubscriptionKey = @"OGRules.profileSubscription";

@implementation OGRules

+ (NSArray *)keys
{
    return @[OGRulesItemsKey, OGRulesRussianKey, OGRulesSitesKey, OGRulesProgramsKey, OGRulesLocalKey, OGRulesAdvertisingKey, OGRulesOnlyChosenKey,
        OGRulesAtOnceKey, OGRulesNameServerKey, OGRulesProfileKey, OGRulesSubscriptionKey, OGCoreLineDownloadKey, OGCoreLineUploadKey];
}

+ (void)storeValue:(id)value forKey:(NSString *)key
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (value == nil)
        [defaults removeObjectForKey:key];
    else
        [defaults setObject:value forKey:key];
    [defaults synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:OGRulesDidChangeNotification object:nil];
}

+ (NSDictionary *)itemWithAction:(OGRuleAction)action kind:(OGRuleKind)kind value:(NSString *)value
{
    return @{OGRuleActionKey: @(action), OGRuleKindKey: @(kind), OGRuleValueKey: value};
}

+ (BOOL)itemIsValid:(id)item
{
    return [item isKindOfClass:[NSDictionary class]] && [item[OGRuleActionKey] isKindOfClass:[NSNumber class]] &&
        [item[OGRuleKindKey] isKindOfClass:[NSNumber class]] && [item[OGRuleValueKey] isKindOfClass:[NSString class]];
}

+ (NSArray *)itemsFromTextsForKey:(NSString *)key kind:(OGRuleKind)kind
{
    NSMutableArray *items = [NSMutableArray array];
    for (id text in [[NSUserDefaults standardUserDefaults] arrayForKey:key])
    {
        if ([text isKindOfClass:[NSString class]])
            [items addObject:[self itemWithAction:OGRuleActionDirect kind:kind value:text]];
    }
    return items;
}

+ (NSArray *)items
{
    NSArray *stored = [[NSUserDefaults standardUserDefaults] arrayForKey:OGRulesItemsKey];
    if (stored == nil)
        return [[self itemsFromTextsForKey:OGRulesSitesKey kind:OGRuleKindSite] arrayByAddingObjectsFromArray:[self itemsFromTextsForKey:OGRulesProgramsKey kind:OGRuleKindProgram]];
    NSMutableArray *items = [NSMutableArray array];
    for (id item in stored)
    {
        if ([self itemIsValid:item])
            [items addObject:item];
    }
    return items;
}

+ (NSArray *)itemsWithAction:(OGRuleAction)action
{
    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *item in [self items])
    {
        if ([item[OGRuleActionKey] integerValue] == action && [item[OGRuleKindKey] integerValue] != OGRuleKindProgram)
            [items addObject:item];
    }
    return items;
}

+ (void)removeItemLike:(NSDictionary *)item fromItems:(NSMutableArray *)items
{
    for (NSDictionary *existing in [items copy])
    {
        if ([existing[OGRuleKindKey] isEqual:item[OGRuleKindKey]] && [existing[OGRuleValueKey] isEqual:item[OGRuleValueKey]])
            [items removeObject:existing];
    }
}

+ (void)addItems:(NSArray *)added
{
    NSMutableArray *items = [[self items] mutableCopy];
    for (NSDictionary *item in added)
    {
        [self removeItemLike:item fromItems:items];
        [items addObject:item];
    }
    [self storeValue:items forKey:OGRulesItemsKey];
}

+ (void)removeItem:(NSDictionary *)item
{
    NSMutableArray *items = [[self items] mutableCopy];
    [self removeItemLike:item fromItems:items];
    [self storeValue:items forKey:OGRulesItemsKey];
}

+ (OGRuleAction)actionForProgram:(NSString *)identifier
{
    for (NSDictionary *item in [self items])
    {
        if ([item[OGRuleKindKey] integerValue] == OGRuleKindProgram && [item[OGRuleValueKey] isEqualToString:identifier])
            return (OGRuleAction)[item[OGRuleActionKey] integerValue];
    }
    return OGRuleActionNone;
}

+ (void)setAction:(OGRuleAction)action forProgram:(NSString *)identifier
{
    NSDictionary *item = [self itemWithAction:action kind:OGRuleKindProgram value:identifier];
    if (action == OGRuleActionNone)
        [self removeItem:item];
    else
        [self addItems:@[item]];
}

+ (NSString *)portsFromText:(NSString *)text
{
    NSArray *parts = [text componentsSeparatedByString:@"-"];
    NSCharacterSet *others = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
    if (parts.count > 2)
        return nil;
    for (NSString *part in parts)
    {
        if (part.length == 0 || part.length > 5 || [part rangeOfCharacterFromSet:others].location != NSNotFound || [part integerValue] < 1 || [part integerValue] > UINT16_MAX)
            return nil;
    }
    return [parts[0] integerValue] <= [[parts lastObject] integerValue] ? text : nil;
}

+ (NSString *)siteFromText:(NSString *)text
{
    char name[OGSiteNameCapacity];
    const char *bytes = [text UTF8String];
    return bytes != NULL && OGSiteNameNormalize(bytes, name, sizeof(name)) ? [NSString stringWithUTF8String:name] : nil;
}

+ (NSString *)networkFromText:(NSString *)text
{
    OGAddress first, last;
    int prefix;
    const char *bytes = [text UTF8String];
    return bytes != NULL && OGAddressReadNetwork(bytes, &first, &last, &prefix) ? text : nil;
}

+ (NSString *)listFromText:(NSString *)text
{
    NSString *name = [[text substringFromIndex:[text rangeOfString:@":"].location + 1] lowercaseString];
    NSCharacterSet *others = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789-_!@"] invertedSet];
    return name.length == 0 || name.length > 64 || [name rangeOfCharacterFromSet:others].location != NSNotFound ? nil : [[text lowercaseString] hasPrefix:@"geoip:"] ? [@"geoip:" stringByAppendingString:name] : [@"geosite:" stringByAppendingString:name];
}

+ (NSDictionary *)itemFromText:(NSString *)text action:(OGRuleAction)action
{
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *lower = [text lowercaseString];
    NSDictionary *prefixes = @{@"domain:": @(OGRuleKindSite), @"full:": @(OGRuleKindExactSite), @"keyword:": @(OGRuleKindWord), @"regexp:": @(OGRuleKindPattern),
        @"ip:": @(OGRuleKindNetwork), @"port:": @(OGRuleKindPort), @"geosite:": @(OGRuleKindList), @"geoip:": @(OGRuleKindList)};
    NSNumber *known = nil;
    NSString *body = text;
    for (NSString *prefix in prefixes)
    {
        if (![lower hasPrefix:prefix])
            continue;
        known = prefixes[prefix];
        if ([known integerValue] != OGRuleKindList)
            body = [text substringFromIndex:prefix.length];
    }
    OGRuleKind kind;
    NSString *value = nil;
    if (known != nil)
        kind = (OGRuleKind)[known integerValue];
    else if ([self networkFromText:body] != nil)
        kind = OGRuleKindNetwork;
    else if ([self portsFromText:body] != nil)
        kind = OGRuleKindPort;
    else
        kind = [self siteFromText:body] != nil ? OGRuleKindSite : OGRuleKindWord;
    switch (kind)
    {
        case OGRuleKindSite:
            value = [self siteFromText:body];
            break;
        case OGRuleKindExactSite:
            value = [self siteFromText:body];
            if (value != nil && [[body lowercaseString] hasPrefix:@"www."] && ![value hasPrefix:@"www."])
                value = [@"www." stringByAppendingString:value];
            break;
        case OGRuleKindNetwork:
            value = [self networkFromText:body];
            break;
        case OGRuleKindPort:
            value = [self portsFromText:body];
            break;
        case OGRuleKindList:
            value = [self listFromText:body];
            break;
        case OGRuleKindPattern:
            value = body.length == 0 || body.length > 512 || [NSRegularExpression regularExpressionWithPattern:body options:0 error:NULL] == nil ? nil : body;
            break;
        case OGRuleKindWord:
        {
            NSCharacterSet *others = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789-_."] invertedSet];
            NSString *word = [body lowercaseString];
            value = word.length < 2 || word.length > 128 || [word rangeOfCharacterFromSet:others].location != NSNotFound ? nil : word;
            break;
        }
        default:
            break;
    }
    return value == nil ? nil : [self itemWithAction:action kind:kind value:value];
}

+ (BOOL)russianSitesGoDirectly
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:OGRulesRussianKey];
}

+ (void)setRussianSitesGoDirectly:(BOOL)direct
{
    [self storeValue:@(direct) forKey:OGRulesRussianKey];
}

+ (BOOL)localNetworkGoesDirectly
{
    NSNumber *value = [[NSUserDefaults standardUserDefaults] objectForKey:OGRulesLocalKey];
    return value == nil || [value boolValue];
}

+ (void)setLocalNetworkGoesDirectly:(BOOL)direct
{
    [self storeValue:@(direct) forKey:OGRulesLocalKey];
}

+ (BOOL)blocksAdvertising
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:OGRulesAdvertisingKey];
}

+ (void)setBlocksAdvertising:(BOOL)blocks
{
    [self storeValue:@(blocks) forKey:OGRulesAdvertisingKey];
}

+ (BOOL)tunnelsOnlyChosen
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:OGRulesOnlyChosenKey];
}

+ (void)setTunnelsOnlyChosen:(BOOL)onlyChosen
{
    [self storeValue:@(onlyChosen) forKey:OGRulesOnlyChosenKey];
}

+ (BOOL)answersNamesAtOnce
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:OGRulesAtOnceKey];
}

+ (void)setAnswersNamesAtOnce:(BOOL)atOnce
{
    [self storeValue:@(atOnce) forKey:OGRulesAtOnceKey];
}

+ (NSString *)nameServer
{
    NSString *text = [[NSUserDefaults standardUserDefaults] stringForKey:OGRulesNameServerKey];
    return [self nameServerIsValid:text] ? text : nil;
}

+ (BOOL)nameServerIsValid:(NSString *)text
{
    OGAddress address;
    if (text.length == 0 || [text UTF8String] == NULL)
        return NO;
    if (OGAddressRead([text UTF8String], &address))
        return !OGAddressIsLocal(address);
    NSURL *url = [NSURL URLWithString:text];
    return [[url.scheme lowercaseString] isEqualToString:@"https"] && url.host.length != 0 && url.host.length < 254 && url.user == nil;
}

+ (void)setNameServer:(NSString *)text
{
    [self storeValue:text.length == 0 ? nil : text forKey:OGRulesNameServerKey];
}

+ (void)setLineDownload:(double)download upload:(double)upload
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:download forKey:OGCoreLineDownloadKey];
    [self storeValue:@(upload) forKey:OGCoreLineUploadKey];
}

+ (double)lineDownload
{
    return [[NSUserDefaults standardUserDefaults] doubleForKey:OGCoreLineDownloadKey];
}

+ (double)lineUpload
{
    return [[NSUserDefaults standardUserDefaults] doubleForKey:OGCoreLineUploadKey];
}

+ (NSString *)profileText
{
    return [[NSUserDefaults standardUserDefaults] stringForKey:OGRulesProfileKey];
}

+ (void)setProfileText:(NSString *)text
{
    [self storeValue:text forKey:OGRulesProfileKey];
}

+ (NSString *)profileSubscription
{
    return [[NSUserDefaults standardUserDefaults] stringForKey:OGRulesSubscriptionKey];
}

+ (void)setProfileSubscription:(NSString *)address
{
    [self storeValue:address forKey:OGRulesSubscriptionKey];
}

@end
