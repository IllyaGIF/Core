#import <Foundation/Foundation.h>

#import "../shared/OGStatusBarMode.h"

@interface OGStatusIcon : NSObject

+ (OGStatusIcon *)sharedIcon;
- (void)clearMode;
- (void)showMode:(OGStatusBarMode)mode visible:(BOOL)visible;

@end
