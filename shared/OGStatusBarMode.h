#ifndef OGStatusBarMode_h
#define OGStatusBarMode_h

#define OGStatusBarModeName "dev.IllyaGIF.OnegramCore.statusBarMode"
#define OGStatusBarReadyName "dev.IllyaGIF.OnegramCore.statusBarReady"
#define OGStatusBarGeneration 1
#define OGStatusBarStartsPath "/var/mobile/Library/OnegramCore/statusbar.plist"
#define OGStatusBarBlockedKey "blocked"
#define OGStatusBarStartsKey "starts"
#define OGStatusBarLibrary "/Library/MobileSubstrate/DynamicLibraries/OnegramCoreStatusBar.dylib"

typedef enum {
    OGStatusBarModeNone,
    OGStatusBarModeBypass,
    OGStatusBarModeWARP,
    OGStatusBarModeVLESS,
    OGStatusBarModeTor
} OGStatusBarMode;

#endif
