#import <Foundation/Foundation.h>

@interface OGSystemBridge : NSObject

+ (OGSystemBridge *)sharedBridge;
@property (nonatomic, copy) void (^commandReceived)(NSDictionary *message);
@property (nonatomic, copy) BOOL (^tunnelWanted)(void);
- (void)start;
- (void)modeDidTurnOff;
- (void)dismiss;

@end
