#include "OGFakeNames.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

enum {
    OGFakeCapacity = 8192,
    OGFakeProbes = 8
};

static const uint32_t OGFakeNetwork = 0xc6130000;

typedef struct {
    char *name;
    uint64_t used;
} OGFakeEntry;

static pthread_mutex_t OGFakeLock = PTHREAD_MUTEX_INITIALIZER;
static OGFakeEntry OGFakeEntries[OGFakeCapacity];
static uint64_t OGFakeClock = 0;

static uint32_t OGFakeHash(const char *name)
{
    uint32_t hash = 2166136261U;
    for (; *name != 0; name++)
        hash = (hash ^ (uint8_t)*name) * 16777619U;
    return hash ^ hash >> 15;
}

uint32_t OGFakeNamesAddress(const char *name)
{
    uint32_t start = OGFakeHash(name);
    uint32_t chosen = start % OGFakeCapacity;
    pthread_mutex_lock(&OGFakeLock);
    for (uint32_t probe = 0; probe < OGFakeProbes; probe++)
    {
        uint32_t index = (start + probe) % OGFakeCapacity;
        if (OGFakeEntries[index].name != NULL && strcmp(OGFakeEntries[index].name, name) == 0)
        {
            chosen = index;
            break;
        }
        if (OGFakeEntries[index].used < OGFakeEntries[chosen].used)
            chosen = index;
    }
    OGFakeEntry *entry = &OGFakeEntries[chosen];
    if (entry->name == NULL || strcmp(entry->name, name) != 0)
    {
        char *copy = strdup(name);
        if (copy == NULL)
        {
            pthread_mutex_unlock(&OGFakeLock);
            return 0;
        }
        free(entry->name);
        entry->name = copy;
    }
    entry->used = ++OGFakeClock;
    pthread_mutex_unlock(&OGFakeLock);
    return OGFakeNetwork + chosen + 1;
}

bool OGFakeNamesContains(OGAddress address)
{
    return OGAddressIsIPv4(address) && OGAddressIPv4(address) >> 16 == OGFakeNetwork >> 16;
}

bool OGFakeNamesFind(OGAddress address, char *name, size_t capacity)
{
    uint32_t index = OGFakeNamesContains(address) ? OGAddressIPv4(address) - OGFakeNetwork - 1 : OGFakeCapacity;
    if (index >= OGFakeCapacity)
        return false;
    pthread_mutex_lock(&OGFakeLock);
    OGFakeEntry *entry = &OGFakeEntries[index];
    bool found = entry->name != NULL && strlcpy(name, entry->name, capacity) < capacity;
    if (found)
        entry->used = ++OGFakeClock;
    pthread_mutex_unlock(&OGFakeLock);
    return found;
}
