#import "../shared/OGStatusBarMode.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const CGFloat OGBadgeHeight = 12.0f;
static const CGFloat OGBadgeCorner = 2.5f;
static const CGFloat OGBadgeInset = 3.0f;
static const CGFloat OGBadgeFontSize = 9.0f;
static const NSTimeInterval OGBadgeStartWindow = 180.0;
static const NSUInteger OGBadgeStartLimit = 3;

typedef id (*OGPlainImageMethod)(id view, SEL selector);
typedef id (*OGStyledImageMethod)(id view, SEL selector, int style);
typedef void (*OGWindowMethod)(id view, SEL selector);

static OGPlainImageMethod OGOriginalPlainImage = NULL;
static OGStyledImageMethod OGOriginalStyledImage = NULL;
static OGWindowMethod OGOriginalWindowMove = NULL;
static int OGBadgeToken = 0;
static int OGBadgeReadyToken = 0;
static BOOL OGBadgeOnHomeScreen = NO;
static BOOL OGBadgeKnowsHomeScreen = NO;
static BOOL OGBadgeFollows = NO;
static NSMutableArray *OGBadgeViews = nil;

static BOOL OGBadgeHomeScreenIsReady(void)
{
    uint64_t generation = 0;
    return OGBadgeOnHomeScreen || (OGBadgeKnowsHomeScreen && notify_get_state(OGBadgeReadyToken, &generation) == NOTIFY_STATUS_OK && generation != 0);
}

static void OGBadgeAnnounce(uint64_t generation)
{
    if (notify_register_check(OGStatusBarReadyName, &OGBadgeReadyToken) != NOTIFY_STATUS_OK)
        return;
    notify_set_state(OGBadgeReadyToken, generation);
    notify_post(OGStatusBarReadyName);
}

static OGStatusBarMode OGBadgeMode(void)
{
    uint64_t state = 0;
    if (!OGBadgeHomeScreenIsReady())
        return OGStatusBarModeNone;
    if (!OGBadgeFollows || notify_get_state(OGBadgeToken, &state) != NOTIFY_STATUS_OK || state > OGStatusBarModeTor)
        return OGStatusBarModeNone;
    return (OGStatusBarMode)state;
}

static NSString *OGBadgeTitle(OGStatusBarMode mode)
{
    if (mode == OGStatusBarModeWARP)
        return @"WARP";
    if (mode == OGStatusBarModeVLESS)
        return @"VLESS";
    if (mode == OGStatusBarModeTor)
        return @"TOR";
    NSArray *languages = [NSLocale preferredLanguages];
    return languages.count != 0 && [[languages objectAtIndex:0] hasPrefix:@"ru"] ? @"ОБХОД" : @"BYPASS";
}

static UIColor *OGBadgeColor(OGStatusBarMode mode)
{
    static const uint32_t colors[] = {0x000000, 0x2aa1dd, 0xff7a00, 0xff5fb0, 0x7d4cdb};
    uint32_t value = colors[mode];
    return [UIColor colorWithRed:(CGFloat)(value >> 16) / 255.0f green:(CGFloat)(value >> 8 & 0xff) / 255.0f blue:(CGFloat)(value & 0xff) / 255.0f alpha:1.0f];
}

static UIImage *OGBadgeImage(OGStatusBarMode mode, UIImage *original)
{
    NSString *title = OGBadgeTitle(mode);
    UIFont *font = [UIFont boldSystemFontOfSize:OGBadgeFontSize];
    CGSize text = [title sizeWithFont:font];
    CGFloat height = MAX(original.size.height, OGBadgeHeight);
    CGFloat width = ceilf((float)text.width) + OGBadgeInset * 2.0f;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(width, height), NO, original.scale);
    CGRect plate = CGRectMake(0.0f, floorf((float)(height - OGBadgeHeight) / 2.0f), width, OGBadgeHeight);
    [OGBadgeColor(mode) setFill];
    [[UIBezierPath bezierPathWithRoundedRect:plate cornerRadius:OGBadgeCorner] fill];
    [[UIColor whiteColor] setFill];
    [title drawAtPoint:CGPointMake(OGBadgeInset, plate.origin.y + (OGBadgeHeight - text.height) / 2.0f) withFont:font];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}

