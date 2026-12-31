#include "OGSecureLookup.h"
#include "OGAddress.h"
#include "OGSiteName.h"

#include "OGCoreHTTPSFetch.h"
#include "OGCoreSocket.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <string.h>

enum {
    OGLookupQueryCapacity = 300,
    OGLookupAnswerCapacity = 4096,
    OGLookupAddressLimit = 8,
    OGLookupTimeout = 4,
    OGLookupTypeIPv4 = 1,
    OGLookupTypeIPv6 = 28
};

typedef struct {
    const char *name;
    const char *address;
} OGLookupServer;

typedef struct {
    uint8_t bytes[OGLookupAnswerCapacity];
    size_t length;
} OGLookupAnswer;

static const OGLookupServer OGLookupServers[] = {
    {"cloudflare-dns.com", "1.1.1.1"},
    {"dns.google", "8.8.8.8"},
    {"unfiltered.adguard-dns.com", "94.140.14.140"}
};

static size_t OGLookupWriteQuery(uint8_t *query, const char *host, uint8_t type)
{
    static const uint8_t header[12] = {0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0};
    size_t length = sizeof(header);
    memcpy(query, header, sizeof(header));
    while (*host != 0)
    {
        size_t label = strcspn(host, ".");
        if (label == 0 || label > 63 || length + label + 6 > OGLookupQueryCapacity)
            return 0;
        query[length++] = (uint8_t)label;
        memcpy(query + length, host, label);
        length += label;
        host += label;
        if (*host == '.')
            host++;
    }
    const uint8_t ending[5] = {0, 0, type, 0, 1};
    memcpy(query + length, ending, sizeof(ending));
    return length + sizeof(ending);
}

static int OGLookupReceive(void *context, const uint8_t *bytes, size_t length, int64_t expected)
{
    OGLookupAnswer *answer = context;
    (void)expected;
    if (length > sizeof(answer->bytes) - answer->length)
        return 1;
    memcpy(answer->bytes + answer->length, bytes, length);
    answer->length += length;
    return 0;
}

static bool OGLookupAsk(const OGLookupServer *server, const uint8_t *query, size_t length, OGLookupAnswer *answer)
{
    static const char *const headers[] = {"Content-Type: application/dns-message", "Accept: application/dns-message", NULL};
    OGCoreFetchRequest request;
    OGCoreFetchHead head;
    memset(&request, 0, sizeof(request));
    answer->length = 0;
    request.host = server->name;
    request.address = server->address;
    request.port = 443;
    request.path = "/dns-query";
    request.method = "POST";
    request.headers = headers;
    request.body = query;
    request.bodyLength = length;
    request.idleTimeoutSeconds = OGLookupTimeout;
    request.maximumBodyLength = sizeof(answer->bytes);
    request.receiveBody = OGLookupReceive;
    request.context = answer;
    return OGCoreHTTPSFetch(&request, &head) == OGCoreFetchStatusOK && head.statusCode == 200 && answer->length >= 12 && (answer->bytes[2] & 0x80) != 0;
}

static void OGLookupStore(OGAddress source, OGCoreSocketAddress *address)
{
    memset(address, 0, sizeof(*address));
    if (OGAddressIsIPv4(source))
    {
        struct sockaddr_in *ipv4 = (struct sockaddr_in *)&address->storage;
        ipv4->sin_len = sizeof(*ipv4);
        ipv4->sin_family = AF_INET;
        ipv4->sin_addr.s_addr = htonl(OGAddressIPv4(source));
        address->length = sizeof(*ipv4);
        return;
    }
    struct sockaddr_in6 *ipv6 = (struct sockaddr_in6 *)&address->storage;
    ipv6->sin6_len = sizeof(*ipv6);
    ipv6->sin6_family = AF_INET6;
    memcpy(&ipv6->sin6_addr, source.bytes, OGAddressLength);
    address->length = sizeof(*ipv6);
}

static int OGSecureLookupResolve(const char *host, OGCoreSocketAddress *addresses, int capacity)
{
    static const uint8_t types[] = {OGLookupTypeIPv4, OGLookupTypeIPv6};
    uint8_t query[OGLookupQueryCapacity];
    OGLookupAnswer answer;
    OGAddress found[OGLookupAddressLimit];
    if (strchr(host, '.') == NULL || OGCoreSocketHasNetwork() == 0)
        return 0;
    for (size_t index = 0; index < sizeof(OGLookupServers) / sizeof(OGLookupServers[0]); index++)
    {
        bool answered = false;
        for (size_t kind = 0; kind < sizeof(types); kind++)
        {
            size_t length = OGLookupWriteQuery(query, host, types[kind]);
            if (length == 0)
                return 0;
            if (!OGLookupAsk(&OGLookupServers[index], query, length, &answer))
                break;
            answered = true;
            int count = (int)OGSiteAddressesFromAnswer(answer.bytes, answer.length, found, OGLookupAddressLimit);
            if (count > capacity)
                count = capacity;
            for (int position = 0; position < count; position++)
                OGLookupStore(found[position], &addresses[position]);
            if (count != 0)
                return count;
        }
        if (answered)
            return 0;
    }
    return 0;
}

void OGSecureLookupInstall(void)
{
    OGCoreSocketSetReserveResolver(OGSecureLookupResolve);
}
