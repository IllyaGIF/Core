#import <Foundation/Foundation.h>

extern NSString *const OGSystemTunnelDidChangeNotification;

@interface OGSystemTunnel : NSObject

+ (OGSystemTunnel *)sharedTunnel;
@property (nonatomic, readonly) BOOL available;
@property (nonatomic, readonly) BOOL enabled;
- (void)start;
- (NSString *)reportWithState:(NSString *)report;
- (void)setEnabled:(BOOL)enabled completion:(void (^)(NSError *error))completion;

@end
