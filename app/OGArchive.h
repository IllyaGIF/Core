#import <Foundation/Foundation.h>

@interface OGArchive : NSObject

+ (BOOL)isArchive:(NSData *)data;
+ (NSDictionary *)filesInArchive:(NSData *)data;

@end
