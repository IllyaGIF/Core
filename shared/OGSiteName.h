#ifndef OGSiteName_h
#define OGSiteName_h

#include "OGAddress.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    OGSiteNameCapacity = 256
};

bool OGSiteNameNormalize(const char *text, char *name, size_t capacity);
bool OGSiteNameBelongs(const char *name, const char *site);
bool OGSiteNameIsRussian(const char *name);
bool OGSiteNameFromQuery(const uint8_t *bytes, size_t length, char *name, size_t capacity);
bool OGSiteNameFromHello(const uint8_t *bytes, size_t length, char *name, size_t capacity);
bool OGSiteNameFromRequest(const uint8_t *bytes, size_t length, char *name, size_t capacity);
uint16_t OGSiteQueryType(const uint8_t *bytes, size_t length);
size_t OGSiteAnswerWithoutAddress(const uint8_t *query, size_t length, uint8_t code, uint8_t *answer, size_t capacity);
size_t OGSiteAnswerWithAddress(const uint8_t *query, size_t length, uint32_t address, uint8_t *answer, size_t capacity);
size_t OGSiteAddressesFromAnswer(const uint8_t *bytes, size_t length, OGAddress *addresses, size_t capacity);

#endif
