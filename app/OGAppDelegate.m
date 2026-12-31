#import "OGAppDelegate.h"
#import "OGFileImport.h"
#import "OGModeIcon.h"
#import "OGQuickActions.h"
#import "OGRespring.h"
#import "OGUpdateCheck.h"
#import "OGWelcomeSheet.h"
#import "OGTheme.h"
#import "OGSystemTunnel.h"
#import "OGTransferCoordinator.h"

#import "../client/OGCoreClient.h"

@implementation OGAppDelegate

- (BOOL)application:(UIApplication *)__unused application didFinishLaunchingWithOptions:(NSDictionary *)__unused launchOptions
{
    [[OGCoreClient sharedClient] start];
    [OGModeIcon start];
    [OGUpdateCheck start];
    [[OGSystemTunnel sharedTunnel] start];
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.backgroundColor = [UIColor blackColor];
    [OGTheme prepareWindow:self.window];
    [self.window makeKeyAndVisible];
    return YES;
}

- (BOOL)openURL:(NSURL *)url source:(NSString *)source
{
    if (url.isFileURL)
        return [OGFileImport openFile:url.path];
    return [OGQuickActions handleURL:url source:source] || [[OGTransferCoordinator sharedCoordinator] handleURL:url];
}

- (void)applicationDidBecomeActive:(UIApplication *)__unused application
{
    [OGTheme systemDidChange];
    if (![OGWelcomeSheet presentIfNeeded])
    {
        [[OGTransferCoordinator sharedCoordinator] offerIfNeeded];
        [OGRespring offerIfNeeded];
    }
    [OGUpdateCheck applicationDidOpen];
}

- (void)applicationDidEnterBackground:(UIApplication *)__unused application
{
    [OGUpdateCheck applicationDidHide];
}

- (BOOL)application:(UIApplication *)__unused application openURL:(NSURL *)url sourceApplication:(NSString *)sourceApplication annotation:(id)__unused annotation
{
    return [self openURL:url source:sourceApplication];
}

- (BOOL)application:(UIApplication *)__unused application openURL:(NSURL *)url options:(NSDictionary *)options
{
    id source = options[@"UIApplicationOpenURLOptionsSourceApplicationKey"];
    return [self openURL:url source:[source isKindOfClass:[NSString class]] ? source : nil];
}

@end
