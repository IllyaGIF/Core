#import <Foundation/Foundation.h>

@interface OGGateway : NSObject

+ (OGGateway *)sharedGateway;
- (NSInteger)measureLatency;
- (void)serveRedirectedClient:(int)client host:(NSString *)host port:(uint16_t)port directly:(BOOL)directly;
- (int)openConnectionToHost:(NSString *)host port:(uint16_t)port;
- (int)openDatagramAssociation:(uint16_t *)port;

@end
