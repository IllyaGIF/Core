#import <Foundation/Foundation.h>

extern NSString *const OGTransferDidFinishNotification;

@interface OGTransferCoordinator : NSObject

+ (OGTransferCoordinator *)sharedCoordinator;
@property (nonatomic, readonly) BOOL available;
- (void)offerIfNeeded;
- (void)begin;
- (BOOL)handleURL:(NSURL *)url;

@end
