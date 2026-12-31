#include "OGAddress.h"

#include <arpa/inet.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>

static const uint8_t OGAddressIPv4Prefix[12] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff};

OGAddress OGAddressMakeIPv4(uint32_t address)
{
    OGAddress result;
    memcpy(result.bytes, OGAddressIPv4Prefix, sizeof(OGAddressIPv4Prefix));
    for (int index = 0; index < 4; index++)
        result.bytes[12 + index] = (uint8_t)(address >> (24 - index * 8));
    return result;
}

OGAddress OGAddressMakeIPv6(const uint8_t *bytes)
{
    OGAddress result;
    memcpy(result.bytes, bytes, sizeof(result.bytes));
    return result;
}

bool OGAddressIsIPv4(OGAddress address)
{
    return memcmp(address.bytes, OGAddressIPv4Prefix, sizeof(OGAddressIPv4Prefix)) == 0;
}

uint32_t OGAddressIPv4(OGAddress address)
{
    const uint8_t *bytes = address.bytes + 12;
    return (uint32_t)bytes[0] << 24 | (uint32_t)bytes[1] << 16 | (uint32_t)bytes[2] << 8 | bytes[3];
}

bool OGAddressEqual(OGAddress first, OGAddress second)
{
    return memcmp(first.bytes, second.bytes, sizeof(first.bytes)) == 0;
}

uint64_t OGAddressHash(OGAddress address)
{
    uint64_t hash = 14695981039346656037ULL;
    for (int index = 0; index < OGAddressLength; index++)
        hash = (hash ^ address.bytes[index]) * 1099511628211ULL;
    return hash ^ hash >> 29;
}

bool OGAddressIsLocal(OGAddress address)
{
    if (!OGAddressIsIPv4(address))
        return (address.bytes[0] & 0xfe) == 0xfc || (address.bytes[0] == 0xfe && (address.bytes[1] & 0xc0) == 0x80) || address.bytes[0] == 0xff;
    uint32_t value = OGAddressIPv4(address);
    return value >> 24 == 10 || value >> 20 == 0xac1 || value >> 16 == 0xc0a8 || value >> 16 == 0xa9fe || value >> 22 == 0x191 || value >> 28 == 0xe;
}

bool OGAddressRead(const char *text, OGAddress *address)
{
    struct in_addr ipv4;
    struct in6_addr ipv6;
    if (inet_pton(AF_INET, text, &ipv4) == 1)
        *address = OGAddressMakeIPv4(ntohl(ipv4.s_addr));
    else if (inet_pton(AF_INET6, text, &ipv6) == 1)
        *address = OGAddressMakeIPv6(ipv6.s6_addr);
    else
        return false;
    return true;
}

void OGAddressWrite(OGAddress address, char text[OGAddressTextCapacity])
{
    bool ipv4 = OGAddressIsIPv4(address);
    if (inet_ntop(ipv4 ? AF_INET : AF_INET6, address.bytes + (ipv4 ? 12 : 0), text, OGAddressTextCapacity) == NULL)
        text[0] = 0;
}

bool OGAddressReadNetwork(const char *text, OGAddress *first, OGAddress *last, int *prefix)
{
    char address[OGAddressTextCapacity];
    size_t length = strcspn(text, "/");
    if (length == 0 || length >= sizeof(address))
        return false;
    memcpy(address, text, length);
    address[length] = 0;
    if (!OGAddressRead(address, first))
        return false;
    bool ipv4 = OGAddressIsIPv4(*first);
    long bits = ipv4 ? 32 : 128;
    if (text[length] == '/')
    {
        char *end = NULL;
        long value = strtol(text + length + 1, &end, 10);
        if (end == text + length + 1 || *end != 0 || value < 0 || value > bits)
            return false;
        bits = value;
    }
    *prefix = (int)bits + (ipv4 ? 96 : 0);
    *last = *first;
    for (int bit = *prefix; bit < 128; bit++)
    {
        uint8_t mask = (uint8_t)(0x80 >> (bit % 8));
        first->bytes[bit / 8] &= (uint8_t)~mask;
        last->bytes[bit / 8] |= mask;
    }
    return true;
}
