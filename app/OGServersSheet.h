#import "OGListSheet.h"

@interface OGServersSheet : OGListSheet

@property (nonatomic) BOOL connectsAfterAdding;

+ (NSString *)selectedServerTitle;

+ (BOOL)isImportable:(NSString *)payload;
- (void)importPayload:(NSString *)payload;

@end
