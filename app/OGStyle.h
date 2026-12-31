#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, OGIcon) {
    OGIconClose,
    OGIconReload,
    OGIconPlus,
    OGIconPaste,
    OGIconScan,
    OGIconPhoto,
    OGIconTrash,
    OGIconChevron,
    OGIconCheck,
    OGIconText,
    OGIconCopy,
    OGIconGlobe,
    OGIconSupport,
    OGIconMove,
    OGIconTorch,
    OGIconMenu
};

UIFont *OGRegularFont(CGFloat size);
UIFont *OGMediumFont(CGFloat size);

UIColor *OGTextColor(void);
UIColor *OGContrastColor(void);
UIColor *OGPageColor(void);
UIColor *OGCardColor(void);
UIColor *OGSecondaryColor(void);
UIColor *OGFillColor(void);
UIColor *OGPressedColor(void);
UIColor *OGLineColor(void);
UIColor *OGGoodColor(void);
UIColor *OGFairColor(void);
UIColor *OGBadColor(void);

NSString *OGLocalized(NSString *key);
NSString *OGReasonText(NSString *reason);
NSString *OGTrafficText(long long bytes);
CGFloat OGPixel(void);
CGFloat OGTextHeight(NSString *text, UIFont *font, CGFloat width);
CGFloat OGTextWidth(NSString *text, UIFont *font);
UILabel *OGMakeLabel(UIFont *font, UIColor *color, NSTextAlignment alignment);
UIImage *OGIconImage(OGIcon icon, UIColor *color);
UIImage *OGFlagImage(NSString *countryCode);
UIButton *OGMakeIconButton(OGIcon icon, NSString *label, id target, SEL action);
