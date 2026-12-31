#include "OGSafariPatch.h"

#include <dlfcn.h>
#include <stddef.h>
#include <string.h>

typedef void (*OGHookFunction)(void *symbol, void *replacement, void **original);

static OGHookFunction OGHook = NULL;

bool OGSafariPatchPrepare(void)
{
    static const char * const libraries[] = {
        "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
        "/usr/lib/libsubstrate.dylib"
    };
    OGHook = (OGHookFunction)dlsym(RTLD_DEFAULT, "MSHookFunction");
    for (size_t index = 0; OGHook == NULL && index < sizeof(libraries) / sizeof(libraries[0]); index++)
    {
        void *library = dlopen(libraries[index], RTLD_LAZY);
        if (library != NULL)
            OGHook = (OGHookFunction)dlsym(library, "MSHookFunction");
    }
    return OGHook != NULL;
}

#if defined(__arm__)

static bool OGIsThumb(const void *address)
{
    return ((uintptr_t)address & 1) != 0;
}

static const uint16_t *OGThumbCode(const void *address)
{
    return (const uint16_t *)((uintptr_t)address & ~(uintptr_t)1);
}

static bool OGIsWide(uint16_t first)
{
    return first >> 11 >= 29;
}

static bool OGIsLongBranch(uint16_t first, uint16_t second)
{
    return (first & 0xf800) == 0xf000 && (second & 0xd000) == 0x9000;
}

static bool OGEndsFunction(const uint16_t *code)
{
    if (OGIsWide(code[0]))
        return OGIsLongBranch(code[0], code[1]) || (code[0] == 0xe8bd && (code[1] & 0x8000) != 0);
    return (code[0] & 0xff87) == 0x4700 || (code[0] & 0xff00) == 0xbd00 || (code[0] & 0xf800) == 0xe000;
}

static bool OGResumeMatches(const void *address, const OGSafariResume *resume)
{
    return resume != NULL && OGIsThumb(address) && memcmp(OGThumbCode(address), resume->prologue, sizeof(resume->prologue)) == 0;
}

static bool OGPrologueMoves(const void *address)
{
    if (!OGIsThumb(address))
        return true;
    const uint16_t *code = OGThumbCode(address);
    size_t required = ((uintptr_t)code & 2) == 0 ? 6 : 7;
    size_t used = 0;
    unsigned conditional = 0;
    while (used < required)
    {
        const uint16_t *instruction = code + used;
        used += OGIsWide(instruction[0]) ? 2 : 1;
        if (conditional > 0)
            conditional--;
        else if ((instruction[0] & 0xff00) == 0xbf00 && (instruction[0] & 0x000f) != 0)
            conditional = 4 - (unsigned)__builtin_ctz(instruction[0] & 0x000f);
        else if (used < required && OGEndsFunction(instruction))
            return false;
    }
    return conditional == 0;
}

void *OGSafariPatchFollow(void *address)
{
    if (address == NULL || !OGIsThumb(address))
        return NULL;
    const uint16_t *code = OGThumbCode(address);
    if (code[0] != 0x2200 || !OGIsLongBranch(code[1], code[2]))
        return NULL;
    uint32_t sign = code[1] >> 10 & 1;
    uint32_t high = (code[2] >> 13 & 1) ^ sign ^ 1;
    uint32_t low = (code[2] >> 11 & 1) ^ sign ^ 1;
    uint32_t offset = sign << 24 | high << 23 | low << 22 | (uint32_t)(code[1] & 0x3ff) << 12 | (uint32_t)(code[2] & 0x7ff) << 1;
    if (sign != 0)
        offset |= 0xfe000000;
    return (void *)(((uintptr_t)(code + 3) + offset) | 1);
}

#else

static bool OGResumeMatches(const void *address, const OGSafariResume *resume)
{
    (void)address;
    (void)resume;
    return false;
}

static bool OGPrologueMoves(const void *address)
{
    const uint32_t *code = (const uint32_t *)address;
    for (size_t index = 0; index < 3; index++)
        if ((code[index] & 0xfc000000) == 0x14000000 || (code[index] & 0xff9ffc1f) == 0xd61f0000)
            return false;
    return true;
}

void *OGSafariPatchFollow(void *address)
{
    (void)address;
    return NULL;
}

#endif

bool OGSafariPatchPossible(const void *address, const OGSafariResume *resume)
{
    return address != NULL && (OGResumeMatches(address, resume) || OGPrologueMoves(address));
}

void OGSafariPatchApply(void *address, void *replacement, void **original, const OGSafariResume *resume)
{
    if (!OGResumeMatches(address, resume))
    {
        OGHook(address, replacement, original);
        return;
    }
    *resume->target = (uintptr_t)address + sizeof(resume->prologue);
    *original = resume->entry;
    OGHook(address, replacement, NULL);
}
