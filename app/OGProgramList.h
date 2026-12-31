#import <UIKit/UIKit.h>

@interface OGProgram : NSObject

@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, strong) UIImage *icon;

@end

@interface OGProgramList : NSObject

+ (void)load:(void (^)(NSArray *programs))completion;
+ (void)loadIndex:(void (^)(NSDictionary *programs))completion;

@end
