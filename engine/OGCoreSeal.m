#import "OGCoreSeal.h"
#import "monocypher.h"

#import "../shared/OGTunnelProtocol.h"

#import <Security/Security.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <pthread.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <sys/un.h>
#import <unistd.h>

static const uint8_t OGSealMagic[4] = {'O', 'G', 'S', '1'};
static const uint8_t OGSealEmbeddedA[16] = {0x6a, 0x11, 0xea, 0xc8, 0x1a, 0xd2, 0x89, 0xf1, 0x9d, 0xb9, 0xec, 0x92, 0x25, 0xd0, 0xd0, 0x0a};
static const uint8_t OGSealEmbeddedB[16] = {0x97, 0x8e, 0x6b, 0xe3, 0xae, 0x86, 0x00, 0xd2, 0x77, 0x16, 0xc8, 0x4e, 0x32, 0x19, 0xca, 0xd3};

enum {
    OGSealNonceLength = 24,
    OGSealMacLength = 16,
    OGSealHeaderLength = 4 + OGSealNonceLength + OGSealMacLength,
    OGSealKeyLength = 32
};

static uint8_t OGSealKey[OGSealKeyLength];
static BOOL OGSealKeyReady = NO;
static uint8_t OGSealFileKey[OGSealKeyLength];
static BOOL OGSealFileKeyReady = NO;
static NSData *OGSealRoot = nil;
static pthread_mutex_t OGSealLock = PTHREAD_MUTEX_INITIALIZER;

static NSData *OGSealRandom(NSUInteger length)
{
    NSMutableData *data = [NSMutableData dataWithLength:length];
    if (SecRandomCopyBytes(kSecRandomDefault, length, data.mutableBytes) == 0)
        return data;
    int descriptor = open("/dev/urandom", O_RDONLY);
    if (descriptor < 0)
        return nil;
    BOOL ok = read(descriptor, data.mutableBytes, length) == (ssize_t)length;
    close(descriptor);
    return ok ? data : nil;
}

static NSData *OGSealDeviceIdentifier(void)
{
    NSMutableData *identifier = [NSMutableData data];
    void *handle = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY);
    if (handle != NULL)
    {
        CFTypeRef (*answer)(CFStringRef) = dlsym(handle, "MGCopyAnswer");
        if (answer != NULL)
        {
            NSArray *questions = [NSArray arrayWithObjects:@"UniqueDeviceID", @"SerialNumber", @"UniqueChipID", nil];
            for (NSString *question in questions)
            {
                CFTypeRef value = answer((CFStringRef)question);
                if (value == NULL)
                    continue;
                if (CFGetTypeID(value) == CFStringGetTypeID())
                {
                    NSData *bytes = [(NSString *)value dataUsingEncoding:NSUTF8StringEncoding];
                    if (bytes != nil)
                        [identifier appendData:bytes];
                }
                CFRelease(value);
            }
        }
    }
    if (identifier.length == 0)
    {
        uuid_t uuid;
        struct timespec wait = {1, 0};
        int (*hostIdentifier)(uuid_t, const struct timespec *) = dlsym(RTLD_DEFAULT, "gethostuuid");
        if (hostIdentifier != NULL && hostIdentifier(uuid, &wait) == 0)
            [identifier appendBytes:uuid length:sizeof(uuid)];
    }
    return identifier;
}

static NSMutableDictionary *OGSealKeychainQuery(void)
{
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:
        (id)kSecClassGenericPassword, (id)kSecClass,
        @"Onegram.Seal", (id)kSecAttrService,
        @"component", (id)kSecAttrAccount, nil];
}

static NSData *OGSealKeychainComponent(void)
{
    NSMutableDictionary *query = OGSealKeychainQuery();
    [query setObject:(id)kCFBooleanTrue forKey:(id)kSecReturnData];
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((CFDictionaryRef)query, &result) == errSecSuccess)
        return [(NSData *)result autorelease];
    NSData *fresh = OGSealRandom(OGSealKeyLength);
    if (fresh == nil)
        return nil;
    NSMutableDictionary *add = OGSealKeychainQuery();
    [add setObject:fresh forKey:(id)kSecValueData];
    [add setObject:(id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly forKey:(id)kSecAttrAccessible];
    OSStatus status = SecItemAdd((CFDictionaryRef)add, NULL);
    if (status == errSecSuccess)
        return fresh;
    if (status == errSecDuplicateItem)
    {
        CFTypeRef again = NULL;
        if (SecItemCopyMatching((CFDictionaryRef)query, &again) == errSecSuccess)
            return [(NSData *)again autorelease];
    }
    return nil;
}

