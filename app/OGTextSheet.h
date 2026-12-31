#import "OGSheet.h"

@interface OGTextSheet : OGSheet

@property (nonatomic, copy) NSString *hint;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) void (^scanRequested)(void);
@property (nonatomic, copy) void (^saved)(NSString *text, void (^finish)(NSString *error));

- (void)appendText:(NSString *)text;

@end
