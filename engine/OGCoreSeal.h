#import <Foundation/Foundation.h>

BOOL OGCoreSealIsWrapped(NSData *data);
BOOL OGCoreSealKeyAvailable(void);
BOOL OGCoreSealIsLocked(NSData *data);
NSData *OGCoreSealSeal(NSData *plaintext);
NSData *OGCoreSealOpen(NSData *stored);
BOOL OGCoreSealHelperAnswers(void);
NSData *OGCoreSealSealFile(NSData *plaintext);
NSData *OGCoreSealOpenFile(NSData *stored);
