#import "OGLiveIcon.h"
#import "OGMark.h"

#import "../shared/OGNetworkRules.h"
#import "OGCoreSupport.h"
#import "OGPlatformVersion.h"

#import <dlfcn.h>
#import <libkern/OSAtomic.h>
#import <mach/mach.h>
#import <objc/message.h>
#import <unistd.h>

typedef mach_port_t (*OGSpringBoardPortFunction)(void);
typedef kern_return_t (*OGSpringBoardReloadFunction)(mach_port_t port, const char *identifier);

static const NSUInteger OGLiveIconSteps = 5;
static const useconds_t OGLiveIconStepDelay = 70000;
static const useconds_t OGLiveIconSettleDelay = 700000;
static const useconds_t OGLiveIconForgetDelay = 300000;
static const useconds_t OGLiveIconRepeatDelay = 2000000;
static const int64_t OGLiveIconAnswerLimit = 5;
static NSString *const OGLiveIconDirectory = @"LiveIcon";
static NSString *const OGLiveIconShownKey = @"OGLiveIconShownStatus";
static const char *OGSpringBoardServicesPath = "/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices";

@interface OGLiveIcon ()
{
    dispatch_queue_t _queue;
    NSString *_directory;
    OGSpringBoardPortFunction _springBoardPort;
    OGSpringBoardReloadFunction _reloadIcon;
    OGAppStatus _shownStatus;
    BOOL _knowsShownStatus;
    volatile int32_t _latestRequest;
}

@end

@implementation OGLiveIcon

+ (OGLiveIcon *)sharedIcon
{
    static OGLiveIcon *icon = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        icon = [[OGLiveIcon alloc] init];
    });
    return icon;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.icon", NULL);
        _directory = [[OGCoreResourceBundle() bundlePath] stringByAppendingPathComponent:OGLiveIconDirectory];
        void *services = dlopen(OGSpringBoardServicesPath, RTLD_LAZY);
        if (services != NULL)
        {
            _springBoardPort = (OGSpringBoardPortFunction)dlsym(services, "SBSSpringBoardServerPort");
            _reloadIcon = (OGSpringBoardReloadFunction)dlsym(services, "SBReloadIconForIdentifier");
            if (_reloadIcon == NULL)
                _reloadIcon = (OGSpringBoardReloadFunction)dlsym(services, "SBReloadIconForDisplayIdentifier");
        }
    }
    return self;
}

typedef struct {
    __unsafe_unretained NSString *name;
    OGMarkIconLayout layout;
} OGLiveIconFile;

static const OGLiveIconFile OGLiveIconPhoneFiles[] = {
    {@"Icon.png", {59.0f, 60.0f, 1.0f, 0.0f, 57.0f, 1.0f}},
    {@"Icon@2x.png", {118.0f, 120.0f, 2.0f, 1.0f, 114.0f, 2.0f}},
    {@"Icon-60@2x.png", {120.0f, 120.0f, 0.0f, 0.0f, 120.0f, 0.0f}},
    {@"Icon-60@3x.png", {180.0f, 180.0f, 0.0f, 0.0f, 180.0f, 0.0f}}
};

static const OGLiveIconFile OGLiveIconPadFiles[] = {
    {@"Icon-72.png", {74.0f, 76.0f, 1.0f, 1.0f, 72.0f, 1.0f}},
    {@"Icon-72@2x.png", {148.0f, 152.0f, 2.0f, 2.0f, 144.0f, 2.0f}},
    {@"Icon-76.png", {76.0f, 76.0f, 0.0f, 0.0f, 76.0f, 0.0f}},
    {@"Icon-76@2x.png", {152.0f, 152.0f, 0.0f, 0.0f, 152.0f, 0.0f}},
    {@"Icon-83.5@2x.png", {167.0f, 167.0f, 0.0f, 0.0f, 167.0f, 0.0f}}
};

- (const OGLiveIconFile *)files:(NSUInteger *)count
{
    BOOL pad = UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad;
    *count = pad ? sizeof(OGLiveIconPadFiles) / sizeof(OGLiveIconPadFiles[0]) : sizeof(OGLiveIconPhoneFiles) / sizeof(OGLiveIconPhoneFiles[0]);
    return pad ? OGLiveIconPadFiles : OGLiveIconPhoneFiles;
}

- (BOOL)switchesPreparedIcons
{
    return OGPlatformMajorVersion() >= 11;
}

