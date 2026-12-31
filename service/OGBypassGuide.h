#import <Foundation/Foundation.h>
#import "OGBypass.h"

@interface OGBypassGuide : NSObject

+ (OGBypassGuide *)sharedGuide;
+ (NSArray *)usualOrder;
- (size_t)copyMethods:(OGBypassMethod *)methods forName:(NSString *)name;
- (void)method:(OGBypassMethod)method openedName:(NSString *)name;
- (void)method:(OGBypassMethod)method stalledOnName:(NSString *)name;
- (void)nameDidNotOpen:(NSString *)name;
- (void)setRanking:(NSArray *)ranking;
- (void)setVideoRanking:(NSArray *)ranking;
+ (BOOL)nameServesVideo:(NSString *)name;
- (int)hedgeMilliseconds;
- (BOOL)knowsNetwork;
- (NSString *)summary;
@property (atomic, copy) void (^needsCheck)(void);

@end
