#import "OGMarkView.h"
#import "OGMark.h"
#import "OGStyle.h"

#import <QuartzCore/QuartzCore.h>

static NSString *const OGMarkBreathKey = @"breath";
static const NSTimeInterval OGMarkFlowDuration = 0.55;
static const NSTimeInterval OGMarkBreathDuration = 1.3;

@interface OGMarkView ()
{
    CAShapeLayer *_coreLayer;
    NSMutableArray *_rayLayers;
    NSMutableArray *_elements;
    OGAppStatus _status;
}

@end

@implementation OGMarkView

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.backgroundColor = [UIColor clearColor];
        _rayLayers = [[NSMutableArray alloc] init];
        for (NSUInteger index = 0; index < OGMarkRayCount; index++)
            [_rayLayers addObject:[self addShapeLayer]];
        _coreLayer = [self addShapeLayer];
        [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)]];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateBreath) name:UIApplicationWillEnterForegroundNotification object:nil];
        [self setStatus:_status animated:NO];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (CAShapeLayer *)addShapeLayer
{
    CAShapeLayer *layer = [CAShapeLayer layer];
    layer.contentsScale = [UIScreen mainScreen].scale;
    [self.layer addSublayer:layer];
    return layer;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger index = 0; index < OGMarkRayCount; index++)
    {
        CAShapeLayer *layer = _rayLayers[index];
        CGPathRef path = OGMarkCreateRayPath(OGMarkRays[index], side);
        layer.frame = self.bounds;
        layer.path = path;
        CGPathRelease(path);
    }
    CGPathRef core = OGMarkCreateCorePath(side);
    _coreLayer.frame = self.bounds;
    _coreLayer.path = core;
    CGPathRelease(core);
    [CATransaction commit];
    _elements = nil;
}

- (void)setStatus:(OGAppStatus)status animated:(BOOL)animated
{
    _status = status;
    [CATransaction begin];
    [CATransaction setDisableActions:!animated];
    [CATransaction setAnimationDuration:OGMarkFlowDuration];
    for (NSUInteger index = 0; index < OGMarkRayCount; index++)
    {
        OGOnegramCoreMode mode = OGMarkRays[index].mode;
        ((CAShapeLayer *)_rayLayers[index]).fillColor = (mode == status.mode ? OGAppModeColor(mode) : OGTextColor()).CGColor;
    }
    _coreLayer.fillColor = (status.state == OGOnegramCoreStateDisabled ? OGTextColor() : OGAppStateColor(status.state)).CGColor;
    [CATransaction commit];
    [self updateBreath];
    _elements = nil;
}

- (void)updateBreath
{
    if (_status.state != OGOnegramCoreStateConnecting)
    {
        [_coreLayer removeAnimationForKey:OGMarkBreathKey];
        return;
    }
    if ([_coreLayer animationForKey:OGMarkBreathKey] != nil)
        return;
    UIColor *color = OGAppStateColor(OGOnegramCoreStateConnecting);
    CABasicAnimation *breath = [CABasicAnimation animationWithKeyPath:@"fillColor"];
    breath.fromValue = (__bridge id)color.CGColor;
    breath.toValue = (__bridge id)[color colorWithAlphaComponent:0.35f].CGColor;
    breath.beginTime = [_coreLayer convertTime:CACurrentMediaTime() fromLayer:nil] + OGMarkFlowDuration;
    breath.duration = OGMarkBreathDuration;
    breath.autoreverses = YES;
    breath.repeatCount = HUGE_VALF;
    breath.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_coreLayer addAnimation:breath forKey:OGMarkBreathKey];
}

- (void)didMoveToWindow
{
    [super didMoveToWindow];
    [self updateBreath];
}

- (void)tapped:(UITapGestureRecognizer *)recognizer
{
    CGPoint point = [recognizer locationInView:self];
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    CGFloat horizontal = point.x - CGRectGetMidX(self.bounds);
    CGFloat vertical = point.y - CGRectGetMidY(self.bounds);
    if (horizontal * horizontal + vertical * vertical <= side * side * 0.026f)
    {
        if (_corePressed != nil)
            _corePressed();
        return;
    }
    for (NSUInteger index = 0; index < OGMarkRayCount; index++)
    {
        OGMarkRay ray = OGMarkRays[index];
        if (ray.horizontal * horizontal > 0.0f && ray.vertical * vertical > 0.0f && _modePressed != nil)
            _modePressed(ray.mode);
    }
}

- (NSArray *)accessibleElements
{
    if (_elements != nil)
        return _elements;
    _elements = [[NSMutableArray alloc] init];
    UIAccessibilityElement *core = [[UIAccessibilityElement alloc] initWithAccessibilityContainer:self];
    core.accessibilityLabel = @"Core";
    core.accessibilityValue = OGAppStateTitle(_status.state);
    core.accessibilityTraits = UIAccessibilityTraitButton;
    core.accessibilityFrame = [self screenRectForPath:_coreLayer.path];
    [_elements addObject:core];
    for (NSUInteger index = 0; index < OGMarkRayCount; index++)
    {
        OGOnegramCoreMode mode = OGMarkRays[index].mode;
        UIAccessibilityElement *element = [[UIAccessibilityElement alloc] initWithAccessibilityContainer:self];
        element.accessibilityLabel = OGAppModeTitle(mode);
        element.accessibilityTraits = UIAccessibilityTraitButton | (mode == _status.mode ? UIAccessibilityTraitSelected : 0);
        element.accessibilityFrame = [self screenRectForPath:((CAShapeLayer *)_rayLayers[index]).path];
        [_elements addObject:element];
    }
    return _elements;
}

- (CGRect)screenRectForPath:(CGPathRef)path
{
    CGRect rect = path == NULL ? CGRectZero : CGPathGetBoundingBox(path);
    return self.window == nil ? rect : [self.window convertRect:[self convertRect:rect toView:nil] toWindow:nil];
}

- (BOOL)isAccessibilityElement
{
    return NO;
}

- (NSInteger)accessibilityElementCount
{
    return (NSInteger)[self accessibleElements].count;
}

- (id)accessibilityElementAtIndex:(NSInteger)index
{
    return [self accessibleElements][(NSUInteger)index];
}

- (NSInteger)indexOfAccessibilityElement:(id)element
{
    NSUInteger index = [[self accessibleElements] indexOfObject:element];
    return index == NSNotFound ? NSNotFound : (NSInteger)index;
}

@end
