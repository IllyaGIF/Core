#import <Foundation/Foundation.h>

typedef void (^OGNameReceiver)(const uint8_t *bytes, size_t length);

@interface OGNameRelay : NSObject

- (void)start;
- (void)stop;
- (void)resolveQuery:(NSData *)query receiver:(OGNameReceiver)receiver;

@end
