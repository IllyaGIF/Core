#import "OGServerMarks.h"

static NSString *const OGServerFavoritesKey = @"OGServers.favorites";
static NSString *const OGServerNamesKey = @"OGServers.names";
static NSString *const OGServerCollapsedKey = @"OGServers.collapsed";
static NSString *const OGServerOrderKey = @"OGServers.order";

@implementation OGServerMarks

+ (NSString *)keyForLine:(NSString *)line
{
    NSRange name = [line rangeOfString:@"#"];
    return name.location == NSNotFound ? line : [line substringToIndex:name.location];
}

+ (void)storeValue:(id)value forKey:(NSString *)key
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:value forKey:key];
    [defaults synchronize];
}

+ (void)setMember:(NSString *)member present:(BOOL)present forKey:(NSString *)key
{
    NSMutableArray *members = [NSMutableArray arrayWithArray:[[NSUserDefaults standardUserDefaults] arrayForKey:key]];
    [members removeObject:member];
    if (present)
        [members addObject:member];
    [self storeValue:members forKey:key];
}

+ (BOOL)isFavorite:(NSString *)line
{
    return [[[NSUserDefaults standardUserDefaults] arrayForKey:OGServerFavoritesKey] containsObject:[self keyForLine:line]];
}

+ (void)setFavorite:(BOOL)favorite line:(NSString *)line
{
    [self setMember:[self keyForLine:line] present:favorite forKey:OGServerFavoritesKey];
}

+ (NSString *)nameForLine:(NSString *)line
{
    return line == nil ? nil : [[NSUserDefaults standardUserDefaults] dictionaryForKey:OGServerNamesKey][[self keyForLine:line]];
}

+ (void)setName:(NSString *)name line:(NSString *)line
{
    NSMutableDictionary *names = [NSMutableDictionary dictionaryWithDictionary:[[NSUserDefaults standardUserDefaults] dictionaryForKey:OGServerNamesKey]];
    if (name.length == 0)
        [names removeObjectForKey:[self keyForLine:line]];
    else
        names[[self keyForLine:line]] = name;
    [self storeValue:names forKey:OGServerNamesKey];
}

+ (void)moveMarksFromLine:(NSString *)line toLine:(NSString *)replacement
{
    BOOL favorite = [self isFavorite:line];
    [self setFavorite:NO line:line];
    [self setName:nil line:line];
    if (favorite)
        [self setFavorite:YES line:replacement];
}

+ (BOOL)isCollapsed:(NSString *)group
{
    return [[[NSUserDefaults standardUserDefaults] arrayForKey:OGServerCollapsedKey] containsObject:group];
}

+ (void)setCollapsed:(BOOL)collapsed group:(NSString *)group
{
    [self setMember:group present:collapsed forKey:OGServerCollapsedKey];
}

+ (OGServerOrder)order
{
    return [[NSUserDefaults standardUserDefaults] integerForKey:OGServerOrderKey];
}

+ (void)setOrder:(OGServerOrder)order
{
    [self storeValue:@(order) forKey:OGServerOrderKey];
}

+ (NSArray *)keys
{
    return @[OGServerFavoritesKey, OGServerNamesKey, OGServerCollapsedKey, OGServerOrderKey];
}

+ (NSDictionary *)snapshot
{
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    for (NSString *key in [self keys])
    {
        id value = [[NSUserDefaults standardUserDefaults] objectForKey:key];
        if (value != nil)
            snapshot[key] = value;
    }
    return snapshot;
}

+ (void)applySnapshot:(NSDictionary *)snapshot
{
    if (![snapshot isKindOfClass:[NSDictionary class]])
        return;
    NSDictionary *classes = @{OGServerFavoritesKey: [NSArray class], OGServerNamesKey: [NSDictionary class], OGServerCollapsedKey: [NSArray class], OGServerOrderKey: [NSNumber class]};
    for (NSString *key in classes)
    {
        if ([snapshot[key] isKindOfClass:classes[key]])
            [self storeValue:snapshot[key] forKey:key];
    }
}

@end
