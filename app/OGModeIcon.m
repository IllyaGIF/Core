#import "OGModeIcon.h"
#import "OGAppStatus.h"

#import "../client/OGCoreClient.h"
#import "../shared/OGNetworkRules.h"
#import "OGPlatformVersion.h"

#import <objc/message.h>

static const NSTimeInterval OGModeIconDelay = 2.0;

@implementation OGModeIcon

+ (void)start
{
    if (OGPlatformMajorVersion() < 11)
        return;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    for (NSString *name in @[OGOnegramCoreDidChangeNotification, OGHomeIconSettingDidChangeNotification, UIApplicationDidBecomeActiveNotification])
        [center addObserver:self selector:@selector(statusDidChange) name:name object:nil];
}

+ (void)statusDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showStatus) object:nil];
        [self performSelector:@selector(showStatus) withObject:nil afterDelay:OGModeIconDelay];
    });
}

+ (void)showStatus
{
    UIApplication *application = [UIApplication sharedApplication];
    SEL currentSelector = NSSelectorFromString(@"alternateIconName");
    SEL chooseSelector = NSSelectorFromString(@"_setAlternateIconName:completionHandler:");
    if (application.applicationState != UIApplicationStateActive || ![application respondsToSelector:currentSelector] || ![application respondsToSelector:chooseSelector])
        return;
    if ([[OGCoreClient sharedClient].lastError.domain isEqualToString:OGCoreServiceErrorDomain])
        return;
    NSString *current = ((id (*)(id, SEL))objc_msgSend)(application, currentSelector);
    NSString *wanted = [OGNetworkRules changesHomeIcon] ? OGAppStatusIconName(OGAppStatusCurrent()) : nil;
    if (current == wanted || [current isEqualToString:wanted])
        return;
    ((void (*)(id, SEL, id, id))objc_msgSend)(application, chooseSelector, wanted, ^(NSError *error)
    {
        if (error != nil)
            NSLog(@"Home screen icon was not changed: %@", error);
    });
}

@end
