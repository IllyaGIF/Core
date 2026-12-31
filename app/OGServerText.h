#import <Foundation/Foundation.h>

@interface OGServerText : NSObject

+ (NSString *)textFromLine:(NSString *)line;
+ (NSString *)lineFromText:(NSString *)text;

@end
