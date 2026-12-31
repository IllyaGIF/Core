#import "VLESSSubscriptions.h"
#import "VLESSConfig.h"
#import "VLESSCertificateTrust.h"
#import "VLESSChain.h"
#import "OGCoreSeal.h"
#import "OGCoreVault.h"
#import "OGOnegramCore.h"
#import "OGCoreHTTPSFetch.h"
#import "OGCoreSocket.h"
#import "VLESSEncoding.h"
#import "VLESSHapp.h"
#import "VLESSIncy.h"
#include <sys/sysctl.h>
#import <fcntl.h>
#import <sys/file.h>
#import <unistd.h>
#import <Security/Security.h>
#import "OGCoreSupport.h"

NSString * const VLESSSubscriptionsDidChangeNotification = @"VLESSSubscriptionsDidChangeNotification";
NSString * const VLESSSubscriptionsInfoDidChangeNotification = @"VLESSSubscriptionsInfoDidChangeNotification";

static NSString * const kVLKeychainService = @"Onegram.VLESS";
static const NSTimeInterval kVLBlindRetry = 30.0;
static NSString * const kVLLegacyKeychainService = @"Onegram.DantePower";
static NSString * const kVLKeychainAccount = @"configuration";
static NSString * const kVLLegacySubsKey = @"power_subscriptions";
static NSString * const kVLLegacyManualKey = @"power_configs";
static const NSTimeInterval kVLRefreshEvery = 3600;          
static const NSTimeInterval kVLRetryAfterFailure = 10 * 60;
static const NSTimeInterval kVLRefreshCheckInterval = 60;
static NSString * const kVLUserAgentKey = @"userAgent";
static NSString * const kVLCustomTitleKey = @"customTitle";
static const NSInteger kVLSubscriptionFormat = 3;

static BOOL VLStringLines(id lines) {
    if (![lines isKindOfClass:[NSArray class]]) return NO;
    BOOL valid = YES;
    for (id line in lines) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        valid = [line isKindOfClass:[NSString class]] && [VLESSConfig configFromURI:line];
        [pool drain];
        if (!valid) break;
    }
    return valid;
}

static BOOL VLValidPremium(id premium) {
    if (![premium isKindOfClass:[NSDictionary class]]) return NO;
    id line = [premium objectForKey:@"line"];
    if (![[premium objectForKey:@"key"] isKindOfClass:[NSString class]] || ![line isKindOfClass:[NSString class]] || ![VLESSConfig configFromURI:line] ||
        ![[premium objectForKey:@"country"] isKindOfClass:[NSString class]] || ![[premium objectForKey:@"countryName"] isKindOfClass:[NSString class]]) return NO;
    id expire = [premium objectForKey:@"expire"];
    if (expire && ![expire isKindOfClass:[NSNumber class]]) return NO;
    id countries = [premium objectForKey:@"countries"];
    if (![countries isKindOfClass:[NSArray class]]) return NO;
    for (id country in countries) {
        if (![country isKindOfClass:[NSDictionary class]] || ![[country objectForKey:@"code"] isKindOfClass:[NSString class]] ||
            ![[country objectForKey:@"name"] isKindOfClass:[NSString class]]) return NO;
        id flag = [country objectForKey:@"flag"];
        if (flag && ![flag isKindOfClass:[NSString class]]) return NO;
    }
    return YES;
}

static BOOL VLValidState(id value) {
    if (![value isKindOfClass:[NSDictionary class]] || !VLStringLines([value objectForKey:@"manual"])) return NO;
    id deviceID = [value objectForKey:@"deviceID"];
    if (deviceID && (![deviceID isKindOfClass:[NSString class]] || ![deviceID length])) return NO;
    id installation = [value objectForKey:@"premiumInstallation"];
    if (installation && (![installation isKindOfClass:[NSString class]] || ![installation length])) return NO;
    id premium = [value objectForKey:@"premium"];
    if (premium && !VLValidPremium(premium)) return NO;
    id selected = [value objectForKey:@"selected"];
    if (selected && ![selected isKindOfClass:[NSString class]]) return NO;
    id subscriptions = [value objectForKey:@"subscriptions"];
    if (![subscriptions isKindOfClass:[NSArray class]]) return NO;
    for (id sub in subscriptions) {
        if (![sub isKindOfClass:[NSDictionary class]] || ![[sub objectForKey:@"url"] isKindOfClass:[NSString class]] ||
            !VLStringLines([sub objectForKey:@"lines"])) return NO;
        for (NSString *key in [NSArray arrayWithObjects:@"fetchedAt", @"triedAt", @"upload", @"download", @"total", @"expire", @"updateInterval", @"format", nil]) {
            id number = [sub objectForKey:key];
            if (number && ![number isKindOfClass:[NSNumber class]]) return NO;
        }
        for (NSString *key in [NSArray arrayWithObjects:@"lastError", @"title", @"announce", @"supportURL", @"siteURL", @"skipped", @"routing", kVLUserAgentKey, kVLCustomTitleKey, nil]) {
            id text = [sub objectForKey:key];
            if (text && ![text isKindOfClass:[NSString class]]) return NO;
        }
    }
    return YES;
}

static NSString *VLCanonURL(NSString *url) {
    return url ? [url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
}

static void VLTombstoneAdd(NSMutableDictionary *state, NSString *bucket, NSString *value) {
    if (!value.length) return;
    NSMutableDictionary *removed = [NSMutableDictionary dictionaryWithDictionary:[state objectForKey:@"removed"] ?: [NSDictionary dictionary]];
    NSMutableArray *list = [NSMutableArray arrayWithArray:[removed objectForKey:bucket]];
    [list removeObject:value];
    [list addObject:value];
    while (list.count > 400) [list removeObjectAtIndex:0];
    [removed setObject:list forKey:bucket];
    [state setObject:removed forKey:@"removed"];
}

static void VLTombstoneDrop(NSMutableDictionary *state, NSString *bucket, NSString *value) {
    NSDictionary *existing = [state objectForKey:@"removed"];
    if (![existing objectForKey:bucket]) return;
    NSMutableDictionary *removed = [NSMutableDictionary dictionaryWithDictionary:existing];
    NSMutableArray *list = [NSMutableArray arrayWithArray:[removed objectForKey:bucket]];
    [list removeObject:value];
    if (list.count) [removed setObject:list forKey:bucket];
    else [removed removeObjectForKey:bucket];
    if (removed.count) [state setObject:removed forKey:@"removed"];
    else [state removeObjectForKey:@"removed"];
}

static BOOL VLEquivalentValues(id first, id second) {
    if (first == second) return YES;
    if ([first isKindOfClass:[NSNumber class]] && [second isKindOfClass:[NSNumber class]])
        return [(NSNumber *)first compare:second] == NSOrderedSame;
    if ([first isKindOfClass:[NSArray class]] && [second isKindOfClass:[NSArray class]]) {
        if ([first count] != [second count]) return NO;
        for (NSUInteger i = 0; i < [first count]; i++)
            if (!VLEquivalentValues([first objectAtIndex:i], [second objectAtIndex:i])) return NO;
        return YES;
    }
    if ([first isKindOfClass:[NSDictionary class]] && [second isKindOfClass:[NSDictionary class]]) {
        if ([first count] != [second count]) return NO;
        for (id key in first) if (!VLEquivalentValues([first objectForKey:key], [second objectForKey:key])) return NO;
        return YES;
    }
    return [first isEqual:second];
}

static NSString *VLLineWithoutExtra(NSString *line) {
    NSRange start = [line rangeOfString:@"?extra="];
    if (start.location == NSNotFound) start = [line rangeOfString:@"&extra="];
    if (start.location == NSNotFound) return nil;
    NSUInteger from = NSMaxRange(start);
    NSRange end = [line rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"&#"]
                                        options:0 range:NSMakeRange(from, line.length - from)];
    NSUInteger to = end.location == NSNotFound ? line.length : end.location;
    return [line stringByReplacingCharactersInRange:NSMakeRange(from, to - from) withString:@""];
}

