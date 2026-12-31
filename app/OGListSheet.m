#import "OGListSheet.h"

#import <QuartzCore/QuartzCore.h>

static const CGFloat OGListInset = 20.0f;
static const CGFloat OGListRowHeight = 52.0f;
static const CGFloat OGListImageSide = 24.0f;
static const CGFloat OGListRemoveWidth = 72.0f;
static const CGFloat OGListBottomInset = 16.0f;
static const CGFloat OGListSearchHeight = 38.0f;

@implementation OGListRow

+ (OGListRow *)rowWithTitle:(NSString *)title action:(void (^)(void))action
{
    OGListRow *row = [[OGListRow alloc] init];
    row.title = title;
    row.action = action;
    return row;
}

+ (OGListRow *)rowWithIcon:(OGIcon)icon title:(NSString *)title action:(void (^)(void))action
{
    OGListRow *row = [self rowWithTitle:title action:action];
    row.image = OGIconImage(icon, OGTextColor());
    return row;
}

- (UIFont *)titleFont
{
    return _emphasized ? OGMediumFont(16.0f) : OGRegularFont(16.0f);
}

- (UIFont *)detailFont
{
    return OGRegularFont(13.0f);
}

- (CGFloat)textLeft
{
    return _image == nil ? OGListInset : OGListInset + OGListImageSide + 14.0f;
}

- (CGFloat)trailingWidth
{
    CGFloat trailing = OGListInset;
    if (_toggle != nil)
        trailing += 58.0f;
    if (_checked || _opensMore)
        trailing += 28.0f;
    return trailing;
}

- (CGFloat)detailHeightForWidth:(CGFloat)width
{
    if (_detail.length == 0)
        return 0.0f;
    if (!_wrapsDetail)
        return 17.0f;
    return OGTextHeight(_detail, [self detailFont], width - [self textLeft] - [self trailingWidth]);
}

- (CGFloat)heightForWidth:(CGFloat)width
{
    CGFloat height = 15.0f + 22.0f + 15.0f;
    if (_detail.length != 0)
        height = 9.0f + 21.0f + 1.0f + [self detailHeightForWidth:width] + 10.0f;
    if (_progress != nil)
        height += 12.0f;
    return MAX(OGListRowHeight, height);
}

@end

@implementation OGListSection

+ (OGListSection *)sectionWithHeader:(NSString *)header footer:(NSString *)footer rows:(NSArray *)rows
{
    OGListSection *section = [[OGListSection alloc] init];
    section.header = header;
    section.footer = footer;
    section.rows = rows;
    return section;
}

@end

typedef NS_ENUM(NSInteger, OGListEntryKind) {
    OGListEntryHeader,
    OGListEntryRow,
    OGListEntryFooter
};

@interface OGListEntry : NSObject

@property (nonatomic) OGListEntryKind kind;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, strong) OGListRow *row;
@property (nonatomic) BOOL showsLine;

@end

@implementation OGListEntry

+ (OGListEntry *)entryWithKind:(OGListEntryKind)kind text:(NSString *)text
{
    OGListEntry *entry = [[OGListEntry alloc] init];
    entry.kind = kind;
    entry.text = text;
    return entry;
}

- (UIFont *)font
{
    return _kind == OGListEntryHeader ? OGMediumFont(13.0f) : OGRegularFont(13.0f);
}

- (CGFloat)textTop
{
    return _kind == OGListEntryHeader ? 10.0f : 8.0f;
}

- (CGFloat)heightForWidth:(CGFloat)width
{
    if (_kind == OGListEntryRow)
        return [_row heightForWidth:width];
    if (_kind == OGListEntryHeader)
        return 34.0f;
    return OGTextHeight(_text, [self font], width - OGListInset * 2.0f) + 18.0f;
}

@end

@interface OGListTextCell : UITableViewCell
{
    UILabel *_label;
}

@property (nonatomic, strong) OGListEntry *entry;

@end

@implementation OGListTextCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self != nil)
    {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = OGCardColor();
        _label = OGMakeLabel(OGRegularFont(13.0f), OGSecondaryColor(), NSTextAlignmentLeft);
        _label.numberOfLines = 0;
        [self.contentView addSubview:_label];
    }
    return self;
}

