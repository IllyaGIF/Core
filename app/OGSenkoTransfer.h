#import <Foundation/Foundation.h>

@interface OGSenkoTransfer : NSObject

+ (BOOL)available;
+ (void)offerIfNeeded;
+ (void)begin;

@end
