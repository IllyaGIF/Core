#import "OGMark.h"

const OGMarkRay OGMarkRays[OGMarkRayCount] = {
    {OGOnegramCoreModeBypass, -1.0f, -1.0f},
    {OGOnegramCoreModeTor, 1.0f, -1.0f},
    {OGOnegramCoreModeWARP, 1.0f, 1.0f},
    {OGOnegramCoreModeVLESS, -1.0f, 1.0f}
};

static const CGFloat OGMarkCanvas = 1024.0f;
static const CGFloat OGMarkRayInner = 236.0f;
static const CGFloat OGMarkRayOuter = 424.0f;
static const CGFloat OGMarkRayRadius = 68.0f;
static const CGFloat OGMarkCoreHalf = 110.0f;
static const CGFloat OGMarkCoreRadius = 52.0f;

static CGAffineTransform OGMarkTransform(CGFloat angle, CGFloat side)
{
    CGFloat scale = side / OGMarkCanvas;
    CGAffineTransform transform = CGAffineTransformMakeTranslation(side / 2.0f, side / 2.0f);
    transform = CGAffineTransformScale(transform, scale, scale);
    return CGAffineTransformRotate(transform, angle);
}

static void OGMarkAddRoundedRect(CGMutablePathRef path, const CGAffineTransform *transform, CGRect rect, CGFloat radius)
{
    CGFloat left = CGRectGetMinX(rect), right = CGRectGetMaxX(rect);
    CGFloat top = CGRectGetMinY(rect), bottom = CGRectGetMaxY(rect);
    CGPathMoveToPoint(path, transform, left + radius, top);
    CGPathAddArcToPoint(path, transform, right, top, right, bottom, radius);
    CGPathAddArcToPoint(path, transform, right, bottom, left, bottom, radius);
    CGPathAddArcToPoint(path, transform, left, bottom, left, top, radius);
    CGPathAddArcToPoint(path, transform, left, top, right, top, radius);
    CGPathCloseSubpath(path);
}

CGPathRef OGMarkCreateRayPath(OGMarkRay ray, CGFloat side)
{
    CGAffineTransform transform = OGMarkTransform((CGFloat)atan2(ray.vertical, ray.horizontal), side);
    CGMutablePathRef path = CGPathCreateMutable();
    CGRect rect = CGRectMake(OGMarkRayInner - OGMarkRayRadius, -OGMarkRayRadius, OGMarkRayOuter - OGMarkRayInner + OGMarkRayRadius * 2.0f, OGMarkRayRadius * 2.0f);
    OGMarkAddRoundedRect(path, &transform, rect, OGMarkRayRadius);
    return path;
}

CGPathRef OGMarkCreateCorePath(CGFloat side)
{
    CGAffineTransform transform = OGMarkTransform((CGFloat)M_PI_4, side);
    CGMutablePathRef path = CGPathCreateMutable();
    OGMarkAddRoundedRect(path, &transform, CGRectMake(-OGMarkCoreHalf, -OGMarkCoreHalf, OGMarkCoreHalf * 2.0f, OGMarkCoreHalf * 2.0f), OGMarkCoreRadius);
    return path;
}

static void OGMarkReadColor(UIColor *color, CGFloat components[3])
{
    const CGFloat *values = CGColorGetComponents(color.CGColor);
    BOOL gray = CGColorGetNumberOfComponents(color.CGColor) < 4;
    for (NSUInteger index = 0; index < 3; index++)
        components[index] = values[gray ? 0 : index];
}

OGMarkColors OGMarkColorsForStatus(OGAppStatus status)
{
    OGMarkColors colors;
    OGMarkReadColor(OGAppStateColor(status.state), colors.core);
    for (NSUInteger index = 0; index < OGMarkRayCount; index++)
        OGMarkReadColor(OGMarkRays[index].mode == status.mode ? OGAppModeColor(status.mode) : [UIColor blackColor], colors.rays[index]);
    return colors;
}

static void OGMarkBlendComponents(const CGFloat from[3], const CGFloat to[3], CGFloat amount, CGFloat result[3])
{
    for (NSUInteger index = 0; index < 3; index++)
        result[index] = from[index] + (to[index] - from[index]) * amount;
}

OGMarkColors OGMarkColorsBlend(OGMarkColors from, OGMarkColors to, CGFloat amount)
{
    OGMarkColors colors;
    OGMarkBlendComponents(from.core, to.core, amount, colors.core);
    for (NSUInteger index = 0; index < OGMarkRayCount; index++)
        OGMarkBlendComponents(from.rays[index], to.rays[index], amount, colors.rays[index]);
    return colors;
}

static void OGMarkFill(CGContextRef context, CGPathRef path, const CGFloat color[3])
{
    CGContextSetRGBFillColor(context, color[0], color[1], color[2], 1.0f);
    CGContextAddPath(context, path);
    CGContextFillPath(context);
}

static const CGFloat OGMarkIconCornerShare = 10.0f / 57.0f;
static const CGFloat OGMarkShadowOpacity = 0.5f;
static const CGFloat OGMarkShadowReach = 1.4f;

static CGFloat OGMarkShadowAlpha(CGFloat distance)
{
    CGFloat rest = MAX(0.0f, 1.0f - (CGFloat)fabs(distance) / OGMarkShadowReach);
    CGFloat outside = 0.5f * rest * rest;
    return OGMarkShadowOpacity * (distance > 0.0f ? outside : 1.0f - outside);
}

static void OGMarkDrawShadow(CGContextRef context, CGRect body, CGFloat radius, CGFloat size)
{
    CGContextSaveGState(context);
    CGContextSetBlendMode(context, kCGBlendModeCopy);
    CGRect base = CGRectOffset(body, 0.0f, size);
    for (CGFloat outset = size; outset > -size; outset -= 1.0f)
    {
        CGContextSetRGBFillColor(context, 0.0f, 0.0f, 0.0f, OGMarkShadowAlpha((outset - 0.5f) / size));
        CGContextAddPath(context, [UIBezierPath bezierPathWithRoundedRect:CGRectInset(base, -outset, -outset) cornerRadius:radius + outset].CGPath);
        CGContextFillPath(context);
    }
    CGContextRestoreGState(context);
}

UIImage *OGMarkIconImage(OGMarkColors colors, OGMarkIconLayout layout)
{
    BOOL raised = layout.shadow > 0.0f;
    CGRect body = CGRectMake(layout.left, layout.top, layout.side, layout.side);
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(layout.width, layout.height), !raised, 1.0f);
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (raised)
    {
        CGFloat radius = layout.side * OGMarkIconCornerShare;
        OGMarkDrawShadow(context, body, radius, layout.shadow);
        [[UIBezierPath bezierPathWithRoundedRect:body cornerRadius:radius] addClip];
    }
    CGContextSetRGBFillColor(context, 1.0f, 1.0f, 1.0f, 1.0f);
    CGContextFillRect(context, body);
    CGContextTranslateCTM(context, layout.left, layout.top);
    for (NSUInteger index = 0; index < OGMarkRayCount; index++)
    {
        CGPathRef path = OGMarkCreateRayPath(OGMarkRays[index], layout.side);
        OGMarkFill(context, path, colors.rays[index]);
        CGPathRelease(path);
    }
    CGPathRef core = OGMarkCreateCorePath(layout.side);
    OGMarkFill(context, core, colors.core);
    CGPathRelease(core);
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}
