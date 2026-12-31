#ifndef OGFlowMeter_h
#define OGFlowMeter_h

#include "../shared/OGAddress.h"
#include "../shared/OGSiteName.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    OGFlowMeterCapacity = 768
};

typedef struct {
    uint32_t identifier;
    OGAddress address;
    uint16_t port;
    uint16_t localPort;
    uint8_t protocol;
    uint8_t route;
    bool closed;
    bool shared;
    int64_t incoming;
    int64_t outgoing;
    double startedAt;
    double usedAt;
    char name[OGSiteNameCapacity];
} OGFlowRecord;

void OGFlowMeterSetOpened(void (*opened)(void));
uint32_t OGFlowMeterOpen(uint8_t protocol, uint16_t localPort, OGAddress address, uint16_t port, uint8_t route);
uint32_t OGFlowMeterOpenShared(const char *name, OGAddress address, uint16_t port, uint8_t route);
void OGFlowMeterBlockName(const char *name, uint8_t route);
void OGFlowMeterDescribe(uint32_t identifier, const char *name, uint8_t route);
void OGFlowMeterClose(uint32_t identifier);
void OGFlowMeterAdd(uint32_t identifier, size_t incoming, size_t outgoing);
void OGFlowMeterCount(uint8_t protocol, uint16_t localPort, OGAddress address, uint16_t port, uint8_t route, size_t incoming, size_t outgoing);
size_t OGFlowMeterCopy(OGFlowRecord *records, size_t capacity);
void OGFlowMeterCloseAll(void);

void OGFlowNamesRemember(const uint8_t *answer, size_t length);

#endif
