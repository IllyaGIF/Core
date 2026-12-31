#import "OGStyle.h"
#import "OGTheme.h"

static const CGFloat OGIconSide = 24.0f;

UIFont *OGRegularFont(CGFloat size)
{
    return [UIFont systemFontOfSize:size];
}

UIFont *OGMediumFont(CGFloat size)
{
    return [UIFont boldSystemFontOfSize:size];
}

static UIColor *OGHexColor(uint32_t value)
{
    return [UIColor colorWithRed:((value >> 16) & 0xff) / 255.0f green:((value >> 8) & 0xff) / 255.0f blue:(value & 0xff) / 255.0f alpha:1.0f];
}

static UIColor *OGPairColor(uint32_t light, uint32_t dark)
{
    return OGHexColor([OGTheme dark] ? dark : light);
}

UIColor *OGTextColor(void)
{
    return OGPairColor(0x000000, 0xffffff);
}

UIColor *OGContrastColor(void)
{
    return OGPairColor(0xffffff, 0x000000);
}

UIColor *OGPageColor(void)
{
    return OGPairColor(0xffffff, 0x000000);
}

UIColor *OGCardColor(void)
{
    return OGPairColor(0xffffff, 0x1c1c1e);
}

UIColor *OGSecondaryColor(void)
{
    return OGHexColor(0x8e8e93);
}

UIColor *OGFillColor(void)
{
    return OGPairColor(0xf2f2f4, 0x2c2c2e);
}

UIColor *OGPressedColor(void)
{
    return OGPairColor(0xe4e4e8, 0x3a3a3c);
}

UIColor *OGLineColor(void)
{
    return OGPairColor(0xe8e8ec, 0x38383a);
}

UIColor *OGGoodColor(void)
{
    return OGPairColor(0x2fc84f, 0x32d158);
}

UIColor *OGFairColor(void)
{
    return OGHexColor(0xffb000);
}

UIColor *OGBadColor(void)
{
    return OGPairColor(0xf0201a, 0xff453a);
}

NSString *OGReasonText(NSString *reason)
{
    if (reason.length == 0)
        return nil;
    NSString *known = OGLocalized(reason);
    if (![known isEqualToString:reason])
        return known;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [reason componentsSeparatedByString:@": "])
        [parts addObject:OGLocalized(part)];
    return [parts componentsJoinedByString:@": "];
}

NSString *OGLocalized(NSString *key)
{
    return [[NSBundle mainBundle] localizedStringForKey:key value:nil table:nil];
}

NSString *OGTrafficText(long long bytes)
{
    double kilobytes = (double)bytes / 1024.0;
    if (kilobytes < 1000.0)
        return [NSString stringWithFormat:@"%.0f %@", kilobytes, OGLocalized(@"VLESS.KB")];
    double megabytes = kilobytes / 1024.0;
    return megabytes < 1000.0 ? [NSString stringWithFormat:@"%.1f %@", megabytes, OGLocalized(@"VLESS.MB")] : [NSString stringWithFormat:@"%.2f %@", megabytes / 1024.0, OGLocalized(@"VLESS.GB")];
}

CGFloat OGPixel(void)
{
    return 1.0f / [UIScreen mainScreen].scale;
}

CGFloat OGTextHeight(NSString *text, UIFont *font, CGFloat width)
{
    if (text.length == 0)
        return 0.0f;
    return ceilf([text sizeWithFont:font constrainedToSize:CGSizeMake(width, 10000.0f) lineBreakMode:NSLineBreakByWordWrapping].height);
}

CGFloat OGTextWidth(NSString *text, UIFont *font)
{
    return text.length == 0 ? 0.0f : ceilf([text sizeWithFont:font].width);
}

UILabel *OGMakeLabel(UIFont *font, UIColor *color, NSTextAlignment alignment)
{
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.backgroundColor = [UIColor clearColor];
    label.font = font;
    label.textColor = color;
    label.textAlignment = alignment;
    return label;
}

static void OGIconLine(UIBezierPath *path, CGFloat x1, CGFloat y1, CGFloat x2, CGFloat y2)
{
    [path moveToPoint:CGPointMake(x1, y1)];
    [path addLineToPoint:CGPointMake(x2, y2)];
}

static void OGIconPolyline(UIBezierPath *path, const CGPoint *points, NSUInteger count)
{
    [path moveToPoint:points[0]];
    for (NSUInteger index = 1; index < count; index++)
        [path addLineToPoint:points[index]];
}

