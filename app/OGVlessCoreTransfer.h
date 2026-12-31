#import <Foundation/Foundation.h>

@interface OGVlessCoreTransfer : NSObject

+ (BOOL)available;
+ (void)offerIfNeeded;
+ (void)begin;

@end
