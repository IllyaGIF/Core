#import "OGModeSelector.h"
#import "OGStyle.h"

#import <QuartzCore/QuartzCore.h>

static const OGOnegramCoreMode OGModeOrder[] = {OGOnegramCoreModeBypass, OGOnegramCoreModeWARP, OGOnegramCoreModeVLESS, OGOnegramCoreModeTor};
static const NSInteger OGModeCount = sizeof(OGModeOrder) / sizeof(OGModeOrder[0]);
static const CGFloat OGModeInset = 3.0f;

@interface OGModeSelector ()
{
    UIView *_highlight;
    NSArray *_labels;
}

@end

@implementation OGModeSelector

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.backgroundColor = OGFillColor();
        self.layer.cornerRadius = 12.0f;
        _highlight = [[UIView alloc] initWithFrame:CGRectZero];
        _highlight.layer.cornerRadius = 9.0f;
        [self addSubview:_highlight];
        NSMutableArray *labels = [NSMutableArray array];
        for (NSInteger index = 0; index < OGModeCount; index++)
        {
            UILabel *label = OGMakeLabel(OGMediumFont(14.0f), OGTextColor(), NSTextAlignmentCenter);
            label.text = OGAppModeTitle(OGModeOrder[index]);
            label.adjustsFontSizeToFitWidth = YES;
            label.minimumFontSize = 10.0f;
            label.isAccessibilityElement = YES;
            [self addSubview:label];
            [labels addObject:label];
        }
        _labels = labels;
        [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)]];
    }
    return self;
}

- (NSInteger)indexOfMode
{
    for (NSInteger index = 0; index < OGModeCount; index++)
    {
        if (OGModeOrder[index] == _mode)
            return index;
    }
    return 0;
}

- (CGRect)frameAtIndex:(NSInteger)index
{
    CGFloat total = 0.0f, before = 0.0f, own = 0.0f;
    for (NSInteger current = 0; current < OGModeCount; current++)
    {
        UILabel *label = _labels[(NSUInteger)current];
        CGFloat textWidth = OGTextWidth(label.text, label.font);
        total += textWidth;
        if (current < index)
            before += textWidth;
        else if (current == index)
            own = textWidth;
    }
    CGFloat available = self.bounds.size.width - OGModeInset * 2.0f;
    CGFloat padding = (available - total) / OGModeCount;
    CGFloat left = floorf(before + padding * index), right = floorf(before + own + padding * (index + 1));
    return CGRectMake(OGModeInset + left, OGModeInset, right - left, self.bounds.size.height - OGModeInset * 2.0f);
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    for (NSInteger index = 0; index < OGModeCount; index++)
        ((UILabel *)_labels[(NSUInteger)index]).frame = [self frameAtIndex:index];
    _highlight.frame = [self frameAtIndex:[self indexOfMode]];
}

- (void)setMode:(OGOnegramCoreMode)mode active:(BOOL)active animated:(BOOL)animated
{
    _mode = mode;
    NSInteger selected = [self indexOfMode];
    void (^changes)(void) = ^
    {
        _highlight.backgroundColor = active ? OGAppModeColor(mode) : OGTextColor();
        _highlight.frame = [self frameAtIndex:selected];
    };
    if (animated)
        [UIView animateWithDuration:0.3 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:changes completion:nil];
    else
        changes();
    for (NSInteger index = 0; index < OGModeCount; index++)
    {
        UILabel *label = _labels[(NSUInteger)index];
        label.textColor = index == selected ? (active ? [UIColor whiteColor] : OGContrastColor()) : OGTextColor();
        label.accessibilityTraits = UIAccessibilityTraitButton | (index == selected ? UIAccessibilityTraitSelected : 0);
    }
}

- (OGOnegramCoreMode)modeBesideCurrent:(NSInteger)offset
{
    return OGModeOrder[([self indexOfMode] + offset + OGModeCount) % OGModeCount];
}

- (void)tapped:(UITapGestureRecognizer *)recognizer
{
    CGFloat x = [recognizer locationInView:self].x;
    for (NSInteger index = 0; index < OGModeCount; index++)
    {
        CGRect frame = [self frameAtIndex:index];
        if (x >= CGRectGetMinX(frame) && x < CGRectGetMaxX(frame) && _selected != nil)
            _selected(OGModeOrder[index]);
    }
}

@end