static UIBezierPath *OGIconPath(OGIcon icon)
{
    UIBezierPath *path = [UIBezierPath bezierPath];
    switch (icon)
    {
        case OGIconClose:
            OGIconLine(path, 6, 6, 18, 18);
            OGIconLine(path, 18, 6, 6, 18);
            break;
        case OGIconReload:
        {
            [path addArcWithCenter:CGPointMake(12, 12) radius:7.5f startAngle:0.35f endAngle:5.35f clockwise:YES];
            const CGPoint arrow[] = {{17.2f, 2.6f}, {17.2f, 6.6f}, {13.2f, 6.6f}};
            OGIconPolyline(path, arrow, 3);
            break;
        }
        case OGIconPlus:
            OGIconLine(path, 12, 4.5f, 12, 19.5f);
            OGIconLine(path, 4.5f, 12, 19.5f, 12);
            break;
        case OGIconPaste:
            [path appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(5, 5, 14, 16) cornerRadius:3]];
            OGIconLine(path, 9.5f, 3, 14.5f, 3);
            OGIconLine(path, 9, 11, 15, 11);
            OGIconLine(path, 9, 15.5f, 13, 15.5f);
            break;
        case OGIconScan:
        {
            const CGPoint corners[4][3] = {
                {{4, 9}, {4, 4}, {9, 4}}, {{15, 4}, {20, 4}, {20, 9}},
                {{20, 15}, {20, 20}, {15, 20}}, {{9, 20}, {4, 20}, {4, 15}}
            };
            for (NSUInteger index = 0; index < 4; index++)
                OGIconPolyline(path, corners[index], 3);
            OGIconLine(path, 8, 12, 16, 12);
            break;
        }
        case OGIconPhoto:
        {
            [path appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(3, 5, 18, 14) cornerRadius:3]];
            const CGPoint mountain[] = {{6, 15.5f}, {10, 10.5f}, {13, 14}, {15, 12}, {18, 15.5f}};
            OGIconPolyline(path, mountain, 5);
            break;
        }
        case OGIconTrash:
        {
            OGIconLine(path, 4.5f, 6.5f, 19.5f, 6.5f);
            OGIconLine(path, 10, 3.5f, 14, 3.5f);
            const CGPoint bin[] = {{6.5f, 6.5f}, {7.5f, 20}, {16.5f, 20}, {17.5f, 6.5f}};
            OGIconPolyline(path, bin, 4);
            break;
        }
        case OGIconChevron:
        {
            const CGPoint arrow[] = {{9.5f, 6}, {15.5f, 12}, {9.5f, 18}};
            OGIconPolyline(path, arrow, 3);
            break;
        }
        case OGIconCheck:
        {
            const CGPoint check[] = {{5, 12.5f}, {10, 17.5f}, {19, 7}};
            OGIconPolyline(path, check, 3);
            break;
        }
        case OGIconText:
            OGIconLine(path, 4.5f, 7, 19.5f, 7);
            OGIconLine(path, 4.5f, 12, 19.5f, 12);
            OGIconLine(path, 4.5f, 17, 13, 17);
            break;
        case OGIconCopy:
        {
            [path appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(8.5f, 8.5f, 12, 12) cornerRadius:3]];
            const CGPoint back[] = {{4, 15}, {4, 4}, {15, 4}};
            OGIconPolyline(path, back, 3);
            break;
        }
        case OGIconGlobe:
            [path appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(3.5f, 3.5f, 17, 17)]];
            [path appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(8.2f, 3.5f, 7.6f, 17)]];
            OGIconLine(path, 4, 12, 20, 12);
            break;
        case OGIconSupport:
        {
            const CGPoint bubble[] = {{4, 5}, {20, 5}, {20, 16}, {12, 16}, {7.5f, 20}, {7.5f, 16}, {4, 16}, {4, 5}};
            OGIconPolyline(path, bubble, 8);
            break;
        }
        case OGIconMove:
        {
            OGIconLine(path, 4, 12, 19.5f, 12);
            const CGPoint arrow[] = {{13.5f, 6}, {19.5f, 12}, {13.5f, 18}};
            OGIconPolyline(path, arrow, 3);
            break;
        }
        case OGIconTorch:
        {
            const CGPoint bolt[] = {{13.5f, 3}, {6, 13.5f}, {11.5f, 13.5f}, {10.5f, 21}, {18, 10.5f}, {12.5f, 10.5f}, {13.5f, 3}};
            OGIconPolyline(path, bolt, 7);
            break;
        }
        case OGIconMenu:
        {
            for (NSUInteger index = 0; index < 3; index++)
            {
                const CGFloat y = 6.0f + index * 6.0f;
                const CGPoint line[] = {{4, y}, {20, y}};
                OGIconPolyline(path, line, 2);
            }
            break;
        }
    }
    path.lineWidth = 2.0f;
    path.lineCapStyle = kCGLineCapRound;
    path.lineJoinStyle = kCGLineJoinRound;
    return path;
}

UIImage *OGIconImage(OGIcon icon, UIColor *color)
{
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(OGIconSide, OGIconSide), NO, 0.0f);
    [color setStroke];
    [OGIconPath(icon) stroke];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}

UIImage *OGFlagImage(NSString *countryCode)
{
    NSString *path = countryCode.length != 2 ? nil : [[NSBundle mainBundle] pathForResource:[countryCode lowercaseString] ofType:@"png" inDirectory:@"Flags"];
    UIImage *flag = path == nil ? nil : [UIImage imageWithContentsOfFile:path];
    if (flag == nil)
        return OGIconImage(OGIconGlobe, OGTextColor());
    CGRect rect = CGRectMake(0.0f, 3.0f, OGIconSide, 18.0f);
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(OGIconSide, OGIconSide), NO, 0.0f);
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSaveGState(context);
    [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:4.0f] addClip];
    [flag drawInRect:rect];
    CGContextRestoreGState(context);
    [OGPressedColor() setStroke];
    UIBezierPath *border = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(rect, 0.5f, 0.5f) cornerRadius:3.5f];
    border.lineWidth = 1.0f;
    [border stroke];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}

UIButton *OGMakeIconButton(OGIcon icon, NSString *label, id target, SEL action)
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(0.0f, 0.0f, 44.0f, 44.0f);
    [button setImage:OGIconImage(icon, OGTextColor()) forState:UIControlStateNormal];
    [button setImage:OGIconImage(icon, OGSecondaryColor()) forState:UIControlStateHighlighted];
    button.accessibilityLabel = label;
    [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}
