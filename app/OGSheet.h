#import <UIKit/UIKit.h>

@interface OGSheet : UIView

@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) void (^dismissed)(void);
@property (nonatomic, readonly) UIView *contentView;

+ (UIView *)hostView;
+ (CGFloat)topInset;
+ (CGFloat)bottomInset;
- (BOOL)keepsOpen;
- (void)present;
- (void)dismiss;
- (void)dismissWithCompletion:(void (^)(void))completion;
- (void)addHeaderButton:(UIButton *)button;
- (void)updateHeightAnimated:(BOOL)animated;
- (CGFloat)contentHeightForWidth:(CGFloat)width;
- (void)layoutContentInBounds:(CGRect)bounds;

@end
