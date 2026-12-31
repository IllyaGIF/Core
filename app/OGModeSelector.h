#import "OGAppStatus.h"

@interface OGModeSelector : UIView

@property (nonatomic, readonly) OGOnegramCoreMode mode;
@property (nonatomic, copy) void (^selected)(OGOnegramCoreMode mode);

- (void)setMode:(OGOnegramCoreMode)mode active:(BOOL)active animated:(BOOL)animated;
- (OGOnegramCoreMode)modeBesideCurrent:(NSInteger)offset;

@end
