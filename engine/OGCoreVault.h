#import <Foundation/Foundation.h>

enum {
    OGCoreVaultLocked = -1,
    OGCoreVaultUnreadable = -2
};

OSStatus OGCoreVaultRead(NSString *legacyService, NSString *service, NSString *account, NSData **data, NSData **earlier);
OSStatus OGCoreVaultStore(NSString *service, NSString *account, NSData *data);
void OGCoreVaultDelete(NSString *service, NSString *account);
BOOL OGCoreVaultContains(NSString *service, NSString *account);