static NSString *VLEquivalentLine(NSString *line, NSArray *lines) {
    NSString *base = VLLineWithoutExtra(line);
    if (!base) return nil;
    VLESSConfig *config = [VLESSConfig configFromURI:line];
    NSDictionary *extra = config.extra;
    if (!extra) return nil;
    for (NSString *candidate in lines) {
        if (![VLLineWithoutExtra(candidate) isEqualToString:base]) continue;
        VLESSConfig *candidateConfig = [VLESSConfig configFromURI:candidate];
        if (VLEquivalentValues(extra, candidateConfig.extra)) return candidate;
    }
    return nil;
}

static NSArray *VLReadableLines(id lines) {
    if (![lines isKindOfClass:[NSArray class]]) return [NSArray array];
    NSMutableArray *readable = [NSMutableArray arrayWithCapacity:[lines count]];
    for (id line in lines) if ([VLESSConfig configFromURI:line]) [readable addObject:line];
    return readable;
}

static NSDictionary *VLReadableState(id value) {
    if (VLValidState(value)) return value;
    if (![value isKindOfClass:[NSDictionary class]]) return nil;
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:value];
    [state setObject:VLReadableLines([value objectForKey:@"manual"]) forKey:@"manual"];
    id stored = [value objectForKey:@"subscriptions"];
    if ([stored isKindOfClass:[NSArray class]]) {
        NSMutableArray *subscriptions = [NSMutableArray arrayWithCapacity:[stored count]];
        for (id item in stored) {
            if (![item isKindOfClass:[NSDictionary class]]) return nil;
            NSMutableDictionary *subscription = [NSMutableDictionary dictionaryWithDictionary:item];
            [subscription setObject:VLReadableLines([item objectForKey:@"lines"]) forKey:@"lines"];
            [subscriptions addObject:subscription];
        }
        [state setObject:subscriptions forKey:@"subscriptions"];
    }
    return VLValidState(state) ? state : nil;
}

typedef struct {
    NSMutableData *body;
    NSMutableDictionary *headers;
} VLSubscriptionFetch;

static void VLSubscriptionReceiveHeader(void *context, const char *name, const char *value) {
    VLSubscriptionFetch *fetch = context;
    NSString *key = [[NSString stringWithUTF8String:name] lowercaseString];
    NSString *text = [NSString stringWithUTF8String:value];
    if (key && text) [fetch->headers setObject:text forKey:key];
}

static int VLSubscriptionReceiveBody(void *context, const uint8_t *bytes, size_t length, int64_t expectedLength) {
    VLSubscriptionFetch *fetch = context;
    [fetch->body appendBytes:bytes length:length];
    return 0;
}

static NSString *VLSubscriptionFailure(OGCoreFetchStatus status) {
    if (status != OGCoreFetchStatusOK && !OGCoreSocketHasNetwork()) return @"Нет интернета. Подключите телефон к Wi-Fi или мобильной сети";
    switch (status) {
        case OGCoreFetchStatusResolve: return @"Не удалось узнать адрес сервера подписки. Проверьте интернет и ссылку";
        case OGCoreFetchStatusConnect: return @"Не удалось подключиться к серверу подписки";
        case OGCoreFetchStatusTLS: return @"Не удалось установить защищённое соединение с сервером подписки";
        case OGCoreFetchStatusCertificate: return @"Сертификат сервера подписки не прошёл проверку";
        case OGCoreFetchStatusTimeout: return @"Истекло время загрузки подписки";
        case OGCoreFetchStatusTooLarge: return @"Подписка превышает 4 МБ";
        default: return @"Не удалось загрузить подписку";
    }
}

static NSString *VLSubscriptionSystemVersion(void) {
    NSDictionary *system = [NSDictionary dictionaryWithContentsOfFile:@"/System/Library/CoreServices/SystemVersion.plist"];
    NSString *version = [system objectForKey:@"ProductVersion"];
    return [version isKindOfClass:[NSString class]] && version.length ? version : @"0";
}

static NSString *VLSubscriptionDeviceModel(void) {
    char model[64];
    size_t length = sizeof(model);
    if (sysctlbyname("hw.machine", model, &length, NULL, 0) != 0 || !length) return @"iPhone";
    model[sizeof(model) - 1] = 0;
    return [NSString stringWithUTF8String:model] ?: @"iPhone";
}

static NSURL *VLSubscriptionAddress(NSString *text, BOOL *happ, NSString **name) {
    NSString *address = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    *happ = NO;
    if (name) *name = nil;
    if ([VLESSIncy isLink:address] && !(address = [VLESSIncy sourceOfLink:address name:name])) return nil;
    *happ = [VLESSHapp isLink:address];
    if (*happ && [VLESSHapp resolveLink:address text:&address] != VLHappContentSubscription) return nil;
    NSURL *url = [NSURL URLWithString:address];
    BOOL cleartext = [url.scheme.lowercaseString isEqualToString:@"http"];
    if (!url.host.length || url.user.length || url.password.length || (!cleartext && ![url.scheme.lowercaseString isEqualToString:@"https"])) return nil;
    return cleartext && url.path.length < 2 && !url.query.length ? nil : url;
}

