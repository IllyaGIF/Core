#import "OGUpdateState.h"
#import "OGUpdateManifest.h"

#import <errno.h>
#import <fcntl.h>
#import <notify.h>
#import <sys/stat.h>
#import <unistd.h>

const char *const OGUpdateStateNotification = "dev.IllyaGIF.OnegramCore.update";

NSString *const OGUpdatePhaseKey = @"phase";
NSString *const OGUpdateFailureKey = @"failure";
NSString *const OGUpdateVersionKey = @"version";
NSString *const OGUpdateBuildKey = @"build";
NSString *const OGUpdateSizeKey = @"size";
NSString *const OGUpdateProgressKey = @"progress";
NSString *const OGUpdateChangedKey = @"changedAt";
NSString *const OGUpdateCheckedKey = @"checkedAt";
NSString *const OGUpdateReadyKey = @"readyAt";
NSString *const OGUpdateAttemptsKey = @"attempts";
NSString *const OGUpdateSeenKey = @"seenRequest";
NSString *const OGUpdateAnsweredKey = @"answeredRequest";
NSString *const OGUpdateDetailKey = @"detail";

static const char OGUpdateStatePath[] = OGUpdateDirectory "/state.plist";
static const char OGUpdateManualPath[] = OGUpdateDirectory "/manual";
static const char OGUpdateReopenPath[] = OGUpdateDirectory "/reopen";
static const char OGUpdateRequestPath[] = OGUpdateDirectory "/request";

@implementation OGUpdateState

+ (void)prepare
{
    mkdir(OGUpdateDirectory, 0700);
    int descriptor = open(OGUpdateRequestPath, O_WRONLY | O_CREAT, 0600);
    if (descriptor < 0)
        NSLog(@"Update folder is unavailable: %s", strerror(errno));
    else
        close(descriptor);
}

+ (NSDictionary *)values
{
    return [NSDictionary dictionaryWithContentsOfFile:@(OGUpdateStatePath)] ?: @{};
}

+ (BOOL)saveValues:(NSDictionary *)values
{
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:values format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    BOOL saved = [data writeToFile:@(OGUpdateStatePath) options:NSDataWritingAtomic error:&error];
    if (!saved)
        NSLog(@"Update state was not saved: %@", error);
    notify_post(OGUpdateStateNotification);
    return saved;
}

+ (BOOL)automatic
{
    return access(OGUpdateManualPath, F_OK) != 0;
}

+ (void)setMark:(const char *)path present:(BOOL)present
{
    if (!present)
    {
        unlink(path);
        return;
    }
    mkdir(OGUpdateDirectory, 0700);
    int descriptor = open(path, O_WRONLY | O_CREAT, 0600);
    if (descriptor < 0)
        NSLog(@"Update setting was not saved: %s", strerror(errno));
    else
        close(descriptor);
}

+ (void)setAutomatic:(BOOL)automatic
{
    [self setMark:OGUpdateManualPath present:!automatic];
}

+ (void)setReopensApplication:(BOOL)reopens
{
    [self setMark:OGUpdateReopenPath present:reopens];
}

+ (BOOL)takeReopening
{
    return unlink(OGUpdateReopenPath) == 0;
}

+ (NSTimeInterval)sendRequest:(OGUpdateRequest)request
{
    uint8_t byte = (uint8_t)request;
    mkdir(OGUpdateDirectory, 0700);
    int descriptor = open(OGUpdateRequestPath, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    BOOL sent = descriptor >= 0 && write(descriptor, &byte, sizeof(byte)) == (ssize_t)sizeof(byte);
    if (!sent)
        NSLog(@"Update request was not sent: %s", strerror(errno));
    if (descriptor >= 0)
        close(descriptor);
    NSTimeInterval time = 0.0;
    return sent && [self requestSentAt:&time] == request ? time : 0.0;
}

+ (OGUpdateRequest)requestSentAt:(NSTimeInterval *)time
{
    uint8_t byte = OGUpdateRequestNone;
    struct stat info;
    int descriptor = open(OGUpdateRequestPath, O_RDONLY);
    BOOL known = descriptor >= 0 && fstat(descriptor, &info) == 0 && read(descriptor, &byte, sizeof(byte)) == (ssize_t)sizeof(byte);
    if (descriptor >= 0)
        close(descriptor);
    if (!known || byte > OGUpdateRequestInstall)
        return OGUpdateRequestNone;
    *time = (NSTimeInterval)info.st_mtimespec.tv_sec + (NSTimeInterval)info.st_mtimespec.tv_nsec / 1e9;
    return (OGUpdateRequest)byte;
}

@end
