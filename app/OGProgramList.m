#import "OGProgramList.h"

#import <dlfcn.h>

typedef CFArrayRef (*OGCopyIdentifiersFunction)(bool onlyActive, bool debuggable);
typedef CFStringRef (*OGCopyNameFunction)(CFStringRef identifier);
typedef CFDataRef (*OGCopyIconFunction)(CFStringRef identifier);

static const CGFloat OGProgramIconSide = 24.0f;
static const char *OGProgramServicesPath = "/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices";

@implementation OGProgram

@end

@implementation OGProgramList

+ (UIImage *)iconFromData:(NSData *)data scale:(CGFloat)scale
{
    UIImage *image = data == nil ? nil : [UIImage imageWithData:data];
    if (image == nil)
        return nil;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(OGProgramIconSide, OGProgramIconSide), NO, scale);
    [image drawInRect:CGRectMake(0.0f, 0.0f, OGProgramIconSide, OGProgramIconSide)];
    UIImage *icon = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return icon;
}

+ (NSArray *)programsWithScale:(CGFloat)scale
{
    void *services = dlopen(OGProgramServicesPath, RTLD_LAZY);
    OGCopyIdentifiersFunction copyIdentifiers = services == NULL ? NULL : (OGCopyIdentifiersFunction)dlsym(services, "SBSCopyApplicationDisplayIdentifiers");
    OGCopyNameFunction copyName = services == NULL ? NULL : (OGCopyNameFunction)dlsym(services, "SBSCopyLocalizedApplicationNameForDisplayIdentifier");
    OGCopyIconFunction copyIcon = services == NULL ? NULL : (OGCopyIconFunction)dlsym(services, "SBSCopyIconImagePNGDataForDisplayIdentifier");
    if (copyIdentifiers == NULL || copyName == NULL)
        return @[];
    NSMutableArray *programs = [NSMutableArray array];
    NSString *own = [[NSBundle mainBundle] bundleIdentifier];
    for (NSString *identifier in (__bridge_transfer NSArray *)copyIdentifiers(false, false))
    {
        @autoreleasepool
        {
            NSString *title = (__bridge_transfer NSString *)copyName((__bridge CFStringRef)identifier);
            if (title.length == 0 || [identifier isEqualToString:own])
                continue;
            OGProgram *program = [[OGProgram alloc] init];
            program.identifier = identifier;
            program.title = title;
            program.icon = copyIcon == NULL ? nil : [self iconFromData:(__bridge_transfer NSData *)copyIcon((__bridge CFStringRef)identifier) scale:scale];
            [programs addObject:program];
        }
    }
    [programs sortUsingComparator:^NSComparisonResult(OGProgram *first, OGProgram *second)
    {
        return [first.title localizedCaseInsensitiveCompare:second.title];
    }];
    return programs;
}

+ (void)loadIndex:(void (^)(NSDictionary *programs))completion
{
    [self load:^(NSArray *programs)
    {
        NSMutableDictionary *index = [NSMutableDictionary dictionaryWithCapacity:programs.count];
        for (OGProgram *program in programs)
            index[program.identifier] = program;
        completion(index);
    }];
}

+ (void)load:(void (^)(NSArray *programs))completion
{
    CGFloat scale = [UIScreen mainScreen].scale;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSArray *programs = [self programsWithScale:scale];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(programs); });
    });
}

@end