static NSData *VLSubscriptionDownload(NSURL *url, NSString *agent, NSString *deviceID, uint16_t socksPort,
                                      NSInteger *statusCode, NSDictionary **headers, BOOL *unreachable, NSString **error) {
    NSURL *current = url;
    BOOL allowsCleartext = [url.scheme.lowercaseString isEqualToString:@"http"];
    *unreachable = NO;
    for (NSUInteger hop = 0; hop <= 5; hop++) {
        NSNumber *portNumber = current.port;
        BOOL cleartext = allowsCleartext && [current.scheme.lowercaseString isEqualToString:@"http"];
        NSInteger port = portNumber ? [portNumber integerValue] : cleartext ? 80 : 443;
        if ((!cleartext && ![current.scheme.lowercaseString isEqualToString:@"https"]) || !current.host.length ||
            current.user.length || current.password.length || port < 1 || port > 65535) {
            *error = hop ? @"Недопустимое перенаправление подписки" : @"Нужна ссылка подписки https:// без имени пользователя и пароля";
            return nil;
        }
        NSString *path = [(NSString *)CFURLCopyPath((CFURLRef)current) autorelease];
        NSString *query = [(NSString *)CFURLCopyQueryString((CFURLRef)current, NULL) autorelease];
        NSString *resource = path.length ? path : @"/";
        if (query.length) resource = [resource stringByAppendingFormat:@"?%@", query];
        NSArray *lines = [NSArray arrayWithObjects:
            [NSString stringWithFormat:@"User-Agent: %@", agent],
            [NSString stringWithFormat:@"x-hwid: %@", deviceID],
            @"x-device-os: iOS",
            [NSString stringWithFormat:@"x-ver-os: %@", VLSubscriptionSystemVersion()],
            [NSString stringWithFormat:@"x-device-model: %@", VLSubscriptionDeviceModel()],
            @"Accept: text/plain, application/json;q=0.9, */*;q=0.1", nil];
        const char *fields[7];
        for (NSUInteger i = 0; i < lines.count; i++) fields[i] = [[lines objectAtIndex:i] UTF8String];
        fields[lines.count] = NULL;
        VLSubscriptionFetch fetch;
        fetch.body = [NSMutableData data];
        fetch.headers = [NSMutableDictionary dictionary];
        OGCoreFetchRequest request;
        memset(&request, 0, sizeof(request));
        request.host = [current.host UTF8String];
        request.port = (uint16_t)port;
        request.path = [resource UTF8String];
        request.headers = fields;
        request.idleTimeoutSeconds = 20;
        request.maximumBodyLength = 4 * 1024 * 1024;
        request.receiveBody = VLSubscriptionReceiveBody;
        request.receiveHeader = VLSubscriptionReceiveHeader;
        request.context = &fetch;
        request.socksPort = socksPort;
        request.cleartext = cleartext;
        OGCoreFetchHead head;
        OGCoreFetchStatus status = OGCoreHTTPSFetch(&request, &head);
        if (status != OGCoreFetchStatusOK) {
            *unreachable = status == OGCoreFetchStatusResolve || status == OGCoreFetchStatusConnect ||
                status == OGCoreFetchStatusTLS || status == OGCoreFetchStatusIO ||
                status == OGCoreFetchStatusTimeout || status == OGCoreFetchStatusProtocol;
            *error = VLSubscriptionFailure(status);
            return nil;
        }
        if ((head.statusCode == 301 || head.statusCode == 302 || head.statusCode == 303 ||
             head.statusCode == 307 || head.statusCode == 308) && head.location[0]) {
            NSString *location = [NSString stringWithUTF8String:head.location];
            current = location ? [[NSURL URLWithString:location relativeToURL:current] absoluteURL] : nil;
            if (!current) {
                *error = @"Недопустимое перенаправление подписки";
                return nil;
            }
            continue;
        }
        *statusCode = head.statusCode;
        *headers = fetch.headers;
        return fetch.body;
    }
    *error = @"Недопустимое перенаправление подписки";
    return nil;
}

static BOOL VLIntervalPassed(NSTimeInterval since, NSTimeInterval interval, NSTimeInterval now) {
    return now < since || now - since >= interval;
}

@implementation VLESSSubscriptions {
    dispatch_queue_t _queue;       
    volatile BOOL _refreshing;
    NSTimeInterval _lastAttempt;
    NSDictionary *_state;
    NSError *_storageError;
    BOOL _blind;
    BOOL _merging;
    NSTimeInterval _retryAt;
}

+ (VLESSSubscriptions *)shared {
    static VLESSSubscriptions *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[VLESSSubscriptions alloc] init]; });
    return s;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("org.onegram.vless.subscriptions", NULL);
        [self loadState];
    }
    return self;
}

static NSError *VLStorageError(OSStatus status) {
    NSString *text = [NSString stringWithFormat:@"Связка ключей недоступна: OSStatus %d", (int)status];
    return [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:[NSDictionary dictionaryWithObject:text forKey:NSLocalizedDescriptionKey]];
}

- (void)mergeEarlierData:(NSData *)data {
    NSDictionary *state = VLReadableState([NSPropertyListSerialization propertyListFromData:data mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL]);
    if (_merging || !state) return;
    _merging = YES;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        BOOL merged = [self mergeTransferredState:state error:NULL];
        @synchronized (self) { _merging = NO; }
        OGCoreNote(@"[store] servers from the keychain %@", merged ? @"were added" : @"were not added");
        [pool drain];
    });
}

- (void)loadState {
    [_storageError release];
    _storageError = nil;
    _blind = NO;
    NSData *stored = nil, *earlier = nil;
    OSStatus status = OGCoreVaultRead(kVLLegacyKeychainService, kVLKeychainService, kVLKeychainAccount, &stored, &earlier);
    if (status == OGCoreVaultLocked) {
        _storageError = [[NSError errorWithDomain:NSOSStatusErrorDomain code:errSecNotAvailable userInfo:
            [NSDictionary dictionaryWithObject:@"Не удалось получить ключ к сохранённым серверам. Перезагрузите устройство" forKey:NSLocalizedDescriptionKey]] retain];
    } else if (status == errSecSuccess || status == OGCoreVaultUnreadable) {
        NSDictionary *state = stored == nil ? nil : VLReadableState([NSPropertyListSerialization propertyListFromData:stored mutabilityOption:NSPropertyListImmutable format:NULL errorDescription:NULL]);
        if (state) _state = [state copy];
        else _storageError = [[NSError errorWithDomain:@"Onegram.VLESS" code:2 userInfo:[NSDictionary dictionaryWithObject:@"Не удалось прочитать сохранённые настройки VLESS" forKey:NSLocalizedDescriptionKey]] retain];
        if (state && earlier) [self mergeEarlierData:earlier];
    } else if (status == errSecNotAvailable && OGCoreSealHelperAnswers()) {
        _state = [[NSDictionary alloc] initWithObjectsAndKeys:[NSArray array], @"manual", [NSArray array], @"subscriptions", nil];
        _blind = YES;
        _retryAt = [NSProcessInfo processInfo].systemUptime + kVLBlindRetry;
    } else if (status == errSecItemNotFound) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSDictionary *state = [NSDictionary dictionaryWithObjectsAndKeys:
            [defaults objectForKey:kVLLegacyManualKey] ?: [NSArray array], @"manual",
            [defaults objectForKey:kVLLegacySubsKey] ?: [NSArray array], @"subscriptions", nil];
        if ([self saveState:VLReadableState(state) error:NULL]) {
            [defaults removeObjectForKey:kVLLegacyManualKey];
            [defaults removeObjectForKey:kVLLegacySubsKey];
            [defaults synchronize];
        }
    } else _storageError = [VLStorageError(status) retain];
}

