#import <Foundation/Foundation.h>

extern NSString *const OGNetworkRulesDidChangeNotification;
extern NSString *const OGProtectionDidChangeNotification;
extern NSString *const OGSharingDidChangeNotification;
extern NSString *const OGStatusBarSettingDidChangeNotification;
extern NSString *const OGHomeIconSettingDidChangeNotification;

typedef NS_ENUM(NSInteger, OGNetworkAction) {
    OGNetworkActionKeep,
    OGNetworkActionConnect,
    OGNetworkActionDisconnect
};

@interface OGNetworkRules : NSObject

+ (NSArray *)keys;
+ (NSString *)notificationForKey:(NSString *)key;

+ (OGNetworkAction)mobileAction;
+ (void)setMobileAction:(OGNetworkAction)action;
+ (OGNetworkAction)wirelessAction;
+ (void)setWirelessAction:(OGNetworkAction)action;
+ (NSDictionary *)knownNetworks;
+ (void)setAction:(OGNetworkAction)action forNetwork:(NSString *)name;
+ (void)forgetNetwork:(NSString *)name;
+ (OGNetworkAction)actionForNetwork:(NSString *)name mobile:(BOOL)mobile;
+ (BOOL)active;

+ (BOOL)blocksUnprotected;
+ (void)setBlocksUnprotected:(BOOL)blocks;

+ (BOOL)showsModeInStatusBar;
+ (void)setShowsModeInStatusBar:(BOOL)shows;

+ (BOOL)changesHomeIcon;
+ (void)setChangesHomeIcon:(BOOL)changes;

+ (BOOL)sharesConnection;
+ (void)setSharesConnection:(BOOL)shares;
+ (uint16_t)sharingPort;
+ (void)setSharingPort:(uint16_t)port;
+ (NSString *)sharingPassword;
+ (void)setSharingPassword:(NSString *)password;

@end
