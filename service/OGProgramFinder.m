#import "OGProgramFinder.h"
#import "OGProcessSockets.h"

enum {
    OGFinderProcessLimit = 1024,
    OGFinderPathCapacity = 4096
};

@interface OGProgramFinder ()
{
    NSMutableDictionary *_identifiers;
}

@end

@implementation OGProgramFinder

+ (OGProgramFinder *)sharedFinder
{
    static OGProgramFinder *finder = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        finder = [[OGProgramFinder alloc] init];
    });
    return finder;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil)
        _identifiers = [NSMutableDictionary dictionary];
    return self;
}

- (NSString *)identifierOfBundle:(NSString *)bundle
{
    @synchronized (_identifiers)
    {
        NSString *known = _identifiers[bundle];
        if (known != nil)
            return known;
        NSString *identifier = [NSDictionary dictionaryWithContentsOfFile:[bundle stringByAppendingPathComponent:@"Info.plist"]][@"CFBundleIdentifier"];
        if (![identifier isKindOfClass:[NSString class]])
            return nil;
        _identifiers[bundle] = identifier;
        return identifier;
    }
}

- (NSString *)identifierOfProcess:(pid_t)process
{
    char path[OGFinderPathCapacity];
    if (!OGProcessPath(process, path, sizeof(path)))
        return nil;
    char *end = strstr(path, ".app/");
    char *extension = strstr(path, ".appex/");
    if (end == NULL || (extension != NULL && extension < end))
        return nil;
    end[4] = 0;
    NSString *bundle = [NSString stringWithUTF8String:path];
    return bundle == nil ? nil : [self identifierOfBundle:bundle];
}

- (NSString *)toolNameOfProcess:(pid_t)process
{
    char path[OGFinderPathCapacity];
    return OGProcessPath(process, path, sizeof(path)) ? [[NSString stringWithUTF8String:path] lastPathComponent] : nil;
}

typedef struct {
    __unsafe_unretained NSMutableDictionary *owners;
    pid_t process;
} OGFinderSearch;

static void OGFinderAddPort(void *context, int protocol, uint16_t port)
{
    OGFinderSearch *search = context;
    NSNumber *key = @((uint32_t)protocol << 16 | port);
    if (search->owners[key] == nil)
        search->owners[key] = @(search->process);
}

- (NSDictionary *)programsAtPorts
{
    NSMutableDictionary *owners = [NSMutableDictionary dictionary];
    pid_t *processes = malloc(OGFinderProcessLimit * sizeof(*processes));
    size_t count = processes == NULL ? 0 : OGProcessList(processes, OGFinderProcessLimit);
    pid_t own = getpid();
    for (size_t index = 0; index < count; index++)
    {
        OGFinderSearch search = {owners, processes[index]};
        if (processes[index] > 0 && processes[index] != own)
            OGProcessEachPort(processes[index], OGFinderAddPort, &search);
    }
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    for (size_t index = 0; index < count; index++)
    {
        NSString *identifier = processes[index] <= 0 ? nil : [self identifierOfProcess:processes[index]];
        uint64_t group = identifier == nil ? 0 : OGProcessGroup(processes[index]);
        if (identifier != nil)
            names[@(processes[index])] = identifier;
        if (group != 0)
            groups[@(group)] = identifier;
    }
    free(processes);
    NSMutableDictionary *programs = [NSMutableDictionary dictionaryWithCapacity:owners.count];
    for (NSNumber *port in owners)
    {
        NSNumber *process = owners[port];
        NSString *name = names[process];
        if (name == nil)
        {
            uint64_t group = OGProcessGroup([process intValue]);
            name = (group == 0 ? nil : groups[@(group)]) ?: [self toolNameOfProcess:[process intValue]];
            if (name != nil)
                names[process] = name;
        }
        if (name != nil)
            programs[port] = name;
    }
    return programs;
}

@end