- (BOOL)linesOfState:(NSDictionary *)state matchState:(NSDictionary *)other {
    NSString *selected = [state objectForKey:@"selected"];
    NSString *otherSelected = [other objectForKey:@"selected"];
    return [[self configurationLinesInState:state] isEqual:[self configurationLinesInState:other]] &&
        (selected == otherSelected || [selected isEqual:otherSelected]);
}

- (void)reloadStoredState {
    @synchronized (self) {
        NSDictionary *previous = [_state autorelease];
        _state = nil;
        [self loadState];
        if (previous && (_blind || !_state)) {
            [_state release];
            _state = [previous retain];
        }
        if ([previous isEqual:_state]) return;
        SEL notice = [self linesOfState:previous matchState:_state] ? @selector(postInfoChange) : @selector(postChange);
        [self performSelectorOnMainThread:notice withObject:nil waitUntilDone:NO];
    }
}

- (NSDictionary *)currentState {
    if (!_state && [_storageError.domain isEqualToString:NSOSStatusErrorDomain]) [self loadState];
    else if (_blind && [NSProcessInfo processInfo].systemUptime >= _retryAt) {
        _retryAt = [NSProcessInfo processInfo].systemUptime + kVLBlindRetry;
        [self reloadStoredState];
    }
    return _state;
}

- (BOOL)stateAvailable:(NSString **)error {
    if ([self currentState]) return YES;
    if (error) *error = _storageError.localizedDescription ?: @"Настройки VLESS недоступны";
    return NO;
}

- (void)dealloc {
    dispatch_release(_queue);
    [_state release];
    [_storageError release];
    [super dealloc];
}

- (NSError *)storageError {
    @synchronized (self) {
        return [self currentState] ? nil : [[_storageError retain] autorelease];
    }
}

- (void)postChange {
    [[NSNotificationCenter defaultCenter] postNotificationName:VLESSSubscriptionsDidChangeNotification object:self];
}

- (void)postInfoChange {
    [[NSNotificationCenter defaultCenter] postNotificationName:VLESSSubscriptionsInfoDidChangeNotification object:self];
}

- (NSArray *)configurationLinesInState:(NSDictionary *)state {
    NSMutableArray *lines = [NSMutableArray arrayWithArray:[state objectForKey:@"manual"] ?: [NSArray array]];
    NSString *premium = [[state objectForKey:@"premium"] objectForKey:@"line"];
    if (premium) [lines addObject:premium];
    for (NSDictionary *subscription in [state objectForKey:@"subscriptions"]) [lines addObjectsFromArray:[subscription objectForKey:@"lines"]];
    return lines;
}

static void VLStoreUnlock(int *descriptor) {
    if (*descriptor < 0) return;
    flock(*descriptor, LOCK_UN);
    close(*descriptor);
}

- (int)lockStore {
    NSString *directory = [[NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) objectAtIndex:0] stringByAppendingPathComponent:@"OnegramCore"];
    int descriptor = open([[directory stringByAppendingPathComponent:@"servers.lock"] fileSystemRepresentation], O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (descriptor < 0) {
        OGCoreLog(@"[vless] server list is not locked: %s", strerror(errno));
        return -1;
    }
    while (flock(descriptor, LOCK_EX) != 0 && errno == EINTR) {}
    [self reloadStoredState];
    return descriptor;
}

- (BOOL)saveState:(NSDictionary *)state error:(NSString **)error {
    if (!VLValidState(state)) {
        if (!_state && !_storageError) _storageError = [[NSError errorWithDomain:@"Onegram.VLESS" code:2 userInfo:
            [NSDictionary dictionaryWithObject:@"Повреждены настройки VLESS" forKey:NSLocalizedDescriptionKey]] retain];
        if (error) *error = @"Повреждены настройки VLESS";
        return NO;
    }
    if (!_state && _storageError) { if (error) *error = _storageError.localizedDescription; return NO; }
    NSString *selected = [state objectForKey:@"selected"];
    NSArray *configurationLines = selected ? [self configurationLinesInState:state] : nil;
    if (selected && ![configurationLines containsObject:selected]) {
        NSMutableDictionary *normalized = [NSMutableDictionary dictionaryWithDictionary:state];
        NSString *equivalent = VLEquivalentLine(selected, configurationLines);
        if (equivalent) [normalized setObject:equivalent forKey:@"selected"];
        else [normalized removeObjectForKey:@"selected"];
        state = normalized;
    }
    BOOL infoChanged = ![[state objectForKey:@"subscriptions"] isEqual:[_state objectForKey:@"subscriptions"]] ||
        !([[state objectForKey:@"premium"] isEqual:[_state objectForKey:@"premium"]] || (![state objectForKey:@"premium"] && ![_state objectForKey:@"premium"]));
    BOOL changed = ![self linesOfState:state matchState:_state];
    NSString *description = nil;
    NSData *data = [NSPropertyListSerialization dataFromPropertyList:state format:NSPropertyListBinaryFormat_v1_0 errorDescription:&description];
    OSStatus status = errSecParam;
    if (data) {
        status = OGCoreVaultStore(kVLKeychainService, kVLKeychainAccount, data);
    }
    [_storageError release];
    _storageError = nil;
    if (status == errSecSuccess) {
        [_state release];
        _state = [state copy];
        if (changed) [self performSelectorOnMainThread:@selector(postChange) withObject:nil waitUntilDone:NO];
        else if (infoChanged) [self performSelectorOnMainThread:@selector(postInfoChange) withObject:nil waitUntilDone:NO];
    } else {
        _storageError = [description ? [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:[NSDictionary dictionaryWithObject:description forKey:NSLocalizedDescriptionKey]] : VLStorageError(status) retain];
        if (error) *error = _storageError.localizedDescription;
    }
    [description release];
    return status == errSecSuccess;
}

- (NSDictionary *)transferableState {
    @synchronized (self) {
        return [[[self currentState] retain] autorelease];
    }
}

