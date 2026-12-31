#include "OGSiteName.h"

#include <ctype.h>
#include <string.h>

enum {
    OGPunycodeBase = 36,
    OGPunycodeMinimum = 1,
    OGPunycodeMaximum = 26,
    OGPunycodeSkew = 38,
    OGPunycodeDamp = 700,
    OGPunycodeBias = 72,
    OGPunycodeStart = 128,
    OGLabelLimit = 63
};

static const char *const OGRussianSites[] = {
    "ru", "su", "xn--p1ai", "xn--p1acf", "xn--80adxhks", "xn--d1acj3b", "moscow", "tatar",
    "vk.com", "vk.me", "vk.cc", "userapi.com", "vkuser.net", "vkuservideo.net", "vkuseraudio.net", "vk-cdn.net", "mycdn.me",
    "yandex.com", "yandex.net", "yastatic.net", "yandexcloud.net", "avito.st", "wbstatic.net", "2gis.com", "moex.com"
};

static uint32_t OGReadCharacter(const unsigned char **cursor)
{
    const unsigned char *bytes = *cursor;
    uint32_t value = bytes[0];
    size_t extra = value < 0x80 ? 0 : (value & 0xe0) == 0xc0 ? 1 : (value & 0xf0) == 0xe0 ? 2 : (value & 0xf8) == 0xf0 ? 3 : 4;
    if (extra == 4)
        return UINT32_MAX;
    if (extra != 0)
        value &= 0x3fU >> extra;
    for (size_t index = 1; index <= extra; index++)
    {
        if ((bytes[index] & 0xc0) != 0x80)
            return UINT32_MAX;
        value = value << 6 | (bytes[index] & 0x3f);
    }
    *cursor = bytes + extra + 1;
    return value;
}

static uint32_t OGLowerCharacter(uint32_t value)
{
    if (value < 0x80)
        return (uint32_t)tolower((int)value);
    if (value >= 0x410 && value <= 0x42f)
        return value + 0x20;
    if (value >= 0x400 && value <= 0x40f)
        return value + 0x50;
    return value;
}

static uint32_t OGAdaptBias(uint32_t delta, uint32_t points, bool first)
{
    delta = first ? delta / OGPunycodeDamp : delta / 2;
    delta += delta / points;
    uint32_t steps = 0;
    for (; delta > ((OGPunycodeBase - OGPunycodeMinimum) * OGPunycodeMaximum) / 2; steps += OGPunycodeBase)
        delta /= OGPunycodeBase - OGPunycodeMinimum;
    return steps + (OGPunycodeBase - OGPunycodeMinimum + 1) * delta / (delta + OGPunycodeSkew);
}

static char OGPunycodeDigit(uint32_t digit)
{
    return (char)(digit < 26 ? 'a' + digit : '0' + digit - 26);
}

static size_t OGEncodeLabel(const uint32_t *characters, size_t count, char *output, size_t capacity)
{
    size_t length = 0;
    for (size_t index = 0; index < count; index++)
    {
        if (characters[index] >= OGPunycodeStart)
            continue;
        if (length == capacity)
            return 0;
        output[length++] = (char)characters[index];
    }
    size_t basic = length;
    if (basic == count)
        return length;
    if (length + 5 > capacity)
        return 0;
    memmove(output + 4, output, length);
    memcpy(output, "xn--", 4);
    length += 4;
    if (basic != 0)
        output[length++] = '-';
    uint32_t current = OGPunycodeStart;
    uint32_t delta = 0;
    uint32_t bias = OGPunycodeBias;
    size_t handled = basic;
    while (handled < count)
    {
        uint32_t next = UINT32_MAX;
        for (size_t index = 0; index < count; index++)
        {
            if (characters[index] >= current && characters[index] < next)
                next = characters[index];
        }
        delta += (next - current) * (uint32_t)(handled + 1);
        current = next;
        for (size_t index = 0; index < count; index++)
        {
            if (characters[index] < current)
                delta++;
            if (characters[index] != current)
                continue;
            uint32_t rest = delta;
            for (uint32_t step = OGPunycodeBase;; step += OGPunycodeBase)
            {
                uint32_t threshold = step <= bias ? OGPunycodeMinimum : step >= bias + OGPunycodeMaximum ? OGPunycodeMaximum : step - bias;
                if (length == capacity)
                    return 0;
                if (rest < threshold)
                {
                    output[length++] = OGPunycodeDigit(rest);
                    break;
                }
                output[length++] = OGPunycodeDigit(threshold + (rest - threshold) % (OGPunycodeBase - threshold));
                rest = (rest - threshold) / (OGPunycodeBase - threshold);
            }
            bias = OGAdaptBias(delta, (uint32_t)handled + 1, handled == basic);
            delta = 0;
            handled++;
        }
        delta++;
        current++;
    }
    return length;
}