- (BOOL)keepsPlainIcon
{
    return ![OGNetworkRules changesHomeIcon];
}

- (BOOL)redrawsOnce
{
    return OGPlatformMajorVersion() >= 7;
}

- (NSString *)stampOfFile:(NSString *)path
{
    NSDate *date = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileModificationDate];
    return date == nil ? nil : [NSString stringWithFormat:@"%.0f", [date timeIntervalSince1970]];
}

- (NSString *)signatureForStatus:(OGAppStatus)status
{
    return [NSString stringWithFormat:@"%@-%d-%d", [OGCoreResourceBundle() objectForInfoDictionaryKey:@"CFBundleVersion"], (int)status.mode, (int)status.state];
}

- (NSString *)homeScreenIconName
{
    CGFloat scale = [UIScreen mainScreen].scale;
    BOOL modern = OGPlatformMajorVersion() >= 7;
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad)
        return modern ? (scale > 1.5f ? @"Icon-76@2x.png" : @"Icon-76.png") : (scale > 1.5f ? @"Icon-72@2x.png" : @"Icon-72.png");
    if (modern)
        return scale > 2.5f ? @"Icon-60@3x.png" : @"Icon-60@2x.png";
    return scale > 1.5f ? @"Icon@2x.png" : @"Icon.png";
}

- (BOOL)writeFile:(OGLiveIconFile)file colors:(OGMarkColors)colors error:(NSError **)error
{
    NSData *data = UIImagePNGRepresentation(OGMarkIconImage(colors, file.layout));
    return [data writeToFile:[_directory stringByAppendingPathComponent:file.name] options:NSDataWritingAtomic error:error];
}

- (BOOL)writeFileNamed:(NSString *)name colors:(OGMarkColors)colors error:(NSError **)error
{
    NSUInteger count = 0;
    const OGLiveIconFile *files = [self files:&count];
    for (NSUInteger index = 0; index < count; index++)
    {
        if ([files[index].name isEqualToString:name])
            return [self writeFile:files[index] colors:colors error:error];
    }
    return NO;
}

- (BOOL)writeFilesWithColors:(OGMarkColors)colors error:(NSError **)error
{
    if (![[NSFileManager defaultManager] createDirectoryAtPath:_directory withIntermediateDirectories:YES attributes:nil error:error])
        return NO;
    NSUInteger count = 0;
    const OGLiveIconFile *files = [self files:&count];
    for (NSUInteger index = 0; index < count; index++)
    {
        if (![self writeFile:files[index] colors:colors error:error])
            return NO;
    }
    return YES;
}

- (void)refreshHomeScreen
{
    NSString *identifier = [OGCoreResourceBundle() bundleIdentifier];
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    SEL sharedSelector = NSSelectorFromString(@"defaultWorkspace");
    SEL invalidateSelector = NSSelectorFromString(@"invalidateIconCache:");
    if ([workspaceClass respondsToSelector:sharedSelector])
    {
        id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, sharedSelector);
        if ([workspace respondsToSelector:invalidateSelector])
        {
            ((void (*)(id, SEL, id))objc_msgSend)(workspace, invalidateSelector, identifier);
            if ([self redrawsOnce])
                usleep(OGLiveIconForgetDelay);
        }
    }
    [self reloadIcon];
}

- (void)reloadIcon
{
    if (_springBoardPort != NULL && _reloadIcon != NULL)
        _reloadIcon(_springBoardPort(), [[OGCoreResourceBundle() bundleIdentifier] UTF8String]);
}

- (void)flowToStatus:(OGAppStatus)status request:(int32_t)request
{
    OGMarkColors from = OGMarkColorsForStatus(_shownStatus);
    OGMarkColors to = OGMarkColorsForStatus(status);
    for (NSUInteger step = 1; step < OGLiveIconSteps && request == _latestRequest; step++)
    {
        @autoreleasepool
        {
            NSError *error = nil;
            if (![self writeFileNamed:[self homeScreenIconName] colors:OGMarkColorsBlend(from, to, (CGFloat)step / OGLiveIconSteps) error:&error])
            {
                NSLog(@"Live icon step was not saved: %@", error);
                return;
            }
            [self refreshHomeScreen];
            usleep(OGLiveIconStepDelay);
        }
    }
}

