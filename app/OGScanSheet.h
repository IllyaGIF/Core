#import <UIKit/UIKit.h>

@interface OGScanSheet : UIView

@property (nonatomic, copy) NSString *hint;
@property (nonatomic, copy) NSString *invalidHint;
@property (nonatomic, copy) BOOL (^accepts)(NSString *payload);
@property (nonatomic, copy) NSString *(^assembles)(NSString *payload, NSString **progress);
@property (nonatomic, copy) void (^scanned)(NSString *payload);

+ (BOOL)isAvailable;
- (void)present;

@end
