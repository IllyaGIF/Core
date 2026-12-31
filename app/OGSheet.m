#import "OGSheet.h"
#import "OGStyle.h"
#import "OGTheme.h"

#import "OGPlatformVersion.h"

#import <QuartzCore/QuartzCore.h>

static const CGFloat OGSheetHeaderHeight = 56.0f;
static const CGFloat OGSheetCorner = 18.0f;
static const CGFloat OGSheetMaximumWidth = 480.0f;
static const NSTimeInterval OGSheetDuration = 0.3;

@interface OGSheet ()
{
    UIView *_shade;
    UIView *_card;
    UIView *_grabber;
    UILabel *_titleLabel;
    UIButton *_closeButton;
    UIButton *_headerButton;
    CGFloat _keyboardHeight;
    BOOL _shown;
    BOOL _dismissing;
}

@end

@implementation OGSheet

+ (UIView *)hostView
{
    return [UIApplication sharedApplication].delegate.window.rootViewController.view;
}

+ (UIEdgeInsets)safeInsets
{
    UIWindow *window = [UIApplication sharedApplication].delegate.window;
    if (![window respondsToSelector:NSSelectorFromString(@"safeAreaInsets")])
        return UIEdgeInsetsZero;
    return [[window valueForKey:@"safeAreaInsets"] UIEdgeInsetsValue];
}

+ (CGFloat)topInset
{
    if (OGPlatformMajorVersion() >= 11)
        return MAX(20.0f, [self safeInsets].top);
    UIView *host = [self hostView];
    if (host.window == nil)
        return 0.0f;
    CGRect covered = CGRectIntersection([UIApplication sharedApplication].statusBarFrame, [host convertRect:host.bounds toView:nil]);
    return CGRectIsEmpty(covered) ? 0.0f : MIN(covered.size.width, covered.size.height);
}

+ (CGFloat)bottomInset
{
    return [self safeInsets].bottom;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _shade = [[UIView alloc] initWithFrame:CGRectZero];
        _shade.backgroundColor = [UIColor blackColor];
        _shade.alpha = 0.0f;
        [_shade addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(shadePressed)]];
        [self addSubview:_shade];

        _card = [[UIView alloc] initWithFrame:CGRectZero];
        _card.backgroundColor = OGCardColor();
        _card.layer.cornerRadius = OGSheetCorner;
        _card.clipsToBounds = YES;
        [self addSubview:_card];

        _contentView = [[UIView alloc] initWithFrame:CGRectZero];
        [_card addSubview:_contentView];

        UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 0.0f, OGSheetHeaderHeight)];
        header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [header addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)]];
        [_card addSubview:header];

        _grabber = [[UIView alloc] initWithFrame:CGRectZero];
        _grabber.backgroundColor = OGPressedColor();
        _grabber.layer.cornerRadius = 2.0f;
        _grabber.userInteractionEnabled = NO;
        [_card addSubview:_grabber];

        _titleLabel = OGMakeLabel(OGMediumFont(17.0f), OGTextColor(), NSTextAlignmentLeft);
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumFontSize = 13.0f;
        [_card addSubview:_titleLabel];

        _closeButton = OGMakeIconButton(OGIconClose, NSLocalizedString(@"Common.Close", nil), self, @selector(dismiss));
        [_card addSubview:_closeButton];

        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillShowNotification object:nil];
        [center addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillHideNotification object:nil];
        [center addObserver:self selector:@selector(keyboardWillChange:) name:@"UIKeyboardWillChangeFrameNotification" object:nil];
        if ([self respondsToSelector:@selector(setAccessibilityViewIsModal:)])
            self.accessibilityViewIsModal = YES;
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)setTitle:(NSString *)title
{
    _title = [title copy];
    _titleLabel.text = title;
}

- (void)addHeaderButton:(UIButton *)button
{
    [_headerButton removeFromSuperview];
    _headerButton = button;
    if (button != nil)
        [_card addSubview:button];
    [self setNeedsLayout];
}

- (CGFloat)contentHeightForWidth:(CGFloat)__unused width
{
    return 0.0f;
}

- (void)layoutContentInBounds:(CGRect)__unused bounds
{
}

- (CGFloat)cardBottomInset
{
    return _keyboardHeight > 0.0f ? 0.0f : [OGSheet bottomInset];
}

- (CGRect)cardFrame
{
    CGSize size = self.bounds.size;
    CGFloat width = MIN(size.width, OGSheetMaximumWidth);
    CGFloat available = size.height - [OGSheet topInset] - 24.0f - _keyboardHeight;
    CGFloat height = MIN(available, OGSheetHeaderHeight + [self contentHeightForWidth:width] + [self cardBottomInset]);
    CGFloat y = size.height - _keyboardHeight - height;
    return CGRectMake(floorf((size.width - width) / 2.0f), y, width, height + OGSheetCorner);
}