- (void)setEntry:(OGListEntry *)entry
{
    _entry = entry;
    _label.font = [entry font];
    _label.text = entry.text;
    [self setNeedsLayout];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width - OGListInset * 2.0f;
    self.contentView.frame = self.bounds;
    _label.frame = CGRectMake(OGListInset, [_entry textTop], width, OGTextHeight(_entry.text, _label.font, width));
}

@end

@interface OGToggle : UIView
{
    UIView *_knob;
}

- (void)setOn:(BOOL)on animated:(BOOL)animated;

@end

@implementation OGToggle

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        self.layer.cornerRadius = 14.0f;
        self.userInteractionEnabled = NO;
        _knob = [[UIView alloc] initWithFrame:CGRectMake(3.0f, 3.0f, 22.0f, 22.0f)];
        _knob.backgroundColor = [UIColor whiteColor];
        _knob.layer.cornerRadius = 11.0f;
        [self addSubview:_knob];
    }
    return self;
}

- (void)setOn:(BOOL)on animated:(BOOL)animated
{
    void (^changes)(void) = ^
    {
        self.backgroundColor = on ? OGTextColor() : OGPressedColor();
        _knob.backgroundColor = on ? OGContrastColor() : [UIColor whiteColor];
        _knob.frame = CGRectMake(on ? 23.0f : 3.0f, 3.0f, 22.0f, 22.0f);
    };
    if (animated)
        [UIView animateWithDuration:0.18 animations:changes];
    else
        changes();
}

@end

@interface OGListCell : UITableViewCell <UIGestureRecognizerDelegate>
{
    UIView *_plate;
    UIImageView *_iconView;
    UILabel *_titleLabel;
    UILabel *_detailLabel;
    UILabel *_valueLabel;
    UIImageView *_markView;
    OGToggle *_toggle;
    UIView *_track;
    UIView *_bar;
    UIView *_line;
    UIButton *_removeButton;
    UIPanGestureRecognizer *_pan;
    CGFloat _panOrigin;
}

@property (nonatomic, strong) OGListRow *row;
@property (nonatomic) BOOL showsLine;
@property (nonatomic, copy) void (^opened)(OGListCell *cell);

- (void)updateContents;
- (void)closeAnimated:(BOOL)animated;

@end

@implementation OGListCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self != nil)
    {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = OGCardColor();
        self.contentView.clipsToBounds = YES;

        _removeButton = OGMakeIconButton(OGIconTrash, NSLocalizedString(@"Common.Delete", nil), self, @selector(removePressed));
        [_removeButton setImage:OGIconImage(OGIconTrash, [UIColor whiteColor]) forState:UIControlStateNormal];
        _removeButton.backgroundColor = OGBadColor();
        [self.contentView addSubview:_removeButton];

        _plate = [[UIView alloc] initWithFrame:CGRectZero];
        _plate.backgroundColor = OGCardColor();
        [self.contentView addSubview:_plate];
        _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        [_plate addSubview:_iconView];
        _titleLabel = OGMakeLabel(OGRegularFont(16.0f), OGTextColor(), NSTextAlignmentLeft);
        [_plate addSubview:_titleLabel];
        _detailLabel = OGMakeLabel(OGRegularFont(13.0f), OGSecondaryColor(), NSTextAlignmentLeft);
        [_plate addSubview:_detailLabel];
        _valueLabel = OGMakeLabel(OGRegularFont(15.0f), OGSecondaryColor(), NSTextAlignmentRight);
        [_plate addSubview:_valueLabel];
        _markView = [[UIImageView alloc] initWithFrame:CGRectZero];
        [_plate addSubview:_markView];
        _toggle = [[OGToggle alloc] initWithFrame:CGRectZero];
        [_plate addSubview:_toggle];
        _track = [[UIView alloc] initWithFrame:CGRectZero];
        _track.backgroundColor = OGFillColor();
        _track.layer.cornerRadius = 2.0f;
        [_plate addSubview:_track];
        _bar = [[UIView alloc] initWithFrame:CGRectZero];
        _bar.layer.cornerRadius = 2.0f;
        [_track addSubview:_bar];
        _line = [[UIView alloc] initWithFrame:CGRectZero];
        _line.backgroundColor = OGLineColor();
        [_plate addSubview:_line];

        _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
        _pan.delegate = self;
        [self addGestureRecognizer:_pan];
        [self addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPressed:)]];
    }
    return self;
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    _plate.transform = CGAffineTransformIdentity;
}

