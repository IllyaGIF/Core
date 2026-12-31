#import <Foundation/Foundation.h>

@interface OGHistory : NSObject

+ (OGHistory *)sharedHistory;
- (void)start;
- (void)finish;
- (NSArray *)entries;

@end
