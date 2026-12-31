#ifndef OGPacket_h
#define OGPacket_h

#include "../shared/OGAddress.h"

#include <netinet/in.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    OGPacketFamilyLength = 4,
    OGPacketProtocolTCP = 6,
    OGPacketProtocolUDP = 17,
    OGPacketProtocolICMPv6 = 58
};

typedef struct {
    size_t headerLength;
    size_t length;
    uint8_t protocol;
    bool startsPayload;
    bool fragmented;
    bool opensConnection;
    OGAddress source;
    OGAddress destination;
    uint16_t sourcePort;
    uint16_t destinationPort;
} OGPacketInfo;

bool OGPacketRead(const uint8_t *bytes, size_t length, OGPacketInfo *info);
void OGPacketRewrite(uint8_t *bytes, const OGPacketInfo *info, OGAddress source, uint16_t sourcePort, OGAddress destination, uint16_t destinationPort);
size_t OGPacketWriteDatagram(uint8_t *bytes, size_t capacity, OGAddress source, uint16_t sourcePort, OGAddress destination, uint16_t destinationPort, const uint8_t *payload, size_t length);
size_t OGPacketWriteUnreachable(uint8_t *bytes, size_t capacity, const uint8_t *original, const OGPacketInfo *info);

#endif