- (void)restorePlainIcon
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *signature = [NSString stringWithFormat:@"%@-plain", [OGCoreResourceBundle() objectForInfoDictionaryKey:@"CFBundleVersion"]];
    NSArray *drawn = [manager contentsOfDirectoryAtPath:_directory error:NULL];
    if (drawn.count == 0 && [[defaults stringForKey:OGLiveIconShownKey] isEqualToString:signature])
        return;
    for (NSString *name in drawn)
    {
        NSError *error = nil;
        if (![manager removeItemAtPath:[_directory stringByAppendingPathComponent:name] error:&error])
            NSLog(@"Drawn icon was not removed: %@", error);
    }
    [self refreshHomeScreen];
    usleep(OGLiveIconRepeatDelay);
    [self reloadIcon];
    [defaults setObject:signature forKey:OGLiveIconShownKey];
    [defaults synchronize];
}

- (void)choosePreparedIcon:(NSString *)name
{
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    SEL findSelector = NSSelectorFromString(@"applicationProxyForIdentifier:");
    SEL currentSelector = NSSelectorFromString(@"alternateIconName");
    SEL chooseSelector = NSSelectorFromString(@"setAlternateIconName:withResult:");
    id proxy = [proxyClass respondsToSelector:findSelector] ? ((id (*)(id, SEL, id))objc_msgSend)(proxyClass, findSelector, [OGCoreResourceBundle() bundleIdentifier]) : nil;
    if (![proxy respondsToSelector:currentSelector] || ![proxy respondsToSelector:chooseSelector])
    {
        OGCoreNote(@"[icon] this system does not switch icons");
        return;
    }
    NSString *current = ((id (*)(id, SEL))objc_msgSend)(proxy, currentSelector);
    if (current == name || [current isEqualToString:name])
        return;
    dispatch_semaphore_t answered = dispatch_semaphore_create(0);
    ((void (*)(id, SEL, id, id))objc_msgSend)(proxy, chooseSelector, name, ^(BOOL changed, NSError *error)
    {
        OGCoreNote(@"[icon] %@: %@", name ?: @"plain", changed ? @"shown" : [NSString stringWithFormat:@"refused, %@ %ld", error.domain, (long)error.code]);
        dispatch_semaphore_signal(answered);
    });
    if (dispatch_semaphore_wait(answered, dispatch_time(DISPATCH_TIME_NOW, OGLiveIconAnswerLimit * (int64_t)NSEC_PER_SEC)) != 0)
        OGCoreNote(@"[icon] %@: no answer from the system", name ?: @"plain");
}

- (void)applyStatus:(OGAppStatus)status flowing:(BOOL)flowing request:(int32_t)request
{
    if ([self switchesPreparedIcons])
    {
        if (flowing)
            usleep(OGLiveIconSettleDelay);
        if (request == _latestRequest)
            [self choosePreparedIcon:[self keepsPlainIcon] ? nil : OGAppStatusIconName(status)];
        return;
    }
    if ([self keepsPlainIcon])
    {
        [self restorePlainIcon];
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *signature = [self signatureForStatus:status];
    NSString *shownImage = [_directory stringByAppendingPathComponent:[self homeScreenIconName]];
    NSString *stamp = [self stampOfFile:shownImage];
    if (stamp != nil && [[defaults stringForKey:OGLiveIconShownKey] isEqualToString:[NSString stringWithFormat:@"%@-%@", signature, stamp]])
        return;
    if ([self redrawsOnce] && flowing)
    {
        usleep(OGLiveIconSettleDelay);
        if (request != _latestRequest)
            return;
    }
    else if (flowing && _knowsShownStatus)
        [self flowToStatus:status request:request];
    NSError *error = nil;
    if (![self writeFilesWithColors:OGMarkColorsForStatus(status) error:&error])
    {
        NSLog(@"Live icon was not saved: %@", error);
        return;
    }
    [self refreshHomeScreen];
    _shownStatus = status;
    _knowsShownStatus = YES;
    [defaults setObject:[NSString stringWithFormat:@"%@-%@", signature, [self stampOfFile:shownImage]] forKey:OGLiveIconShownKey];
    [defaults synchronize];
    if (!flowing || ![self redrawsOnce])
        return;
    usleep(OGLiveIconRepeatDelay);
    if (request == _latestRequest)
        [self reloadIcon];
}

- (void)showStatus:(OGAppStatus)status
{
    int32_t request = OSAtomicIncrement32(&_latestRequest);
    dispatch_async(_queue, ^
    {
        [self applyStatus:status flowing:YES request:request];
    });
}

@end