- (void)setRow:(OGListRow *)row
{
    _row = row;
    _plate.transform = CGAffineTransformIdentity;
    [self updateContents];
}

- (void)updateContents
{
    _iconView.image = _row.image;
    _titleLabel.text = _row.title;
    _titleLabel.font = [_row titleFont];
    _titleLabel.textColor = _row.destructive ? OGBadColor() : OGTextColor();
    _detailLabel.text = _row.detail;
    _detailLabel.textColor = _row.detailColor ?: OGSecondaryColor();
    _detailLabel.numberOfLines = _row.wrapsDetail ? 0 : 1;
    _valueLabel.text = _row.value;
    _valueLabel.textColor = _row.valueColor ?: OGSecondaryColor();
    _markView.image = _row.checked ? OGIconImage(OGIconCheck, OGTextColor()) : _row.opensMore ? OGIconImage(OGIconChevron, OGSecondaryColor()) : nil;
    _toggle.hidden = _row.toggle == nil;
    [_toggle setOn:[_row.toggle boolValue] animated:NO];
    _track.hidden = _row.progress == nil;
    _bar.backgroundColor = !_row.comparesProgress && [_row.progress doubleValue] >= 0.9 ? OGBadColor() : OGTextColor();
    _removeButton.hidden = _row.removed == nil;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = [[NSArray arrayWithObjects:_row.title ?: @"", _row.value ?: @"", _row.detail ?: @"", nil] componentsJoinedByString:@", "];
    self.accessibilityTraits = (_row.action != nil || _row.toggle != nil ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText) | (_row.checked ? UIAccessibilityTraitSelected : 0);
    [self setNeedsLayout];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    self.contentView.frame = self.bounds;
    CGAffineTransform transform = _plate.transform;
    _plate.transform = CGAffineTransformIdentity;
    _plate.frame = self.bounds;
    _plate.transform = transform;
    _removeButton.frame = CGRectMake(size.width - OGListRemoveWidth, 0.0f, OGListRemoveWidth, size.height);

    CGFloat left = [_row textLeft];
    CGFloat right = size.width - [_row trailingWidth];
    BOOL detailed = _row.detail.length != 0;
    CGFloat titleTop = detailed ? 9.0f : floorf((size.height - 22.0f) / 2.0f);
    CGFloat iconTop = _row.wrapsDetail ? 9.0f : floorf((size.height - OGListImageSide) / 2.0f);
    _iconView.frame = CGRectMake(OGListInset, iconTop, OGListImageSide, OGListImageSide);
    CGFloat valueWidth = MIN(OGTextWidth(_row.value, _valueLabel.font), (right - left) * 0.6f);
    CGFloat valueTop = detailed && !_row.wrapsDetail ? floorf((size.height - 20.0f) / 2.0f) : titleTop + 1.0f;
    _valueLabel.frame = CGRectMake(right - valueWidth, valueTop, valueWidth, 20.0f);
    CGFloat textRight = valueWidth == 0.0f ? right : right - valueWidth - 10.0f;
    _titleLabel.frame = CGRectMake(left, titleTop, textRight - left, 22.0f);
    CGFloat detailHeight = [_row detailHeightForWidth:size.width];
    _detailLabel.frame = CGRectMake(left, titleTop + 22.0f, (_row.wrapsDetail ? right : textRight) - left, detailHeight);
    _markView.frame = CGRectMake(size.width - OGListInset - 22.0f, floorf((size.height - 24.0f) / 2.0f), 24.0f, 24.0f);
    _toggle.frame = CGRectMake(size.width - OGListInset - 48.0f, floorf((size.height - 28.0f) / 2.0f), 48.0f, 28.0f);
    [_toggle setOn:[_row.toggle boolValue] animated:NO];
    CGFloat trackWidth = size.width - left - OGListInset;
    _track.frame = CGRectMake(left, size.height - 14.0f, trackWidth, 4.0f);
    _bar.frame = CGRectMake(0.0f, 0.0f, trackWidth * (CGFloat)MIN(1.0, MAX(0.0, [_row.progress doubleValue])), 4.0f);
    _line.hidden = !_showsLine;
    _line.frame = CGRectMake(left, size.height - OGPixel(), size.width - left, OGPixel());
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated
{
    [super setHighlighted:highlighted animated:animated];
    _plate.backgroundColor = highlighted && (_row.action != nil || _row.toggle != nil) ? OGFillColor() : OGCardColor();
}

- (void)toggleValue
{
    BOOL value = ![_row.toggle boolValue];
    _row.toggle = @(value);
    [_toggle setOn:value animated:YES];
    if (_row.toggled != nil)
        _row.toggled(value);
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer
{
    if (recognizer != _pan)
        return YES;
    CGPoint velocity = [_pan velocityInView:self];
    return _row.removed != nil && fabsf((float)velocity.x) > fabsf((float)velocity.y) * 1.2f;
}

- (void)panned:(UIPanGestureRecognizer *)recognizer
{
    if (recognizer.state == UIGestureRecognizerStateBegan)
    {
        _panOrigin = _plate.transform.tx;
        if (_opened != nil)
            _opened(self);
    }
    CGFloat offset = MIN(0.0f, MAX(-OGListRemoveWidth * 1.4f, _panOrigin + [recognizer translationInView:self].x));
    if (recognizer.state == UIGestureRecognizerStateChanged)
        _plate.transform = CGAffineTransformMakeTranslation(offset, 0.0f);
    if (recognizer.state != UIGestureRecognizerStateEnded && recognizer.state != UIGestureRecognizerStateCancelled)
        return;
    BOOL opens = offset + [recognizer velocityInView:self].x * 0.1f < -OGListRemoveWidth * 0.5f;
    [UIView animateWithDuration:0.2 delay:0.0 options:UIViewAnimationOptionCurveEaseOut animations:^
    {
        _plate.transform = opens ? CGAffineTransformMakeTranslation(-OGListRemoveWidth, 0.0f) : CGAffineTransformIdentity;
    } completion:nil];
}

- (void)longPressed:(UILongPressGestureRecognizer *)recognizer
{
    if (recognizer.state == UIGestureRecognizerStateBegan && _row.held != nil && ![self isOpen])
        _row.held();
}

- (BOOL)isOpen
{
    return _plate.transform.tx < 0.0f;
}

- (void)closeAnimated:(BOOL)animated
{
    if (![self isOpen])
        return;
    if (animated)
        [UIView animateWithDuration:0.2 animations:^{ _plate.transform = CGAffineTransformIdentity; }];
    else
        _plate.transform = CGAffineTransformIdentity;
}

- (void)removePressed
{
    if (_row.removed != nil)
        _row.removed();
}

@end

@interface OGListSheet () <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>
{
    UIView *_searchPlate;
    UITextField *_searchField;
    UITableView *_tableView;
    UILabel *_messageLabel;
    NSArray *_entries;
    __unsafe_unretained OGListCell *_openCell;
}

@end

@implementation OGListSheet

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        _messageLabel = OGMakeLabel(OGRegularFont(15.0f), OGSecondaryColor(), NSTextAlignmentLeft);
        _messageLabel.numberOfLines = 0;
        [self.contentView addSubview:_messageLabel];
        _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
        _tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
        _tableView.backgroundColor = OGCardColor();
        _tableView.dataSource = self;
        _tableView.delegate = self;
        _tableView.contentInset = UIEdgeInsetsMake(0.0f, 0.0f, OGListBottomInset, 0.0f);
        [self.contentView addSubview:_tableView];
    }
    return self;
}

