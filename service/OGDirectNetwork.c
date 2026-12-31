#include "OGDirectNetwork.h"
#include "OGCoreSocket.h"
#include "OGDnstt.h"

#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

enum {
    OGBoundInterfaceIPv4 = 25,
    OGBoundInterfaceIPv6 = 125,
    OGResolverLimit = 6,
    OGResolverRounds = 2,
    OGResolverWait = 2000,
    OGResolverLimitSeconds = 7
};

static pthread_mutex_t OGDirectLock = PTHREAD_MUTEX_INITIALIZER;
static volatile unsigned OGDirectInterface = 0;
static volatile bool OGDirectInterfaceRequired = false;
static struct in_addr OGDirectResolvers[OGResolverLimit];
static uint32_t OGDirectResolverCount = 0;
static uint32_t OGNetworkResolverCount = 0;

static size_t OGWriteQuestion(uint8_t *query, size_t capacity, const char *host, uint16_t identifier)
{
    const uint8_t header[12] = {(uint8_t)(identifier >> 8), (uint8_t)identifier, 1, 0, 0, 1};
    size_t length = sizeof(header);
    memcpy(query, header, sizeof(header));
    while (*host != 0)
    {
        size_t label = strcspn(host, ".");
        if (label == 0 || label > 63 || length + label + 6 > capacity)
            return 0;
        query[length++] = (uint8_t)label;
        memcpy(query + length, host, label);
        length += label;
        host += label;
        if (*host == '.')
            host++;
    }
    const uint8_t ending[5] = {0, 0, 1, 0, 1};
    memcpy(query + length, ending, sizeof(ending));
    return length + sizeof(ending);
}

static size_t OGSkipName(const uint8_t *bytes, size_t length, size_t offset)
{
    while (offset < length)
    {
        uint8_t label = bytes[offset];
        if (label == 0)
            return offset + 1;
        if ((label & 0xc0) == 0xc0)
            return offset + 2;
        offset += (size_t)label + 1;
    }
    return length + 1;
}

static int OGReadAnswer(const uint8_t *bytes, size_t length, uint16_t identifier, OGCoreSocketAddress *addresses, int capacity)
{
    if (length < 12 || (bytes[0] << 8 | bytes[1]) != identifier || (bytes[2] & 0x80) == 0 || (bytes[3] & 0x0f) != 0)
        return 0;
    int questions = bytes[4] << 8 | bytes[5];
    int answers = bytes[6] << 8 | bytes[7];
    size_t offset = 12;
    while (questions-- > 0)
        offset = OGSkipName(bytes, length, offset) + 4;
    int count = 0;
    while (answers-- > 0 && count < capacity)
    {
        offset = OGSkipName(bytes, length, offset);
        if (offset + 10 > length)
            break;
        int type = bytes[offset] << 8 | bytes[offset + 1];
        size_t size = (size_t)(bytes[offset + 8] << 8 | bytes[offset + 9]);
        offset += 10;
        if (offset + size > length)
            break;
        if (type == 1 && size == 4)
        {
            struct sockaddr_in *address = (struct sockaddr_in *)&addresses[count].storage;
            memset(&addresses[count], 0, sizeof(addresses[count]));
            address->sin_len = sizeof(*address);
            address->sin_family = AF_INET;
            memcpy(&address->sin_addr, bytes + offset, 4);
            addresses[count++].length = sizeof(*address);
        }
        offset += size;
    }
    return count;
}

static size_t OGAskResolver(struct in_addr resolver, const uint8_t *query, size_t queryLength, uint8_t *answer, size_t capacity)
{
    int descriptor = socket(AF_INET, SOCK_DGRAM, 0);
    if (descriptor < 0)
        return 0;
    struct sockaddr_in server;
    memset(&server, 0, sizeof(server));
    server.sin_len = sizeof(server);
    server.sin_family = AF_INET;
    server.sin_port = htons(53);
    server.sin_addr = resolver;
    ssize_t length = 0;
    if (connect(descriptor, (struct sockaddr *)&server, sizeof(server)) == 0 && send(descriptor, query, queryLength, 0) == (ssize_t)queryLength)
    {
        struct pollfd item = {descriptor, POLLIN, 0};
        if (poll(&item, 1, OGResolverWait) > 0)
            length = recv(descriptor, answer, capacity, 0);
    }
    close(descriptor);
    return length >= 12 && answer[0] == query[0] && answer[1] == query[1] && (answer[2] & 0x80) != 0 ? (size_t)length : 0;
}

