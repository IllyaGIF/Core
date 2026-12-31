#import "OGAppStatus.h"

@interface OGMarkView : UIView

@property (nonatomic, copy) void (^corePressed)(void);
@property (nonatomic, copy) void (^modePressed)(OGOnegramCoreMode mode);
- (void)setStatus:(OGAppStatus)status animated:(BOOL)animated;

@end
