#import "OGRoutingProfile.h"
#import "OGRules.h"

#import "OGCoreJSON.h"
#import "VLESSEncoding.h"
#import "VLESSSubscriptions.h"

static NSString *const OGRoutingPrefix = @"happ://routing/";
static const NSUInteger OGRoutingTextLimit = 256 * 1024;
static const NSUInteger OGRoutingItemLimit = 4096;

@implementation OGRoutingProfile

+ (BOOL)isLink:(NSString *)text
{
    return [[text lowercaseString] hasPrefix:OGRoutingPrefix];
}

static NSData *OGRoutingDecode(NSString *text)
{
    NSString *plain = [[text stringByReplacingOccurrencesOfString:@"-" withString:@"+"] stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    NSData *encoded = [plain dataUsingEncoding:NSASCIIStringEncoding];
    NSMutableData *decoded = [NSMutableData dataWithLength:encoded.length];
    size_t length = 0;
    if (encoded.length == 0 || !VLDecodeBase64Bytes(encoded.bytes, encoded.length, decoded.mutableBytes, decoded.length, &length))
        return nil;
    [decoded setLength:length];
    return decoded;
}

static NSString *OGRoutingText(id value)
{
    return [value isKindOfClass:[NSString class]] ? value : [value isKindOfClass:[NSNumber class]] ? [value stringValue] : nil;
}

- (void)addTexts:(id)texts action:(OGRuleAction)action addresses:(BOOL)addresses toItems:(NSMutableArray *)items
{
    if (![texts isKindOfClass:[NSArray class]])
        return;
    for (id text in texts)
    {
        NSString *value = OGRoutingText(text);
        NSDictionary *item = value == nil || items.count >= OGRoutingItemLimit ? nil : [OGRules itemFromText:value action:action];
        OGRuleKind kind = item == nil ? OGRuleKindPort : (OGRuleKind)[item[OGRuleKindKey] integerValue];
        BOOL fits = kind == OGRuleKindList || (addresses ? kind == OGRuleKindNetwork : kind != OGRuleKindNetwork && kind != OGRuleKindPort);
        if (fits)
            [items addObject:item];
        else
            _skippedCount++;
    }
}

- (instancetype)initWithValues:(NSDictionary *)values
{
    self = [super init];
    if (self != nil)
    {
        _name = [OGRoutingText(values[@"Name"]) copy] ?: @"Happ";
        NSString *global = [OGRoutingText(values[@"GlobalProxy"]) lowercaseString];
        _tunnelsOnlyChosen = [global isEqualToString:@"false"] || [global isEqualToString:@"0"];
        NSString *fake = [OGRoutingText(values[@"FakeDNS"]) lowercaseString];
        _answersNamesAtOnce = [fake isEqualToString:@"true"] || [fake isEqualToString:@"1"];
        NSString *type = [OGRoutingText(values[@"RemoteDNSType"]) lowercaseString];
        NSString *server = OGRoutingText(values[[type isEqualToString:@"doh"] ? @"RemoteDNSDomain" : @"RemoteDNSIP"]);
        if ([type isEqualToString:@"doh"] && server.length != 0 && ![server hasPrefix:@"https://"])
            server = [NSString stringWithFormat:@"https://%@/dns-query", server];
        _nameServer = [OGRules nameServerIsValid:server] ? [server copy] : nil;
        NSMutableArray *items = [NSMutableArray array];
        [self addTexts:values[@"BlockSites"] action:OGRuleActionBlock addresses:NO toItems:items];
        [self addTexts:values[@"BlockIp"] action:OGRuleActionBlock addresses:YES toItems:items];
        [self addTexts:values[@"DirectSites"] action:OGRuleActionDirect addresses:NO toItems:items];
        [self addTexts:values[@"DirectIp"] action:OGRuleActionDirect addresses:YES toItems:items];
        [self addTexts:values[@"ProxySites"] action:OGRuleActionTunnel addresses:NO toItems:items];
        [self addTexts:values[@"ProxyIp"] action:OGRuleActionTunnel addresses:YES toItems:items];
        _items = [items copy];
    }
    return self;
}

+ (OGRoutingProfile *)profileFromText:(NSString *)text
{
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0 || text.length > OGRoutingTextLimit)
        return nil;
    if ([self isLink:text])
    {
        NSRange separator = [text rangeOfString:@"/" options:NSBackwardsSearch];
        NSString *body = [[text substringFromIndex:OGRoutingPrefix.length] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        NSRange action = [body rangeOfString:@"/"];
        if (separator.location == NSNotFound || action.location == NSNotFound)
            return nil;
        text = [body substringFromIndex:NSMaxRange(action)];
    }
    NSData *data = [text hasPrefix:@"{"] ? [text dataUsingEncoding:NSUTF8StringEncoding] : OGRoutingDecode(text);
    id values = data == nil ? nil : OGCoreJSONObjectWithData(data, NULL);
    return [values isKindOfClass:[NSDictionary class]] ? [[OGRoutingProfile alloc] initWithValues:values] : nil;
}

+ (OGRoutingProfile *)activeProfile
{
    NSString *address = [OGRules profileSubscription];
    if (address == nil)
        return [self profileFromText:[OGRules profileText]];
    for (NSDictionary *subscription in [[VLESSSubscriptions shared] subscriptions])
    {
        if ([subscription[@"url"] isEqual:address])
            return [self profileFromText:subscription[@"routing"]];
    }
    return nil;
}

@end
