#import <Foundation/Foundation.h>

#import "OGNameSet.h"

extern NSString *const OGRuleListsDidChangeNotification;

@interface OGRuleList : NSObject

- (const OGNameSet *)set NS_RETURNS_INNER_POINTER;

@end

@interface OGRuleLists : NSObject

+ (OGRuleLists *)sharedLists;
- (OGRuleList *)listNamed:(NSString *)name;
- (void)keepListsNamed:(NSSet *)names;
- (void)updateIfNeeded;
- (NSString *)summary;

@end
