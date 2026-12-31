#include "OGTunnelInterface.h"
#include "../shared/OGTunnelProtocol.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/sockio.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

enum {
    OGSystemDomain = 32,
    OGControlProtocol = 2,
    OGControlAddress = 2,
    OGTunnelNameOption = 2
};

typedef struct {
    uint32_t identifier;
    char name[96];
} OGControlInfo;

typedef struct {
    uint8_t length;
    uint8_t family;
    uint16_t address;
    uint32_t identifier;
    uint32_t unit;
    uint32_t reserved[5];
} OGControlSocketAddress;

#define OGControlGetInfo _IOWR('N', 3, OGControlInfo)

typedef struct {
    char name[IFNAMSIZ];
    struct sockaddr_in6 address;
    struct sockaddr_in6 destination;
    struct sockaddr_in6 mask;
    int flags;
    struct {
        time_t expires;
        time_t preferred;
        uint32_t validLifetime;
        uint32_t preferredLifetime;
    } lifetime;
} OGAliasIPv6;

#define OGControlAddIPv6 _IOW('i', 26, OGAliasIPv6)

static bool OGCarriesIPv6 = false;

bool OGTunnelInterfaceCarriesIPv6(void)
{
    return OGCarriesIPv6;
}

static bool OGTunnelInterfaceAddIPv6(const char *name)
{
    int descriptor = socket(AF_INET6, SOCK_DGRAM, 0);
    if (descriptor < 0)
        return false;
    OGAliasIPv6 alias;
    memset(&alias, 0, sizeof(alias));
    strlcpy(alias.name, name, sizeof(alias.name));
    alias.address.sin6_len = sizeof(alias.address);
    alias.address.sin6_family = AF_INET6;
    alias.destination = alias.address;
    alias.mask = alias.address;
    inet_pton(AF_INET6, OGTunnelLocalAddressIPv6, &alias.address.sin6_addr);
    inet_pton(AF_INET6, OGTunnelPeerAddressIPv6, &alias.destination.sin6_addr);
    memset(&alias.mask.sin6_addr, 0xff, sizeof(alias.mask.sin6_addr));
    alias.lifetime.validLifetime = UINT32_MAX;
    alias.lifetime.preferredLifetime = UINT32_MAX;
    bool added = ioctl(descriptor, OGControlAddIPv6, &alias) == 0;
    if (!added)
        syslog(LOG_NOTICE, "tunnel has no IPv6 address: %s", strerror(errno));
    close(descriptor);
    return added;
}

static int OGTunnelInterfaceConfigure(const char *name)
{
    int descriptor = socket(AF_INET, SOCK_DGRAM, 0);
    if (descriptor < 0)
        return errno;
    struct ifaliasreq alias;
    memset(&alias, 0, sizeof(alias));
    strlcpy(alias.ifra_name, name, sizeof(alias.ifra_name));
    struct sockaddr_in *addresses[] = {(struct sockaddr_in *)&alias.ifra_addr, (struct sockaddr_in *)&alias.ifra_broadaddr, (struct sockaddr_in *)&alias.ifra_mask};
    const char *values[] = {OGTunnelLocalAddress, OGTunnelPeerAddress, "255.255.255.255"};
    for (int index = 0; index < 3; index++)
    {
        addresses[index]->sin_len = sizeof(struct sockaddr_in);
        addresses[index]->sin_family = AF_INET;
        inet_pton(AF_INET, values[index], &addresses[index]->sin_addr);
    }
    struct ifreq request;
    memset(&request, 0, sizeof(request));
    strlcpy(request.ifr_name, name, sizeof(request.ifr_name));
    request.ifr_mtu = OGTunnelMTU;
    int failure = 0;
    if (ioctl(descriptor, SIOCAIFADDR, &alias) != 0 || ioctl(descriptor, SIOCSIFMTU, &request) != 0 || ioctl(descriptor, SIOCGIFFLAGS, &request) != 0)
        failure = errno;
    request.ifr_flags |= IFF_UP;
    if (failure == 0 && ioctl(descriptor, SIOCSIFFLAGS, &request) != 0)
        failure = errno;
    close(descriptor);
    return failure;
}

int OGTunnelInterfaceOpen(void)
{
    int descriptor = socket(OGSystemDomain, SOCK_DGRAM, OGControlProtocol);
    if (descriptor < 0)
        return -1;
    OGControlInfo info;
    memset(&info, 0, sizeof(info));
    strlcpy(info.name, "com.apple.net.utun_control", sizeof(info.name));
    OGControlSocketAddress address;
    memset(&address, 0, sizeof(address));
    address.length = sizeof(address);
    address.family = OGSystemDomain;
    address.address = OGControlAddress;
    char name[IFNAMSIZ];
    socklen_t nameLength = sizeof(name);
    int failure = 0;
    if (ioctl(descriptor, OGControlGetInfo, &info) != 0)
        failure = errno;
    address.identifier = info.identifier;
    if (failure == 0 && connect(descriptor, (struct sockaddr *)&address, sizeof(address)) != 0)
        failure = errno;
    if (failure == 0 && getsockopt(descriptor, OGControlProtocol, OGTunnelNameOption, name, &nameLength) != 0)
        failure = errno;
    if (failure == 0)
        failure = OGTunnelInterfaceConfigure(name);
    if (failure == 0)
        OGCarriesIPv6 = OGTunnelInterfaceAddIPv6(name);
    if (failure == 0 && (fcntl(descriptor, F_SETFD, FD_CLOEXEC) != 0 || fcntl(descriptor, F_SETFL, O_NONBLOCK) != 0))
        failure = errno;
    if (failure == 0)
        return descriptor;
    close(descriptor);
    errno = failure;
    return -1;
}
