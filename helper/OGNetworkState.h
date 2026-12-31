#ifndef OGNetworkState_h
#define OGNetworkState_h

#include "../shared/OGTunnelProtocol.h"

#include <stdbool.h>

typedef struct {
    unsigned interfaceIndex;
    struct in_addr router;
    uint32_t resolverCount;
    struct in_addr resolvers[OGTunnelResolverLimit];
} OGNetworkSummary;

bool OGNetworkStateStart(void (*changed)(void));
OGNetworkSummary OGNetworkStateSummary(void);
void OGNetworkStateOverrideResolvers(bool overrides);
void OGNetworkStateFindOtherTunnel(char name[OGTunnelNameCapacity]);

#endif
