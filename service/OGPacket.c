#include "OGPacket.h"

#include <arpa/inet.h>
#include <string.h>
#include <sys/param.h>

enum {
    OGHeaderLength = 20,
    OGHeaderLengthIPv6 = 40,
    OGFragmentHeader = 44,
    OGUnreachableQuoteIPv6 = 128,
    OGDatagramHeaderLength = 8,
    OGChecksumOffsetTCP = 16,
    OGChecksumOffsetUDP = 6,
    OGUnreachableQuote = 8
};

static uint16_t OGRead16(const uint8_t *bytes)
{
    return (uint16_t)(bytes[0] << 8 | bytes[1]);
}

static uint32_t OGRead32(const uint8_t *bytes)
{
    return (uint32_t)OGRead16(bytes) << 16 | OGRead16(bytes + 2);
}

static void OGWrite16(uint8_t *bytes, uint16_t value)
{
    bytes[0] = (uint8_t)(value >> 8);
    bytes[1] = (uint8_t)value;
}

static uint16_t OGFold(uint32_t sum)
{
    while (sum >> 16 != 0)
        sum = (sum & 0xffff) + (sum >> 16);
    return (uint16_t)sum;
}

static uint32_t OGSum(const uint8_t *bytes, size_t length, uint32_t sum)
{
    for (; length > 1; length -= 2, bytes += 2)
        sum += OGRead16(bytes);
    return length == 0 ? sum : sum + (uint32_t)(bytes[0] << 8);
}

static uint32_t OGDifference(uint32_t before, uint32_t after)
{
    return (~(before >> 16) & 0xffff) + (~before & 0xffff) + (after >> 16) + (after & 0xffff);
}

static uint32_t OGAddressDifference(OGAddress before, OGAddress after)
{
    uint32_t difference = 0;
    for (int offset = OGAddressIsIPv4(before) ? 12 : 0; offset < OGAddressLength; offset += 4)
        difference += OGFold(OGDifference(OGRead32(before.bytes + offset), OGRead32(after.bytes + offset)));
    return difference;
}

static void OGAdjustChecksum(uint8_t *checksum, uint32_t difference)
{
    uint32_t sum = (~(uint32_t)OGRead16(checksum) & 0xffff) + OGFold(difference);
    OGWrite16(checksum, (uint16_t)~OGFold(sum));
}

static bool OGPacketReadPorts(const uint8_t *bytes, OGPacketInfo *info)
{
    if (!info->startsPayload || (info->protocol != OGPacketProtocolTCP && info->protocol != OGPacketProtocolUDP))
        return true;
    size_t minimum = info->protocol == OGPacketProtocolTCP ? OGHeaderLength : OGDatagramHeaderLength;
    if (info->length < info->headerLength + minimum)
        return false;
    info->sourcePort = OGRead16(bytes + info->headerLength);
    info->destinationPort = OGRead16(bytes + info->headerLength + 2);
    info->opensConnection = info->protocol == OGPacketProtocolTCP && (bytes[info->headerLength + 13] & 0x12) == 0x02;
    return true;
}

static bool OGPacketReadIPv6(const uint8_t *bytes, size_t length, OGPacketInfo *info)
{
    if (length < OGHeaderLengthIPv6)
        return false;
    info->headerLength = OGHeaderLengthIPv6;
    info->length = (size_t)OGRead16(bytes + 4) + OGHeaderLengthIPv6;
    if (info->length > length)
        return false;
    info->protocol = bytes[6];
    info->source = OGAddressMakeIPv6(bytes + 8);
    info->destination = OGAddressMakeIPv6(bytes + 24);
    info->fragmented = info->protocol == OGFragmentHeader;
    info->startsPayload = !info->fragmented;
    return !OGAddressIsIPv4(info->source) && !OGAddressIsIPv4(info->destination) && OGPacketReadPorts(bytes, info);
}

bool OGPacketRead(const uint8_t *bytes, size_t length, OGPacketInfo *info)
{
    memset(info, 0, sizeof(*info));
    if (length >= 1 && bytes[0] >> 4 == 6)
        return OGPacketReadIPv6(bytes, length, info);
    if (length < OGHeaderLength || bytes[0] >> 4 != 4)
        return false;
    info->headerLength = (size_t)(bytes[0] & 0x0f) * 4;
    info->length = OGRead16(bytes + 2);
    if (info->headerLength < OGHeaderLength || info->length < info->headerLength || info->length > length)
        return false;
    info->protocol = bytes[9];
    info->startsPayload = (OGRead16(bytes + 6) & 0x1fff) == 0;
    info->fragmented = (OGRead16(bytes + 6) & 0x3fff) != 0;
    info->source = OGAddressMakeIPv4(OGRead32(bytes + 12));
    info->destination = OGAddressMakeIPv4(OGRead32(bytes + 16));
    return OGPacketReadPorts(bytes, info);
}