- (BOOL)mergeTransferredState:(NSDictionary *)transferred error:(NSString **)error {
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        if (![self stateAvailable:error]) return NO;
        if (!VLValidState(transferred)) { if (error) *error = @"Повреждены настройки VLESS"; return NO; }
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:transferred];
        for (NSString *key in [NSArray arrayWithObjects:@"deviceID", @"premiumInstallation", @"premium", @"removed", nil]) {
            id existing = [_state objectForKey:key];
            if (existing) [state setObject:existing forKey:key];
        }
        NSDictionary *tombstones = [_state objectForKey:@"removed"];
        NSSet *deadLines = [NSSet setWithArray:[tombstones objectForKey:@"lines"] ?: [NSArray array]];
        NSSet *deadURLs = [NSSet setWithArray:[tombstones objectForKey:@"urls"] ?: [NSArray array]];
        NSMutableArray *manual = [NSMutableArray arrayWithArray:[_state objectForKey:@"manual"]];
        for (NSString *line in [transferred objectForKey:@"manual"]) if (![manual containsObject:line] && ![deadLines containsObject:line]) [manual addObject:line];
        [state setObject:manual forKey:@"manual"];
        NSMutableArray *subscriptions = [NSMutableArray arrayWithArray:[_state objectForKey:@"subscriptions"]];
        for (NSDictionary *subscription in [transferred objectForKey:@"subscriptions"])
            if (![[subscriptions valueForKey:@"url"] containsObject:[subscription objectForKey:@"url"]] && ![deadURLs containsObject:VLCanonURL([subscription objectForKey:@"url"])]) [subscriptions addObject:subscription];
        [state setObject:subscriptions forKey:@"subscriptions"];
        NSString *chosen = [state objectForKey:@"selected"];
        NSArray *available = [self configurationLinesInState:state];
        BOOL usable = chosen && ([available containsObject:chosen] || VLEquivalentLine(chosen, available));
        if (!usable && [_state objectForKey:@"selected"]) [state setObject:[_state objectForKey:@"selected"] forKey:@"selected"];
        return [self saveState:state error:error];
    }
}

- (NSString *)subscriptionDeviceID:(NSString **)error {
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        NSString *identifier = [[self currentState] objectForKey:@"deviceID"];
        if (identifier.length) return [[identifier retain] autorelease];
        if (!_state || _storageError) {
            if (error) *error = _storageError.localizedDescription ?: @"Настройки VLESS недоступны";
            return nil;
        }
        CFUUIDRef uuid = CFUUIDCreate(NULL);
        if (!uuid) { if (error) *error = @"Не удалось создать идентификатор подписки"; return nil; }
        NSString *generated = [(NSString *)CFUUIDCreateString(NULL, uuid) autorelease];
        CFRelease(uuid);
        if (!generated.length) { if (error) *error = @"Не удалось создать идентификатор подписки"; return nil; }
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:_state];
        [state setObject:generated forKey:@"deviceID"];
        return [self saveState:state error:error] ? generated : nil;
    }
}

- (NSString *)premiumInstallation:(NSString **)error {
    @synchronized (self) {
        NSString *identifier = [[self currentState] objectForKey:@"premiumInstallation"];
        if (identifier.length) return [[identifier retain] autorelease];
        if (!_state || _storageError) {
            if (error) *error = _storageError.localizedDescription ?: @"Настройки VLESS недоступны";
            return nil;
        }
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        identifier = [_state objectForKey:@"premiumInstallation"];
        if (identifier.length) return [[identifier retain] autorelease];
        CFUUIDRef uuid = CFUUIDCreate(NULL);
        if (!uuid) { if (error) *error = @"Не удалось создать идентификатор устройства"; return nil; }
        NSString *generated = [[(NSString *)CFUUIDCreateString(NULL, uuid) autorelease] lowercaseString];
        CFRelease(uuid);
        if (!generated.length) { if (error) *error = @"Не удалось создать идентификатор устройства"; return nil; }
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:_state];
        [state setObject:generated forKey:@"premiumInstallation"];
        return [self saveState:state error:error] ? generated : nil;
    }
}

- (NSDictionary *)premium {
    @synchronized (self) { return [[[[self currentState] objectForKey:@"premium"] retain] autorelease]; }
}

- (BOOL)storePremium:(NSDictionary *)premium error:(NSString **)error {
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self currentState] ?: [NSDictionary dictionary]];
        NSString *previous = [[state objectForKey:@"premium"] objectForKey:@"line"];
        NSString *line = [premium objectForKey:@"line"];
        if (premium) [state setObject:premium forKey:@"premium"];
        else [state removeObjectForKey:@"premium"];
        if (previous && [[state objectForKey:@"selected"] isEqualToString:previous]) {
            if (line) [state setObject:line forKey:@"selected"];
            else [state removeObjectForKey:@"selected"];
        }
        return [self saveState:state error:error];
    }
}

- (NSArray *)stored { return [[self currentState] objectForKey:@"subscriptions"] ?: [NSArray array]; }

- (BOOL)store:(NSArray *)subs error:(NSString **)error {
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self currentState] ?: [NSDictionary dictionary]];
    [state setObject:subs forKey:@"subscriptions"];
    return [self saveState:state error:error];
}

- (NSString *)selectedLine {
    @synchronized (self) { return [[[[self currentState] objectForKey:@"selected"] retain] autorelease]; }
}

- (BOOL)selectLine:(NSString *)line error:(NSString **)error {
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        if (line && ![[self allLines] containsObject:line]) { if (error) *error = @"Сервер отсутствует в списке"; return NO; }
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self currentState] ?: [NSDictionary dictionary]];
        if (line) [state setObject:line forKey:@"selected"];
        else [state removeObjectForKey:@"selected"];
        return [self saveState:state error:error];
    }
}

- (NSArray *)manualLines {
    @synchronized (self) { return [[[[self currentState] objectForKey:@"manual"] retain] autorelease] ?: [NSArray array]; }
}

- (BOOL)addText:(NSString *)text skipped:(NSString **)skipped error:(NSString **)error {
    NSString *omitted = nil;
    NSArray *lines = [VLESSConfig linesFromText:text skipped:&omitted];
    if (skipped) *skipped = omitted;
    if (!lines.count) {
        if (error) *error = omitted ? [NSString stringWithFormat:@"Не найдено поддерживаемых ссылок на серверы (%@)", omitted] : @"Не найдено поддерживаемых ссылок на серверы";
        return NO;
    }
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        if (![self stateAvailable:error]) return NO;
        NSMutableArray *manual = [NSMutableArray arrayWithArray:[self manualLines]];
        for (NSString *line in lines) if (![manual containsObject:line]) [manual addObject:line];
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self currentState] ?: [NSDictionary dictionary]];
        [state setObject:manual forKey:@"manual"];
        for (NSString *line in lines) VLTombstoneDrop(state, @"lines", line);
        return [self saveState:state error:error];
    }
}