- (void)setSearchHint:(NSString *)searchHint
{
    _searchHint = [searchHint copy];
    if (_searchField == nil)
    {
        _searchPlate = [[UIView alloc] initWithFrame:CGRectZero];
        _searchPlate.backgroundColor = OGFillColor();
        _searchPlate.layer.cornerRadius = 10.0f;
        [self.contentView addSubview:_searchPlate];
        _searchField = [[UITextField alloc] initWithFrame:CGRectZero];
        _searchField.font = OGRegularFont(16.0f);
        _searchField.textColor = OGTextColor();
        _searchField.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
        _searchField.autocorrectionType = UITextAutocorrectionTypeNo;
        _searchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _searchField.clearButtonMode = UITextFieldViewModeAlways;
        _searchField.returnKeyType = UIReturnKeyDone;
        _searchField.delegate = self;
        [_searchField addTarget:self action:@selector(reload) forControlEvents:UIControlEventEditingChanged];
        [_searchPlate addSubview:_searchField];
    }
    _searchField.placeholder = searchHint;
    _searchPlate.hidden = searchHint == nil;
}

- (NSString *)searchText
{
    return _searchHint == nil ? @"" : _searchField.text ?: @"";
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
    [textField resignFirstResponder];
    return NO;
}

- (CGFloat)searchHeight
{
    return _searchHint == nil ? 0.0f : OGListSearchHeight + 8.0f;
}

