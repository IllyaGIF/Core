#ifndef OGFlowTable_h
#define OGFlowTable_h

#include "../shared/OGAddress.h"

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    OGAddress destination;
    uint16_t destinationPort;
    uint16_t sourcePort;
} OGFlow;

typedef struct OGFlowTable OGFlowTable;

OGFlowTable *OGFlowTableCreate(void);
void OGFlowTableDestroy(OGFlowTable *table);
uint16_t OGFlowTableAdd(OGFlowTable *table, OGFlow flow, uint8_t route);
uint16_t OGFlowTablePort(OGFlowTable *table, OGFlow flow);
void OGFlowTableRemove(OGFlowTable *table, OGFlow flow);
bool OGFlowTableFind(OGFlowTable *table, uint16_t port, OGFlow *flow, uint8_t *route);

#endif
