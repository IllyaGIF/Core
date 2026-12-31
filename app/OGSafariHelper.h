#import <Foundation/Foundation.h>

@interface OGSafariHelper : NSObject

+ (BOOL)available;
+ (BOOL)installed;
+ (BOOL)enabled;
+ (BOOL)setEnabled:(BOOL)enabled error:(NSError **)error;

@end
