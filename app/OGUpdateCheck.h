#import <Foundation/Foundation.h>

extern NSString *const OGUpdateDidChangeNotification;

@interface OGUpdateCheck : NSObject

+ (void)start;
+ (BOOL)enabled;
+ (void)setEnabled:(BOOL)enabled;
+ (NSString *)newVersion;
+ (NSString *)stateText;
+ (void)applicationDidOpen;
+ (void)applicationDidHide;
+ (void)check;
+ (void)present;

@end