static BOOL OGBadgeBelongsTo(id view)
{
    SEL itemSelector = @selector(item);
    SEL nameSelector = NSSelectorFromString(@"indicatorName");
    id item = [view respondsToSelector:itemSelector] ? ((id (*)(id, SEL))objc_msgSend)(view, itemSelector) : nil;
    id name = [item respondsToSelector:nameSelector] ? ((id (*)(id, SEL))objc_msgSend)(item, nameSelector) : nil;
    return [name isKindOfClass:[NSString class]] && [name caseInsensitiveCompare:@"VPN"] == NSOrderedSame;
}

static void OGBadgeRemember(UIView *view)
{
    if (OGBadgeViews == nil)
        OGBadgeViews = [[NSMutableArray alloc] init];
    for (NSUInteger index = OGBadgeViews.count; index-- != 0;)
    {
        UIView *known = [OGBadgeViews objectAtIndex:index];
        if (known != view && known.superview == nil && [known retainCount] == 1)
            [OGBadgeViews removeObjectAtIndex:index];
    }
    if ([OGBadgeViews indexOfObjectIdenticalTo:view] == NSNotFound)
        [OGBadgeViews addObject:view];
}

static id OGBadgeReplace(id view, id original)
{
    if (original == nil || !OGBadgeBelongsTo(view))
        return original;
    OGStatusBarMode mode = OGBadgeMode();
    OGBadgeRemember(view);
    if (mode == OGStatusBarModeNone)
        return original;
    if ([original isKindOfClass:[UIImage class]])
        return OGBadgeImage(mode, original) ?: original;
    SEL imageSelector = @selector(image);
    SEL createSelector = NSSelectorFromString(@"imageFromImage:withShadowImage:");
    Class set = [original class];
    id image = [original respondsToSelector:imageSelector] ? ((id (*)(id, SEL))objc_msgSend)(original, imageSelector) : nil;
    if (![image isKindOfClass:[UIImage class]] || ![set respondsToSelector:createSelector])
        return original;
    UIImage *badge = OGBadgeImage(mode, image);
    return badge == nil ? original : ((id (*)(id, SEL, id, id))objc_msgSend)(set, createSelector, badge, nil) ?: original;
}

static id OGBadgePlainImage(id view, SEL selector)
{
    return OGBadgeReplace(view, OGOriginalPlainImage(view, selector));
}

static id OGBadgeStyledImage(id view, SEL selector, int style)
{
    return OGBadgeReplace(view, OGOriginalStyledImage(view, selector, style));
}

static IMP OGBadgeInstall(Class target, SEL selector, IMP replacement)
{
    Method method = class_getInstanceMethod(target, selector);
    if (method == NULL)
        return NULL;
    IMP original = method_getImplementation(method);
    if (!class_addMethod(target, selector, replacement, method_getTypeEncoding(method)))
        method_setImplementation(method, replacement);
    return original;
}

static void OGBadgeRedraw(UIView *view)
{
    SEL updateSelector = NSSelectorFromString(@"updateContentsAndWidth");
    SEL managerSelector = NSSelectorFromString(@"layoutManager");
    if (![view respondsToSelector:updateSelector])
        return;
    CGFloat change = ((CGFloat (*)(id, SEL))objc_msgSend)(view, updateSelector);
    id manager = [view respondsToSelector:managerSelector] ? ((id (*)(id, SEL))objc_msgSend)(view, managerSelector) : nil;
    if (change == 0.0f)
        return;
    for (NSString *name in [NSArray arrayWithObjects:@"itemView:sizeChangedBy:", @"itemView:widthChangedBy:", nil])
    {
        SEL moveSelector = NSSelectorFromString(name);
        if ([manager respondsToSelector:moveSelector])
        {
            ((void (*)(id, SEL, id, CGFloat))objc_msgSend)(manager, moveSelector, view, change);
            return;
        }
    }
}

static void OGBadgeRefresh(void)
{
    for (UIView *view in [NSArray arrayWithArray:OGBadgeViews])
    {
        if (view.superview != nil)
            OGBadgeRedraw(view);
    }
}

static void OGBadgeWindowMove(UIView *view, SEL selector)
{
    OGOriginalWindowMove(view, selector);
    if (view.window != nil && [OGBadgeViews indexOfObjectIdenticalTo:view] != NSNotFound)
        OGBadgeRedraw(view);
}

