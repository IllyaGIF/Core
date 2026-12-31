#import "OGSafeStart.h"

#import "../shared/OGServiceChannel.h"

static const NSTimeInterval OGSafeStartWindow = 300.0;
static const NSUInteger OGSafeStartLimit = 4;
static const NSUInteger OGSafeStartHopelessLimit = 8;

static BOOL OGSafeStartActive = NO;
static BOOL OGSafeStartHopeless = NO;

@implementation OGSafeStart

+ (NSString *)filePath
{
    return [[OGServiceSocketPath() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"starts.plist"];
}

+ (void)noteStart
{
    NSDate *now = [NSDate date];
    NSMutableArray *starts = [NSMutableArray array];
    for (id start in [NSArray arrayWithContentsOfFile:[self filePath]])
    {
        NSTimeInterval age = [start isKindOfClass:[NSDate class]] ? [now timeIntervalSinceDate:start] : -1.0;
        if (age >= 0.0 && age < OGSafeStartWindow)
            [starts addObject:start];
    }
    [starts addObject:now];
    OGSafeStartActive = starts.count >= OGSafeStartLimit;
    OGSafeStartHopeless = starts.count >= OGSafeStartHopelessLimit;
    if (OGSafeStartActive)
        NSLog(@"Service started %lu times in a row, rules are off", (unsigned long)starts.count);
    if (![starts writeToFile:[self filePath] atomically:YES])
        NSLog(@"Service start was not noted");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(OGSafeStartWindow * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self noteFinish]; });
}

+ (void)noteFinish
{
    [[NSFileManager defaultManager] removeItemAtPath:[self filePath] error:NULL];
}

+ (BOOL)active
{
    return OGSafeStartActive;
}

+ (BOOL)hopeless
{
    return OGSafeStartHopeless;
}

+ (void)leave
{
    OGSafeStartActive = NO;
    OGSafeStartHopeless = NO;
    [self noteFinish];
}

@end
