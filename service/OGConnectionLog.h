#import <Foundation/Foundation.h>

@interface OGConnectionLog : NSObject

+ (OGConnectionLog *)sharedLog;
- (void)start;
- (void)finish;
- (NSArray *)connections;
- (NSDictionary *)usage;
- (void)clearUsage;

@end
