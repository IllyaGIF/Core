#import "OGToast.h"
#import "OGSheet.h"
#import "OGStyle.h"

#import <QuartzCore/QuartzCore.h>

static const CGFloat OGToastInset = 12.0f;
static OGToast *OGToastCurrent = nil;

@interface OGToast ()
{
    UILabel *_label;
    BOOL _progress;
}

@end

@implementation OGToast

+ (void)presentText:(NSString *)text progress:(BOOL)progress
{
    if (text.length == 0)
        return;
    [OGToastCurrent hide];
    OGToast *toast = [[OGToast alloc] initWithText:text progress:progress];
    OGToastCurrent = toast;
    [toast show];
}

+ (void)showText:(NSString *)text
{
    [self presentText:text progress:NO];
}

+ (void)showProgress:(NSString *)text
{
    [self presentText:text progress:YES];
}

+ (void)hideProgress
{
    if (OGToastCurrent != nil && OGToastCurrent->_progress)
        [OGToastCurrent hide];
}

- (instancetype)initWithText:(NSString *)text progress:(BOOL)progress
{
    self = [super initWithFrame:CGRectZero];
    if (self != nil)
    {
        _progress = progress;
        self.backgroundColor = OGTextColor();
        self.layer.cornerRadius = 14.0f;
        _label = OGMakeLabel(OGMediumFont(14.0f), OGContrastColor(), NSTextAlignmentCenter);
        _label.numberOfLines = 0;
        _label.text = text;
        [self addSubview:_label];
        [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)]];
    }
    return self;
}

- (void)tapped
{
    if (!_progress)
        [self hide];
}

- (void)show
{
    UIView *host = [OGSheet hostView];
    CGFloat maximum = MIN(host.bounds.size.width - OGToastInset * 2.0f, 420.0f);
    CGFloat width = MIN(maximum, OGTextWidth(_label.text, _label.font) + 32.0f);
    CGFloat height = OGTextHeight(_label.text, _label.font, width - 32.0f) + 22.0f;
    self.frame = CGRectMake(floorf((host.bounds.size.width - width) / 2.0f), [OGSheet topInset] + 8.0f, width, height);
    self.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    _label.frame = CGRectMake(16.0f, 11.0f, width - 32.0f, height - 22.0f);
    [host addSubview:self];
    self.alpha = 0.0f;
    self.transform = CGAffineTransformMakeTranslation(0.0f, -height - 24.0f);
    [UIView animateWithDuration:0.28 delay:0.0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^
    {
        self.alpha = 1.0f;
        self.transform = CGAffineTransformIdentity;
    } completion:nil];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, _label.text);
    if (!_progress)
        [self performSelector:@selector(hide) withObject:nil afterDelay:MAX(2.2, MIN(7.0, _label.text.length * 0.07))];
}

- (void)hide
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if (OGToastCurrent == self)
        OGToastCurrent = nil;
    [UIView animateWithDuration:0.2 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState animations:^
    {
        self.alpha = 0.0f;
        self.transform = CGAffineTransformMakeTranslation(0.0f, -20.0f);
    } completion:^(__unused BOOL finished)
    {
        [self removeFromSuperview];
    }];
}

@end
