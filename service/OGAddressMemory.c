#include "OGAddressMemory.h"

#include <pthread.h>
#include <string.h>

enum {
    OGMemorySets = 1024,
    OGMemoryWays = 4
};

static const double OGMemoryLifetime = 6.0 * 3600.0;

typedef struct {
    OGAddress address;
    uint8_t action;
    double expires;
} OGMemoryEntry;

static pthread_mutex_t OGMemoryLock = PTHREAD_MUTEX_INITIALIZER;
static OGMemoryEntry OGMemory[OGMemorySets][OGMemoryWays];

static OGMemoryEntry *OGMemorySet(OGAddress address)
{
    return OGMemory[OGAddressHash(address) % OGMemorySets];
}

void OGAddressMemoryAdd(OGAddress address, uint8_t action, double now)
{
    pthread_mutex_lock(&OGMemoryLock);
    OGMemoryEntry *set = OGMemorySet(address);
    OGMemoryEntry *chosen = set;
    for (int index = 0; index < OGMemoryWays; index++)
    {
        if (OGAddressEqual(set[index].address, address))
        {
            chosen = &set[index];
            break;
        }
        if (set[index].expires < chosen->expires)
            chosen = &set[index];
    }
    chosen->address = address;
    chosen->action = action;
    chosen->expires = now + OGMemoryLifetime;
    pthread_mutex_unlock(&OGMemoryLock);
}

uint8_t OGAddressMemoryFind(OGAddress address, double now)
{
    uint8_t action = 0;
    pthread_mutex_lock(&OGMemoryLock);
    OGMemoryEntry *set = OGMemorySet(address);
    for (int index = 0; index < OGMemoryWays && action == 0; index++)
    {
        if (set[index].expires > now && OGAddressEqual(set[index].address, address))
            action = set[index].action;
    }
    pthread_mutex_unlock(&OGMemoryLock);
    return action;
}

void OGAddressMemoryClear(void)
{
    pthread_mutex_lock(&OGMemoryLock);
    memset(OGMemory, 0, sizeof(OGMemory));
    pthread_mutex_unlock(&OGMemoryLock);
}
