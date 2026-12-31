#import "OGSharedSettings.h"
#import "OGNetworkRules.h"
#import "OGRules.h"

#import "OGPublicServers.h"
#import "OGTorCircumvention.h"
#import "OGTorSettings.h"
#import "VLESSCertificateTrust.h"
#import "VLESSChain.h"
#import "VLESSSubscriptions.h"

static NSString *const OGSharedValuesKey = @"values";
static NSString *const OGSharedCertificatesKey = @"certificates";
static NSString *const OGSharedClearsTorKey = @"clearsTor";
static NSString *const OGSharedTorPrefix = @"OGTor.";

@implementation OGSharedSettings

+ (NSArray *)keys
{
    return [@[@"OGTor.bridgeMode", @"OGTor.conceal", @"OGTor.exitCountry", @"OGTor.entryNodes", @"OGTor.excludedNodes", @"OGTor.strictNodes",
        @"OGTor.isolateDestinations", @"OGTor.advancedOptions", OGPublicServersEnabledKey, VLESSChainKey] arrayByAddingObjectsFromArray:[[OGRules keys] arrayByAddingObjectsFromArray:[OGNetworkRules keys]]];
}

+ (NSDictionary *)snapshot
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (NSString *key in [self keys])
    {
        id value = [defaults objectForKey:key];
        if (value != nil)
            values[key] = value;
    }
    return @{OGSharedValuesKey: values, OGSharedCertificatesKey: [[VLESSCertificateTrust shared] trustedCertificates], OGSharedClearsTorKey: @([OGTorSettings takeCacheClearing])};
}

+ (void)applySnapshot:(NSDictionary *)snapshot
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *values = snapshot[OGSharedValuesKey];
    BOOL torChanged = NO;
    BOOL rulesChanged = NO;
    BOOL publicChanged = NO;
    BOOL chainChanged = NO;
    NSMutableSet *network = [NSMutableSet set];
    for (NSString *key in values == nil ? @[] : [self keys])
    {
        id value = values[key];
        id current = [defaults objectForKey:key];
        if (value == current || [value isEqual:current])
            continue;
        if (value == nil)
            [defaults removeObjectForKey:key];
        else
            [defaults setObject:value forKey:key];
        if ([key hasPrefix:OGSharedTorPrefix])
            torChanged = YES;
        else if ([key isEqualToString:OGPublicServersEnabledKey])
            publicChanged = YES;
        else if ([key isEqualToString:VLESSChainKey])
            chainChanged = YES;
        else if ([[OGNetworkRules keys] containsObject:key])
            [network addObject:[OGNetworkRules notificationForKey:key]];
        else
            rulesChanged = YES;
    }
    [[VLESSCertificateTrust shared] replaceTrustedCertificates:snapshot[OGSharedCertificatesKey]];
    if ([snapshot[OGSharedClearsTorKey] boolValue])
    {
        [OGTorSettings scheduleCacheClearing];
        [OGTorCircumvention forgetRoutes];
    }
    [defaults synchronize];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (torChanged)
        [center postNotificationName:OGTorSettingsDidChangeNotification object:nil];
    if (publicChanged)
        [center postNotificationName:OGPublicServersDidChangeNotification object:nil];
    if (chainChanged)
        [center postNotificationName:VLESSSubscriptionsDidChangeNotification object:nil];
    if (rulesChanged)
        [center postNotificationName:OGRulesDidChangeNotification object:nil];
    for (NSString *name in network)
        [center postNotificationName:name object:nil];
}

@end