static BOOL OGSealReceiveAll(int descriptor, uint8_t *bytes, size_t length)
{
    size_t filled = 0;
    while (filled < length)
    {
        ssize_t count = recv(descriptor, bytes + filled, length - filled, 0);
        if (count <= 0)
            return NO;
        filled += (size_t)count;
    }
    return YES;
}

static NSData *OGSealRootComponent(void)
{
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_len = sizeof(address);
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, OGImportSocketPath, sizeof(address.sun_path));
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor < 0)
        return nil;
    struct timeval timeout = {2, 0};
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    NSData *component = nil;
    uint8_t selector = OGImportCoreSeal;
    if (connect(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0 && send(descriptor, &selector, 1, 0) == 1)
    {
        uint8_t header[4];
        if (OGSealReceiveAll(descriptor, header, sizeof(header)))
        {
            NSUInteger length = (NSUInteger)header[0] << 24 | (NSUInteger)header[1] << 16 | (NSUInteger)header[2] << 8 | header[3];
            if (length >= OGSealKeyLength && length <= 64)
            {
                NSMutableData *data = [NSMutableData dataWithLength:length];
                if (OGSealReceiveAll(descriptor, data.mutableBytes, length))
                    component = data;
            }
        }
    }
    close(descriptor);
    return component;
}

static void OGSealAbsorb(crypto_blake2b_ctx *context, NSData *data)
{
    uint8_t prefix[4];
    uint32_t length = (uint32_t)data.length;
    prefix[0] = (uint8_t)(length >> 24);
    prefix[1] = (uint8_t)(length >> 16);
    prefix[2] = (uint8_t)(length >> 8);
    prefix[3] = (uint8_t)length;
    crypto_blake2b_update(context, prefix, sizeof(prefix));
    crypto_blake2b_update(context, data.bytes, data.length);
}

static NSData *OGSealRootLocked(void)
{
    if (OGSealRoot == nil)
    {
        NSData *component = OGSealRootComponent();
        if (component.length >= OGSealKeyLength)
            OGSealRoot = [component retain];
    }
    return OGSealRoot;
}

static void OGSealMakeKey(const char *label, NSData *keychain, NSData *root, uint8_t key[OGSealKeyLength])
{
    crypto_blake2b_ctx context;
    crypto_blake2b_init(&context, OGSealKeyLength);
    crypto_blake2b_update(&context, (const uint8_t *)label, strlen(label));
    crypto_blake2b_update(&context, OGSealEmbeddedA, sizeof(OGSealEmbeddedA));
    crypto_blake2b_update(&context, OGSealEmbeddedB, sizeof(OGSealEmbeddedB));
    OGSealAbsorb(&context, OGSealDeviceIdentifier());
    if (keychain != nil)
        OGSealAbsorb(&context, keychain);
    OGSealAbsorb(&context, root);
    crypto_blake2b_final(&context, key);
}

static BOOL OGSealPrepareKeyLocked(void)
{
    if (OGSealKeyReady)
        return YES;
    NSData *root = OGSealRootLocked();
    NSData *keychain = root == nil ? nil : OGSealKeychainComponent();
    if (keychain.length < OGSealKeyLength)
        return NO;
    OGSealMakeKey("OGCoreSeal.v1", keychain, root, OGSealKey);
    OGSealKeyReady = YES;
    return YES;
}

static BOOL OGSealDeriveKey(uint8_t key[OGSealKeyLength])
{
    pthread_mutex_lock(&OGSealLock);
    BOOL ready = OGSealPrepareKeyLocked();
    if (ready)
        memcpy(key, OGSealKey, OGSealKeyLength);
    pthread_mutex_unlock(&OGSealLock);
    return ready;
}

