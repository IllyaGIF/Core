#include "OGNetworkState.h"

#include <CoreFoundation/CoreFoundation.h>
#include <arpa/inet.h>
#include <errno.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <syslog.h>
#include <unistd.h>

typedef const struct __SCDynamicStore *SCDynamicStoreRef;
typedef void (*SCDynamicStoreCallBack)(SCDynamicStoreRef store, CFArrayRef keys, void *info);

extern SCDynamicStoreRef SCDynamicStoreCreate(CFAllocatorRef allocator, CFStringRef name, SCDynamicStoreCallBack callout, void *context);
extern CFPropertyListRef SCDynamicStoreCopyValue(SCDynamicStoreRef store, CFStringRef key);
extern CFArrayRef SCDynamicStoreCopyKeyList(SCDynamicStoreRef store, CFStringRef pattern);
extern Boolean SCDynamicStoreSetValue(SCDynamicStoreRef store, CFStringRef key, CFPropertyListRef value);
extern Boolean SCDynamicStoreRemoveValue(SCDynamicStoreRef store, CFStringRef key);
extern Boolean SCDynamicStoreSetNotificationKeys(SCDynamicStoreRef store, CFArrayRef keys, CFArrayRef patterns);
extern CFRunLoopSourceRef SCDynamicStoreCreateRunLoopSource(CFAllocatorRef allocator, SCDynamicStoreRef store, CFIndex order);

#define OGResolverBackupPath "/var/run/onegram-core-resolvers.plist"

static const CFStringRef OGGlobalKey = CFSTR("State:/Network/Global/IPv4");
static const char *const OGManualDomain = "Setup";
static const char *const OGAutomaticDomain = "State";
static const CFStringRef OGServersKey = CFSTR("ServerAddresses");
static const CFStringRef OGBackupKeyName = CFSTR("Key");
static const CFStringRef OGBackupValueName = CFSTR("Value");

static SCDynamicStoreRef OGStore = NULL;
static void (*OGChanged)(void) = NULL;
static bool OGOverrides = false;
static CFStringRef OGOverriddenKey = NULL;
static CFDictionaryRef OGOriginalValue = NULL;

static CFArrayRef OGTunnelResolvers(void)
{
    static CFArrayRef resolvers = NULL;
    if (resolvers == NULL)
    {
        const void *values[] = {CFSTR("1.1.1.1"), CFSTR("1.0.0.1")};
        resolvers = CFArrayCreate(NULL, values, 2, &kCFTypeArrayCallBacks);
    }
    return resolvers;
}

static CFDictionaryRef OGCopyDictionary(CFStringRef key)
{
    CFPropertyListRef value = key == NULL ? NULL : SCDynamicStoreCopyValue(OGStore, key);
    if (value == NULL || CFGetTypeID(value) == CFDictionaryGetTypeID())
        return value;
    CFRelease(value);
    return NULL;
}

static bool OGInterfaceIsTunnel(CFStringRef interface)
{
    return interface != NULL && (CFStringHasPrefix(interface, CFSTR("utun")) || CFStringHasPrefix(interface, CFSTR("ppp")) ||
        CFStringHasPrefix(interface, CFSTR("ipsec")) || CFStringHasPrefix(interface, CFSTR("tun")) || CFStringHasPrefix(interface, CFSTR("tap")));
}

static int OGInterfaceRank(CFStringRef interface)
{
    if (interface == NULL || OGInterfaceIsTunnel(interface) || CFStringHasPrefix(interface, CFSTR("lo")))
        return 0;
    return CFStringHasPrefix(interface, CFSTR("en")) ? 3 : CFStringHasPrefix(interface, CFSTR("pdp_ip0")) ? 2 : 1;
}

