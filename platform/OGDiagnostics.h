#ifndef OGDiagnostics_h
#define OGDiagnostics_h

#include <stdbool.h>

extern bool OGDiagnosticsActive;

static inline bool OGDiagnosticsEnabled(void)
{
    return OGDiagnosticsActive;
}

#endif
