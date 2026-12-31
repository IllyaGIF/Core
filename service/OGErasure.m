#import "OGErasure.h"

#import <Security/Security.h>
#import <unistd.h>

static NSString *const OGErasureIdentifier = @"dev.IllyaGIF.OnegramCore";

static const uid_t OGErasureUser = 501;

int OGErasureRun(void)
{
    if (getuid() == 0 && (setgid(OGErasureUser) != 0 || setuid(OGErasureUser) != 0))
    {
        NSLog(@"Saved servers were not erased: %s", strerror(errno));
        return 1;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSString *domain in @[OGErasureIdentifier, @"onegram-core-service"])
        [defaults removePersistentDomainForName:domain];
    [defaults synchronize];
    NSDictionary *query = @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrAccessGroup: OGErasureIdentifier};
    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
    if (status == errSecSuccess || status == errSecItemNotFound)
        return 0;
    NSLog(@"Saved servers were not erased: %ld", (long)status);
    return 1;
}
