#import "OGCoreSupport.h"

extern NSString * const VLESSSubscriptionsDidChangeNotification;
extern NSString * const VLESSSubscriptionsInfoDidChangeNotification;

@interface VLESSSubscriptions : NSObject

+ (VLESSSubscriptions *)shared;
+ (BOOL)isSubscriptionLink:(NSString *)text;
+ (BOOL)isCleartextLink:(NSString *)text;

- (NSArray *)allLines;
- (NSArray *)manualLines;
- (BOOL)addText:(NSString *)text skipped:(NSString **)skipped error:(NSString **)error;
- (BOOL)removeManualLine:(NSString *)line error:(NSString **)error;

- (BOOL)replaceManualLine:(NSString *)line withLine:(NSString *)replacement error:(NSString **)error;
- (BOOL)setTitle:(NSString *)title userAgent:(NSString *)agent forURL:(NSString *)url error:(NSString **)error;
- (BOOL)refreshSubscription:(NSString *)url error:(NSString **)error;

- (NSString *)addURL:(NSString *)url error:(NSString **)error;

- (NSArray *)subscriptions;
- (BOOL)removeAtIndex:(NSUInteger)index error:(NSString **)error;

- (NSDictionary *)premium;
- (NSString *)premiumInstallation:(NSString **)error;
- (BOOL)storePremium:(NSDictionary *)premium error:(NSString **)error;
@property (nonatomic, readonly) NSError *storageError;
@property (nonatomic, readonly) NSString *selectedLine;
- (BOOL)selectLine:(NSString *)line error:(NSString **)error;

- (NSDictionary *)transferableState;
- (BOOL)restoreState:(NSDictionary *)restored error:(NSString **)error;
- (BOOL)mergeTransferredState:(NSDictionary *)transferred error:(NSString **)error;

- (void)refreshIfStale;
- (void)reloadStoredState;

@end
