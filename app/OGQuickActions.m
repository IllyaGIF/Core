#import "OGQuickActions.h"
#import "OGAppStatus.h"
#import "OGListSheet.h"
#import "OGMainController.h"
#import "OGToast.h"

#import "OGOnegramCore.h"

@implementation OGQuickActions

+ (NSDictionary *)modes
{
    return @{@"bypass": @(OGOnegramCoreModeBypass), @"warp": @(OGOnegramCoreModeWARP), @"vless": @(OGOnegramCoreModeVLESS), @"tor": @(OGOnegramCoreModeTor)};
}

+ (BOOL)isTrustedSource:(NSString *)source
{
    return source != nil && [@[@"com.apple.springboard", @"libactivator", @"com.apple.shortcuts", @"is.workflow.my.app", @"com.apple.WorkflowKit.ShortcutsIntents"] containsObject:source];
}

+ (void)connectWithMode:(OGOnegramCoreMode)mode
{
    UIViewController *controller = [UIApplication sharedApplication].delegate.window.rootViewController;
    if ([controller isKindOfClass:[OGMainController class]])
        [(OGMainController *)controller connectWithMode:mode];
}

+ (void)disconnectAskedBy:(NSString *)source
{
    void (^disconnect)(void) = ^{ [[OGOnegramCore sharedCore] setMode:OGOnegramCoreModeNone]; };
    if ([self isTrustedSource:source])
    {
        disconnect();
        return;
    }
    NSArray *rows = @[
        [OGListRow rowWithIcon:OGIconCheck title:OGLocalized(@"Quick.TurnOff") action:disconnect],
        [OGListRow rowWithIcon:OGIconClose title:OGLocalized(@"Transfer.Later") action:^{}]
    ];
    [[OGListSheet promptWithTitle:OGLocalized(@"Quick.TurnOff") message:OGLocalized(@"Quick.TurnOffInfo") rows:rows] present];
}

+ (BOOL)handleURL:(NSURL *)url source:(NSString *)source
{
    NSString *command = [url.host lowercaseString];
    if (![@[@"on", @"off", @"toggle", @"reconnect"] containsObject:command ?: @""] && [self modes][command ?: @""] == nil)
        return NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^
    {
        OGOnegramCore *core = [OGOnegramCore sharedCore];
        BOOL enabled = core.mode != OGOnegramCoreModeNone;
        if ([command isEqualToString:@"reconnect"])
            [core reconnect];
        else if ([self modes][command] != nil)
            [self connectWithMode:[[self modes][command] integerValue]];
        else if ([command isEqualToString:@"off"] || ([command isEqualToString:@"toggle"] && enabled))
        {
            if (enabled)
                [self disconnectAskedBy:source];
        }
        else if (!enabled)
            [self connectWithMode:core.preferredMode];
    });
    return YES;
}

@end
