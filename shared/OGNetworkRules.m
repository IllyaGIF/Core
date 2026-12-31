#import "OGNetworkRules.h"

NSString *const OGNetworkRulesDidChangeNotification = @"OGNetworkRulesDidChangeNotification";
NSString *const OGProtectionDidChangeNotification = @"OGProtectionDidChangeNotification";
NSString *const OGSharingDidChangeNotification = @"OGSharingDidChangeNotification";
NSString *const OGStatusBarSettingDidChangeNotification = @"OGStatusBarSettingDidChangeNotification";
NSString *const OGHomeIconSettingDidChangeNotification = @"OGHomeIconSettingDidChangeNotification";

static NSString *const OGNetworkMobileKey = @"OGNetwork.mobile";
static NSString *const OGNetworkWirelessKey = @"OGNetwork.wireless";
static NSString *const OGNetworkKnownKey = @"OGNetwork.known";
static NSString *const OGProtectionKey = @"OGProtection.blocks";
static NSString *const OGStatusBarModeKey = @"OGStatusBar.showsMode";
static NSString *const OGHomeIconKey = @"OGHomeIcon.changes";
static NSString *const OGSharingEnabledKey = @"OGSharing.enabled";
static NSString *const OGSharingPortKey = @"OGSharing.port";
static NSString *const OGSharingPasswordKey = @"OGSharing.password";
static const uint16_t OGSharingUsualPort = 8090;
static const NSUInteger OGSharingPasswordLength = 8;

@implementation OGNetworkRules

+ (NSArray *)keys
{
    return @[OGNetworkMobileKey, OGNetworkWirelessKey, OGNetworkKnownKey, OGProtectionKey, OGStatusBarModeKey, OGHomeIconKey, OGSharingEnabledKey, OGSharingPortKey, OGSharingPasswordKey];
}

+ (NSString *)notificationForKey:(NSString *)key
{
    if ([key isEqualToString:OGProtectionKey])
        return OGProtectionDidChangeNotification;
    if ([key isEqualToString:OGStatusBarModeKey])
        return OGStatusBarSettingDidChangeNotification;
    if ([key isEqualToString:OGHomeIconKey])
        return OGHomeIconSettingDidChangeNotification;
    return [key hasPrefix:@"OGSharing."] ? OGSharingDidChangeNotification : OGNetworkRulesDidChangeNotification;
}

+ (void)storeValue:(id)value forKey:(NSString *)key
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (value == nil)
        [defaults removeObjectForKey:key];
    else
        [defaults setObject:value forKey:key];
    [defaults synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:[self notificationForKey:key] object:nil];
}

static OGNetworkAction OGNetworkActionFromValue(id value)
{
    NSInteger action = [value isKindOfClass:[NSNumber class]] ? [value integerValue] : OGNetworkActionKeep;
    return action == OGNetworkActionConnect || action == OGNetworkActionDisconnect ? (OGNetworkAction)action : OGNetworkActionKeep;
}

+ (OGNetworkAction)mobileAction
{
    return OGNetworkActionFromValue([[NSUserDefaults standardUserDefaults] objectForKey:OGNetworkMobileKey]);
}

+ (void)setMobileAction:(OGNetworkAction)action
{
    [self storeValue:@(action) forKey:OGNetworkMobileKey];
}

+ (OGNetworkAction)wirelessAction
{
    return OGNetworkActionFromValue([[NSUserDefaults standardUserDefaults] objectForKey:OGNetworkWirelessKey]);
}

+ (void)setWirelessAction:(OGNetworkAction)action
{
    [self storeValue:@(action) forKey:OGNetworkWirelessKey];
}

+ (NSDictionary *)knownNetworks
{
    return [[NSUserDefaults standardUserDefaults] dictionaryForKey:OGNetworkKnownKey] ?: @{};
}

+ (void)setAction:(OGNetworkAction)action forNetwork:(NSString *)name
{
    NSMutableDictionary *known = [[self knownNetworks] mutableCopy];
    known[name] = @(action);
    [self storeValue:known forKey:OGNetworkKnownKey];
}

+ (void)forgetNetwork:(NSString *)name
{
    NSMutableDictionary *known = [[self knownNetworks] mutableCopy];
    [known removeObjectForKey:name];
    [self storeValue:known forKey:OGNetworkKnownKey];
}

+ (OGNetworkAction)actionForNetwork:(NSString *)name mobile:(BOOL)mobile
{
    if (mobile)
        return [self mobileAction];
    id chosen = name == nil ? nil : [self knownNetworks][name];
    return chosen == nil ? [self wirelessAction] : OGNetworkActionFromValue(chosen);
}

+ (BOOL)active
{
    return [self mobileAction] != OGNetworkActionKeep || [self wirelessAction] != OGNetworkActionKeep || [self knownNetworks].count != 0;
}

+ (BOOL)blocksUnprotected
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:OGProtectionKey];
}

+ (void)setBlocksUnprotected:(BOOL)blocks
{
    [self storeValue:@(blocks) forKey:OGProtectionKey];
}

+ (BOOL)showsModeInStatusBar
{
    NSNumber *value = [[NSUserDefaults standardUserDefaults] objectForKey:OGStatusBarModeKey];
    return value == nil || [value boolValue];
}

+ (void)setShowsModeInStatusBar:(BOOL)shows
{
    [self storeValue:@(shows) forKey:OGStatusBarModeKey];
}

+ (BOOL)changesHomeIcon
{
    NSNumber *value = [[NSUserDefaults standardUserDefaults] objectForKey:OGHomeIconKey];
    return value == nil || [value boolValue];
}

+ (void)setChangesHomeIcon:(BOOL)changes
{
    [self storeValue:@(changes) forKey:OGHomeIconKey];
}

+ (BOOL)sharesConnection
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:OGSharingEnabledKey];
}

+ (NSString *)freshPassword
{
    static const char letters[] = "abcdefghjkmnpqrstuvwxyz23456789";
    NSMutableString *password = [NSMutableString string];
    while (password.length < OGSharingPasswordLength)
        [password appendFormat:@"%c", letters[arc4random_uniform(sizeof(letters) - 1)]];
    return password;
}

+ (void)setSharesConnection:(BOOL)shares
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (shares && [defaults objectForKey:OGSharingPasswordKey] == nil)
        [defaults setObject:[self freshPassword] forKey:OGSharingPasswordKey];
    [self storeValue:@(shares) forKey:OGSharingEnabledKey];
}

+ (uint16_t)sharingPort
{
    NSInteger port = [[NSUserDefaults standardUserDefaults] integerForKey:OGSharingPortKey];
    return port < 1024 || port > UINT16_MAX ? OGSharingUsualPort : (uint16_t)port;
}

+ (void)setSharingPort:(uint16_t)port
{
    [self storeValue:@(port) forKey:OGSharingPortKey];
}

+ (NSString *)sharingPassword
{
    return [[NSUserDefaults standardUserDefaults] stringForKey:OGSharingPasswordKey] ?: @"";
}

+ (void)setSharingPassword:(NSString *)password
{
    [self storeValue:password ?: @"" forKey:OGSharingPasswordKey];
}

@end
