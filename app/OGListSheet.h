#import "OGSheet.h"
#import "OGStyle.h"

@interface OGListRow : NSObject

@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *detail;
@property (nonatomic, copy) NSString *detailBase;
@property (nonatomic, strong) UIColor *detailColor;
@property (nonatomic, copy) NSString *value;
@property (nonatomic, strong) UIColor *valueColor;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, strong) NSNumber *progress;
@property (nonatomic) BOOL comparesProgress;
@property (nonatomic, strong) NSNumber *toggle;
@property (nonatomic, strong) id identifier;
@property (nonatomic) BOOL checked;
@property (nonatomic) BOOL opensMore;
@property (nonatomic) BOOL emphasized;
@property (nonatomic) BOOL destructive;
@property (nonatomic) BOOL wrapsDetail;
@property (nonatomic, copy) void (^action)(void);
@property (nonatomic, copy) void (^toggled)(BOOL value);
@property (nonatomic, copy) void (^removed)(void);
@property (nonatomic, copy) void (^held)(void);

+ (OGListRow *)rowWithTitle:(NSString *)title action:(void (^)(void))action;
+ (OGListRow *)rowWithIcon:(OGIcon)icon title:(NSString *)title action:(void (^)(void))action;

@end

@interface OGListSection : NSObject

@property (nonatomic, copy) NSString *header;
@property (nonatomic, copy) NSString *footer;
@property (nonatomic, copy) NSArray *rows;

+ (OGListSection *)sectionWithHeader:(NSString *)header footer:(NSString *)footer rows:(NSArray *)rows;

@end

@interface OGListSheet : OGSheet

@property (nonatomic, copy) NSString *message;
@property (nonatomic, copy) NSArray *(^sections)(void);
@property (nonatomic, copy) void (^scrolled)(void);
@property (nonatomic, copy) NSString *searchHint;
@property (nonatomic, readonly) NSString *searchText;
@property (nonatomic) BOOL dismissesOnAction;
@property (nonatomic, readonly) NSArray *visibleRows;
@property (nonatomic, readonly) BOOL interacting;

- (void)reload;
- (void)refreshRow:(OGListRow *)row;
+ (void)confirmDeletionOf:(NSString *)name message:(NSString *)message action:(void (^)(void))action;
+ (OGListSheet *)promptWithTitle:(NSString *)title message:(NSString *)message rows:(NSArray *)rows;

@end
