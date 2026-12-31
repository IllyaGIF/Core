#ifndef OGAddress_h
#define OGAddress_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    OGAddressLength = 16,
    OGAddressTextCapacity = 46
};

typedef struct {
    uint8_t bytes[OGAddressLength];
} OGAddress;

OGAddress OGAddressMakeIPv4(uint32_t address);
OGAddress OGAddressMakeIPv6(const uint8_t *bytes);
bool OGAddressIsIPv4(OGAddress address);
uint32_t OGAddressIPv4(OGAddress address);
bool OGAddressEqual(OGAddress first, OGAddress second);
uint64_t OGAddressHash(OGAddress address);
bool OGAddressIsLocal(OGAddress address);
bool OGAddressRead(const char *text, OGAddress *address);
void OGAddressWrite(OGAddress address, char text[OGAddressTextCapacity]);
bool OGAddressReadNetwork(const char *text, OGAddress *first, OGAddress *last, int *prefix);

#endif
