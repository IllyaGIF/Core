#import <Foundation/Foundation.h>

@interface OGPacketRouter : NSObject

- (instancetype)initWithDescriptor:(int)descriptor managedBySystem:(BOOL)managed;
- (BOOL)start;
- (void)stop;
+ (long long)packetCount;

@end
