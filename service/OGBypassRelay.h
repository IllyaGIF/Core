#import <Foundation/Foundation.h>
#import "OGBypass.h"

@interface OGBypassRelay : NSObject

+ (void)serveClient:(int)client host:(NSString *)host port:(uint16_t)port keepsRunning:(BOOL (^)(void))keepsRunning;
+ (int)openConnectionToHost:(NSString *)host port:(uint16_t)port methods:(NSArray *)methods;

@end

BOOL OGBypassAddress(NSString *host, uint16_t port, OGCoreSocketAddress *address);