static void OGBadgeApplicationReturned(CFNotificationCenterRef __unused center, void __unused *observer, CFStringRef __unused name, const void __unused *object, CFDictionaryRef __unused details)
{
    OGBadgeRefresh();
}

static void OGBadgeApplicationLeft(CFNotificationCenterRef __unused center, void __unused *observer, CFStringRef __unused name, const void __unused *object, CFDictionaryRef __unused details)
{
    for (UIView *view in [NSArray arrayWithArray:OGBadgeViews])
    {
        if (view.superview != nil)
            view.layer.contents = nil;
    }
}

static BOOL OGBadgeIsBlocked(void)
{
    if (!OGBadgeOnHomeScreen)
        return NO;
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfFile:@OGStatusBarStartsPath];
    if ([[stored objectForKey:@OGStatusBarBlockedKey] boolValue])
        return YES;
    NSDate *now = [NSDate date];
    NSMutableArray *starts = [NSMutableArray arrayWithObject:now];
    id known = [stored objectForKey:@OGStatusBarStartsKey];
    for (id start in [known isKindOfClass:[NSArray class]] ? known : [NSArray array])
    {
        if ([start isKindOfClass:[NSDate class]] && fabs([now timeIntervalSinceDate:start]) < OGBadgeStartWindow)
            [starts addObject:start];
    }
    BOOL blocked = starts.count >= OGBadgeStartLimit;
    NSDictionary *changed = [NSDictionary dictionaryWithObjectsAndKeys:starts, @OGStatusBarStartsKey, [NSNumber numberWithBool:blocked], @OGStatusBarBlockedKey, nil];
    return ![changed writeToFile:@OGStatusBarStartsPath atomically:YES] || blocked;
}

__attribute__((constructor)) static void OGBadgeStart(void)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    OGBadgeOnHomeScreen = [[[NSBundle mainBundle] bundleIdentifier] isEqualToString:@"com.apple.springboard"];
    if (OGBadgeIsBlocked())
    {
        OGBadgeAnnounce(0);
        [pool drain];
        return;
    }
    Class target = NSClassFromString(@"UIStatusBarIndicatorItemView");
    SEL plain = NSSelectorFromString(@"contentsImage");
    SEL styled = NSSelectorFromString(@"contentsImageForStyle:");
    if (target != Nil && notify_register_dispatch(OGStatusBarModeName, &OGBadgeToken, dispatch_get_main_queue(), ^(int __unused token) { OGBadgeRefresh(); }) == NOTIFY_STATUS_OK)
    {
        OGBadgeFollows = YES;
        if (OGBadgeOnHomeScreen)
            OGBadgeAnnounce(OGStatusBarGeneration);
        else
            OGBadgeKnowsHomeScreen = notify_register_dispatch(OGStatusBarReadyName, &OGBadgeReadyToken, dispatch_get_main_queue(), ^(int __unused token) { OGBadgeRefresh(); }) == NOTIFY_STATUS_OK;
        OGOriginalPlainImage = (OGPlainImageMethod)class_getMethodImplementation(target, plain);
        OGOriginalStyledImage = (OGStyledImageMethod)class_getMethodImplementation(target, styled);
        OGOriginalWindowMove = (OGWindowMethod)class_getMethodImplementation(target, @selector(didMoveToWindow));
        OGBadgeInstall(target, @selector(didMoveToWindow), (IMP)OGBadgeWindowMove);
        OGBadgeInstall(target, plain, (IMP)OGBadgePlainImage);
        OGBadgeInstall(target, styled, (IMP)OGBadgeStyledImage);
        CFNotificationCenterRef center = CFNotificationCenterGetLocalCenter();
        CFNotificationCenterAddObserver(center, &OGBadgeToken, OGBadgeApplicationReturned, (CFStringRef)UIApplicationWillEnterForegroundNotification, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, &OGBadgeToken, OGBadgeApplicationReturned, (CFStringRef)UIApplicationDidBecomeActiveNotification, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, &OGBadgeToken, OGBadgeApplicationLeft, (CFStringRef)UIApplicationDidEnterBackgroundNotification, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    }
    [pool drain];
}