- (BOOL)replaceManualLine:(NSString *)line withLine:(NSString *)replacement error:(NSString **)error {
    VLESSConfig *config = [VLESSConfig configFromURI:replacement];
    NSString *reason = config ? [config unsupportedReason] : @"Ссылка не распознана";
    if (reason) { if (error) *error = reason; return NO; }
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        if (![self stateAvailable:error]) return NO;
        NSMutableArray *manual = [NSMutableArray arrayWithArray:[self manualLines]];
        NSUInteger at = line ? [manual indexOfObject:line] : NSNotFound;
        [manual removeObject:replacement];
        if (line && at != NSNotFound) {
            at = [line isEqualToString:replacement] ? MIN(at, manual.count) : [manual indexOfObject:line];
            if (![line isEqualToString:replacement]) [manual removeObjectAtIndex:at];
        } else at = manual.count;
        [manual insertObject:replacement atIndex:at];
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self currentState] ?: [NSDictionary dictionary]];
        [state setObject:manual forKey:@"manual"];
        if (line && [[state objectForKey:@"selected"] isEqualToString:line]) [state setObject:replacement forKey:@"selected"];
        VLTombstoneDrop(state, @"lines", replacement);
        if (![self saveState:state error:error]) return NO;
        NSString *relay = [VLESSChain relayLineForLine:line];
        if (relay && ![[VLESSConfig identityOfLine:line] isEqualToString:[VLESSConfig identityOfLine:replacement]]) {
            [VLESSChain setRelayLine:nil forLine:line];
            if (![VLESSChain reasonLine:replacement cannotUseRelay:relay]) [VLESSChain setRelayLine:relay forLine:replacement];
        }
        return YES;
    }
}

- (BOOL)restoreState:(NSDictionary *)restored error:(NSString **)error {
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        if (![self stateAvailable:error]) return NO;
        if (!VLValidState(restored)) { if (error) *error = @"Повреждены настройки VLESS"; return NO; }
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self currentState] ?: [NSDictionary dictionary]];
        for (NSString *line in [restored objectForKey:@"manual"]) VLTombstoneDrop(state, @"lines", line);
        for (NSDictionary *subscription in [restored objectForKey:@"subscriptions"]) VLTombstoneDrop(state, @"urls", VLCanonURL([subscription objectForKey:@"url"]));
        if (![self saveState:state error:error]) return NO;
    }
    return [self mergeTransferredState:restored error:error];
}

- (BOOL)removeManualLine:(NSString *)line error:(NSString **)error {
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        if (![self stateAvailable:error]) return NO;
        NSMutableArray *manual = [NSMutableArray arrayWithArray:[self manualLines]];
        [manual removeObject:line];
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self currentState] ?: [NSDictionary dictionary]];
        [state setObject:manual forKey:@"manual"];
        VLTombstoneAdd(state, @"lines", line);
        if (![self saveState:state error:error]) return NO;
        [[VLESSCertificateTrust shared] forgetConfig:[VLESSConfig configFromURI:line]];
        if ([VLESSChain relayLineForLine:line]) [VLESSChain setRelayLine:nil forLine:line];
        return YES;
    }
}

- (NSArray *)allLines {
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSArray *manual = [self manualLines];
    for (NSString *l in manual) if (![seen containsObject:l]) { [seen addObject:l]; [out addObject:l]; }
    NSString *premium = [[self premium] objectForKey:@"line"];
    if (premium && ![seen containsObject:premium]) { [seen addObject:premium]; [out addObject:premium]; }
    @synchronized (self) {
        for (NSDictionary *sub in [self stored]) {
            for (NSString *l in [sub objectForKey:@"lines"]) {
                if (![seen containsObject:l]) { [seen addObject:l]; [out addObject:l]; }
            }
        }
    }
    return out;
}

- (NSArray *)subscriptions {
    NSMutableArray *out = [NSMutableArray array];
    @synchronized (self) {
        for (NSDictionary *sub in [self stored]) {
            NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:sub];
            [d setObject:@([[sub objectForKey:@"lines"] count]) forKey:@"count"];
            if ([[sub objectForKey:kVLCustomTitleKey] length]) [d setObject:[sub objectForKey:kVLCustomTitleKey] forKey:@"title"];
            [out addObject:d];
        }
    }
    return out;
}

- (BOOL)removeAtIndex:(NSUInteger)index error:(NSString **)error {
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        if (![self stateAvailable:error]) return NO;
        NSMutableArray *subs = [NSMutableArray arrayWithArray:[self stored]];
        if (index >= subs.count) return NO;
        NSString *url = [[subs objectAtIndex:index] objectForKey:@"url"];
        [subs removeObjectAtIndex:index];
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self currentState] ?: [NSDictionary dictionary]];
        [state setObject:subs forKey:@"subscriptions"];
        VLTombstoneAdd(state, @"urls", VLCanonURL(url));
        return [self saveState:state error:error];
    }
}

static NSArray *VLSubscriptionInfoKeys(void) {
    return [NSArray arrayWithObjects:@"title", @"upload", @"download", @"total", @"expire", @"announce", @"supportURL", @"siteURL", @"updateInterval", @"format", @"skipped", @"routing", nil];
}

static NSString *VLSubscriptionHeaderText(NSString *value) {
    value = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([value hasPrefix:@"base64:"]) {
        NSData *encoded = [[value substringFromIndex:7] dataUsingEncoding:NSASCIIStringEncoding];
        NSMutableData *decoded = [NSMutableData dataWithLength:encoded.length];
        size_t length = 0;
        if (!encoded || !VLDecodeBase64Bytes(encoded.bytes, encoded.length, decoded.mutableBytes, decoded.length, &length)) return nil;
        [decoded setLength:length];
        value = [[[NSString alloc] initWithData:decoded encoding:NSUTF8StringEncoding] autorelease];
    }
    return value.length && value.length <= 2048 ? value : nil;
}

