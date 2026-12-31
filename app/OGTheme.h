#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, OGThemeChoice) {
    OGThemeChoiceSystem,
    OGThemeChoiceLight,
    OGThemeChoiceDark
};

@interface OGTheme : NSObject

+ (BOOL)dark;
+ (BOOL)followsSystem;
+ (OGThemeChoice)choice;
+ (void)setChoice:(OGThemeChoice)choice;
+ (UIStatusBarStyle)statusBarStyle;
+ (void)prepareWindow:(UIWindow *)window;
+ (void)systemDidChange;

@end