static bool OGIsNameCharacter(uint32_t value)
{
    return value >= 0x80 || isalnum((int)value) || value == '-' || value == '_';
}

bool OGSiteNameNormalize(const char *text, char *name, size_t capacity)
{
    while (isspace((unsigned char)*text))
        text++;
    const char *scheme = strstr(text, "://");
    if (scheme != NULL)
        text = scheme + 3;
    if (strncmp(text, "*.", 2) == 0)
        text += 2;
    if (strncasecmp(text, "www.", 4) == 0)
        text += 4;
    const unsigned char *cursor = (const unsigned char *)text;
    uint32_t label[OGLabelLimit];
    size_t count = 0;
    size_t length = 0;
    size_t labels = 0;
    for (;;)
    {
        bool ends = *cursor == 0 || *cursor == '/' || *cursor == ':' || *cursor == '?' || *cursor == '#' || isspace(*cursor);
        if (ends || *cursor == '.')
        {
            if (count == 0)
                return false;
            char encoded[OGLabelLimit];
            size_t size = OGEncodeLabel(label, count, encoded, sizeof(encoded));
            if (size == 0 || length + size + 2 > capacity)
                return false;
            if (length != 0)
                name[length++] = '.';
            memcpy(name + length, encoded, size);
            length += size;
            labels++;
            count = 0;
            if (ends)
                break;
            cursor++;
            if (*cursor == 0 || *cursor == '/')
                break;
            continue;
        }
        uint32_t value = OGReadCharacter(&cursor);
        if (value == UINT32_MAX || !OGIsNameCharacter(value) || count == OGLabelLimit)
            return false;
        label[count++] = OGLowerCharacter(value);
    }
    name[length] = 0;
    return labels > 1 || strncmp(name, "xn--", 4) == 0 || OGSiteNameIsRussian(name);
}

bool OGSiteNameBelongs(const char *name, const char *site)
{
    size_t nameLength = strlen(name);
    size_t siteLength = strlen(site);
    if (siteLength == 0 || nameLength < siteLength || strcasecmp(name + nameLength - siteLength, site) != 0)
        return false;
    return nameLength == siteLength || name[nameLength - siteLength - 1] == '.';
}

bool OGSiteNameIsRussian(const char *name)
{
    for (size_t index = 0; index < sizeof(OGRussianSites) / sizeof(OGRussianSites[0]); index++)
    {
        if (OGSiteNameBelongs(name, OGRussianSites[index]))
            return true;
    }
    return false;
}

bool OGSiteNameFromQuery(const uint8_t *bytes, size_t length, char *name, size_t capacity)
{
    if (length < 17 || (bytes[2] & 0xf8) != 0 || bytes[4] != 0 || bytes[5] != 1)
        return false;
    size_t offset = 12;
    size_t written = 0;
    while (offset < length && bytes[offset] != 0)
    {
        size_t label = bytes[offset++];
        if (label > OGLabelLimit || offset + label > length || written + label + 2 > capacity)
            return false;
        if (written != 0)
            name[written++] = '.';
        for (size_t index = 0; index < label; index++)
        {
            uint8_t value = bytes[offset + index];
            if (value <= ' ' || value == '.' || value >= 0x7f)
                return false;
            name[written++] = (char)tolower(value);
        }
        offset += label;
    }
    if (offset + 5 > length || written == 0)
        return false;
    name[written] = 0;
    return true;
}

static size_t OGRead16(const uint8_t *bytes)
{
    return (size_t)(bytes[0] << 8 | bytes[1]);
}

static bool OGSkipVector(const uint8_t *bytes, size_t length, size_t *offset, size_t prefix)
{
    if (*offset + prefix > length)
        return false;
    size_t size = prefix == 1 ? bytes[*offset] : OGRead16(bytes + *offset);
    *offset += prefix + size;
    return *offset <= length;
}

bool OGSiteNameFromHello(const uint8_t *bytes, size_t length, char *name, size_t capacity)
{
    size_t offset = 43;
    if (length < offset || bytes[0] != 22 || bytes[1] != 3 || bytes[5] != 1)
        return false;
    if (!OGSkipVector(bytes, length, &offset, 1) || !OGSkipVector(bytes, length, &offset, 2) || !OGSkipVector(bytes, length, &offset, 1) || offset + 2 > length)
        return false;
    offset += 2;
    while (offset + 4 <= length)
    {
        size_t type = OGRead16(bytes + offset);
        size_t size = OGRead16(bytes + offset + 2);
        offset += 4;
        if (type != 0)
        {
            offset += size;
            continue;
        }
        if (size < 5 || offset + size > length || bytes[offset + 2] != 0)
            return false;
        size_t nameLength = OGRead16(bytes + offset + 3);
        if (nameLength == 0 || nameLength + 5 > size || nameLength >= capacity)
            return false;
        for (size_t index = 0; index < nameLength; index++)
        {
            uint8_t value = bytes[offset + 5 + index];
            if (value <= ' ' || value >= 0x7f)
                return false;
            name[index] = (char)tolower(value);
        }
        name[nameLength] = 0;
        return true;
    }
    return false;
}