- (void)dealloc
{
    _searchField.delegate = nil;
    _tableView.dataSource = nil;
    _tableView.delegate = nil;
}

+ (void)confirmDeletionOf:(NSString *)name message:(NSString *)message action:(void (^)(void))action
{
    OGListRow *remove = [OGListRow rowWithIcon:OGIconTrash title:OGLocalized(@"Common.Delete") action:action];
    remove.image = OGIconImage(OGIconTrash, OGBadColor());
    remove.destructive = YES;
    OGListRow *keep = [OGListRow rowWithTitle:OGLocalized(@"Common.Keep") action:^{}];
    [[self promptWithTitle:[NSString stringWithFormat:OGLocalized(@"Common.DeleteQuestion"), name] message:message rows:@[remove, keep]] present];
}

+ (OGListSheet *)promptWithTitle:(NSString *)title message:(NSString *)message rows:(NSArray *)rows
{
    OGListSheet *sheet = [[OGListSheet alloc] initWithFrame:CGRectZero];
    sheet.title = title;
    sheet.message = message;
    sheet.dismissesOnAction = YES;
    sheet.sections = ^NSArray *
    {
        return @[[OGListSection sectionWithHeader:nil footer:nil rows:rows]];
    };
    return sheet;
}

- (void)present
{
    [self reload];
    [super present];
}

- (void)dismissWithCompletion:(void (^)(void))completion
{
    [super dismissWithCompletion:^
    {
        _sections = nil;
        _entries = @[];
        if (completion != nil)
            completion();
    }];
}

- (NSArray *)entriesOfSections:(NSArray *)sections
{
    NSMutableArray *entries = [NSMutableArray array];
    for (OGListSection *section in sections)
    {
        if (section.header.length != 0)
            [entries addObject:[OGListEntry entryWithKind:OGListEntryHeader text:section.header]];
        for (OGListRow *row in section.rows)
        {
            OGListEntry *entry = [OGListEntry entryWithKind:OGListEntryRow text:nil];
            entry.row = row;
            entry.showsLine = row != [section.rows lastObject];
            [entries addObject:entry];
        }
        if (section.footer.length != 0)
            [entries addObject:[OGListEntry entryWithKind:OGListEntryFooter text:section.footer]];
    }
    return entries;
}

- (void)reload
{
    _openCell = nil;
    _messageLabel.text = _message;
    _entries = [self entriesOfSections:_sections == nil ? @[] : _sections()];
    [_tableView reloadData];
    [self updateHeightAnimated:YES];
}

- (BOOL)interacting
{
    return _openCell != nil || _tableView.tracking || _tableView.dragging || _tableView.decelerating;
}

- (NSArray *)visibleRowCells
{
    NSMutableArray *cells = [NSMutableArray array];
    for (UITableViewCell *cell in [_tableView visibleCells])
    {
        if ([cell isKindOfClass:[OGListCell class]])
            [cells addObject:cell];
    }
    return cells;
}

