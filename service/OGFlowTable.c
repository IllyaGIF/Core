#include "OGFlowTable.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

enum {
    OGFlowCapacity = 16384,
    OGFlowFirstPort = 20000,
    OGFlowBuckets = 8192,
    OGFlowEmpty = 0xffff
};

typedef struct {
    OGFlow flow;
    uint16_t next;
    uint16_t newer;
    uint16_t older;
    bool used;
    uint8_t route;
} OGFlowEntry;

struct OGFlowTable {
    pthread_mutex_t lock;
    OGFlowEntry entries[OGFlowCapacity];
    uint16_t buckets[OGFlowBuckets];
    uint16_t newest;
    uint16_t oldest;
};

static uint16_t OGFlowBucket(OGFlow flow)
{
    uint32_t hash = (uint32_t)OGAddressHash(flow.destination) ^ ((uint32_t)flow.destinationPort << 16 | flow.sourcePort) * 2246822519U;
    return (uint16_t)((hash ^ hash >> 15) % OGFlowBuckets);
}

static bool OGFlowEqual(OGFlow first, OGFlow second)
{
    return OGAddressEqual(first.destination, second.destination) && first.destinationPort == second.destinationPort && first.sourcePort == second.sourcePort;
}

OGFlowTable *OGFlowTableCreate(void)
{
    OGFlowTable *table = calloc(1, sizeof(*table));
    if (table == NULL)
        return NULL;
    pthread_mutex_init(&table->lock, NULL);
    memset(table->buckets, 0xff, sizeof(table->buckets));
    for (uint16_t index = 0; index < OGFlowCapacity; index++)
    {
        table->entries[index].newer = index == 0 ? OGFlowEmpty : (uint16_t)(index - 1);
        table->entries[index].older = index + 1 == OGFlowCapacity ? OGFlowEmpty : (uint16_t)(index + 1);
    }
    table->newest = 0;
    table->oldest = OGFlowCapacity - 1;
    return table;
}

void OGFlowTableDestroy(OGFlowTable *table)
{
    if (table == NULL)
        return;
    pthread_mutex_destroy(&table->lock);
    free(table);
}

static void OGFlowTouch(OGFlowTable *table, uint16_t index)
{
    OGFlowEntry *entry = &table->entries[index];
    if (table->newest == index)
        return;
    table->entries[entry->newer].older = entry->older;
    if (entry->older == OGFlowEmpty)
        table->oldest = entry->newer;
    else
        table->entries[entry->older].newer = entry->newer;
    entry->newer = OGFlowEmpty;
    entry->older = table->newest;
    table->entries[table->newest].newer = index;
    table->newest = index;
}

static void OGFlowForget(OGFlowTable *table, uint16_t index)
{
    OGFlowEntry *entry = &table->entries[index];
    if (!entry->used)
        return;
    uint16_t *link = &table->buckets[OGFlowBucket(entry->flow)];
    while (*link != index)
        link = &table->entries[*link].next;
    *link = entry->next;
    entry->used = false;
}

static uint16_t OGFlowLookup(OGFlowTable *table, OGFlow flow)
{
    uint16_t index = table->buckets[OGFlowBucket(flow)];
    while (index != OGFlowEmpty && !OGFlowEqual(table->entries[index].flow, flow))
        index = table->entries[index].next;
    return index;
}

uint16_t OGFlowTableAdd(OGFlowTable *table, OGFlow flow, uint8_t route)
{
    pthread_mutex_lock(&table->lock);
    uint16_t index = OGFlowLookup(table, flow);
    if (index == OGFlowEmpty)
    {
        uint16_t bucket = OGFlowBucket(flow);
        index = table->oldest;
        OGFlowForget(table, index);
        table->entries[index].flow = flow;
        table->entries[index].used = true;
        table->entries[index].next = table->buckets[bucket];
        table->buckets[bucket] = index;
    }
    table->entries[index].route = route;
    OGFlowTouch(table, index);
    pthread_mutex_unlock(&table->lock);
    return (uint16_t)(OGFlowFirstPort + index);
}

uint16_t OGFlowTablePort(OGFlowTable *table, OGFlow flow)
{
    pthread_mutex_lock(&table->lock);
    uint16_t index = OGFlowLookup(table, flow);
    if (index != OGFlowEmpty)
        OGFlowTouch(table, index);
    pthread_mutex_unlock(&table->lock);
    return index == OGFlowEmpty ? 0 : (uint16_t)(OGFlowFirstPort + index);
}

void OGFlowTableRemove(OGFlowTable *table, OGFlow flow)
{
    pthread_mutex_lock(&table->lock);
    uint16_t index = OGFlowLookup(table, flow);
    if (index != OGFlowEmpty)
        OGFlowForget(table, index);
    pthread_mutex_unlock(&table->lock);
}

bool OGFlowTableFind(OGFlowTable *table, uint16_t port, OGFlow *flow, uint8_t *route)
{
    if (port < OGFlowFirstPort || port >= OGFlowFirstPort + OGFlowCapacity)
        return false;
    uint16_t index = (uint16_t)(port - OGFlowFirstPort);
    pthread_mutex_lock(&table->lock);
    bool found = table->entries[index].used;
    if (found)
    {
        *flow = table->entries[index].flow;
        *route = table->entries[index].route;
        OGFlowTouch(table, index);
    }
    pthread_mutex_unlock(&table->lock);
    return found;
}
