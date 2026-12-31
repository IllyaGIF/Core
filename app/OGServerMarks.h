#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, OGServerOrder) {
    OGServerOrderStored,
    OGServerOrderLatency,
    OGServerOrderName
};

@interface OGServerMarks : NSObject

+ (BOOL)isFavorite:(NSString *)line;
+ (void)setFavorite:(BOOL)favorite line:(NSString *)line;
+ (NSString *)nameForLine:(NSString *)line;
+ (void)setName:(NSString *)name line:(NSString *)line;
+ (void)moveMarksFromLine:(NSString *)line toLine:(NSString *)replacement;
+ (BOOL)isCollapsed:(NSString *)group;
+ (void)setCollapsed:(BOOL)collapsed group:(NSString *)group;
+ (OGServerOrder)order;
+ (void)setOrder:(OGServerOrder)order;
+ (NSDictionary *)snapshot;
+ (void)applySnapshot:(NSDictionary *)snapshot;

@end
