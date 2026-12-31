#import <Foundation/Foundation.h>

@interface OGFileImport : NSObject

+ (void)presentFiles;
+ (BOOL)openFile:(NSString *)path;
+ (void)presentBackupSaving;

@end