static BOOL OGSealDeriveFileKey(uint8_t key[OGSealKeyLength])
{
    pthread_mutex_lock(&OGSealLock);
    NSData *root = OGSealRootLocked();
    if (!OGSealFileKeyReady && root != nil)
    {
        OGSealMakeKey("OGCoreSeal.v1.file", nil, root, OGSealFileKey);
        OGSealFileKeyReady = YES;
    }
    BOOL ready = OGSealFileKeyReady;
    if (ready)
        memcpy(key, OGSealFileKey, OGSealKeyLength);
    pthread_mutex_unlock(&OGSealLock);
    return ready;
}

BOOL OGCoreSealHelperAnswers(void)
{
    pthread_mutex_lock(&OGSealLock);
    BOOL answers = OGSealRootLocked() != nil;
    pthread_mutex_unlock(&OGSealLock);
    return answers;
}

BOOL OGCoreSealKeyAvailable(void)
{
    pthread_mutex_lock(&OGSealLock);
    BOOL ready = OGSealPrepareKeyLocked();
    pthread_mutex_unlock(&OGSealLock);
    return ready;
}

BOOL OGCoreSealIsLocked(NSData *data)
{
    return OGCoreSealIsWrapped(data) && !OGCoreSealKeyAvailable();
}

BOOL OGCoreSealIsWrapped(NSData *data)
{
    return data.length >= OGSealHeaderLength && memcmp(data.bytes, OGSealMagic, sizeof(OGSealMagic)) == 0;
}

static NSData *OGSealLockData(NSData *plaintext, const uint8_t key[OGSealKeyLength])
{
    NSData *nonce = OGSealRandom(OGSealNonceLength);
    if (nonce == nil)
        return nil;
    NSMutableData *out = [NSMutableData dataWithLength:OGSealHeaderLength + plaintext.length];
    uint8_t *bytes = out.mutableBytes;
    memcpy(bytes, OGSealMagic, sizeof(OGSealMagic));
    memcpy(bytes + 4, nonce.bytes, OGSealNonceLength);
    crypto_aead_lock(bytes + OGSealHeaderLength, bytes + 4 + OGSealNonceLength, key, nonce.bytes, OGSealMagic, sizeof(OGSealMagic), plaintext.bytes, plaintext.length);
    return out;
}

static NSData *OGSealUnlockData(NSData *stored, const uint8_t key[OGSealKeyLength])
{
    const uint8_t *bytes = stored.bytes;
    NSUInteger cipherLength = stored.length - OGSealHeaderLength;
    NSMutableData *out = [NSMutableData dataWithLength:cipherLength];
    int ok = crypto_aead_unlock(out.mutableBytes, bytes + 4 + OGSealNonceLength, key, bytes + 4, OGSealMagic, sizeof(OGSealMagic), bytes + OGSealHeaderLength, cipherLength);
    return ok == 0 ? out : nil;
}

NSData *OGCoreSealSeal(NSData *plaintext)
{
    uint8_t key[OGSealKeyLength];
    if (plaintext == nil || !OGSealDeriveKey(key))
        return nil;
    NSData *sealed = OGSealLockData(plaintext, key);
    crypto_wipe(key, sizeof(key));
    return sealed;
}

NSData *OGCoreSealSealFile(NSData *plaintext)
{
    uint8_t key[OGSealKeyLength];
    if (plaintext == nil || !OGSealDeriveFileKey(key))
        return nil;
    NSData *sealed = OGSealLockData(plaintext, key);
    crypto_wipe(key, sizeof(key));
    return sealed;
}

NSData *OGCoreSealOpenFile(NSData *stored)
{
    uint8_t key[OGSealKeyLength];
    if (!OGCoreSealIsWrapped(stored) || !OGSealDeriveFileKey(key))
        return nil;
    NSData *opened = OGSealUnlockData(stored, key);
    crypto_wipe(key, sizeof(key));
    return opened;
}

NSData *OGCoreSealOpen(NSData *stored)
{
    if (!OGCoreSealIsWrapped(stored))
        return stored;
    uint8_t key[OGSealKeyLength];
    if (!OGSealDeriveKey(key))
        return nil;
    NSData *opened = OGSealUnlockData(stored, key);
    crypto_wipe(key, sizeof(key));
    return opened;
}
