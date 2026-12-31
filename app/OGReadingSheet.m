#import "OGReadingSheet.h"
#import "OGStyle.h"
#import "OGSystemTunnel.h"
#import "OGToast.h"

#import "../client/OGCoreClient.h"

static const CGFloat OGReadingInset = 14.0f;
static const CGFloat OGReadingHeight = 2000.0f;

@interface OGReadingSheet ()
{
    UITextView *_textView;
}

@end

@implementation OGReadingSheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        _textView = [[UITextView alloc] initWithFrame:CGRectZero];
        _textView.editable = NO;
        _textView.backgroundColor = [UIColor clearColor];
        _textView.textColor = OGTextColor();
        _textView.font = [UIFont fontWithName:@"Courier" size:11.0f];
        [self.contentView addSubview:_textView];
        self.title = OGLocalized(@"Journal.Title");
        [self addHeaderButton:OGMakeIconButton(OGIconCopy, OGLocalized(@"Report.Copy"), self, @selector(copyPressed))];
    }
    return self;
}

- (void)copyPressed
{
    [UIPasteboard generalPasteboard].string = _textView.text;
    [OGToast showText:OGLocalized(@"Common.Copied")];
}

- (CGFloat)contentHeightForWidth:(CGFloat)__unused width
{
    return OGReadingHeight;
}

- (void)layoutContentInBounds:(CGRect)bounds
{
    _textView.frame = CGRectInset(bounds, OGReadingInset, 0.0f);
}

- (void)showText:(NSString *)text
{
    _textView.text = text;
    [_textView scrollRangeToVisible:NSMakeRange(text.length, 0)];
}

+ (void)presentJournal
{
    [OGToast showProgress:OGLocalized(@"Common.Loading")];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^
    {
        NSString *report = [[OGSystemTunnel sharedTunnel] reportWithState:[[OGCoreClient sharedClient] report]];
        dispatch_async(dispatch_get_main_queue(), ^
        {
            [OGToast hideProgress];
            if (report.length == 0)
            {
                [OGToast showText:OGLocalized(@"Error.Service")];
                return;
            }
            OGReadingSheet *sheet = [[OGReadingSheet alloc] initWithFrame:CGRectZero];
            [sheet present];
            [sheet showText:report];
        });
    });
}

@end
