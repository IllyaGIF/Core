#include "OGRouteTable.h"
#include "OGTunnelInterface.h"

#include <arpa/inet.h>
#include <errno.h>
#include <stdbool.h>
#include <string.h>
#include <sys/socket.h>
#include <syslog.h>
#include <unistd.h>

enum {
    OGRouteVersion = 5,
    OGRouteAdd = 1,
    OGRouteDelete = 2,
    OGRouteUp = 0x1,
    OGRouteGateway = 0x2,
    OGRouteReject = 0x8,
    OGRouteStatic = 0x800,
    OGRouteScoped = 0x1000000,
    OGRouteHasDestination = 0x1,
    OGRouteHasGateway = 0x2,
    OGRouteHasMask = 0x4
};

typedef struct {
    uint16_t length;
    uint8_t version;
    uint8_t type;
    uint16_t index;
    int32_t flags;
    int32_t addresses;
    int32_t process;
    int32_t sequence;
    int32_t failure;
    int32_t use;
    uint32_t initialized;
    uint32_t metrics[14];
} OGRouteHeader;

typedef struct {
    OGRouteHeader header;
    uint8_t body[3 * sizeof(struct sockaddr_in6)];
    size_t used;
} OGRouteRequest;

typedef struct {
    const char *network;
    int prefix;
} OGRouteEntry;

static const OGRouteEntry OGRouteEverything[] = {
    {"1.0.0.0", 8}, {"2.0.0.0", 7}, {"4.0.0.0", 6}, {"8.0.0.0", 5}, {"16.0.0.0", 4}, {"32.0.0.0", 3}, {"64.0.0.0", 2}, {"128.0.0.0", 1}
};
static const OGRouteEntry OGRouteEverythingIPv6[] = {{"::", 2}, {"4000::", 2}, {"8000::", 2}, {"c000::", 2}};
static const OGRouteEntry OGRouteHeldIPv6[] = {{"::", 1}, {"8000::", 1}};

#define OGRouteCount(entries) (sizeof(entries) / sizeof((entries)[0]))

static OGTunnelScope OGRouteAppliedScope = OGTunnelScopeNone;
static bool OGRouteCarriedIPv6 = false;
static bool OGRouteHolds = false;

static void OGRouteAppend(OGRouteRequest *request, const void *address, size_t length)
{
    memcpy(request->body + request->used, address, length);
    request->used += (length + 3) & ~(size_t)3;
}

static int OGRouteSend(OGRouteRequest *request)
{
    static int32_t sequence = 0;
    int descriptor = socket(PF_ROUTE, SOCK_RAW, 0);
    if (descriptor < 0)
        return errno;
    shutdown(descriptor, SHUT_RD);
    request->header.length = (uint16_t)(sizeof(request->header) + request->used);
    request->header.version = OGRouteVersion;
    request->header.sequence = ++sequence;
    request->header.addresses = OGRouteHasDestination | OGRouteHasGateway | OGRouteHasMask;
    int failure = write(descriptor, request, request->header.length) < 0 ? errno : 0;
    close(descriptor);
    return failure;
}

static int OGRouteChangeIPv4(int type, struct in_addr network, int prefix, struct in_addr gateway, unsigned scope, bool rejects)
{
    OGRouteRequest request;
    memset(&request, 0, sizeof(request));
    request.header.type = (uint8_t)type;
    request.header.flags = OGRouteUp | OGRouteGateway | OGRouteStatic;
    if (rejects)
        request.header.flags |= OGRouteReject;
    if (scope != 0)
    {
        request.header.flags |= OGRouteScoped;
        request.header.index = (uint16_t)scope;
    }
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_len = sizeof(address);
    address.sin_family = AF_INET;
    address.sin_addr = network;
    OGRouteAppend(&request, &address, sizeof(address));
    address.sin_addr = gateway;
    OGRouteAppend(&request, &address, sizeof(address));
    address.sin_addr.s_addr = prefix == 0 ? 0 : htonl(0xffffffffU << (32 - prefix));
    OGRouteAppend(&request, &address, sizeof(address));
    return OGRouteSend(&request);
}