static NSDictionary *VLSubscriptionInfo(NSDictionary *headers) {
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:[NSNumber numberWithInteger:kVLSubscriptionFormat] forKey:@"format"];
    NSString *title = VLSubscriptionHeaderText([headers objectForKey:@"profile-title"]);
    NSString *announce = VLSubscriptionHeaderText([headers objectForKey:@"announce"]);
    NSString *support = VLSubscriptionHeaderText([headers objectForKey:@"support-url"]);
    NSString *site = VLSubscriptionHeaderText([headers objectForKey:@"profile-web-page-url"]);
    if (title) [info setObject:title forKey:@"title"];
    if (announce) [info setObject:announce forKey:@"announce"];
    if ([support hasPrefix:@"http"] || [support hasPrefix:@"tg:"]) [info setObject:support forKey:@"supportURL"];
    if ([site hasPrefix:@"http"]) [info setObject:site forKey:@"siteURL"];
    NSString *routing = [headers objectForKey:@"routing"];
    if (routing.length && routing.length <= 256 * 1024) [info setObject:routing forKey:@"routing"];
    NSInteger hours = [[headers objectForKey:@"profile-update-interval"] integerValue];
    if (hours > 0) [info setObject:[NSNumber numberWithDouble:MIN(hours * 3600.0, 24 * 3600.0)] forKey:@"updateInterval"];
    for (NSString *pair in [[headers objectForKey:@"subscription-userinfo"] componentsSeparatedByString:@";"]) {
        NSArray *parts = [pair componentsSeparatedByString:@"="];
        if (parts.count != 2) continue;
        NSString *key = [[[parts objectAtIndex:0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
        NSString *text = [[parts objectAtIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!text.length || [text rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound) continue;
        long long value = [text longLongValue];
        if ([key isEqualToString:@"upload"] || [key isEqualToString:@"download"] || [key isEqualToString:@"total"] || [key isEqualToString:@"expire"])
            [info setObject:[NSNumber numberWithLongLong:value] forKey:key];
    }
    return info;
}

static NSArray *VLFetchLines(NSString *urlText, NSString *deviceID, NSString *ownAgent, NSDictionary **info, NSString **error) {
    BOOL happ = NO;
    NSString *name = nil;
    NSURL *url = VLSubscriptionAddress(urlText, &happ, &name);
    if (!url) {
        if (error) *error = happ ? @"Ссылка Happ не расшифровалась или не ведёт на подписку https://"
                         : [VLESSIncy isLink:urlText] ? @"Ссылка INCY не расшифровалась или не ведёт на подписку https://"
                         : @"Нужна ссылка подписки https:// без имени пользователя и пароля";
        return nil;
    }
    uint16_t proxyPort = [OGOnegramCore sharedCore].streamProxyPort;
    NSArray *agents = happ ? [NSArray arrayWithObjects:[VLESSHapp userAgent], @"Onegram/1.0", @"v2rayN/7.0 (Onegram VLESS)", nil]
                           : [NSArray arrayWithObjects:@"Onegram/1.0", @"v2rayN/7.0 (Onegram VLESS)", nil];
    if (ownAgent.length) agents = [NSArray arrayWithObject:ownAgent];
    NSString *failure = nil;
    for (NSString *agent in agents) {
        NSInteger status = 0;
        NSDictionary *headers = nil;
        NSString *fetchError = nil;
        BOOL unreachable = NO;
        NSData *body = nil;
        if (proxyPort) {
            body = VLSubscriptionDownload(url, agent, deviceID, proxyPort, &status, &headers, &unreachable, &fetchError);
            if (!body && unreachable) OGCoreLog(@"[vless] subscription through Onegram Core failed: %@", fetchError);
        }
        if (!proxyPort || (!body && unreachable))
            body = VLSubscriptionDownload(url, agent, deviceID, 0, &status, &headers, &unreachable, &fetchError);
        if (!body) { failure = fetchError; break; }
        if ([[headers objectForKey:@"x-hwid-max-devices-reached"] boolValue] || [[headers objectForKey:@"x-hwid-limit"] boolValue]) {
            failure = @"Провайдер отклонил подписку: требуется HWID или достигнут лимит устройств";
            break;
        }
        if ([[headers objectForKey:@"x-hwid-not-supported"] boolValue]) {
            failure = @"Подписка требует привязки устройства по HWID";
            break;
        }
        if (status < 200 || status >= 300) {
            failure = [NSString stringWithFormat:@"Сервер подписки вернул HTTP %ld", (long)status];
            break;
        }
        if (!body.length) {
            failure = status == 204 ? @"Сервер вернул HTTP 204 без списка серверов. Проверьте срок действия подписки и настройки доступа у провайдера" : @"Сервер вернул пустую подписку";
            continue;
        }
        NSString *text = [[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] autorelease];
        if (!text) { failure = @"Подписка не является текстом UTF-8"; break; }
        NSString *skipped = nil;
        NSArray *lines = [VLESSConfig linesFromText:text skipped:&skipped];
        if (lines.count) {
            NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithDictionary:[VLESSHapp profileFieldsInText:text]];
            [fields addEntriesFromDictionary:headers];
            NSMutableDictionary *details = [NSMutableDictionary dictionaryWithDictionary:VLSubscriptionInfo(fields)];
            if (name.length && ![details objectForKey:@"title"]) [details setObject:name forKey:@"title"];
            if (skipped) [details setObject:skipped forKey:@"skipped"];
            if (info) *info = details;
            return lines;
        }
        failure = @"В ответе нет конфигураций VLESS: ожидается список ссылок, Base64 или Xray JSON";
    }
    if (error) *error = failure ?: @"Не удалось загрузить подписку";
    return nil;
}

+ (BOOL)isCleartextLink:(NSString *)text {
    BOOL happ = NO;
    return [[VLSubscriptionAddress(text, &happ, NULL).scheme lowercaseString] isEqualToString:@"http"];
}

+ (BOOL)isSubscriptionLink:(NSString *)text {
    BOOL happ = NO;
    NSString *address = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([address rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) return NO;
    return VLSubscriptionAddress(address, &happ, NULL) != nil && (happ || [VLESSConfig linesFromText:address].count == 0);
}

static NSUInteger VLIndexOfSubscription(NSArray *subscriptions, NSString *url) {
    for (NSUInteger i = 0; i < subscriptions.count; i++)
        if ([[[subscriptions objectAtIndex:i] objectForKey:@"url"] isEqualToString:url]) return i;
    return NSNotFound;
}

- (NSDictionary *)optionsOfURL:(NSString *)url {
    @synchronized (self) {
        NSArray *subscriptions = [self stored];
        NSUInteger at = VLIndexOfSubscription(subscriptions, url);
        NSMutableDictionary *options = [NSMutableDictionary dictionary];
        for (NSString *key in at == NSNotFound ? nil : [NSArray arrayWithObjects:kVLUserAgentKey, kVLCustomTitleKey, nil]) {
            NSString *value = [[subscriptions objectAtIndex:at] objectForKey:key];
            if (value) [options setObject:value forKey:key];
        }
        return options;
    }
}

- (BOOL)setTitle:(NSString *)title userAgent:(NSString *)agent forURL:(NSString *)url error:(NSString **)error {
    NSCharacterSet *printable = [NSCharacterSet characterSetWithRange:NSMakeRange(0x20, 0x5f)];
    if (agent.length > 256 || [agent rangeOfCharacterFromSet:[printable invertedSet]].location != NSNotFound) {
        if (error) *error = @"User-Agent: только латинские буквы, цифры и знаки, до 256 символов";
        return NO;
    }
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        if (![self stateAvailable:error]) return NO;
        NSMutableArray *subs = [NSMutableArray arrayWithArray:[self stored]];
        NSUInteger at = VLIndexOfSubscription(subs, url);
        if (at == NSNotFound) { if (error) *error = @"Этой подписки больше нет"; return NO; }
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:[subs objectAtIndex:at]];
        [entry removeObjectsForKeys:[NSArray arrayWithObjects:kVLUserAgentKey, kVLCustomTitleKey, nil]];
        if (agent.length) [entry setObject:agent forKey:kVLUserAgentKey];
        if (title.length) [entry setObject:title forKey:kVLCustomTitleKey];
        [subs replaceObjectAtIndex:at withObject:entry];
        return [self store:subs error:error];
    }
}

- (BOOL)refreshSubscription:(NSString *)url error:(NSString **)error {
    BOOL failed = NO;
    NSString *result = [self refreshURL:url added:NULL removed:NULL failed:&failed];
    if (failed && error) *error = [[self subscriptionWithURL:url] objectForKey:@"lastError"] ?: result;
    return result != nil && !failed;
}

- (NSDictionary *)subscriptionWithURL:(NSString *)url {
    @synchronized (self) {
        NSArray *subscriptions = [self stored];
        NSUInteger at = VLIndexOfSubscription(subscriptions, url);
        return at == NSNotFound ? nil : [[[subscriptions objectAtIndex:at] retain] autorelease];
    }
}

- (NSString *)addURL:(NSString *)url error:(NSString **)error {
    url = [url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *err = nil;
    NSString *deviceID = [self subscriptionDeviceID:&err];
    NSDictionary *info = nil;
    NSArray *lines = deviceID ? VLFetchLines(url, deviceID, [[self optionsOfURL:url] objectForKey:kVLUserAgentKey], &info, &err) : nil;
    if (!lines) { if (error) *error = err; return nil; }
    NSUInteger total;
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        NSMutableArray *subs = [NSMutableArray arrayWithArray:[self stored]];
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:info ?: [NSDictionary dictionary]];
        [entry setObject:url forKey:@"url"];
        [entry setObject:lines forKey:@"lines"];
        [entry setObject:@([NSDate timeIntervalSinceReferenceDate]) forKey:@"fetchedAt"];
        [entry addEntriesFromDictionary:[self optionsOfURL:url]];
        NSUInteger existing = VLIndexOfSubscription(subs, url);
        if (existing != NSNotFound) [subs replaceObjectAtIndex:existing withObject:entry];
        else [subs addObject:entry];
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[self currentState] ?: [NSDictionary dictionary]];
        [state setObject:subs forKey:@"subscriptions"];
        VLTombstoneDrop(state, @"urls", VLCanonURL(url));
        if (![self saveState:state error:error]) return nil;
        total = subs.count;
    }
    OGCoreLog(@"[vless] subscription added, %lu servers", (unsigned long)lines.count);
    return [NSString stringWithFormat:@"серверов %lu, подписок %lu", (unsigned long)lines.count, (unsigned long)total];
}

