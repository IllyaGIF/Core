#include "OGNameSet.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint64_t *values;
    size_t count;
    size_t capacity;
} OGHashes;

typedef struct {
    OGAddress first;
    OGAddress last;
} OGRange;

struct OGNameSet {
    OGHashes sites;
    OGHashes exact;
    OGRange *ranges;
    size_t rangeCount;
    size_t rangeCapacity;
};

static uint64_t OGNameHash(const char *name, size_t length)
{
    uint64_t hash = 14695981039346656037ULL;
    for (size_t index = 0; index < length; index++)
        hash = (hash ^ (uint8_t)tolower((unsigned char)name[index])) * 1099511628211ULL;
    return hash;
}

static bool OGHashesAdd(OGHashes *hashes, uint64_t value)
{
    if (hashes->count == hashes->capacity)
    {
        size_t capacity = hashes->capacity == 0 ? 1024 : hashes->capacity * 2;
        uint64_t *values = realloc(hashes->values, capacity * sizeof(*values));
        if (values == NULL)
            return false;
        hashes->values = values;
        hashes->capacity = capacity;
    }
    hashes->values[hashes->count++] = value;
    return true;
}

static int OGCompareHashes(const void *first, const void *second)
{
    uint64_t left = *(const uint64_t *)first, right = *(const uint64_t *)second;
    return left < right ? -1 : left > right;
}

static int OGCompareRanges(const void *first, const void *second)
{
    return memcmp(((const OGRange *)first)->first.bytes, ((const OGRange *)second)->first.bytes, OGAddressLength);
}

static bool OGHashesContain(const OGHashes *hashes, uint64_t value)
{
    return hashes->count != 0 && bsearch(&value, hashes->values, hashes->count, sizeof(value), OGCompareHashes) != NULL;
}

static bool OGNameSetAddRange(OGNameSet *set, OGRange range)
{
    if (set->rangeCount == set->rangeCapacity)
    {
        size_t capacity = set->rangeCapacity == 0 ? 512 : set->rangeCapacity * 2;
        OGRange *ranges = realloc(set->ranges, capacity * sizeof(*ranges));
        if (ranges == NULL)
            return false;
        set->ranges = ranges;
        set->rangeCapacity = capacity;
    }
    set->ranges[set->rangeCount++] = range;
    return true;
}

static bool OGNameSetAddLine(OGNameSet *set, const char *line, size_t length)
{
    char text[256];
    OGRange range;
    int prefix;
    while (length != 0 && isspace((unsigned char)line[length - 1]))
        length--;
    while (length != 0 && isspace((unsigned char)*line))
    {
        line++;
        length--;
    }
    if (length == 0 || length >= sizeof(text) || *line == '#')
        return true;
    memcpy(text, line, length);
    text[length] = 0;
    if (OGAddressReadNetwork(text, &range.first, &range.last, &prefix))
        return OGNameSetAddRange(set, range);
    size_t skipped = strncmp(text, "+.", 2) == 0 || strncmp(text, "*.", 2) == 0 ? 2 : text[0] == '.' ? 1 : 0;
    return OGHashesAdd(skipped == 0 ? &set->exact : &set->sites, OGNameHash(text + skipped, length - skipped));
}

static void OGNameSetJoinRanges(OGNameSet *set)
{
    size_t kept = 0;
    qsort(set->ranges, set->rangeCount, sizeof(*set->ranges), OGCompareRanges);
    for (size_t index = 0; index < set->rangeCount; index++)
    {
        OGRange range = set->ranges[index];
        if (kept != 0 && memcmp(range.first.bytes, set->ranges[kept - 1].last.bytes, OGAddressLength) <= 0)
        {
            if (memcmp(range.last.bytes, set->ranges[kept - 1].last.bytes, OGAddressLength) > 0)
                set->ranges[kept - 1].last = range.last;
        }
        else
            set->ranges[kept++] = range;
    }
    set->rangeCount = kept;
}

OGNameSet *OGNameSetCreate(const char *text, size_t length)
{
    OGNameSet *set = calloc(1, sizeof(*set));
    const char *end = text + length;
    while (set != NULL && text < end)
    {
        const char *newline = memchr(text, '\n', (size_t)(end - text));
        const char *next = newline == NULL ? end : newline;
        if (!OGNameSetAddLine(set, text, (size_t)(next - text)))
        {
            OGNameSetDestroy(set);
            return NULL;
        }
        text = next + 1;
    }
    if (set == NULL)
        return NULL;
    if (set->sites.count != 0)
        qsort(set->sites.values, set->sites.count, sizeof(uint64_t), OGCompareHashes);
    if (set->exact.count != 0)
        qsort(set->exact.values, set->exact.count, sizeof(uint64_t), OGCompareHashes);
    if (set->rangeCount != 0)
        OGNameSetJoinRanges(set);
    return set;
}

void OGNameSetDestroy(OGNameSet *set)
{
    if (set == NULL)
        return;
    free(set->sites.values);
    free(set->exact.values);
    free(set->ranges);
    free(set);
}

size_t OGNameSetCount(const OGNameSet *set)
{
    return set == NULL ? 0 : set->sites.count + set->exact.count + set->rangeCount;
}

bool OGNameSetContainsName(const OGNameSet *set, const char *name)
{
    if (set == NULL)
        return false;
    if (OGHashesContain(&set->exact, OGNameHash(name, strlen(name))))
        return true;
    while (set->sites.count != 0 && name != NULL && *name != 0)
    {
        if (OGHashesContain(&set->sites, OGNameHash(name, strlen(name))))
            return true;
        name = strchr(name, '.');
        if (name != NULL)
            name++;
    }
    return false;
}

bool OGNameSetContainsAddress(const OGNameSet *set, OGAddress address)
{
    size_t low = 0, high = set == NULL ? 0 : set->rangeCount;
    while (low < high)
    {
        size_t middle = (low + high) / 2;
        const OGRange *range = &set->ranges[middle];
        if (memcmp(address.bytes, range->first.bytes, OGAddressLength) < 0)
            high = middle;
        else if (memcmp(address.bytes, range->last.bytes, OGAddressLength) > 0)
            low = middle + 1;
        else
            return true;
    }
    return false;
}