static size_t OGSkipAnswerName(const uint8_t *bytes, size_t length, size_t offset)
{
    while (offset < length)
    {
        uint8_t label = bytes[offset];
        if (label == 0)
            return offset + 1;
        if ((label & 0xc0) == 0xc0)
            return offset + 2;
        offset += (size_t)label + 1;
    }
    return length + 1;
}

bool OGSiteNameFromRequest(const uint8_t *bytes, size_t length, char *name, size_t capacity)
{
    static const char field[] = "\r\nhost:";
    size_t size = sizeof(field) - 1;
    if (length < 16 || !isupper(bytes[0]))
        return false;
    for (size_t start = 0; start + size < length; start++)
    {
        if (strncasecmp((const char *)bytes + start, field, size) != 0)
            continue;
        size_t offset = start + size;
        while (offset < length && bytes[offset] == ' ')
            offset++;
        size_t written = 0;
        while (offset < length && bytes[offset] != '\r' && bytes[offset] != ':')
        {
            uint8_t value = bytes[offset++];
            if (value <= ' ' || value >= 0x7f || written + 1 >= capacity)
                return false;
            name[written++] = (char)tolower(value);
        }
        name[written] = 0;
        return written != 0 && offset < length;
    }
    return false;
}

static size_t OGQuestionEnd(const uint8_t *bytes, size_t length)
{
    size_t offset = length < 17 ? length + 1 : OGSkipAnswerName(bytes, length, 12) + 4;
    return offset <= length ? offset : 0;
}

uint16_t OGSiteQueryType(const uint8_t *bytes, size_t length)
{
    size_t end = OGQuestionEnd(bytes, length);
    return end == 0 ? 0 : (uint16_t)OGRead16(bytes + end - 4);
}

size_t OGSiteAnswerWithoutAddress(const uint8_t *query, size_t length, uint8_t code, uint8_t *answer, size_t capacity)
{
    size_t end = OGQuestionEnd(query, length);
    if (end == 0 || end > capacity)
        return 0;
    memcpy(answer, query, end);
    answer[2] = (uint8_t)(0x80 | (query[2] & 0x01));
    answer[3] = (uint8_t)(0x80 | code);
    memset(answer + 4, 0, 8);
    answer[5] = 1;
    return end;
}

size_t OGSiteAnswerWithAddress(const uint8_t *query, size_t length, uint32_t address, uint8_t *answer, size_t capacity)
{
    size_t end = OGSiteAnswerWithoutAddress(query, length, 0, answer, capacity);
    const uint8_t record[16] = {0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 1, 0, 4, (uint8_t)(address >> 24), (uint8_t)(address >> 16), (uint8_t)(address >> 8), (uint8_t)address};
    if (end == 0 || end + sizeof(record) > capacity)
        return 0;
    answer[7] = 1;
    memcpy(answer + end, record, sizeof(record));
    return end + sizeof(record);
}

size_t OGSiteAddressesFromAnswer(const uint8_t *bytes, size_t length, OGAddress *addresses, size_t capacity)
{
    if (length < 12 || (bytes[2] & 0x80) == 0)
        return 0;
    size_t questions = OGRead16(bytes + 4);
    size_t answers = OGRead16(bytes + 6);
    size_t offset = 12;
    while (questions-- > 0 && offset <= length)
        offset = OGSkipAnswerName(bytes, length, offset) + 4;
    size_t count = 0;
    while (answers-- > 0 && count < capacity && offset <= length)
    {
        offset = OGSkipAnswerName(bytes, length, offset);
        if (offset + 10 > length)
            break;
        size_t type = OGRead16(bytes + offset);
        size_t size = OGRead16(bytes + offset + 8);
        offset += 10;
        if (offset + size > length)
            break;
        if (type == 1 && size == 4)
            addresses[count++] = OGAddressMakeIPv4((uint32_t)OGRead16(bytes + offset) << 16 | (uint32_t)OGRead16(bytes + offset + 2));
        else if (type == 28 && size == 16)
            addresses[count++] = OGAddressMakeIPv6(bytes + offset);
        offset += size;
    }
    return count;
}
