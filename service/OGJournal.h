#import <Foundation/Foundation.h>

@interface OGJournal : NSObject

+ (OGJournal *)sharedJournal;
@property (nonatomic, readonly) BOOL reportSuggested;
@property (nonatomic, copy) void (^suggestionChanged)(void);

- (void)start;
- (void)finish;
- (NSString *)report;

@end
