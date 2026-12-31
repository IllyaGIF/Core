#ifndef OGDirectNetwork_h
#define OGDirectNetwork_h

#include "OGCoreSocket.h"

#include <netinet/in.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

void OGDirectNetworkUpdate(unsigned interfaceIndex, const struct in_addr *resolvers, uint32_t count);
unsigned OGDirectNetworkInterface(void);
void OGDirectNetworkRequireInterface(bool required);
int OGDirectNetworkBind(int descriptor, bool ipv6);
int OGDirectNetworkResolve(const char *host, OGCoreSocketAddress *addresses, int capacity);
size_t OGDirectNetworkExchange(const uint8_t *query, size_t length, uint8_t *answer, size_t capacity);

#endif
