#import "OGAppStatus.h"

@interface OGLiveIcon : NSObject

+ (OGLiveIcon *)sharedIcon;
- (void)showStatus:(OGAppStatus)status;

@end
