#import "OGAppStatus.h"

typedef struct {
    OGOnegramCoreMode mode;
    CGFloat horizontal;
    CGFloat vertical;
} OGMarkRay;

enum { OGMarkRayCount = 4 };

extern const OGMarkRay OGMarkRays[OGMarkRayCount];

CGPathRef OGMarkCreateRayPath(OGMarkRay ray, CGFloat side);
CGPathRef OGMarkCreateCorePath(CGFloat side);

typedef struct {
    CGFloat core[3];
    CGFloat rays[OGMarkRayCount][3];
} OGMarkColors;

OGMarkColors OGMarkColorsForStatus(OGAppStatus status);
OGMarkColors OGMarkColorsBlend(OGMarkColors from, OGMarkColors to, CGFloat amount);

typedef struct {
    CGFloat width;
    CGFloat height;
    CGFloat left;
    CGFloat top;
    CGFloat side;
    CGFloat shadow;
} OGMarkIconLayout;

UIImage *OGMarkIconImage(OGMarkColors colors, OGMarkIconLayout layout);
