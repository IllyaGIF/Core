#ifndef OGSafariPatch_h
#define OGSafariPatch_h

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint16_t prologue[8];
    void *entry;
    uintptr_t *target;
} OGSafariResume;

bool OGSafariPatchPrepare(void);
bool OGSafariPatchPossible(const void *address, const OGSafariResume *resume);
void OGSafariPatchApply(void *address, void *replacement, void **original, const OGSafariResume *resume);
void *OGSafariPatchFollow(void *address);

#endif
