#import "OGVlessCoreTransfer.h"
#import "OGListSheet.h"
#import "OGToast.h"
#import "OGTransferCoordinator.h"

#import "../shared/OGTunnelProtocol.h"
#import "VLESSAESGCM.h"
#import "VLESSConfig.h"
#import "VLESSSubscriptions.h"

#import <sys/socket.h>
#import <sys/time.h>
#import <sys/un.h>
#import <unistd.h>

static NSString *const OGVlessCoreAppPaths[] = {@"/Applications/vless-core.app", @"/var/jb/Applications/vless-core.app"};
static NSString *const OGVlessCoreFingerprintKey = @"OGVlessCoreFingerprint";

static const uint8_t OGVlessCoreMagic[8] = {'V', 'C', 'S', 'A', 'F', 'E', '0', '1'};

@implementation OGVlessCoreTransfer

+ (BOOL)available
{
    NSFileManager *files = [NSFileManager defaultManager];
    for (NSUInteger index = 0; index < sizeof(OGVlessCoreAppPaths) / sizeof(OGVlessCoreAppPaths[0]); index++)
        if ([files fileExistsAtPath:OGVlessCoreAppPaths[index]])
            return YES;
    return NO;
}

+ (NSData *)readAll:(int)descriptor length:(NSUInteger)length
{
    NSMutableData *data = [NSMutableData dataWithLength:length];
    uint8_t *bytes = data.mutableBytes;
    NSUInteger filled = 0;
    while (filled < length)
    {
        ssize_t count = recv(descriptor, bytes + filled, length - filled, 0);
        if (count <= 0)
            return nil;
        filled += (NSUInteger)count;
    }
    return data;
}

+ (NSData *)fetchSelector:(uint8_t)selector
{
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_len = sizeof(address);
    address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, OGImportSocketPath, sizeof(address.sun_path));
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor < 0)
        return nil;
    struct timeval timeout = {6, 0};
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    NSData *body = nil;
    if (connect(descriptor, (struct sockaddr *)&address, sizeof(address)) == 0 &&
        send(descriptor, &selector, sizeof(selector), 0) == (ssize_t)sizeof(selector))
    {
        NSData *header = [self readAll:descriptor length:4];
        const uint8_t *size = header.bytes;
        NSUInteger length = header == nil ? 0 : (NSUInteger)(size[0] << 24 | size[1] << 16 | size[2] << 8 | size[3]);
        if (length != 0 && length <= OGImportSizeLimit)
            body = [self readAll:descriptor length:length];
    }
    close(descriptor);
    return body;
}

+ (NSData *)decryptStore:(NSData *)store key:(NSData *)key
{
    NSUInteger header = sizeof(OGVlessCoreMagic) + 12 + 16;
    if (key.length != 32 || store.length <= header)
        return nil;
    const uint8_t *bytes = store.bytes;
    if (memcmp(bytes, OGVlessCoreMagic, sizeof(OGVlessCoreMagic)) != 0)
        return nil;
    const uint8_t *nonce = bytes + sizeof(OGVlessCoreMagic);
    const uint8_t *tag = nonce + 12;
    const uint8_t *ciphertext = tag + 16;
    NSUInteger ciphertextLength = store.length - header;
    NSMutableData *input = [NSMutableData dataWithCapacity:ciphertextLength + 16];
    [input appendBytes:ciphertext length:ciphertextLength];
    [input appendBytes:tag length:16];
    NSMutableData *plaintext = [NSMutableData dataWithLength:ciphertextLength];
    if (VLAESGCMOpen(key.bytes, 32, nonce, OGVlessCoreMagic, sizeof(OGVlessCoreMagic),
                     input.bytes, input.length, plaintext.mutableBytes, plaintext.length) != 0)
        return nil;
    return plaintext;
}

+ (NSArray *)validLinesIn:(id)array
{
    NSMutableArray *lines = [NSMutableArray array];
    if ([array isKindOfClass:[NSArray class]])
    {
        for (id line in array)
            if ([line isKindOfClass:[NSString class]] && [VLESSConfig configFromURI:line] != nil)
                [lines addObject:line];
    }
    return lines;
}

