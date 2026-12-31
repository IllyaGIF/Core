#include "OGWakeHold.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <stdint.h>

enum {
    OGWakeHoldLevel = 255
};

void OGWakeHoldBegin(void)
{
    static uint32_t assertion = 0;
    if (assertion != 0)
        return;
    void *library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    int (*create)(CFStringRef, uint32_t, CFStringRef, uint32_t *) = library == NULL ? NULL :
        (int (*)(CFStringRef, uint32_t, CFStringRef, uint32_t *))dlsym(library, "IOPMAssertionCreateWithName");
    if (create != NULL)
        create(CFSTR("NoIdleSleepAssertion"), OGWakeHoldLevel, CFSTR("dev.IllyaGIF.OnegramCore.update"), &assertion);
}