- (void)layoutCard
{
    CGRect frame = [self cardFrame];
    _card.frame = frame;
    CGFloat width = frame.size.width;
    CGFloat trailing = 6.0f + 44.0f;
    _grabber.frame = CGRectMake(floorf((width - 36.0f) / 2.0f), 7.0f, 36.0f, 4.0f);
    _closeButton.frame = CGRectMake(width - trailing, 9.0f, 44.0f, 44.0f);
    if (_headerButton != nil)
    {
        _headerButton.frame = CGRectMake(width - trailing - 44.0f, 9.0f, 44.0f, 44.0f);
        trailing += 44.0f;
    }
    _titleLabel.frame = CGRectMake(20.0f, 20.0f, width - 20.0f - trailing - 4.0f, 22.0f);
    _contentView.frame = CGRectMake(0.0f, OGSheetHeaderHeight, width, frame.size.height - OGSheetHeaderHeight - OGSheetCorner - [self cardBottomInset]);
    [self layoutContentInBounds:_contentView.bounds];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    _shade.frame = self.bounds;
    if (!_dismissing && CGAffineTransformIsIdentity(_card.transform))
        [self layoutCard];
}

- (void)updateHeightAnimated:(BOOL)animated
{
    if (!_shown || _dismissing)
        return;
    if (animated)
        [UIView animateWithDuration:0.22 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{ [self layoutCard]; } completion:nil];
    else
        [self layoutCard];
}

- (void)keyboardWillChange:(NSNotification *)notification
{
    CGRect frame = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect local = [self convertRect:frame fromView:nil];
    BOOL hiding = [notification.name isEqualToString:UIKeyboardWillHideNotification];
    BOOL docked = !CGRectIsEmpty(frame) && CGRectGetMaxY(local) >= self.bounds.size.height - 1.0f;
    _keyboardHeight = hiding || !docked ? 0.0f : MAX(0.0f, self.bounds.size.height - local.origin.y);
    if (!_shown || _dismissing)
        return;
    [UIView animateWithDuration:[notification.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue] delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ [self layoutCard]; } completion:nil];
}

- (void)present
{
    UIView *host = [OGSheet hostView];
    [host endEditing:YES];
    self.frame = host.bounds;
    [host addSubview:self];
    _shade.frame = self.bounds;
    [self layoutCard];
    _shown = YES;
    _card.transform = CGAffineTransformMakeTranslation(0.0f, _card.bounds.size.height);
    [UIView animateWithDuration:OGSheetDuration delay:0.0 options:UIViewAnimationOptionCurveEaseOut animations:^
    {
        _shade.alpha = 0.4f;
        _card.transform = CGAffineTransformIdentity;
    } completion:^(__unused BOOL finished)
    {
        UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _titleLabel);
    }];
}

- (BOOL)keepsOpen
{
    return NO;
}

- (void)shadePressed
{
    if ([self keepsOpen])
        [self endEditing:YES];
    else
        [self dismiss];
}

- (void)dismiss
{
    [self dismissWithCompletion:nil];
}

- (void)dismissWithCompletion:(void (^)(void))completion
{
    if (_dismissing)
        return;
    _dismissing = YES;
    [self endEditing:YES];
    [UIView animateWithDuration:0.24 delay:0.0 options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState animations:^
    {
        _shade.alpha = 0.0f;
        _card.transform = CGAffineTransformMakeTranslation(0.0f, _card.bounds.size.height);
    } completion:^(__unused BOOL finished)
    {
        [self removeFromSuperview];
        if (_dismissed != nil)
            _dismissed();
        if (completion != nil)
            completion();
        [OGTheme systemDidChange];
    }];
}

- (void)dragged:(UIPanGestureRecognizer *)recognizer
{
    CGFloat offset = MAX(0.0f, [recognizer translationInView:self].y);
    CGFloat height = MAX(1.0f, _card.bounds.size.height);
    switch (recognizer.state)
    {
        case UIGestureRecognizerStateChanged:
            _card.transform = CGAffineTransformMakeTranslation(0.0f, offset);
            _shade.alpha = 0.4f * (1.0f - offset / height);
            break;
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        {
            if (![self keepsOpen] && (offset > height * 0.3f || [recognizer velocityInView:self].y > 700.0f))
            {
                [self dismiss];
                break;
            }
            [UIView animateWithDuration:0.2 animations:^
            {
                _card.transform = CGAffineTransformIdentity;
                _shade.alpha = 0.4f;
            }];
            break;
        }
        default:
            break;
    }
}

@end
