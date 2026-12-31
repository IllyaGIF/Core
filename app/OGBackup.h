#import <Foundation/Foundation.h>

@interface OGBackup : NSObject

+ (BOOL)isBackup:(NSData *)data;
+ (NSString *)saveWithPassword:(NSString *)password error:(NSError **)error;
+ (BOOL)restoreData:(NSData *)data password:(NSString *)password error:(NSError **)error;

@end
