#ifndef OGUpdateInstaller_h
#define OGUpdateInstaller_h

#include <stdbool.h>

int OGUpdateInstallerRun(bool resumes);
void OGUpdateInstallerResumeIfNeeded(void);

#endif
