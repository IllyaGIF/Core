#ifndef OGFakeNames_h
#define OGFakeNames_h

#include "../shared/OGAddress.h"

uint32_t OGFakeNamesAddress(const char *name);
bool OGFakeNamesContains(OGAddress address);
bool OGFakeNamesFind(OGAddress address, char *name, size_t capacity);

#endif
