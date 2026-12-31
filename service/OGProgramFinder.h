#import <Foundation/Foundation.h>

@interface OGProgramFinder : NSObject

+ (OGProgramFinder *)sharedFinder;
- (NSString *)identifierOfProcess:(pid_t)process;
- (NSDictionary *)programsAtPorts;

@end
