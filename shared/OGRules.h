#import <Foundation/Foundation.h>

extern NSString *const OGRulesDidChangeNotification;
extern NSString *const OGRuleActionKey;
extern NSString *const OGRuleKindKey;
extern NSString *const OGRuleValueKey;

typedef NS_ENUM(uint8_t, OGRuleAction) {
    OGRuleActionNone,
    OGRuleActionTunnel,
    OGRuleActionDirect,
    OGRuleActionBlock
};

typedef NS_ENUM(uint8_t, OGRuleKind) {
    OGRuleKindSite,
    OGRuleKindExactSite,
    OGRuleKindWord,
    OGRuleKindPattern,
    OGRuleKindNetwork,
    OGRuleKindPort,
    OGRuleKindProgram,
    OGRuleKindList
};

@interface OGRules : NSObject

+ (NSArray *)keys;
+ (NSArray *)items;
+ (NSArray *)itemsWithAction:(OGRuleAction)action;
+ (NSDictionary *)itemWithAction:(OGRuleAction)action kind:(OGRuleKind)kind value:(NSString *)value;
+ (NSDictionary *)itemFromText:(NSString *)text action:(OGRuleAction)action;
+ (void)addItems:(NSArray *)items;
+ (void)removeItem:(NSDictionary *)item;
+ (OGRuleAction)actionForProgram:(NSString *)identifier;
+ (void)setAction:(OGRuleAction)action forProgram:(NSString *)identifier;

+ (BOOL)russianSitesGoDirectly;
+ (void)setRussianSitesGoDirectly:(BOOL)direct;
+ (BOOL)localNetworkGoesDirectly;
+ (void)setLocalNetworkGoesDirectly:(BOOL)direct;
+ (BOOL)blocksAdvertising;
+ (void)setBlocksAdvertising:(BOOL)blocks;
+ (BOOL)tunnelsOnlyChosen;
+ (void)setTunnelsOnlyChosen:(BOOL)onlyChosen;
+ (BOOL)answersNamesAtOnce;
+ (void)setAnswersNamesAtOnce:(BOOL)atOnce;
+ (NSString *)nameServer;
+ (BOOL)nameServerIsValid:(NSString *)text;
+ (void)setNameServer:(NSString *)text;

+ (void)setLineDownload:(double)download upload:(double)upload;
+ (double)lineDownload;
+ (double)lineUpload;

+ (NSString *)profileText;
+ (void)setProfileText:(NSString *)text;
+ (NSString *)profileSubscription;
+ (void)setProfileSubscription:(NSString *)address;

@end
