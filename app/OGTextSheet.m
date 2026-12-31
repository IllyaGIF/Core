#import "OGTextSheet.h"
#import "OGStyle.h"
#import "OGToast.h"

#import <QuartzCore/QuartzCore.h>

static const CGFloat OGTextSheetInset = 20.0f;
static const CGFloat OGTextSheetButtonHeight = 48.0f;

@interface OGTextSheet () <UITextViewDelegate>
{
    UIView *_field;
    UITextView *_textView;
    UILabel *_hintLabel;
    UIButton *_saveButton;
    NSString *_initialText;
}

@end

@implementation OGTextSheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        _field = [[UIView alloc] initWithFrame:CGRectZero];
        _field.backgroundColor = OGFillColor();
        _field.layer.cornerRadius = 12.0f;
        [self.contentView addSubview:_field];
        _textView = [[UITextView alloc] initWithFrame:CGRectZero];
        _textView.backgroundColor = [UIColor clearColor];
        _textView.font = OGRegularFont(15.0f);
        _textView.textColor = OGTextColor();
        _textView.autocorrectionType = UITextAutocorrectionTypeNo;
        _textView.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _textView.keyboardType = UIKeyboardTypeURL;
        _textView.keyboardAppearance = UIKeyboardAppearanceAlert;
        _textView.delegate = self;
        [_field addSubview:_textView];
        _hintLabel = OGMakeLabel(OGRegularFont(13.0f), OGSecondaryColor(), NSTextAlignmentLeft);
        _hintLabel.numberOfLines = 0;
        [self.contentView addSubview:_hintLabel];
        _saveButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _saveButton.backgroundColor = OGTextColor();
        _saveButton.layer.cornerRadius = 12.0f;
        _saveButton.titleLabel.font = OGMediumFont(16.0f);
        [_saveButton setTitle:NSLocalizedString(@"Common.Done", nil) forState:UIControlStateNormal];
        [_saveButton setTitleColor:OGContrastColor() forState:UIControlStateNormal];
        [_saveButton setTitleColor:OGSecondaryColor() forState:UIControlStateHighlighted];
        [_saveButton addTarget:self action:@selector(savePressed) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_saveButton];
        [self addHeaderButton:OGMakeIconButton(OGIconPaste, NSLocalizedString(@"VLESS.Paste", nil), self, @selector(pastePressed))];
    }
    return self;
}

- (void)dealloc
{
    _textView.delegate = nil;
}

- (void)setHint:(NSString *)hint
{
    _hint = [hint copy];
    _hintLabel.text = hint;
}

- (void)setText:(NSString *)text
{
    _textView.text = text;
}

- (NSString *)text
{
    return _textView.text;
}

- (BOOL)keepsOpen
{
    return ![_textView.text ?: @"" isEqualToString:_initialText ?: @""];
}

- (void)present
{
    _initialText = [_textView.text copy];
    [super present];
    [_textView becomeFirstResponder];
}

- (CGFloat)contentHeightForWidth:(CGFloat)width
{
    return 120.0f + 10.0f + OGTextHeight(_hint, _hintLabel.font, width - OGTextSheetInset * 2.0f) + 14.0f + OGTextSheetButtonHeight + 16.0f;
}

- (void)layoutContentInBounds:(CGRect)bounds
{
    CGFloat width = bounds.size.width - OGTextSheetInset * 2.0f;
    CGFloat buttonTop = bounds.size.height - 16.0f - OGTextSheetButtonHeight;
    CGFloat hintHeight = MIN(OGTextHeight(_hint, _hintLabel.font, width), MAX(0.0f, buttonTop - 14.0f - 10.0f - 64.0f));
    if (hintHeight < _hintLabel.font.lineHeight)
        hintHeight = 0.0f;
    CGFloat fieldHeight = MAX(44.0f, buttonTop - 14.0f - hintHeight - (hintHeight > 0.0f ? 10.0f : 0.0f));
    _field.frame = CGRectMake(OGTextSheetInset, 0.0f, width, fieldHeight);
    _textView.frame = CGRectInset(_field.bounds, 6.0f, 4.0f);
    _hintLabel.frame = CGRectMake(OGTextSheetInset, fieldHeight + 10.0f, width, hintHeight);
    _saveButton.frame = CGRectMake(OGTextSheetInset, buttonTop, width, OGTextSheetButtonHeight);
}

- (void)setScanRequested:(void (^)(void))scanRequested
{
    _scanRequested = [scanRequested copy];
    [self addHeaderButton:OGMakeIconButton(OGIconScan, NSLocalizedString(@"VLESS.ScanQR", nil), self, @selector(scanPressed))];
}

- (void)scanPressed
{
    [self endEditing:YES];
    if (_scanRequested != nil)
        _scanRequested();
}

- (void)appendText:(NSString *)text
{
    NSString *current = _textView.text;
    _textView.text = current.length == 0 || [current hasSuffix:@"\n"] ? [current stringByAppendingString:text] : [NSString stringWithFormat:@"%@\n%@", current, text];
}

- (void)pastePressed
{
    NSString *text = [UIPasteboard generalPasteboard].string;
    if (text.length == 0)
    {
        [OGToast showText:NSLocalizedString(@"VLESS.NothingToImport", nil)];
        return;
    }
    [self appendText:text];
}

- (void)setBusy:(BOOL)busy
{
    _textView.editable = !busy;
    _saveButton.enabled = !busy;
}

- (void)savePressed
{
    if (_saved == nil)
        return;
    [self setBusy:YES];
    [OGToast showProgress:NSLocalizedString(@"Common.Saving", nil)];
    OGTextSheet *sheet = self;
    _saved([_textView.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]], ^(NSString *error)
    {
        [OGToast hideProgress];
        [sheet setBusy:NO];
        if (error != nil)
            [OGToast showText:OGReasonText(error)];
        else
            [sheet dismiss];
    });
}

@end
