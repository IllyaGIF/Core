#import <Foundation/Foundation.h>

@interface OGRoutingProfile : NSObject

@property (nonatomic, readonly) NSString *name;
@property (nonatomic, readonly) BOOL tunnelsOnlyChosen;
@property (nonatomic, readonly) BOOL answersNamesAtOnce;
@property (nonatomic, readonly) NSString *nameServer;
@property (nonatomic, readonly) NSArray *items;
@property (nonatomic, readonly) NSUInteger skippedCount;

+ (BOOL)isLink:(NSString *)text;
+ (OGRoutingProfile *)profileFromText:(NSString *)text;
+ (OGRoutingProfile *)activeProfile;

@end