static int OGRouteChangeIPv6(int type, const OGRouteEntry *entry, bool carried)
{
    OGRouteRequest request;
    memset(&request, 0, sizeof(request));
    request.header.type = (uint8_t)type;
    request.header.flags = OGRouteUp | OGRouteGateway | OGRouteStatic;
    if (!carried)
        request.header.flags |= OGRouteReject;
    struct sockaddr_in6 address;
    memset(&address, 0, sizeof(address));
    address.sin6_len = sizeof(address);
    address.sin6_family = AF_INET6;
    if (inet_pton(AF_INET6, entry->network, &address.sin6_addr) != 1)
        return EINVAL;
    OGRouteAppend(&request, &address, sizeof(address));
    if (carried)
        inet_pton(AF_INET6, OGTunnelPeerAddressIPv6, &address.sin6_addr);
    else
        address.sin6_addr = in6addr_loopback;
    OGRouteAppend(&request, &address, sizeof(address));
    memset(&address.sin6_addr, 0, sizeof(address.sin6_addr));
    for (int bit = 0; bit < entry->prefix; bit++)
        address.sin6_addr.s6_addr[bit / 8] |= (uint8_t)(0x80 >> (bit % 8));
    OGRouteAppend(&request, &address, sizeof(address));
    return OGRouteSend(&request);
}

static int OGRouteChangeEntries(int type, const OGRouteEntry *entries, size_t count, bool rejects)
{
    struct in_addr gateway;
    inet_pton(AF_INET, rejects ? "127.0.0.1" : OGTunnelPeerAddress, &gateway);
    int result = 0;
    for (size_t index = 0; index < count; index++)
    {
        struct in_addr network;
        inet_pton(AF_INET, entries[index].network, &network);
        for (uint32_t half = 0; half < (rejects ? 1U : 2U); half++)
        {
            struct in_addr part = {htonl(ntohl(network.s_addr) | half << (31 - entries[index].prefix))};
            int failure = OGRouteChangeIPv4(type, part, entries[index].prefix + (rejects ? 0 : 1), gateway, 0, rejects);
            if (failure != 0 && failure != EEXIST && failure != ESRCH)
                result = failure;
        }
    }
    return result;
}

static int OGRouteChangeScope(int type, OGTunnelScope scope)
{
    if (scope != OGTunnelScopeEverything)
        return 0;
    for (size_t index = 0; index < OGRouteCount(OGRouteEverythingIPv6); index++)
    {
        bool carried = type == OGRouteAdd ? OGTunnelInterfaceCarriesIPv6() : OGRouteCarriedIPv6;
        if (OGRouteChangeIPv6(type, &OGRouteEverythingIPv6[index], carried) != 0 && type == OGRouteAdd && carried)
        {
            carried = false;
            OGRouteChangeIPv6(type, &OGRouteEverythingIPv6[index], carried);
        }
        OGRouteCarriedIPv6 = carried;
    }
    return OGRouteChangeEntries(type, OGRouteEverything, OGRouteCount(OGRouteEverything), false);
}

int OGRouteTableApply(OGTunnelScope scope)
{
    if (scope == OGRouteAppliedScope)
        return 0;
    OGRouteChangeScope(OGRouteDelete, OGRouteAppliedScope);
    OGRouteAppliedScope = scope;
    int failure = OGRouteChangeScope(OGRouteAdd, scope);
    if (failure == 0)
        return 0;
    OGRouteChangeScope(OGRouteDelete, scope);
    OGRouteAppliedScope = OGTunnelScopeNone;
    return failure;
}

void OGRouteTableHold(bool holds)
{
    if (holds == OGRouteHolds)
        return;
    OGRouteHolds = holds;
    int type = holds ? OGRouteAdd : OGRouteDelete;
    int failure = OGRouteChangeEntries(type, OGRouteEverything, OGRouteCount(OGRouteEverything), true);
    if (failure != 0)
        syslog(LOG_ERR, "traffic without VPN was not %s: %s", holds ? "stopped" : "allowed", strerror(failure));
    for (size_t index = 0; index < OGRouteCount(OGRouteHeldIPv6); index++)
        OGRouteChangeIPv6(type, &OGRouteHeldIPv6[index], false);
}

int OGRouteTableAddScopedDefault(struct in_addr router, unsigned interfaceIndex)
{
    struct in_addr network = {0};
    int failure = OGRouteChangeIPv4(OGRouteAdd, network, 0, router, interfaceIndex, false);
    return failure == EEXIST ? 0 : failure;
}
