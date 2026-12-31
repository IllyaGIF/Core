#ifndef OGNameSet_h
#define OGNameSet_h

#include "../shared/OGAddress.h"

typedef struct OGNameSet OGNameSet;

OGNameSet *OGNameSetCreate(const char *text, size_t length);
void OGNameSetDestroy(OGNameSet *set);
size_t OGNameSetCount(const OGNameSet *set);
bool OGNameSetContainsName(const OGNameSet *set, const char *name);
bool OGNameSetContainsAddress(const OGNameSet *set, OGAddress address);

#endif