void OGPacketRewrite(uint8_t *bytes, const OGPacketInfo *info, OGAddress source, uint16_t sourcePort, OGAddress destination, uint16_t destinationPort)
{
    uint32_t addresses = OGAddressDifference(info->source, source) + OGAddressDifference(info->destination, destination);
    if (OGAddressIsIPv4(info->source))
    {
        memcpy(bytes + 12, source.bytes + 12, 4);
        memcpy(bytes + 16, destination.bytes + 12, 4);
        OGAdjustChecksum(bytes + 10, addresses);
    }
    else
    {
        memcpy(bytes + 8, source.bytes, OGAddressLength);
        memcpy(bytes + 24, destination.bytes, OGAddressLength);
    }
    uint8_t *segment = bytes + info->headerLength;
    if (info->startsPayload && info->protocol == OGPacketProtocolICMPv6 && info->length >= info->headerLength + 4)
        OGAdjustChecksum(segment + 2, addresses);
    if (!info->startsPayload || (info->protocol != OGPacketProtocolTCP && info->protocol != OGPacketProtocolUDP))
        return;
    uint8_t *checksum = segment + (info->protocol == OGPacketProtocolTCP ? OGChecksumOffsetTCP : OGChecksumOffsetUDP);
    OGWrite16(segment, sourcePort);
    OGWrite16(segment + 2, destinationPort);
    if (info->protocol == OGPacketProtocolUDP && OGRead16(checksum) == 0)
        return;
    uint32_t ports = OGFold(OGDifference((uint32_t)info->sourcePort << 16 | info->destinationPort, (uint32_t)sourcePort << 16 | destinationPort));
    OGAdjustChecksum(checksum, addresses + ports);
    if (info->protocol == OGPacketProtocolUDP && OGRead16(checksum) == 0)
        OGWrite16(checksum, 0xffff);
}

static size_t OGWriteHeader(uint8_t *bytes, size_t payload, uint8_t protocol, OGAddress source, OGAddress destination)
{
    if (!OGAddressIsIPv4(source))
    {
        memset(bytes, 0, OGHeaderLengthIPv6);
        bytes[0] = 0x60;
        OGWrite16(bytes + 4, (uint16_t)payload);
        bytes[6] = protocol;
        bytes[7] = 64;
        memcpy(bytes + 8, source.bytes, OGAddressLength);
        memcpy(bytes + 24, destination.bytes, OGAddressLength);
        return OGHeaderLengthIPv6;
    }
    memset(bytes, 0, OGHeaderLength);
    bytes[0] = 0x45;
    OGWrite16(bytes + 2, (uint16_t)(OGHeaderLength + payload));
    bytes[8] = 64;
    bytes[9] = protocol;
    memcpy(bytes + 12, source.bytes + 12, 4);
    memcpy(bytes + 16, destination.bytes + 12, 4);
    OGWrite16(bytes + 10, (uint16_t)~OGFold(OGSum(bytes, OGHeaderLength, 0)));
    return OGHeaderLength;
}

static uint16_t OGPayloadChecksum(const uint8_t *bytes, size_t header, size_t payload, uint8_t protocol)
{
    size_t offset = header == OGHeaderLength ? 12 : 8;
    uint32_t sum = OGSum(bytes + offset, header - offset, protocol + (uint32_t)payload);
    return (uint16_t)~OGFold(OGSum(bytes + header, payload, sum));
}

size_t OGPacketWriteDatagram(uint8_t *bytes, size_t capacity, OGAddress source, uint16_t sourcePort, OGAddress destination, uint16_t destinationPort, const uint8_t *payload, size_t length)
{
    size_t segmentLength = OGDatagramHeaderLength + length;
    size_t total = (OGAddressIsIPv4(source) ? (size_t)OGHeaderLength : (size_t)OGHeaderLengthIPv6) + segmentLength;
    if (total > capacity || total > UINT16_MAX || OGAddressIsIPv4(source) != OGAddressIsIPv4(destination))
        return 0;
    size_t header = OGWriteHeader(bytes, segmentLength, OGPacketProtocolUDP, source, destination);
    uint8_t *segment = bytes + header;
    OGWrite16(segment, sourcePort);
    OGWrite16(segment + 2, destinationPort);
    OGWrite16(segment + 4, (uint16_t)segmentLength);
    OGWrite16(segment + 6, 0);
    memcpy(segment + OGDatagramHeaderLength, payload, length);
    uint16_t checksum = OGPayloadChecksum(bytes, header, segmentLength, OGPacketProtocolUDP);
    OGWrite16(segment + 6, checksum == 0 ? 0xffff : checksum);
    return total;
}

size_t OGPacketWriteUnreachable(uint8_t *bytes, size_t capacity, const uint8_t *original, const OGPacketInfo *info)
{
    bool ipv4 = OGAddressIsIPv4(info->source);
    size_t quoted = ipv4 ? info->headerLength + OGUnreachableQuote : MIN(info->length, (size_t)OGUnreachableQuoteIPv6);
    size_t payload = OGDatagramHeaderLength + quoted;
    size_t total = (ipv4 ? (size_t)OGHeaderLength : (size_t)OGHeaderLengthIPv6) + payload;
    if (total > capacity || info->length < quoted)
        return 0;
    size_t header = OGWriteHeader(bytes, payload, ipv4 ? 1 : OGPacketProtocolICMPv6, info->destination, info->source);
    uint8_t *message = bytes + header;
    memset(message, 0, OGDatagramHeaderLength);
    message[0] = ipv4 ? 3 : 1;
    message[1] = ipv4 ? 3 : 4;
    memcpy(message + OGDatagramHeaderLength, original, quoted);
    OGWrite16(message + 2, ipv4 ? (uint16_t)~OGFold(OGSum(message, payload, 0)) : OGPayloadChecksum(bytes, header, payload, OGPacketProtocolICMPv6));
    return total;
}