- (NSArray *)visibleRows
{
    return [[self visibleRowCells] valueForKey:@"row"];
}

- (void)refreshRow:(OGListRow *)row
{
    for (OGListCell *cell in [self visibleRowCells])
    {
        if (cell.row == row)
            [cell updateContents];
    }
}

- (CGFloat)messageHeightForWidth:(CGFloat)width
{
    return _message.length == 0 ? 0.0f : OGTextHeight(_message, _messageLabel.font, width - OGListInset * 2.0f) + 14.0f;
}

- (CGFloat)contentHeightForWidth:(CGFloat)width
{
    CGFloat height = [self messageHeightForWidth:width] + [self searchHeight] + OGListBottomInset;
    for (OGListEntry *entry in _entries)
        height += [entry heightForWidth:width];
    return height;
}

- (void)layoutContentInBounds:(CGRect)bounds
{
    CGFloat messageHeight = [self messageHeightForWidth:bounds.size.width];
    _messageLabel.frame = CGRectMake(OGListInset, 0.0f, bounds.size.width - OGListInset * 2.0f, MAX(0.0f, messageHeight - 14.0f));
    CGFloat listTop = messageHeight + [self searchHeight];
    _searchPlate.frame = CGRectMake(OGListInset, messageHeight, bounds.size.width - OGListInset * 2.0f, OGListSearchHeight);
    _searchField.frame = CGRectMake(12.0f, 0.0f, _searchPlate.bounds.size.width - 18.0f, OGListSearchHeight);
    _tableView.frame = CGRectMake(0.0f, listTop, bounds.size.width, MAX(0.0f, bounds.size.height - listTop));
    _tableView.scrollEnabled = [self contentHeightForWidth:bounds.size.width] > bounds.size.height + 0.5f;
}

- (NSInteger)tableView:(UITableView *)__unused tableView numberOfRowsInSection:(NSInteger)__unused section
{
    return (NSInteger)_entries.count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath
{
    return [(OGListEntry *)_entries[(NSUInteger)indexPath.row] heightForWidth:tableView.bounds.size.width];
}

- (OGListTextCell *)textCellForEntry:(OGListEntry *)entry
{
    static NSString *const identifier = @"Text";
    OGListTextCell *cell = (OGListTextCell *)[_tableView dequeueReusableCellWithIdentifier:identifier];
    if (cell == nil)
        cell = [[OGListTextCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
    cell.entry = entry;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    OGListEntry *entry = _entries[(NSUInteger)indexPath.row];
    if (entry.kind != OGListEntryRow)
        return [self textCellForEntry:entry];
    static NSString *const identifier = @"Row";
    OGListCell *cell = (OGListCell *)[tableView dequeueReusableCellWithIdentifier:identifier];
    if (cell == nil)
    {
        cell = [[OGListCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
        __unsafe_unretained OGListSheet *sheet = self;
        cell.opened = ^(OGListCell *opened)
        {
            if (sheet->_openCell != opened)
                [sheet->_openCell closeAnimated:YES];
            sheet->_openCell = opened;
        };
    }
    cell.showsLine = entry.showsLine;
    cell.row = entry.row;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    OGListRow *row = ((OGListEntry *)_entries[(NSUInteger)indexPath.row]).row;
    if (row == nil)
        return;
    OGListCell *cell = (OGListCell *)[tableView cellForRowAtIndexPath:indexPath];
    if ([cell isOpen])
    {
        [cell closeAnimated:YES];
        return;
    }
    if (row.toggle != nil)
    {
        [cell toggleValue];
        return;
    }
    void (^action)(void) = row.action;
    if (action == nil)
        return;
    if (_dismissesOnAction)
        [self dismissWithCompletion:action];
    else
        action();
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)__unused scrollView
{
    [_searchField resignFirstResponder];
    [_openCell closeAnimated:YES];
    _openCell = nil;
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)__unused scrollView
{
    if (_scrolled != nil)
        _scrolled();
}

- (void)scrollViewDidEndDragging:(UIScrollView *)__unused scrollView willDecelerate:(BOOL)decelerates
{
    if (!decelerates && _scrolled != nil)
        _scrolled();
}

@end
