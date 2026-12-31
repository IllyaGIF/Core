#ifndef OGAddressMemory_h
#define OGAddressMemory_h

#include "../shared/OGAddress.h"

void OGAddressMemoryAdd(OGAddress address, uint8_t action, double now);
uint8_t OGAddressMemoryFind(OGAddress address, double now);
void OGAddressMemoryClear(void);

#endif
