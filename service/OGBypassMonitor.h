#import <Foundation/Foundation.h>

@interface OGBypassMonitor : NSObject

+ (OGBypassMonitor *)sharedMonitor;
- (void)start;

@end
