#import "OGBackup.h"
#import "OGServerMarks.h"
#import "OGStyle.h"

#import "../shared/OGNetworkRules.h"
#import "../shared/OGRules.h"
#import "OGCoreTransfer.h"
#import "VLESSChain.h"
#import "VLESSSubscriptions.h"
#import "monocypher.h"

static NSString *const OGBackupDirectory = @"/var/mobile/Documents";
static NSString *const OGBackupExtension = @"corebackup";
static NSString *const OGBackupErrorDomain = @"OGBackup";
static NSString *const OGBackupSettingsKey = @"settings";
static NSString *const OGBackupRulesKey = @"rules";
static NSString *const OGBackupMarksKey = @"marks";
static const uint8_t OGBackupMark[4] = {'O', 'G', 'B', '1'};

enum {
    OGBackupSaltLength = 16,
    OGBackupNonceLength = 24,
    OGBackupMacLength = 16,
    OGBackupKeyLength = 32,
    OGBackupHeaderLength = 4 + OGBackupSaltLength + OGBackupNonceLength + OGBackupMacLength,
    OGBackupBlocks = 8192,
    OGBackupPasses = 3,
    OGBackupSizeLimit = 32 * 1024 * 1024
};

@implementation OGBackup

static NSError *OGBackupError(NSString *key)
{
    return [NSError errorWithDomain:OGBackupErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey: OGLocalized(key)}];
}

static BOOL OGBackupDeriveKey(NSString *password, const uint8_t *salt, uint8_t key[OGBackupKeyLength])
{
    NSData *text = [password dataUsingEncoding:NSUTF8StringEncoding];
    void *area = malloc((size_t)OGBackupBlocks * 1024);
    if (area == NULL)
        return NO;
    crypto_argon2_config config = {CRYPTO_ARGON2_ID, OGBackupBlocks, OGBackupPasses, 1};
    crypto_argon2_inputs inputs = {text.bytes, salt, (uint32_t)text.length, OGBackupSaltLength};
    crypto_argon2(key, OGBackupKeyLength, area, config, inputs, crypto_argon2_no_extras);
    free(area);
    return YES;
}

+ (BOOL)isBackup:(NSData *)data
{
    return data.length > OGBackupHeaderLength && data.length < OGBackupSizeLimit && memcmp(data.bytes, OGBackupMark, sizeof(OGBackupMark)) == 0;
}

+ (NSArray *)ruleKeys
{
    return [[[OGRules keys] arrayByAddingObjectsFromArray:[OGNetworkRules keys]] arrayByAddingObject:VLESSChainKey];
}

+ (NSDictionary *)rules
{
    NSMutableDictionary *rules = [NSMutableDictionary dictionary];
    for (NSString *key in [self ruleKeys])
    {
        id value = [[NSUserDefaults standardUserDefaults] objectForKey:key];
        if (value != nil)
            rules[key] = value;
    }
    return rules;
}

+ (NSString *)freePath
{
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM-dd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"Core-%@", [formatter stringFromDate:[NSDate date]]];
    return [[OGBackupDirectory stringByAppendingPathComponent:name] stringByAppendingPathExtension:OGBackupExtension];
}

+ (NSString *)saveWithPassword:(NSString *)password error:(NSError **)error
{
    NSDictionary *contents = @{OGBackupSettingsKey: [OGCoreTransfer settings], OGBackupRulesKey: [self rules], OGBackupMarksKey: [OGServerMarks snapshot]};
    NSData *plain = [NSPropertyListSerialization dataWithPropertyList:contents format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (plain == nil)
        return nil;
    NSMutableData *sealed = [NSMutableData dataWithLength:OGBackupHeaderLength + plain.length];
    uint8_t *bytes = sealed.mutableBytes;
    uint8_t *salt = bytes + sizeof(OGBackupMark), *nonce = salt + OGBackupSaltLength, *mac = nonce + OGBackupNonceLength;
    uint8_t key[OGBackupKeyLength];
    memcpy(bytes, OGBackupMark, sizeof(OGBackupMark));
    arc4random_buf(salt, OGBackupSaltLength + OGBackupNonceLength);
    if (!OGBackupDeriveKey(password, salt, key))
    {
        if (error != NULL)
            *error = OGBackupError(@"Backup.NoMemory");
        return nil;
    }
    crypto_aead_lock(bytes + OGBackupHeaderLength, mac, key, nonce, OGBackupMark, sizeof(OGBackupMark), plain.bytes, plain.length);
    crypto_wipe(key, sizeof(key));
    NSString *path = [self freePath];
    BOOL ready = [[NSFileManager defaultManager] createDirectoryAtPath:OGBackupDirectory withIntermediateDirectories:YES attributes:nil error:error];
    return ready && [sealed writeToFile:path options:NSDataWritingAtomic error:error] ? path : nil;
}

+ (NSDictionary *)openData:(NSData *)data password:(NSString *)password error:(NSError **)error
{
    const uint8_t *bytes = data.bytes;
    const uint8_t *salt = bytes + sizeof(OGBackupMark), *nonce = salt + OGBackupSaltLength, *mac = nonce + OGBackupNonceLength;
    NSMutableData *plain = [NSMutableData dataWithLength:data.length - OGBackupHeaderLength];
    uint8_t key[OGBackupKeyLength];
    if (!OGBackupDeriveKey(password, salt, key))
    {
        *error = OGBackupError(@"Backup.NoMemory");
        return nil;
    }
    int failure = crypto_aead_unlock(plain.mutableBytes, mac, key, nonce, OGBackupMark, sizeof(OGBackupMark), bytes + OGBackupHeaderLength, plain.length);
    crypto_wipe(key, sizeof(key));
    id contents = failure != 0 ? nil : [NSPropertyListSerialization propertyListWithData:plain options:NSPropertyListImmutable format:NULL error:NULL];
    if (![contents isKindOfClass:[NSDictionary class]])
    {
        *error = OGBackupError(failure != 0 ? @"Backup.WrongPassword" : @"Backup.Damaged");
        return nil;
    }
    return contents;
}

+ (BOOL)restoreData:(NSData *)data password:(NSString *)password error:(NSError **)error
{
    NSError *failure = nil;
    NSDictionary *contents = [self isBackup:data] ? [self openData:data password:password error:&failure] : nil;
    NSDictionary *settings = contents[OGBackupSettingsKey];
    NSDictionary *rules = contents[OGBackupRulesKey];
    if (failure == nil && ![settings isKindOfClass:[NSDictionary class]])
        failure = OGBackupError(@"Backup.Damaged");
    NSString *reason = nil;
    NSDictionary *servers = settings[@"vless"];
    if (failure == nil && [servers isKindOfClass:[NSDictionary class]] && ![[VLESSSubscriptions shared] restoreState:servers error:&reason])
        failure = [NSError errorWithDomain:OGBackupErrorDomain code:2 userInfo:@{NSLocalizedDescriptionKey: reason ?: OGLocalized(@"Backup.Damaged")}];
    if (failure == nil)
        [OGCoreTransfer applySettings:settings error:&failure];
    if (error != NULL)
        *error = failure;
    if (![rules isKindOfClass:[NSDictionary class]])
        return failure == nil;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSString *key in [self ruleKeys])
    {
        if (rules[key] != nil)
            [defaults setObject:rules[key] forKey:key];
    }
    [defaults synchronize];
    [OGServerMarks applySnapshot:contents[OGBackupMarksKey]];
    dispatch_async(dispatch_get_main_queue(), ^{ [[NSNotificationCenter defaultCenter] postNotificationName:OGRulesDidChangeNotification object:nil]; });
    return failure == nil;
}

@end
