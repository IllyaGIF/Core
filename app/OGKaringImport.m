#import "OGKaringImport.h"
#import "OGArchive.h"
#import "OGStyle.h"
#import "OGToast.h"

#import "OGCoreJSON.h"
#import "VLESSConfig.h"
#import "VLESSSubscriptions.h"

static const NSUInteger OGKaringDepthLimit = 12;

@interface OGKaringImport ()
{
    NSMutableArray *_outbounds;
    NSMutableArray *_links;
    NSMutableArray *_texts;
}

@end

@implementation OGKaringImport

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _outbounds = [NSMutableArray array];
        _links = [NSMutableArray array];
        _texts = [NSMutableArray array];
    }
    return self;
}

static BOOL OGKaringIsOutbound(NSDictionary *value)
{
    return [value[@"type"] isKindOfClass:[NSString class]] && [value[@"server"] isKindOfClass:[NSString class]] && [value[@"server"] length] != 0 && [value[@"server_port"] respondsToSelector:@selector(integerValue)];
}

- (NSString *)subscriptionLinkOfGroup:(NSDictionary *)group
{
    if (group[@"groupid"] == nil)
        return nil;
    for (NSString *key in group)
    {
        id value = group[key];
        if ([[key lowercaseString] rangeOfString:@"url"].location != NSNotFound && [value isKindOfClass:[NSString class]] && [VLESSSubscriptions isSubscriptionLink:value])
            return value;
    }
    return nil;
}

- (void)addValue:(id)value depth:(NSUInteger)depth
{
    if (depth > OGKaringDepthLimit)
        return;
    if ([value isKindOfClass:[NSArray class]])
    {
        for (id item in value)
            [self addValue:item depth:depth + 1];
        return;
    }
    if (![value isKindOfClass:[NSDictionary class]])
        return;
    NSString *link = [self subscriptionLinkOfGroup:value];
    if (link != nil)
    {
        if (![_links containsObject:link])
            [_links addObject:link];
        return;
    }
    NSDictionary *raw = value[@"raw"];
    if ([raw isKindOfClass:[NSDictionary class]] && raw.count != 0)
    {
        NSMutableDictionary *outbound = [raw mutableCopy];
        for (NSString *key in @[@"type", @"tag"])
        {
            if (outbound[key] == nil && value[key] != nil)
                outbound[key] = value[key];
        }
        value = outbound;
    }
    if (OGKaringIsOutbound(value))
    {
        if (![_outbounds containsObject:value])
            [_outbounds addObject:value];
        return;
    }
    for (NSString *key in value)
        [self addValue:value[key] depth:depth + 1];
}

- (void)addFiles:(NSDictionary *)files
{
    for (NSString *name in files)
    {
        NSString *extension = [[name pathExtension] lowercaseString];
        NSString *text = [@[@"json", @"conf", @"txt", @"yaml", @"yml"] containsObject:extension] ? [[NSString alloc] initWithData:files[name] encoding:NSUTF8StringEncoding] : nil;
        id value = [extension isEqualToString:@"json"] ? OGCoreJSONObjectWithData(files[name], NULL) : nil;
        if (value != nil)
            [self addValue:value depth:0];
        else if (text != nil && [VLESSConfig linesFromText:text].count != 0)
            [_texts addObject:text];
    }
}

- (NSString *)importServers
{
    VLESSSubscriptions *store = [VLESSSubscriptions shared];
    NSUInteger before = [store manualLines].count;
    NSUInteger failed = 0, subscriptions = 0;
    for (NSDictionary *outbound in _outbounds)
    {
        NSData *data = OGCoreJSONDataWithObject(@{@"outbounds": @[outbound]}, NULL);
        NSString *text = data == nil ? nil : [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        NSArray *lines = text == nil ? nil : [VLESSConfig linesFromText:text];
        if (lines.count != 0)
            [_texts addObject:[lines componentsJoinedByString:@"\n"]];
        else
            failed++;
    }
    for (NSString *text in _texts)
    {
        NSString *skipped = nil, *error = nil;
        if (![store addText:text skipped:&skipped error:&error])
            failed++;
    }
    for (NSString *link in _links)
    {
        NSString *error = nil;
        if (![VLESSSubscriptions isCleartextLink:link] && [store addURL:link error:&error] != nil)
            subscriptions++;
        else
            failed++;
    }
    NSUInteger after = [store manualLines].count;
    return [NSString stringWithFormat:OGLocalized(@"Karing.Done"), (int)(after > before ? after - before : 0), (int)subscriptions, (int)failed];
}

+ (BOOL)openArchive:(NSData *)data
{
    [OGToast showProgress:OGLocalized(@"Common.Loading")];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        OGKaringImport *import = [[OGKaringImport alloc] init];
        [import addFiles:[OGArchive filesInArchive:data]];
        BOOL found = import->_outbounds.count + import->_links.count + import->_texts.count != 0;
        NSString *result = found ? [import importServers] : OGLocalized(@"VLESS.NothingToImport");
        dispatch_async(dispatch_get_main_queue(), ^
        {
            [OGToast hideProgress];
            [OGToast showText:result];
        });
    });
    return YES;
}

@end
