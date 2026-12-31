#import <Foundation/Foundation.h>

extern NSString *const OGSharingStateDidChangeNotification;

@interface OGSharingServer : NSObject

+ (OGSharingServer *)sharedServer;
@property (atomic, readonly) int failure;
- (void)start;
- (NSArray *)addresses;

@end
