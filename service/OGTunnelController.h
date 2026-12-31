#import <Foundation/Foundation.h>

extern NSString *const OGTunnelDidChangeNotification;

@interface OGTunnelController : NSObject

+ (OGTunnelController *)sharedController;
@property (atomic, readonly) NSError *error;
@property (atomic, readonly) NSUInteger interfaceIndex;
@property (atomic, readonly) NSArray *resolvers;
@property (atomic, readonly) NSString *otherTunnel;
@property (atomic, readonly) BOOL managedBySystem;
- (void)start;
- (NSString *)summary;

@end
