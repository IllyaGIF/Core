#ifndef OGRouteTable_h
#define OGRouteTable_h

#include "../shared/OGTunnelProtocol.h"

#include <stdbool.h>

int OGRouteTableApply(OGTunnelScope scope);
void OGRouteTableHold(bool holds);
int OGRouteTableAddScopedDefault(struct in_addr router, unsigned interfaceIndex);

#endif
