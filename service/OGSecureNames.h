#import <Foundation/Foundation.h>

NSUInteger OGSecureNameServerCount(void);
typedef int (^OGSecureNameConnection)(NSString *address, uint16_t port);

int OGSecureNameOpen(NSUInteger index, OGSecureNameConnection connection);
int OGSecureNameOpenAddress(NSURL *address, OGSecureNameConnection connection);
NSString *OGSecureNameResolve(NSString *name);
