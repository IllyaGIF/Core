#import "OGServerText.h"
#import "OGStyle.h"

static NSString *const OGServerTextSeparator = @": ";

@implementation OGServerText

static NSString *OGServerDecode(NSString *text)
{
    return [text stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] ?: text;
}

static NSString *OGServerEncode(NSString *text)
{
    return (__bridge_transfer NSString *)CFURLCreateStringByAddingPercentEscapes(NULL, (__bridge CFStringRef)text, NULL, CFSTR(":/?#[]@!$&'()*+,;=%"), kCFStringEncodingUTF8);
}

+ (NSArray *)labels
{
    return @[@"Edit.Protocol", @"Edit.Name", @"Edit.Address", @"Edit.Port", @"Edit.Key"];
}

static NSString *OGServerRow(NSString *label, NSString *value)
{
    return [NSString stringWithFormat:@"%@%@%@", label, OGServerTextSeparator, [[value componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "]];
}

+ (NSString *)textFromLine:(NSString *)line
{
    NSRange scheme = [line rangeOfString:@"://"];
    NSRange fragment = [line rangeOfString:@"#"];
    NSString *name = fragment.location == NSNotFound ? @"" : OGServerDecode([line substringFromIndex:NSMaxRange(fragment)]);
    NSString *body = fragment.location == NSNotFound ? line : [line substringToIndex:fragment.location];
    NSRange question = [body rangeOfString:@"?"];
    NSString *query = question.location == NSNotFound ? @"" : [body substringFromIndex:NSMaxRange(question)];
    NSString *authority = question.location == NSNotFound ? body : [body substringToIndex:question.location];
    NSRange at = [authority rangeOfString:@"@" options:NSBackwardsSearch];
    NSRange colon = [authority rangeOfString:@":" options:NSBackwardsSearch];
    if (scheme.location == NSNotFound || at.location == NSNotFound || at.location < NSMaxRange(scheme) || colon.location == NSNotFound || colon.location < at.location)
        return line;
    NSString *port = [[authority substringFromIndex:NSMaxRange(colon)] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    NSArray *values = @[[line substringToIndex:scheme.location], name, [authority substringWithRange:NSMakeRange(NSMaxRange(at), colon.location - NSMaxRange(at))], port,
        OGServerDecode([authority substringWithRange:NSMakeRange(NSMaxRange(scheme), at.location - NSMaxRange(scheme))])];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger index = 0; index < values.count; index++)
        [rows addObject:OGServerRow(OGLocalized([self labels][index]), values[index])];
    for (NSString *pair in [query componentsSeparatedByString:@"&"])
    {
        NSRange equals = [pair rangeOfString:@"="];
        if (equals.location != NSNotFound && equals.location != 0)
            [rows addObject:OGServerRow([pair substringToIndex:equals.location], OGServerDecode([pair substringFromIndex:NSMaxRange(equals)]))];
    }
    return [rows componentsJoinedByString:@"\n"];
}

static NSString *OGServerUserInfo(NSString *text)
{
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [text componentsSeparatedByString:@":"])
        [parts addObject:OGServerEncode(part)];
    return [parts componentsJoinedByString:@":"];
}

+ (NSString *)lineFromText:(NSString *)text
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRange scheme = [trimmed rangeOfString:@"://"];
    NSRange separator = [trimmed rangeOfString:OGServerTextSeparator];
    if (scheme.location != NSNotFound && (separator.location == NSNotFound || scheme.location < separator.location))
        return trimmed;
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    NSMutableArray *query = [NSMutableArray array];
    for (NSString *raw in [trimmed componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
    {
        NSRange colon = [raw rangeOfString:@":"];
        if (colon.location == NSNotFound)
        {
            if ([raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].length != 0)
                return nil;
            continue;
        }
        NSString *label = [[raw substringToIndex:colon.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSString *value = [[raw substringFromIndex:NSMaxRange(colon)] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSString *field = nil;
        for (NSString *key in [self labels])
        {
            if ([OGLocalized(key) caseInsensitiveCompare:label] == NSOrderedSame)
                field = key;
        }
        if (field != nil && known[field] == nil)
            known[field] = value;
        else if (label.length != 0 && value.length != 0)
            [query addObject:[NSString stringWithFormat:@"%@=%@", label, OGServerEncode(value)]];
    }
    NSString *address = known[@"Edit.Address"];
    if ([known[@"Edit.Protocol"] length] == 0 || address.length == 0 || [known[@"Edit.Port"] length] == 0)
        return nil;
    if ([address rangeOfString:@":"].location != NSNotFound && ![address hasPrefix:@"["])
        address = [NSString stringWithFormat:@"[%@]", address];
    NSMutableString *line = [NSMutableString stringWithFormat:@"%@://%@@%@:%@", known[@"Edit.Protocol"], OGServerUserInfo(known[@"Edit.Key"] ?: @""), address, known[@"Edit.Port"]];
    if (query.count != 0)
        [line appendFormat:@"?%@", [query componentsJoinedByString:@"&"]];
    if ([known[@"Edit.Name"] length] != 0)
        [line appendFormat:@"#%@", OGServerEncode(known[@"Edit.Name"])];
    return line;
}

@end
