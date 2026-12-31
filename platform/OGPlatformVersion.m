#import "OGPlatformVersion.h"

NSInteger OGPlatformMajorVersion(void)
{
    static NSInteger value = -1;
    if (value >= 0)
        return value;
    @synchronized([UIDevice class])
    {
        if (value < 0)
        {
            NSString *version = [[UIDevice currentDevice] systemVersion];
            NSRange range = [version rangeOfString:@"."];
            NSString *major = range.location == NSNotFound ? version : [version substringToIndex:range.location];
            value = [major integerValue];
            if (value < 0)
                value = 0;
        }
    }
    return value;
}
