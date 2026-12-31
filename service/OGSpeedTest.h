#import <Foundation/Foundation.h>

@interface OGSpeedTest : NSObject

+ (double)measureDownload;
+ (double)currentAverage;

@end