size_t OGDirectNetworkExchange(const uint8_t *query, size_t length, uint8_t *answer, size_t capacity)
{
    struct in_addr resolvers[OGResolverLimit];
    pthread_mutex_lock(&OGDirectLock);
    uint32_t count = OGDirectInterface == 0 ? 0 : OGDirectResolverCount;
    memcpy(resolvers, OGDirectResolvers, sizeof(resolvers));
    pthread_mutex_unlock(&OGDirectLock);
    time_t deadline = time(NULL) + OGResolverLimitSeconds;
    for (int round = 0; length >= 12 && round < OGResolverRounds; round++)
    {
        for (uint32_t index = 0; index < count && time(NULL) < deadline; index++)
        {
            size_t received = OGAskResolver(resolvers[index], query, length, answer, capacity);
            if (received != 0)
                return received;
        }
    }
    return 0;
}

int OGDirectNetworkResolve(const char *host, OGCoreSocketAddress *addresses, int capacity)
{
    uint8_t query[512];
    uint8_t answer[1024];
    uint16_t identifier = (uint16_t)arc4random();
    size_t length = strchr(host, '.') == NULL ? 0 : OGWriteQuestion(query, sizeof(query), host, identifier);
    size_t received = OGDirectNetworkExchange(query, length, answer, sizeof(answer));
    return OGReadAnswer(answer, received, identifier, addresses, capacity);
}

int OGDirectNetworkBind(int descriptor, bool ipv6)
{
    int interface = (int)OGDirectInterface;
    if (interface == 0)
        return -1;
    return setsockopt(descriptor, ipv6 ? IPPROTO_IPV6 : IPPROTO_IP, ipv6 ? OGBoundInterfaceIPv6 : OGBoundInterfaceIPv4, &interface, sizeof(interface));
}

static int OGCopyNetworkResolvers(char resolvers[][64], int capacity)
{
    int copied = 0;
    pthread_mutex_lock(&OGDirectLock);
    for (uint32_t index = 0; OGDirectInterface != 0 && index < OGNetworkResolverCount && copied < capacity; index++)
    {
        char address[INET_ADDRSTRLEN];
        if (inet_ntop(AF_INET, &OGDirectResolvers[index], address, sizeof(address)) != NULL)
            snprintf(resolvers[copied++], 64, "%s:53", address);
    }
    pthread_mutex_unlock(&OGDirectLock);
    return copied;
}

void OGDirectNetworkUpdate(unsigned interfaceIndex, const struct in_addr *resolvers, uint32_t count)
{
    pthread_mutex_lock(&OGDirectLock);
    OGDirectResolverCount = 0;
    for (uint32_t index = 0; index < count && OGDirectResolverCount + 2 < OGResolverLimit; index++)
        OGDirectResolvers[OGDirectResolverCount++] = resolvers[index];
    OGNetworkResolverCount = OGDirectResolverCount;
    inet_pton(AF_INET, "1.1.1.1", &OGDirectResolvers[OGDirectResolverCount++]);
    inet_pton(AF_INET, "8.8.8.8", &OGDirectResolvers[OGDirectResolverCount++]);
    pthread_mutex_unlock(&OGDirectLock);
    OGDirectInterface = interfaceIndex;
    OGCoreSocketSetResolver(OGDirectNetworkResolve);
    OGDnsttSetResolverSource(OGCopyNetworkResolvers);
}

unsigned OGDirectNetworkInterface(void)
{
    return OGDirectInterface;
}

void OGDirectNetworkRequireInterface(bool required)
{
    OGDirectInterfaceRequired = required;
}

static bool OGBindDirectly(int descriptor, const struct sockaddr *address)
{
    if (address == NULL)
        return true;
    bool ipv4 = address->sa_family == AF_INET && ntohl(((const struct sockaddr_in *)address)->sin_addr.s_addr) >> 24 != IN_LOOPBACKNET;
    bool ipv6 = address->sa_family == AF_INET6 && !IN6_IS_ADDR_LOOPBACK(&((const struct sockaddr_in6 *)address)->sin6_addr);
    if (!ipv4 && !ipv6)
        return true;
    int interface = (int)OGDirectInterface;
    if (interface == 0)
        return !OGDirectInterfaceRequired;
    int failure = ipv4 ? setsockopt(descriptor, IPPROTO_IP, OGBoundInterfaceIPv4, &interface, sizeof(interface)) :
        setsockopt(descriptor, IPPROTO_IPV6, OGBoundInterfaceIPv6, &interface, sizeof(interface));
    if (failure != 0)
        syslog(LOG_ERR, "connection was not bound to interface %d: %s", interface, strerror(errno));
    return true;
}

int connect(int descriptor, const struct sockaddr *address, socklen_t length)
{
    static int (*systemConnect)(int, const struct sockaddr *, socklen_t) = NULL;
    if (systemConnect == NULL)
        systemConnect = (int (*)(int, const struct sockaddr *, socklen_t))dlsym(RTLD_NEXT, "connect");
    if (!OGBindDirectly(descriptor, address))
    {
        errno = ENETUNREACH;
        return -1;
    }
    return systemConnect(descriptor, address, length);
}
