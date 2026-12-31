#ifndef OGHelperProcess_h
#define OGHelperProcess_h

#include <stdbool.h>

#define OGHelperFolder "/var/root/Library/Preferences/onegram-core"
#define OGHelperPackage "dev.illyagif.onegramcore"

bool OGHelperProcessStart(const char *command, int output);
void OGHelperProcessPrepare(void);
void OGHelperMakeFolder(void);
bool OGHelperPackagesAreChanging(void);

#endif