static CFDictionaryRef OGCopyPhysicalNetwork(CFStringRef *service)
{
    *service = NULL;
    CFDictionaryRef global = OGCopyDictionary(OGGlobalKey);
    CFStringRef interface = global == NULL ? NULL : CFDictionaryGetValue(global, CFSTR("PrimaryInterface"));
    if (interface != NULL && !OGInterfaceIsTunnel(interface))
    {
        CFStringRef primary = CFDictionaryGetValue(global, CFSTR("PrimaryService"));
        *service = primary == NULL ? NULL : CFRetain(primary);
        return global;
    }
    if (global != NULL)
        CFRelease(global);
    CFArrayRef keys = SCDynamicStoreCopyKeyList(OGStore, CFSTR("State:/Network/Service/[^/]+/IPv4"));
    CFDictionaryRef chosen = NULL;
    int best = 0;
    for (CFIndex index = 0; keys != NULL && index < CFArrayGetCount(keys); index++)
    {
        CFStringRef key = CFArrayGetValueAtIndex(keys, index);
        CFDictionaryRef network = OGCopyDictionary(key);
        int rank = network == NULL ? 0 : OGInterfaceRank(CFDictionaryGetValue(network, CFSTR("InterfaceName")));
        CFArrayRef parts = rank <= best ? NULL : CFStringCreateArrayBySeparatingStrings(NULL, key, CFSTR("/"));
        if (parts != NULL && CFArrayGetCount(parts) == 5)
        {
            if (chosen != NULL)
                CFRelease(chosen);
            if (*service != NULL)
                CFRelease(*service);
            chosen = CFRetain(network);
            *service = CFRetain(CFArrayGetValueAtIndex(parts, 3));
            best = rank;
        }
        if (parts != NULL)
            CFRelease(parts);
        if (network != NULL)
            CFRelease(network);
    }
    if (keys != NULL)
        CFRelease(keys);
    return chosen;
}

static CFStringRef OGCopyPrimaryResolverKey(const char *domain)
{
    CFDictionaryRef global = OGCopyDictionary(OGGlobalKey);
    CFStringRef service = global == NULL ? NULL : CFDictionaryGetValue(global, CFSTR("PrimaryService"));
    CFStringRef key = service == NULL ? NULL : CFStringCreateWithFormat(NULL, NULL, CFSTR("%s:/Network/Service/%@/DNS"), domain, service);
    if (global != NULL)
        CFRelease(global);
    return key;
}

static bool OGWriteResolvers(CFStringRef key, CFDictionaryRef value)
{
    return value == NULL ? SCDynamicStoreRemoveValue(OGStore, key) : SCDynamicStoreSetValue(OGStore, key, value);
}

static bool OGUsesTunnelResolvers(CFDictionaryRef value)
{
    CFTypeRef servers = value == NULL ? NULL : CFDictionaryGetValue(value, OGServersKey);
    return servers != NULL && CFEqual(servers, OGTunnelResolvers());
}