+ (NSDictionary *)settingsFromStore:(NSData *)plaintext
{
    id payload = [NSPropertyListSerialization propertyListFromData:plaintext mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL];
    if (![payload isKindOfClass:[NSDictionary class]])
        return nil;
    NSArray *manual = [self validLinesIn:[payload objectForKey:@"configs"]];
    NSMutableArray *subscriptions = [NSMutableArray array];
    id stored = [payload objectForKey:@"subscriptions"];
    if ([stored isKindOfClass:[NSArray class]])
    {
        for (id item in stored)
        {
            id url = [item isKindOfClass:[NSDictionary class]] ? [item objectForKey:@"url"] : nil;
            if (![url isKindOfClass:[NSString class]] || [url length] == 0)
                continue;
            NSMutableDictionary *subscription = [NSMutableDictionary dictionaryWithObjectsAndKeys:url, @"url", [self validLinesIn:[item objectForKey:@"items"]], @"lines", nil];
            for (NSString *key in [NSArray arrayWithObjects:@"title", @"name", nil])
            {
                id title = [item objectForKey:key];
                if ([title isKindOfClass:[NSString class]] && [title length] != 0) { subscription[@"title"] = title; break; }
            }
            [subscriptions addObject:subscription];
        }
    }
    return @{@"manual": manual, @"subscriptions": subscriptions};
}

+ (NSString *)fingerprintOf:(NSDictionary *)settings count:(NSUInteger *)countOut
{
    NSMutableArray *lines = [NSMutableArray arrayWithArray:settings[@"manual"]];
    for (NSDictionary *subscription in settings[@"subscriptions"])
    {
        [lines addObject:[@"@" stringByAppendingString:subscription[@"url"]]];
        [lines addObjectsFromArray:subscription[@"lines"]];
    }
    if (countOut != NULL)
        *countOut = [settings[@"manual"] count] + lines.count - [settings[@"subscriptions"] count] - [settings[@"manual"] count];
    NSString *joined = [[lines sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@"\n"];
    return [NSString stringWithFormat:@"%lu:%lu", (unsigned long)joined.length, (unsigned long)joined.hash];
}

+ (NSDictionary *)loadSettings
{
    NSData *store = [self fetchSelector:OGImportVlessCoreStore];
    NSData *key = [self fetchSelector:OGImportVlessCoreKey];
    NSData *plaintext = store != nil && key != nil ? [self decryptStore:store key:key] : nil;
    return plaintext != nil ? [self settingsFromStore:plaintext] : nil;
}

+ (BOOL)importSettings:(NSDictionary *)settings announce:(BOOL)announce
{
    NSUInteger count = [settings[@"manual"] count];
    for (NSDictionary *subscription in settings[@"subscriptions"])
        count += [subscription[@"lines"] count];
    if (count == 0 && [settings[@"subscriptions"] count] == 0)
    {
        if (announce)
            [OGToast showText:OGLocalized(@"VlessCore.Empty")];
        return NO;
    }
    NSString *error = nil;
    if (![[VLESSSubscriptions shared] mergeTransferredState:settings error:&error])
    {
        if (announce)
            [OGToast showText:OGReasonText(error)];
        return NO;
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:OGTransferDidFinishNotification object:nil];
    [OGToast showText:[NSString stringWithFormat:OGLocalized(@"VlessCore.Done"), (int)count, (int)[settings[@"subscriptions"] count]]];
    return YES;
}

+ (void)failed
{
    [OGToast showText:OGLocalized(@"VlessCore.NoAccess")];
}

+ (void)offerIfNeeded
{
    if (![self available])
        return;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSDictionary *settings = [self loadSettings];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            if (settings == nil)
                return;
            NSString *fingerprint = [self fingerprintOf:settings count:NULL];
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            if ([fingerprint isEqualToString:[defaults objectForKey:OGVlessCoreFingerprintKey]])
                return;
            [defaults setObject:fingerprint forKey:OGVlessCoreFingerprintKey];
            [defaults synchronize];
            [self importSettings:settings announce:NO];
        });
    });
}

+ (void)begin
{
    [OGToast showProgress:OGLocalized(@"Common.Loading")];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSDictionary *settings = [self loadSettings];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            [OGToast hideProgress];
            if (settings == nil)
                [self failed];
            else
                [self importSettings:settings announce:YES];
        });
    });
}

@end
