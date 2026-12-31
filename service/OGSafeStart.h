#import <Foundation/Foundation.h>

@interface OGSafeStart : NSObject

+ (void)noteStart;
+ (void)noteFinish;
+ (BOOL)active;
+ (BOOL)hopeless;
+ (void)leave;

@end