static void OGForgetResolvedNames(void)
{
    int request[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t size = 0;
    if (sysctl(request, 4, NULL, &size, NULL, 0) != 0)
        return;
    size += size / 4;
    struct kinfo_proc *processes = malloc(size);
    if (processes != NULL && sysctl(request, 4, processes, &size, NULL, 0) == 0)
    {
        for (size_t index = 0; index < size / sizeof(*processes); index++)
        {
            if (strcmp(processes[index].kp_proc.p_comm, "mDNSResponder") == 0 && kill(processes[index].kp_proc.p_pid, SIGHUP) != 0)
                syslog(LOG_ERR, "resolved names were not forgotten: %s", strerror(errno));
        }
    }
    free(processes);
}

static bool OGReadAddress(CFTypeRef value, struct in_addr *address)
{
    char text[INET_ADDRSTRLEN];
    return value != NULL && CFGetTypeID(value) == CFStringGetTypeID() &&
        CFStringGetCString(value, text, sizeof(text), kCFStringEncodingASCII) && inet_pton(AF_INET, text, address) == 1;
}

static void OGSaveBackup(void)
{
    const void *keys[] = {OGBackupKeyName, OGBackupValueName};
    const void *values[] = {OGOverriddenKey, OGOriginalValue};
    CFDictionaryRef backup = CFDictionaryCreate(NULL, keys, values, OGOriginalValue == NULL ? 1 : 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFURLRef url = CFURLCreateWithFileSystemPath(NULL, CFSTR(OGResolverBackupPath), kCFURLPOSIXPathStyle, false);
    CFWriteStreamRef stream = CFWriteStreamCreateWithFile(NULL, url);
    if (!CFWriteStreamOpen(stream) || CFPropertyListWriteToStream(backup, stream, kCFPropertyListBinaryFormat_v1_0, NULL) == 0)
        syslog(LOG_ERR, "resolver backup was not saved");
    CFWriteStreamClose(stream);
    CFRelease(stream);
    CFRelease(url);
    CFRelease(backup);
}

static void OGRestoreBackup(void)
{
    CFURLRef url = CFURLCreateWithFileSystemPath(NULL, CFSTR(OGResolverBackupPath), kCFURLPOSIXPathStyle, false);
    CFReadStreamRef stream = CFReadStreamCreateWithFile(NULL, url);
    CFPropertyListRef backup = NULL;
    if (CFReadStreamOpen(stream))
        backup = CFPropertyListCreateWithStream(NULL, stream, 0, kCFPropertyListImmutable, NULL, NULL);
    CFReadStreamClose(stream);
    CFRelease(stream);
    CFRelease(url);
    if (backup == NULL)
        return;
    if (CFGetTypeID(backup) == CFDictionaryGetTypeID())
    {
        CFStringRef key = CFDictionaryGetValue(backup, OGBackupKeyName);
        CFDictionaryRef value = CFDictionaryGetValue(backup, OGBackupValueName);
        CFDictionaryRef current = OGCopyDictionary(key);
        if (OGUsesTunnelResolvers(current) && !OGWriteResolvers(key, value))
            syslog(LOG_ERR, "resolvers were not restored");
        if (current != NULL)
            CFRelease(current);
    }
    CFRelease(backup);
    unlink(OGResolverBackupPath);
}

static void OGForgetOriginal(void)
{
    if (OGOverriddenKey != NULL)
        CFRelease(OGOverriddenKey);
    if (OGOriginalValue != NULL)
        CFRelease(OGOriginalValue);
    OGOverriddenKey = NULL;
    OGOriginalValue = NULL;
    unlink(OGResolverBackupPath);
}

static void OGRestoreOriginal(void)
{
    if (OGOverriddenKey == NULL)
        return;
    CFDictionaryRef current = OGCopyDictionary(OGOverriddenKey);
    if (OGUsesTunnelResolvers(current) && !OGWriteResolvers(OGOverriddenKey, OGOriginalValue))
        syslog(LOG_ERR, "resolvers were not restored");
    OGForgetResolvedNames();
    if (current != NULL)
        CFRelease(current);
    OGForgetOriginal();
}

static void OGApplyOverride(void)
{
    CFStringRef key = OGCopyPrimaryResolverKey(OGManualDomain);
    if (OGOverriddenKey != NULL && (key == NULL || !CFEqual(key, OGOverriddenKey)))
        OGRestoreOriginal();
    CFDictionaryRef current = OGCopyDictionary(key);
    if (key != NULL && !OGUsesTunnelResolvers(current))
    {
        OGForgetOriginal();
        OGOverriddenKey = CFRetain(key);
        OGOriginalValue = current == NULL ? NULL : CFRetain(current);
        OGSaveBackup();
        CFMutableDictionaryRef changed = current == NULL ?
            CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) :
            CFDictionaryCreateMutableCopy(NULL, 0, current);
        CFDictionarySetValue(changed, OGServersKey, OGTunnelResolvers());
        if (!OGWriteResolvers(key, changed))
            syslog(LOG_ERR, "resolvers were not changed");
        CFRelease(changed);
        OGForgetResolvedNames();
    }
    if (current != NULL)
        CFRelease(current);
    if (key != NULL)
        CFRelease(key);
}

static void OGStateChanged(SCDynamicStoreRef store, CFArrayRef keys, void *info)
{
    (void)store;
    (void)keys;
    (void)info;
    if (OGOverrides)
        OGApplyOverride();
    OGChanged();
}

bool OGNetworkStateStart(void (*changed)(void))
{
    OGChanged = changed;
    OGStore = SCDynamicStoreCreate(NULL, CFSTR("dev.IllyaGIF.OnegramCore.tunnel"), OGStateChanged, NULL);
    if (OGStore == NULL)
        return false;
    OGRestoreBackup();
    const void *keyValues[] = {OGGlobalKey};
    const void *patternValues[] = {CFSTR("(State|Setup):/Network/Service/[^/]+/DNS"), CFSTR("State:/Network/Service/[^/]+/IPv4")};
    CFArrayRef keys = CFArrayCreate(NULL, keyValues, 1, &kCFTypeArrayCallBacks);
    CFArrayRef patterns = CFArrayCreate(NULL, patternValues, 2, &kCFTypeArrayCallBacks);
    CFRunLoopSourceRef source = SCDynamicStoreSetNotificationKeys(OGStore, keys, patterns) ? SCDynamicStoreCreateRunLoopSource(NULL, OGStore, 0) : NULL;
    CFRelease(keys);
    CFRelease(patterns);
    if (source == NULL)
        return false;
    CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
    CFRelease(source);
    return true;
}

void OGNetworkStateOverrideResolvers(bool overrides)
{
    OGOverrides = overrides;
    if (overrides)
        OGApplyOverride();
    else
        OGRestoreOriginal();
}

static void OGReadResolvers(CFDictionaryRef value, OGNetworkSummary *summary)
{
    CFArrayRef servers = value == NULL ? NULL : CFDictionaryGetValue(value, OGServersKey);
    CFIndex count = servers == NULL || CFGetTypeID(servers) != CFArrayGetTypeID() ? 0 : CFArrayGetCount(servers);
    for (CFIndex index = 0; index < count && summary->resolverCount < OGTunnelResolverLimit; index++)
    {
        if (OGReadAddress(CFArrayGetValueAtIndex(servers, index), &summary->resolvers[summary->resolverCount]))
            summary->resolverCount++;
    }
}

static CFStringRef OGCreateResolverKey(const char *domain, CFStringRef service)
{
    return service == NULL ? NULL : CFStringCreateWithFormat(NULL, NULL, CFSTR("%s:/Network/Service/%@/DNS"), domain, service);
}

void OGNetworkStateFindOtherTunnel(char name[OGTunnelNameCapacity])
{
    struct ifaddrs *list = NULL;
    struct in_addr own, system;
    inet_pton(AF_INET, OGTunnelLocalAddress, &own);
    inet_pton(AF_INET, OGTunnelSystemAddress, &system);
    name[0] = 0;
    if (getifaddrs(&list) != 0)
        return;
    for (const struct ifaddrs *item = list; item != NULL && name[0] == 0; item = item->ifa_next)
    {
        if (item->ifa_addr == NULL || item->ifa_addr->sa_family != AF_INET || (item->ifa_flags & (IFF_UP | IFF_POINTOPOINT)) != (IFF_UP | IFF_POINTOPOINT))
            continue;
        bool tunnel = strncmp(item->ifa_name, "utun", 4) == 0 || strncmp(item->ifa_name, "ppp", 3) == 0 || strncmp(item->ifa_name, "ipsec", 5) == 0;
        in_addr_t address = ((const struct sockaddr_in *)item->ifa_addr)->sin_addr.s_addr;
        if (tunnel && address != own.s_addr && address != system.s_addr)
            strlcpy(name, item->ifa_name, OGTunnelNameCapacity);
    }
    freeifaddrs(list);
}

OGNetworkSummary OGNetworkStateSummary(void)
{
    OGNetworkSummary summary;
    memset(&summary, 0, sizeof(summary));
    CFStringRef service = NULL;
    CFDictionaryRef global = OGCopyPhysicalNetwork(&service);
    if (global != NULL)
    {
        CFStringRef interface = CFDictionaryGetValue(global, CFSTR("PrimaryInterface"));
        if (interface == NULL)
            interface = CFDictionaryGetValue(global, CFSTR("InterfaceName"));
        char name[IFNAMSIZ];
        if (interface != NULL && CFStringGetCString(interface, name, sizeof(name), kCFStringEncodingASCII))
            summary.interfaceIndex = if_nametoindex(name);
        OGReadAddress(CFDictionaryGetValue(global, CFSTR("Router")), &summary.router);
        CFRelease(global);
    }
    CFStringRef manualKey = OGCreateResolverKey(OGManualDomain, service);
    CFStringRef automaticKey = OGCreateResolverKey(OGAutomaticDomain, service);
    if (service != NULL)
        CFRelease(service);
    CFDictionaryRef manual = OGCopyDictionary(manualKey);
    CFDictionaryRef automatic = OGCopyDictionary(automaticKey);
    OGReadResolvers(OGUsesTunnelResolvers(manual) && OGOverriddenKey != NULL ? OGOriginalValue : manual, &summary);
    if (summary.resolverCount == 0)
        OGReadResolvers(automatic, &summary);
    if (manual != NULL)
        CFRelease(manual);
    if (automatic != NULL)
        CFRelease(automatic);
    if (manualKey != NULL)
        CFRelease(manualKey);
    if (automaticKey != NULL)
        CFRelease(automaticKey);
    return summary;
}
