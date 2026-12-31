#import <Foundation/Foundation.h>

#import "../shared/OGAddress.h"

typedef void (^OGDatagramReceiver)(OGAddress address, uint16_t port, const uint8_t *bytes, size_t length);

@interface OGDatagramRelay : NSObject

@property (nonatomic, readonly) BOOL finished;
- (instancetype)initWithReceiver:(OGDatagramReceiver)receiver directly:(BOOL)directly ipv6:(BOOL)ipv6;
@property (nonatomic, readonly) BOOL directly;
- (void)sendBytes:(const uint8_t *)bytes length:(size_t)length toAddress:(OGAddress)address port:(uint16_t)port;
- (void)stop;

@end
