#import <Foundation/Foundation.h>

extern NSString *const OGNetworkDidChangeNotification;

@interface OGNetworkWatcher : NSObject

+ (OGNetworkWatcher *)sharedWatcher;
@property (atomic, readonly) NSString *networkName;
@property (atomic, readonly) BOOL mobile;
@property (atomic, readonly) BOOL reachable;
- (void)start;

@end
