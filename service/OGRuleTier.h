#import <Foundation/Foundation.h>

#import "../shared/OGAddress.h"
#import "../shared/OGRules.h"

@interface OGRuleTier : NSObject

@property (nonatomic, readonly) NSDictionary *programs;
@property (nonatomic, readonly) NSSet *lists;
@property (nonatomic, readonly) BOOL watchesNames;
@property (nonatomic, readonly) NSUInteger count;
- (instancetype)initWithItems:(NSArray *)items;
- (OGRuleAction)actionForName:(NSString *)name;
- (OGRuleAction)actionForAddress:(OGAddress)address;
- (OGRuleAction)actionForPort:(uint16_t)port;
- (NSDictionary *)namesToLearn;

@end
