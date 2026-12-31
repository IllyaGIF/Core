#import "OGNetworkWatcher.h"
#import "OGSafeStart.h"

#import "../shared/OGNetworkRules.h"
#import "OGOnegramCore.h"

#import <SystemConfiguration/CaptiveNetwork.h>
#import <arpa/inet.h>
#import <dlfcn.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <notify.h>

NSString *const OGNetworkDidChangeNotification = @"OGNetworkDidChangeNotification";

static const NSTimeInterval OGWatcherSettleDelay = 3.0;
static NSString *const OGWatcherIdentityKey = @"OGNetworkWatcher.identity";
static const char *const OGWatcherWirelessLibrary = "/System/Library/PrivateFrameworks/MobileWiFi.framework/MobileWiFi";

typedef CFTypeRef (*OGWirelessCreateFunction)(CFAllocatorRef allocator, int options);
typedef CFArrayRef (*OGWirelessDevicesFunction)(CFTypeRef manager);
typedef CFTypeRef (*OGWirelessNetworkFunction)(CFTypeRef device);
typedef CFStringRef (*OGWirelessNameFunction)(CFTypeRef network);

@interface OGNetworkWatcher ()

@property (atomic, copy) NSString *networkName;
@property (atomic) BOOL mobile;
@property (atomic) BOOL reachable;

@end

static NSString *OGWatcherNameFromManager(void)
{
    static CFTypeRef manager = NULL;
    static OGWirelessDevicesFunction copyDevices = NULL;
    static OGWirelessNetworkFunction copyNetwork = NULL;
    static OGWirelessNameFunction copyName = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        void *library = dlopen(OGWatcherWirelessLibrary, RTLD_LAZY);
        OGWirelessCreateFunction create = library == NULL ? NULL : (OGWirelessCreateFunction)dlsym(library, "WiFiManagerClientCreate");
        copyDevices = library == NULL ? NULL : (OGWirelessDevicesFunction)dlsym(library, "WiFiManagerClientCopyDevices");
        copyNetwork = library == NULL ? NULL : (OGWirelessNetworkFunction)dlsym(library, "WiFiDeviceClientCopyCurrentNetwork");
        copyName = library == NULL ? NULL : (OGWirelessNameFunction)dlsym(library, "WiFiNetworkGetSSID");
        if (create != NULL && copyDevices != NULL && copyNetwork != NULL && copyName != NULL)
            manager = create(kCFAllocatorDefault, 0);
    });
    NSArray *devices = manager == NULL ? nil : (__bridge_transfer NSArray *)copyDevices(manager);
    for (id device in devices)
    {
        CFTypeRef network = copyNetwork((__bridge CFTypeRef)device);
        NSString *name = network == NULL ? nil : [(__bridge NSString *)copyName(network) copy];
        if (network != NULL)
            CFRelease(network);
        if (name.length != 0)
            return name;
    }
    return nil;
}

static NSString *OGWatcherNameFromPortal(void)
{
    for (NSString *interface in (__bridge_transfer NSArray *)CNCopySupportedInterfaces())
    {
        NSDictionary *info = (__bridge_transfer NSDictionary *)CNCopyCurrentNetworkInfo((__bridge CFStringRef)interface);
        NSString *name = info[(__bridge NSString *)kCNNetworkInfoKeySSID];
        if (name.length != 0)
            return name;
    }
    return nil;
}

@implementation OGNetworkWatcher

+ (OGNetworkWatcher *)sharedWatcher
{
    static OGNetworkWatcher *watcher = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^
    {
        watcher = [[OGNetworkWatcher alloc] init];
    });
    return watcher;
}

- (void)start
{
    int token = 0;
    uint32_t status = notify_register_dispatch("com.apple.system.config.network_change", &token, dispatch_get_main_queue(), ^(int __unused received) { [self planCheck]; });
    if (status != NOTIFY_STATUS_OK)
        NSLog(@"Network changes are not followed: %u", status);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(rulesDidChange) name:OGNetworkRulesDidChangeNotification object:nil];
    [self planCheck];
}

- (void)planCheck
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(check) object:nil];
    [self performSelector:@selector(check) withObject:nil afterDelay:OGWatcherSettleDelay];
}

- (void)readInterfaces
{
    struct ifaddrs *list = NULL;
    BOOL wireless = NO, mobile = NO;
    if (getifaddrs(&list) == 0)
    {
        for (const struct ifaddrs *item = list; item != NULL; item = item->ifa_next)
        {
            if (item->ifa_addr == NULL || (item->ifa_addr->sa_family != AF_INET && item->ifa_addr->sa_family != AF_INET6) || (item->ifa_flags & IFF_UP) == 0)
                continue;
            BOOL ipv4 = item->ifa_addr->sa_family == AF_INET;
            BOOL assigned = ipv4 ? ntohl(((const struct sockaddr_in *)item->ifa_addr)->sin_addr.s_addr) >> 16 != 0xa9fe : !IN6_IS_ADDR_LINKLOCAL(&((const struct sockaddr_in6 *)item->ifa_addr)->sin6_addr);
            wireless = wireless || (assigned && strncmp(item->ifa_name, "en", 2) == 0);
            mobile = mobile || (assigned && strncmp(item->ifa_name, "pdp_ip", 6) == 0);
        }
        freeifaddrs(list);
    }
    self.reachable = wireless || mobile;
    self.mobile = !wireless && mobile;
    self.networkName = wireless ? OGWatcherNameFromManager() ?: OGWatcherNameFromPortal() : nil;
}

- (NSString *)identity
{
    return self.mobile ? @"mobile" : [@"wireless:" stringByAppendingString:self.networkName ?: @""];
}

- (void)check
{
    [self readInterfaces];
    [[NSNotificationCenter defaultCenter] postNotificationName:OGNetworkDidChangeNotification object:self];
    if (!self.reachable)
        return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *identity = [self identity];
    NSString *known = [defaults stringForKey:OGWatcherIdentityKey];
    BOOL nameless = !self.mobile && self.networkName == nil && [known hasPrefix:@"wireless:"];
    if (nameless || [identity isEqualToString:known])
        return;
    [defaults setObject:identity forKey:OGWatcherIdentityKey];
    [defaults synchronize];
    [self apply];
}

- (void)rulesDidChange
{
    dispatch_async(dispatch_get_main_queue(), ^
    {
        [self readInterfaces];
        if (self.reachable)
            [self apply];
    });
}

- (void)apply
{
    OGNetworkAction action = [OGSafeStart active] ? OGNetworkActionKeep : [OGNetworkRules actionForNetwork:self.networkName mobile:self.mobile];
    OGOnegramCore *core = [OGOnegramCore sharedCore];
    BOOL enabled = core.mode != OGOnegramCoreModeNone;
    if (action == OGNetworkActionKeep || enabled == (action == OGNetworkActionConnect))
        return;
    NSLog(@"Network rule turns VPN %@", enabled ? @"off" : @"on");
    [core setMode:enabled ? OGOnegramCoreModeNone : core.preferredMode];
}

@end
