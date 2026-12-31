#import <UIKit/UIKit.h>
#import "OGOnegramCore.h"

typedef struct {
    OGOnegramCoreMode mode;
    OGOnegramCoreState state;
} OGAppStatus;

OGAppStatus OGAppStatusCurrent(void);
BOOL OGAppStatusEqual(OGAppStatus first, OGAppStatus second);
UIColor *OGAppModeColor(OGOnegramCoreMode mode);
UIColor *OGAppStateColor(OGOnegramCoreState state);
NSString *OGAppModeTitle(OGOnegramCoreMode mode);
NSString *OGAppStateTitle(OGOnegramCoreState state);
NSString *OGAppStatusIconName(OGAppStatus status);