- (NSString *)refreshURL:(NSString *)url added:(NSUInteger *)addedOut removed:(NSUInteger *)removedOut failed:(BOOL *)failedOut {
    @synchronized (self) {
        if (VLIndexOfSubscription([self stored], url) == NSNotFound) return nil;
    }
    NSString *err = nil;
    NSString *deviceID = [self subscriptionDeviceID:&err];
    NSDictionary *info = nil;
    NSArray *lines = deviceID ? VLFetchLines(url, deviceID, [[self optionsOfURL:url] objectForKey:kVLUserAgentKey], &info, &err) : nil;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    @synchronized (self) {
        int lock __attribute__((cleanup(VLStoreUnlock), unused)) = [self lockStore];
        NSMutableArray *subs = [NSMutableArray arrayWithArray:[self stored]];
        NSUInteger at = VLIndexOfSubscription(subs, url);
        if (at == NSNotFound) return nil;
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:[subs objectAtIndex:at]];
        [d setObject:@(now) forKey:@"triedAt"];
        if (!lines) {
            if (failedOut) *failedOut = YES;
            [d setObject:err ?: @"ошибка" forKey:@"lastError"];
            [subs replaceObjectAtIndex:at withObject:d];
            if (![self store:subs error:&err]) return err;
            return [NSString stringWithFormat:@"%@ — не обновилась (%@), оставлен прежний список", url, err];
        }
        NSArray *old = [d objectForKey:@"lines"] ?: @[];
        NSUInteger added = 0, removed = 0;
        for (NSString *l in lines) if (![old containsObject:l]) added++;
        for (NSString *l in old) if (![lines containsObject:l]) removed++;
        [d setObject:lines forKey:@"lines"];
        [d setObject:@(now) forKey:@"fetchedAt"];
        [d removeObjectsForKeys:VLSubscriptionInfoKeys()];
        if (info) [d addEntriesFromDictionary:info];
        [d removeObjectForKey:@"lastError"];
        [subs replaceObjectAtIndex:at withObject:d];
        if (![self store:subs error:&err]) return err;
        if (addedOut) *addedOut += added;
        if (removedOut) *removedOut += removed;
        return [NSString stringWithFormat:@"%@ — %lu серверов (+%lu −%lu)", url,
                (unsigned long)lines.count, (unsigned long)added, (unsigned long)removed];
    }
}

- (NSString *)refreshAllOnQueue {
    NSArray *urls;
    @synchronized (self) { urls = [[self stored] valueForKey:@"url"]; }
    NSUInteger count = urls.count;
    if (!count) return @"Подписок нет";
    NSMutableArray *report = [NSMutableArray array];
    NSUInteger added = 0, removed = 0, failed = 0;
    for (NSString *url in urls) {
        BOOL subscriptionFailed = NO;
        NSString *r = [self refreshURL:url added:&added removed:&removed failed:&subscriptionFailed];
        if (r) [report addObject:r];
        if (subscriptionFailed) failed++;
    }
    NSUInteger total = [self allLines].count;
    OGCoreLog(@"[vless] %lu/%lu subscriptions synced, %lu servers (+%lu -%lu)", (unsigned long)(count - failed),
         (unsigned long)count, (unsigned long)total, (unsigned long)added, (unsigned long)removed);
    DLog(@"[vless] подписки обновлены: %@", [report componentsJoinedByString:@"; "]);
    NSString *summary = failed == count
        ? @"Подписки не обновились"
        : [NSString stringWithFormat:@"Серверов %lu (+%lu −%lu)", (unsigned long)total,
           (unsigned long)added, (unsigned long)removed];
    return [[@[summary] arrayByAddingObjectsFromArray:report] componentsJoinedByString:@"\n"];
}

- (void)refreshIfStale {
    @synchronized (self) {
        if (_refreshing) return;
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (!VLIntervalPassed(_lastAttempt, kVLRefreshCheckInterval, now)) return;
        BOOL due = NO;
        for (NSDictionary *sub in [self stored]) {
            double fetched = [[sub objectForKey:@"fetchedAt"] doubleValue];
            double tried = [[sub objectForKey:@"triedAt"] doubleValue];
            BOOL failed = [sub objectForKey:@"lastError"] != nil;
            double every = [[sub objectForKey:@"updateInterval"] doubleValue];
            BOOL current = [[sub objectForKey:@"format"] integerValue] >= kVLSubscriptionFormat;
            if (!current || (VLIntervalPassed(fetched, every > 0 ? every : kVLRefreshEvery, now) && (!failed || VLIntervalPassed(tried, kVLRetryAfterFailure, now)))) {
                due = YES;
                break;
            }
        }
        if (!due) return;
        _refreshing = YES;
        _lastAttempt = now;
    }
    dispatch_async(_queue, ^{
        @autoreleasepool {
            [self refreshAllOnQueue];
            @synchronized (self) { self->_refreshing = NO; }
        }
    });
}

@end
