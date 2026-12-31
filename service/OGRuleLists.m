#import "OGRuleLists.h"

#import "../shared/OGServiceChannel.h"
#import "OGCoreHTTPSFetch.h"
#import "OGOnegramCore.h"

NSString *const OGRuleListsDidChangeNotification = @"OGRuleListsDidChangeNotification";

typedef struct {
    const char *host;
    const char *path;
} OGRuleListSource;

static const OGRuleListSource OGRuleListSources[] = {
    {"raw.githubusercontent.com", "/MetaCubeX/meta-rules-dat/meta/geo"},
    {"cdn.jsdelivr.net", "/gh/MetaCubeX/meta-rules-dat@meta/geo"}
};

static const NSTimeInterval OGRuleListLifetime = 7.0 * 24.0 * 3600.0;
static const NSTimeInterval OGRuleListRetry = 600.0;
static const NSUInteger OGRuleListLimit = 4 * 1024 * 1024;

@interface OGRuleList ()
{
    OGNameSet *_storage;
}

@end

@implementation OGRuleList

- (instancetype)initWithData:(NSData *)data
{
    self = [super init];
    if (self != nil)
        _storage = OGNameSetCreate(data.bytes, data.length);
    return self;
}

- (void)dealloc
{
    OGNameSetDestroy(_storage);
}

- (const OGNameSet *)set
{
    return _storage;
}

@end

@interface OGRuleLists ()
{
    NSMutableDictionary *_lists;
    NSMutableDictionary *_attempts;
    NSSet *_names;
    dispatch_queue_t _queue;
}

@end

@implementation OGRuleLists

+ (OGRuleLists *)sharedLists
{
    static OGRuleLists *lists = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        lists = [[OGRuleLists alloc] init];
    });
    return lists;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
    {
        _lists = [NSMutableDictionary dictionary];
        _attempts = [NSMutableDictionary dictionary];
        _names = [NSSet set];
        _queue = dispatch_queue_create("dev.IllyaGIF.OnegramCore.lists", DISPATCH_QUEUE_SERIAL);
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateIfNeeded) name:OGOnegramCoreDidChangeNotification object:nil];
    }
    return self;
}

- (NSString *)pathForName:(NSString *)name
{
    NSString *directory = [[OGServiceSocketPath() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"lists"];
    return [directory stringByAppendingPathComponent:[[name stringByReplacingOccurrencesOfString:@":" withString:@"-"] stringByAppendingPathExtension:@"list"]];
}

- (OGRuleList *)listNamed:(NSString *)name
{
    @synchronized (self)
    {
        OGRuleList *list = _lists[name];
        if (list == nil)
        {
            NSData *data = [NSData dataWithContentsOfFile:[self pathForName:name] options:NSDataReadingMappedIfSafe error:NULL];
            list = data.length == 0 ? nil : [[OGRuleList alloc] initWithData:data];
            if (list != nil)
                _lists[name] = list;
        }
        return list;
    }
}

- (void)keepListsNamed:(NSSet *)names
{
    @synchronized (self)
    {
        _names = [names copy];
        for (NSString *name in [_lists allKeys])
        {
            if (![names containsObject:name])
                [_lists removeObjectForKey:name];
        }
    }
    [self updateIfNeeded];
}

static int OGRuleListReceive(void *context, const uint8_t *bytes, size_t length, __unused int64_t expected)
{
    [(__bridge NSMutableData *)context appendBytes:bytes length:length];
    return 0;
}

- (NSData *)downloadName:(NSString *)name source:(OGRuleListSource)source socksPort:(uint16_t)port
{
    NSString *file = [[name stringByReplacingOccurrencesOfString:@":" withString:@"/"] stringByAppendingPathExtension:@"list"];
    NSString *path = [NSString stringWithFormat:@"%s/%@", source.path, file];
    NSMutableData *body = [NSMutableData data];
    OGCoreFetchRequest request;
    OGCoreFetchHead head;
    memset(&request, 0, sizeof(request));
    memset(&head, 0, sizeof(head));
    request.host = source.host;
    request.port = 443;
    request.path = [path UTF8String];
    request.idleTimeoutSeconds = 15;
    request.maximumBodyLength = OGRuleListLimit;
    request.receiveBody = OGRuleListReceive;
    request.context = (__bridge void *)body;
    request.socksPort = port;
    return OGCoreHTTPSFetch(&request, &head) == OGCoreFetchStatusOK && head.statusCode == 200 && body.length != 0 ? body : nil;
}

- (NSData *)downloadName:(NSString *)name
{
    uint16_t port = [OGOnegramCore sharedCore].streamProxyPort;
    for (size_t index = 0; index < sizeof(OGRuleListSources) / sizeof(OGRuleListSources[0]); index++)
    {
        NSData *data = port == 0 ? nil : [self downloadName:name source:OGRuleListSources[index] socksPort:port];
        if (data == nil)
            data = [self downloadName:name source:OGRuleListSources[index] socksPort:0];
        if (data != nil)
            return data;
    }
    return nil;
}

- (BOOL)needsName:(NSString *)name at:(NSTimeInterval)now
{
    NSDate *changed = [[[NSFileManager defaultManager] attributesOfItemAtPath:[self pathForName:name] error:NULL] fileModificationDate];
    BOOL old = changed == nil || [[NSDate date] timeIntervalSinceDate:changed] > OGRuleListLifetime;
    @synchronized (self)
    {
        NSNumber *attempt = _attempts[name];
        if (!old || (attempt != nil && now - [attempt doubleValue] < OGRuleListRetry))
            return NO;
        _attempts[name] = @(now);
        return YES;
    }
}

- (BOOL)updateName:(NSString *)name
{
    NSData *data = [self downloadName:name];
    OGRuleList *list = data == nil ? nil : [[OGRuleList alloc] initWithData:data];
    if (OGNameSetCount(list.set) == 0)
    {
        NSLog(@"Rule list %@ was not downloaded", name);
        return NO;
    }
    NSString *path = [self pathForName:name];
    NSError *error = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:&error] ||
        ![data writeToFile:path options:NSDataWritingAtomic error:&error])
        NSLog(@"Rule list %@ was not saved: %@", name, error);
    @synchronized (self)
    {
        if ([_names containsObject:name])
            _lists[name] = list;
    }
    return YES;
}

- (void)updateIfNeeded
{
    if ([OGOnegramCore sharedCore].mode != OGOnegramCoreModeNone && [OGOnegramCore sharedCore].state != OGOnegramCoreStateConnected)
        return;
    dispatch_async(_queue, ^
    {
        NSSet *names;
        @synchronized (self)
        {
            names = self->_names;
        }
        BOOL changed = NO;
        for (NSString *name in names)
        {
            @autoreleasepool
            {
                if ([self needsName:name at:[NSProcessInfo processInfo].systemUptime] && [self updateName:name])
                    changed = YES;
            }
        }
        if (changed)
            [[NSNotificationCenter defaultCenter] postNotificationName:OGRuleListsDidChangeNotification object:self];
    });
}

- (NSString *)summary
{
    @synchronized (self)
    {
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *name in _names)
            [parts addObject:[NSString stringWithFormat:@"%@ %lu", name, (unsigned long)OGNameSetCount(((OGRuleList *)_lists[name]).set)]];
        return parts.count == 0 ? @"-" : [parts componentsJoinedByString:@", "];
    }
}

@end
