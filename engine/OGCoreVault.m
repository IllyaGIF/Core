#import "OGCoreVault.h"
#import "OGCoreSeal.h"
#import "OGCoreSupport.h"

#import <Security/Security.h>
#import <pthread.h>
#import <sys/stat.h>
#import <unistd.h>

typedef enum {
    OGVaultCopySynced,
    OGVaultCopyPending,
    OGVaultCopyPendingBlind
} OGVaultCopyState;

static const NSTimeInterval OGVaultKeychainRest = 30.0;

static pthread_mutex_t OGVaultLock = PTHREAD_MUTEX_INITIALIZER;
static NSTimeInterval OGVaultRestsUntil = 0;
static OSStatus OGVaultLastFailure = errSecSuccess;

static OSStatus OGVaultRestStatus(void)
{
    pthread_mutex_lock(&OGVaultLock);
    OSStatus status = [NSProcessInfo processInfo].systemUptime < OGVaultRestsUntil ? OGVaultLastFailure : errSecSuccess;
    pthread_mutex_unlock(&OGVaultLock);
    return status;
}

static void OGVaultNoteStatus(OSStatus status)
{
    BOOL works = status == errSecSuccess || status == errSecItemNotFound || status == errSecDuplicateItem;
    pthread_mutex_lock(&OGVaultLock);
    BOOL changed = works ? OGVaultLastFailure != errSecSuccess : OGVaultLastFailure != status;
    OGVaultLastFailure = works ? errSecSuccess : status;
    OGVaultRestsUntil = works ? 0 : [NSProcessInfo processInfo].systemUptime + OGVaultKeychainRest;
    pthread_mutex_unlock(&OGVaultLock);
    if (changed)
        OGCoreNote(@"[store] keychain %@", works ? @"answers again" : [NSString stringWithFormat:@"does not answer: %d", (int)status]);
}

static NSMutableDictionary *OGVaultQuery(NSString *service, NSString *account)
{
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:
        (id)kSecClassGenericPassword, (id)kSecClass,
        service, (id)kSecAttrService,
        account, (id)kSecAttrAccount, nil];
}

static OSStatus OGVaultKeychainRead(NSString *legacyService, NSString *service, NSString *account, NSData **stored)
{
    OSStatus status = OGVaultRestStatus();
    if (status != errSecSuccess)
        return status;
    if (legacyService != nil)
        status = OGCoreMoveKeychainItem(legacyService, service, account);
    if (status == errSecSuccess)
    {
        NSMutableDictionary *query = OGVaultQuery(service, account);
        [query setObject:(id)kCFBooleanTrue forKey:(id)kSecReturnData];
        CFTypeRef result = NULL;
        status = SecItemCopyMatching((CFDictionaryRef)query, &result);
        if (status == errSecSuccess && result == NULL)
            status = errSecItemNotFound;
        if (status == errSecSuccess)
            *stored = [(NSData *)result autorelease];
    }
    OGVaultNoteStatus(status);
    return status;
}

static OSStatus OGVaultKeychainStore(NSString *service, NSString *account, NSData *data)
{
    OSStatus status = OGVaultRestStatus();
    if (status != errSecSuccess)
        return status;
    NSMutableDictionary *query = OGVaultQuery(service, account);
    NSDictionary *attributes = [NSDictionary dictionaryWithObjectsAndKeys:
        OGCoreSealSeal(data) ?: data, (id)kSecValueData,
        (id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, (id)kSecAttrAccessible, nil];
    status = SecItemUpdate((CFDictionaryRef)query, (CFDictionaryRef)attributes);
    if (status == errSecItemNotFound)
    {
        [query addEntriesFromDictionary:attributes];
        status = SecItemAdd((CFDictionaryRef)query, NULL);
    }
    OGVaultNoteStatus(status);
    return status;
}

static NSString *OGVaultCopyPath(NSString *service, NSString *account)
{
    NSString *library = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) objectAtIndex:0];
    return [[library stringByAppendingPathComponent:@"OnegramCore/vault"] stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.%@", service, account]];
}

