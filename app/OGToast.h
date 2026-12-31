#import <UIKit/UIKit.h>

@interface OGToast : UIView

+ (void)showText:(NSString *)text;
+ (void)showProgress:(NSString *)text;
+ (void)hideProgress;

@end
