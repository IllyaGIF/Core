#import "OGOnegramCore.h"

extern NSString *const OGCoreServiceErrorDomain;

@interface OGCoreClient : OGOnegramCore

+ (OGCoreClient *)sharedClient;
@property (nonatomic, readonly) NSError *tunnelError;
@property (nonatomic, readonly) NSString *otherTunnel;
@property (nonatomic, readonly) BOOL knowsStatus;
@property (nonatomic, readonly) NSTimeInterval connectedAt;
@property (nonatomic, readonly) BOOL reportSuggested;
- (void)start;
- (void)sendSettings;
- (NSInteger)measureLatency;
- (double)measureSpeed;
@property (nonatomic, readonly) double testedSpeed;
@property (nonatomic, readonly) NSUInteger publicServerCount;
@property (nonatomic, readonly) NSTimeInterval publicServerTime;
@property (nonatomic, readonly) BOOL restricted;
- (NSString *)report;
- (NSArray *)history;
@property (nonatomic, readonly) BOOL startedSafely;
@property (nonatomic, readonly) NSString *networkName;
@property (nonatomic, readonly) NSArray *sharingAddresses;
@property (nonatomic, readonly) NSError *sharingError;
- (void)leaveSafeStart;
- (void)dismissSystemTunnel;
- (NSArray *)connections;
- (NSDictionary *)usage;
- (void)clearUsage;

@end