static NSData *OGVaultCopyRead(NSString *service, NSString *account, OGVaultCopyState *state)
{
    *state = OGVaultCopySynced;
    NSData *sealed = [NSData dataWithContentsOfFile:OGVaultCopyPath(service, account)];
    NSData *opened = sealed == nil ? nil : OGCoreSealOpenFile(sealed);
    if (opened.length == 0)
        return nil;
    uint8_t mark = *(const uint8_t *)opened.bytes;
    if (mark > OGVaultCopyPendingBlind)
        return nil;
    *state = (OGVaultCopyState)mark;
    return [opened subdataWithRange:NSMakeRange(1, opened.length - 1)];
}

static BOOL OGVaultCopyWrite(NSString *service, NSString *account, NSData *data, OGVaultCopyState state)
{
    uint8_t mark = (uint8_t)state;
    NSMutableData *marked = [NSMutableData dataWithBytes:&mark length:sizeof(mark)];
    [marked appendData:data];
    NSData *sealed = OGCoreSealSealFile(marked);
    if (sealed == nil)
        return NO;
    NSString *path = OGVaultCopyPath(service, account);
    NSDictionary *permissions = [NSDictionary dictionaryWithObject:[NSNumber numberWithShort:0700] forKey:NSFilePosixPermissions];
    NSError *error = nil;
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:permissions error:NULL];
    if (![sealed writeToFile:path options:NSDataWritingAtomic error:&error])
    {
        OGCoreNote(@"[store] reserve copy was not written: %@ %ld", [error domain], (long)[error code]);
        return NO;
    }
    chmod([path fileSystemRepresentation], 0600);
    return YES;
}

OSStatus OGCoreVaultRead(NSString *legacyService, NSString *service, NSString *account, NSData **data, NSData **earlier)
{
    OGVaultCopyState state;
    NSData *stored = nil;
    NSData *copy = OGVaultCopyRead(service, account, &state);
    OSStatus status = OGVaultKeychainRead(legacyService, service, account, &stored);
    if (status != errSecSuccess)
    {
        if (copy == nil)
            return status;
        if (status == errSecItemNotFound && OGVaultKeychainStore(service, account, copy) == errSecSuccess && state != OGVaultCopySynced)
            OGVaultCopyWrite(service, account, copy, OGVaultCopySynced);
        *data = copy;
        return errSecSuccess;
    }
    BOOL locked = OGCoreSealIsLocked(stored);
    NSData *plain = locked ? nil : OGCoreSealOpen(stored);
    if (copy != nil && state != OGVaultCopySynced)
    {
        *data = copy;
        if (state == OGVaultCopyPendingBlind && earlier != NULL && plain != nil && ![plain isEqualToData:copy])
            *earlier = plain;
        else if (OGVaultKeychainStore(service, account, copy) == errSecSuccess)
            OGVaultCopyWrite(service, account, copy, OGVaultCopySynced);
        return errSecSuccess;
    }
    if (plain != nil && ![plain isEqualToData:copy])
        OGVaultCopyWrite(service, account, plain, OGVaultCopySynced);
    *data = plain ?: copy;
    return *data != nil ? errSecSuccess : locked ? OGCoreVaultLocked : OGCoreVaultUnreadable;
}

OSStatus OGCoreVaultStore(NSString *service, NSString *account, NSData *data)
{
    OSStatus status = OGVaultKeychainStore(service, account, data);
    if (status == errSecSuccess)
    {
        OGVaultCopyWrite(service, account, data, OGVaultCopySynced);
        return status;
    }
    OGVaultCopyState state;
    BOOL known = OGVaultCopyRead(service, account, &state) != nil;
    BOOL kept = OGVaultCopyWrite(service, account, data, known && state != OGVaultCopyPendingBlind ? OGVaultCopyPending : OGVaultCopyPendingBlind);
    return kept ? errSecSuccess : status;
}

void OGCoreVaultDelete(NSString *service, NSString *account)
{
    unlink([OGVaultCopyPath(service, account) fileSystemRepresentation]);
    if (OGVaultRestStatus() == errSecSuccess)
        OGVaultNoteStatus(SecItemDelete((CFDictionaryRef)OGVaultQuery(service, account)));
}

BOOL OGCoreVaultContains(NSString *service, NSString *account)
{
    if ([[NSFileManager defaultManager] fileExistsAtPath:OGVaultCopyPath(service, account)])
        return YES;
    OSStatus status = OGVaultRestStatus();
    if (status == errSecSuccess)
    {
        status = SecItemCopyMatching((CFDictionaryRef)OGVaultQuery(service, account), NULL);
        OGVaultNoteStatus(status);
    }
    return status == errSecSuccess;
}
