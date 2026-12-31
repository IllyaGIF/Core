#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, OGUpdatePhase) {
    OGUpdatePhaseIdle,
    OGUpdatePhaseDownloading,
    OGUpdatePhaseReady,
    OGUpdatePhaseInstalling,
    OGUpdatePhaseFailed
};

typedef NS_ENUM(NSInteger, OGUpdateFailure) {
    OGUpdateFailureNone,
    OGUpdateFailureNetwork,
    OGUpdateFailureSpace,
    OGUpdateFailurePackage,
    OGUpdateFailureBusy,
    OGUpdateFailureInstall,
    OGUpdateFailureMobile
};

typedef NS_ENUM(NSInteger, OGUpdateRequest) {
    OGUpdateRequestNone,
    OGUpdateRequestCheck,
    OGUpdateRequestInstall
};

extern const char *const OGUpdateStateNotification;

extern NSString *const OGUpdatePhaseKey;
extern NSString *const OGUpdateFailureKey;
extern NSString *const OGUpdateVersionKey;
extern NSString *const OGUpdateBuildKey;
extern NSString *const OGUpdateSizeKey;
extern NSString *const OGUpdateProgressKey;
extern NSString *const OGUpdateChangedKey;
extern NSString *const OGUpdateCheckedKey;
extern NSString *const OGUpdateReadyKey;
extern NSString *const OGUpdateAttemptsKey;
extern NSString *const OGUpdateSeenKey;
extern NSString *const OGUpdateAnsweredKey;
extern NSString *const OGUpdateDetailKey;

@interface OGUpdateState : NSObject

+ (void)prepare;
+ (NSDictionary *)values;
+ (BOOL)saveValues:(NSDictionary *)values;
+ (BOOL)automatic;
+ (void)setAutomatic:(BOOL)automatic;
+ (void)setReopensApplication:(BOOL)reopens;
+ (BOOL)takeReopening;
+ (NSTimeInterval)sendRequest:(OGUpdateRequest)request;
+ (OGUpdateRequest)requestSentAt:(NSTimeInterval *)time;

@end
