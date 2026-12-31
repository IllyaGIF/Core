#import "OGTheme.h"
#import "OGMainController.h"
#import "OGScanSheet.h"
#import "OGSheet.h"

#import "OGPlatformVersion.h"

static NSString *const OGThemeChoiceKey = @"OGTheme.choice";

enum {
    OGThemeStyleLight = 1,
    OGThemeStyleDark = 2,
    OGThemeStatusBarLight = 1,
    OGThemeStatusBarDark = 3
};

static BOOL OGThemeShownDark = NO;

@implementation OGTheme

+ (BOOL)followsSystem
{
    return OGPlatformMajorVersion() >= 13;
}

+ (OGThemeChoice)choice
{
    NSInteger choice = [[NSUserDefaults standardUserDefaults] integerForKey:OGThemeChoiceKey];
    if (choice == OGThemeChoiceDark || choice == OGThemeChoiceLight)
        return choice;
    return [self followsSystem] ? OGThemeChoiceSystem : OGThemeChoiceLight;
}

+ (BOOL)dark
{
    OGThemeChoice choice = [self choice];
    if (choice != OGThemeChoiceSystem)
        return choice == OGThemeChoiceDark;
    return [[[UIScreen mainScreen] valueForKeyPath:@"traitCollection.userInterfaceStyle"] integerValue] == OGThemeStyleDark;
}

+ (UIStatusBarStyle)statusBarStyle
{
    if ([self dark])
        return (UIStatusBarStyle)OGThemeStatusBarLight;
    return [self followsSystem] ? (UIStatusBarStyle)OGThemeStatusBarDark : UIStatusBarStyleDefault;
}

+ (void)prepareWindow:(UIWindow *)window
{
    OGThemeShownDark = [self dark];
    if ([self followsSystem])
        [window setValue:@([self choice] == OGThemeChoiceSystem ? 0 : OGThemeShownDark ? OGThemeStyleDark : OGThemeStyleLight) forKey:@"overrideUserInterfaceStyle"];
    window.rootViewController = [[OGMainController alloc] init];
}

+ (void)rebuild
{
    UIWindow *window = [UIApplication sharedApplication].delegate.window;
    UIView *previous = window.rootViewController.view;
    [self prepareWindow:window];
    [previous removeFromSuperview];
}

+ (void)setChoice:(OGThemeChoice)choice
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setInteger:choice forKey:OGThemeChoiceKey];
    [defaults synchronize];
    [self rebuild];
}

+ (BOOL)isCovered
{
    UIViewController *controller = [UIApplication sharedApplication].delegate.window.rootViewController;
    if ([controller respondsToSelector:@selector(presentedViewController)] && controller.presentedViewController != nil)
        return YES;
    for (UIView *view in controller.view.subviews)
    {
        if ([view isKindOfClass:[OGSheet class]] || [view isKindOfClass:[OGScanSheet class]])
            return YES;
    }
    return NO;
}

+ (void)systemDidChange
{
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive || [self isCovered])
        return;
    if ([self choice] == OGThemeChoiceSystem && [self dark] != OGThemeShownDark)
        [self rebuild];
}

@end
