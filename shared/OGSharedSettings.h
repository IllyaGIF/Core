#import <Foundation/Foundation.h>

@interface OGSharedSettings : NSObject

+ (NSDictionary *)snapshot;
+ (void)applySnapshot:(NSDictionary *)snapshot;

@end
