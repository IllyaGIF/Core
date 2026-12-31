#import "OGTraffic.h"

#import "OGFlowMeter.h"

#import <libkern/OSAtomic.h>
#import <pthread.h>

static volatile int64_t OGTrafficIncoming __attribute__((aligned(8))) = 0;
static volatile int64_t OGTrafficOutgoing __attribute__((aligned(8))) = 0;

static pthread_key_t OGTrafficKey;
static pthread_once_t OGTrafficOnce = PTHREAD_ONCE_INIT;

static void OGTrafficCreateKey(void)
{
    pthread_key_create(&OGTrafficKey, NULL);
}

void OGTrafficAttach(uint32_t identifier)
{
    pthread_once(&OGTrafficOnce, OGTrafficCreateKey);
    pthread_setspecific(OGTrafficKey, (void *)(uintptr_t)identifier);
}

static uint32_t OGTrafficAttached(void)
{
    pthread_once(&OGTrafficOnce, OGTrafficCreateKey);
    return (uint32_t)(uintptr_t)pthread_getspecific(OGTrafficKey);
}

void OGTrafficAddIncoming(size_t length)
{
    OSAtomicAdd64((int64_t)length, &OGTrafficIncoming);
    uint32_t identifier = OGTrafficAttached();
    if (identifier != 0)
        OGFlowMeterAdd(identifier, length, 0);
}

void OGTrafficAddOutgoing(size_t length)
{
    OSAtomicAdd64((int64_t)length, &OGTrafficOutgoing);
    uint32_t identifier = OGTrafficAttached();
    if (identifier != 0)
        OGFlowMeterAdd(identifier, 0, length);
}

OGTraffic OGTrafficTotal(void)
{
    OGTraffic traffic = {OSAtomicAdd64(0, &OGTrafficIncoming), OSAtomicAdd64(0, &OGTrafficOutgoing)};
    return traffic;
}
