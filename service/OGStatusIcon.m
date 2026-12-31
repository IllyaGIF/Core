#import "OGStatusIcon.h"

#import "OGPlatformVersion.h"

#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/message.h>

static const int OGStatusIconTypeLimit = 64;
static const NSTimeInterval OGStatusIconClearDelay = 1.0;
static const NSTimeInterval OGStatusIconRestoreDelay = 1.0;

@interface OGStatusIcon ()
{
    int _type;
    BOOL _visible;
    OGStatusBarMode _mode;
    int _token;
    int _startToken;
}

@end

@implementation OGStatusIcon

+ (OGStatusIcon *)sharedIcon
{
    static OGStatusIcon *icon = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        icon = [[OGStatusIcon alloc] init];
    });
    return icon;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _type = [self findType];
        [self clearMode];
        if (_type >= 0)
        {
            __unsafe_unretained OGStatusIcon *icon = self;
            notify_register_dispatch("com.apple.springboard.finishedstartup", &_startToken, dispatch_get_main_queue(), ^(__unused int token)
            {
                [icon performSelector:@selector(restoreItem) withObject:nil afterDelay:OGStatusIconRestoreDelay];
            });
        }
    }
    return self;
}

- (id)itemOfType:(int)type
{
    Class items = NSClassFromString(@"UIStatusBarItem");
    SEL valid = NSSelectorFromString(@"typeIsValid:");
    SEL modern = NSSelectorFromString(@"itemWithType:idiom:");
    SEL plain = NSSelectorFromString(@"itemWithType:");
    if (![items respondsToSelector:valid] || !((BOOL (*)(id, SEL, int))objc_msgSend)(items, valid, type))
        return nil;
    if ([items respondsToSelector:modern])
        return ((id (*)(id, SEL, int, NSInteger))objc_msgSend)(items, modern, type, UI_USER_INTERFACE_IDIOM());
    return [items respondsToSelector:plain] ? ((id (*)(id, SEL, int))objc_msgSend)(items, plain, type) : nil;
}

- (int)findType
{
    Class server = NSClassFromString(@"UIStatusBarServer");
    if (OGPlatformMajorVersion() > 12 || ![server respondsToSelector:NSSelectorFromString(@"addStatusBarItem:")] || ![server respondsToSelector:NSSelectorFromString(@"removeStatusBarItem:")])
        return -1;
    SEL name = NSSelectorFromString(@"indicatorName");
    for (int type = 0; type < OGStatusIconTypeLimit; type++)
    {
        id item = [self itemOfType:type];
        NSString *title = [item respondsToSelector:name] ? ((id (*)(id, SEL))objc_msgSend)(item, name) : nil;
        if ([title isKindOfClass:[NSString class]] && [title caseInsensitiveCompare:@"VPN"] == NSOrderedSame)
            return type;
    }
    return -1;
}

- (void)publishMode:(OGStatusBarMode)mode
{
    if ([[NSDictionary dictionaryWithContentsOfFile:@OGStatusBarStartsPath][@OGStatusBarBlockedKey] boolValue])
        mode = OGStatusBarModeNone;
    if (_token == 0 && notify_register_check(OGStatusBarModeName, &_token) != NOTIFY_STATUS_OK)
    {
        _token = 0;
        return;
    }
    if (notify_set_state(_token, mode) != NOTIFY_STATUS_OK)
        NSLog(@"Status bar mode was not published");
    notify_post(OGStatusBarModeName);
}

- (void)setItemVisible:(BOOL)visible
{
    SEL selector = NSSelectorFromString(visible ? @"addStatusBarItem:" : @"removeStatusBarItem:");
    ((void (*)(id, SEL, int))objc_msgSend)(NSClassFromString(@"UIStatusBarServer"), selector, _type);
}

- (void)restoreItem
{
    if (!_visible)
        return;
    [self publishMode:_mode];
    [self setItemVisible:YES];
}

- (void)clearMode
{
    if (!_visible && _type >= 0)
        [self publishMode:OGStatusBarModeNone];
}

- (void)showMode:(OGStatusBarMode)mode visible:(BOOL)visible
{
    if (_type < 0 || (visible == _visible && (!visible || mode == _mode)))
        return;
    BOOL appears = visible && !_visible;
    _visible = visible;
    _mode = mode;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(clearMode) object:nil];
    if (!visible)
    {
        [self setItemVisible:NO];
        [self performSelector:@selector(clearMode) withObject:nil afterDelay:OGStatusIconClearDelay];
        return;
    }
    [self publishMode:mode];
    if (appears)
        [self setItemVisible:YES];
}

@end
