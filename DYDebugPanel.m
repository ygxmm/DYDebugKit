#import "DYDebugPanel.h"
#import "TZDebugExport.h"

static UIColor *DYInk(void) {
    return [UIColor colorWithRed:0.30 green:0.27 blue:0.82 alpha:1];
}

static UILabel *DYLabel(NSString *text, UIFontTextStyle style, UIColor *color) {
    UILabel *label = [UILabel new];
    label.font = [UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.numberOfLines = 0;
    label.text = text;
    return label;
}

static UIStackView *DYStack(NSArray<UIView *> *children, BOOL horizontal, CGFloat spacing) {
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:children];
    stack.axis = horizontal ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    stack.alignment = horizontal ? UIStackViewAlignmentCenter : UIStackViewAlignmentFill;
    stack.spacing = spacing;
    return stack;
}

static void DYMount(UIView *parent, UIView *child, CGFloat dx, CGFloat dy) {
    [parent addSubview:child];
    child.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [child.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor constant:dx],
        [child.trailingAnchor constraintEqualToAnchor:parent.trailingAnchor constant:-dx],
        [child.topAnchor constraintEqualToAnchor:parent.topAnchor constant:dy],
        [child.bottomAnchor constraintEqualToAnchor:parent.bottomAnchor constant:-dy]
    ]];
}

static UIImageView *DYIcon(NSString *symbol, CGFloat size, UIColor *color) {
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    icon.tintColor = color;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    [icon.widthAnchor constraintEqualToConstant:size].active = YES;
    [icon.heightAnchor constraintEqualToConstant:size].active = YES;
    icon.isAccessibilityElement = NO;
    return icon;
}

static void DYRound(UIView *v, CGFloat r) {
    v.layer.cornerRadius = r;
    v.layer.cornerCurve = kCACornerCurveContinuous;
}

@interface DYChoiceRow : UIControl
@property (nonatomic, strong) UIImageView *check;
@property (nonatomic, strong) UIImageView *icon;
@end

@implementation DYChoiceRow
- (instancetype)initWithName:(NSString *)name detail:(NSString *)detail symbol:(NSString *)symbol {
    if ((self = [super initWithFrame:CGRectZero])) {
        _icon = DYIcon(symbol, 23, UIColor.systemIndigoColor);
        _check = DYIcon(@"circle", 22, UIColor.tertiaryLabelColor);
        UIStackView *pair = DYStack(@[DYLabel(name, UIFontTextStyleHeadline, UIColor.labelColor),
            DYLabel(detail, UIFontTextStyleSubheadline, UIColor.secondaryLabelColor)], NO, 3);
        UIStackView *line = DYStack(@[_icon, pair, _check], YES, 12);
        line.userInteractionEnabled = NO;
        DYMount(self, line, 15, 14);
        DYRound(self, 17);
        self.isAccessibilityElement = YES;
        self.accessibilityLabel = name;
        self.accessibilityHint = detail;
        self.selected = NO;
    }
    return self;
}
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.7 : 1;
}
- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    self.accessibilityTraits = UIAccessibilityTraitButton | (selected ? UIAccessibilityTraitSelected : 0);
    self.backgroundColor = selected ? [UIColor.systemIndigoColor colorWithAlphaComponent:0.12]
                                    : UIColor.secondarySystemGroupedBackgroundColor;
    self.icon.tintColor = selected ? UIColor.systemIndigoColor : UIColor.secondaryLabelColor;
    self.check.image = [UIImage systemImageNamed:selected ? @"checkmark.circle.fill" : @"circle"];
    self.check.tintColor = selected ? UIColor.systemIndigoColor : UIColor.tertiaryLabelColor;
    self.layer.borderWidth = selected ? 1.5 : 0;
    self.layer.borderColor = UIColor.systemIndigoColor.CGColor;
}
- (void)traitCollectionDidChange:(UITraitCollection *)old {
    [super traitCollectionDidChange:old];
    self.layer.borderColor = UIColor.systemIndigoColor.CGColor;
}
@end

@interface DYDebugPanel ()
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UIStackView *body;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIButton *close;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) DYChoiceRow *pageRow;
@property (nonatomic, strong) DYChoiceRow *allRow;
@property (nonatomic, strong) UIView *shotRow;
@property (nonatomic, strong) UISwitch *shot;
@property (nonatomic, strong) UILabel *footnote;
@property (nonatomic, strong) UILabel *progressTitle;
@property (nonatomic, strong) UILabel *countLabel;
@property (nonatomic, strong) UIProgressView *bar;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@end

@implementation DYDebugPanel
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.accessibilityViewIsModal = YES;
    self.tintColor = UIColor.systemIndigoColor;
    UIControl *dimmer = [UIControl new];
    dimmer.backgroundColor = [UIColor colorWithWhite:0.025 alpha:0.43];
    dimmer.accessibilityElementsHidden = YES;
    [dimmer addTarget:self action:@selector(dismiss) forControlEvents:UIControlEventTouchUpInside];
    DYMount(self, dimmer, 0, 0);

    _card = [UIView new];
    _card.translatesAutoresizingMaskIntoConstraints = NO;
    _card.backgroundColor = UIColor.systemGroupedBackgroundColor;
    DYRound(_card, 28);
    _card.clipsToBounds = YES;
    [self addSubview:_card];
    _close = [UIButton buttonWithType:UIButtonTypeSystem];
    [_close setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    _close.tintColor = UIColor.secondaryLabelColor;
    [_close setPreferredSymbolConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:25]
                                    forImageInState:UIControlStateNormal];
    [_close addTarget:self action:@selector(dismiss) forControlEvents:UIControlEventTouchUpInside];
    [_close.widthAnchor constraintEqualToConstant:44].active = YES;
    [_close.heightAnchor constraintEqualToConstant:44].active = YES;
    _titleLabel = DYLabel(@"DYDebugKit", UIFontTextStyleTitle2, UIColor.labelColor);
    _titleLabel.accessibilityTraits = UIAccessibilityTraitHeader;
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    UIImageView *mark = DYIcon(@"waveform.path.ecg", 26, UIColor.systemIndigoColor);
    UIView *badge = [UIView new];
    DYMount(badge, mark, 9, 9);
    UIStackView *header = DYStack(@[_close, _titleLabel, badge], YES, 5);
    UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)];
    swipe.direction = UISwipeGestureRecognizerDirectionDown;
    [header addGestureRecognizer:swipe];
    _body = DYStack(@[], NO, 12);
    UIStackView *stack = DYStack(@[header, _body], NO, 12);
    _scroll = [UIScrollView new];
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    DYMount(_card, _scroll, 0, 0);
    [_scroll addSubview:stack];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UILayoutGuide *safe = self.safeAreaLayoutGuide;
    UILayoutGuide *guide = _scroll.contentLayoutGuide;
    NSLayoutConstraint *fit = [_card.heightAnchor constraintEqualToAnchor:stack.heightAnchor constant:36];
    fit.priority = 748; // 横屏或辅助大字时滚动，不压扁内容。
    NSLayoutConstraint *full = [_card.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-24];
    full.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [_card.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [_card.widthAnchor constraintLessThanOrEqualToConstant:460], full,
        [_card.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10],
        [_card.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor constant:8], fit,
        [stack.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-18],
        [stack.topAnchor constraintEqualToAnchor:guide.topAnchor constant:14],
        [stack.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-22],
        [stack.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-36]
    ]];
    return self;
}

- (BOOL)accessibilityPerformEscape { [self dismiss]; return YES; }
- (void)dismiss { [self.delegate closePanel]; }
- (void)start { [self.delegate startPage:self.pageRow.selected screenshot:self.pageRow.selected && self.shot.on]; }
- (void)share { [self.delegate sharePackage]; }
- (void)discard { [self.delegate discardPackage]; }

- (UIButton *)action:(NSString *)text selector:(SEL)sel primary:(BOOL)primary {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:text forState:UIControlStateNormal];
    [button setTitleColor:primary ? UIColor.whiteColor : UIColor.systemRedColor forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.titleLabel.numberOfLines = 0;
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    button.contentEdgeInsets = UIEdgeInsetsMake(11, 8, 11, 8);
    if (primary) button.backgroundColor = DYInk();
    DYRound(button, 16);
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:primary ? 52 : 44].active = YES;
    [button addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)content:(NSArray<UIView *> *)views collapse:(BOOL)collapse {
    for (UIView *item in self.body.arrangedSubviews) [item removeFromSuperview];
    for (UIView *item in views) [self.body addArrangedSubview:item];
    self.scroll.contentOffset = CGPointZero;
    self.close.accessibilityLabel = collapse ? @"收起到悬浮球" : @"关闭";
    [self.close setImage:[UIImage systemImageNamed:collapse ? @"chevron.down.circle.fill" : @"xmark.circle.fill"]
                 forState:UIControlStateNormal];
    if (self.window) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.titleLabel);
}

- (void)showOptions {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *app = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"当前应用";
    NSString *version = info[@"CFBundleShortVersionString"];
    NSString *label = version.length ? [NSString stringWithFormat:@"%@  ·  %@", app, version] : app;
    UILabel *context = DYLabel(label, UIFontTextStyleSubheadline, UIColor.secondaryLabelColor);
    context.textAlignment = NSTextAlignmentCenter;
    _pageRow = [[DYChoiceRow alloc] initWithName:@"当前页面" detail:@"视图层级、页面文字与本页类头文件" symbol:@"rectangle.on.rectangle"];
    _allRow = [[DYChoiceRow alloc] initWithName:@"全部类" detail:@"按模块整理头文件，不含页面与截图" symbol:@"square.stack.3d.up"];
    for (DYChoiceRow *row in @[_pageRow, _allRow]) {
        [row addTarget:self action:@selector(selectRow:) forControlEvents:UIControlEventTouchUpInside];
    }
    _shot = [UISwitch new];
    _shot.onTintColor = UIColor.systemIndigoColor;
    _shot.accessibilityLabel = @"本次附带截图";
    [_shot addTarget:self action:@selector(updateNotice) forControlEvents:UIControlEventValueChanged];
    UILabel *shotText = DYLabel(@"附带截图", UIFontTextStyleBody, UIColor.labelColor);
    shotText.isAccessibilityElement = NO;
    _shotRow = [UIView new];
    _shotRow.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    DYRound(_shotRow, 16);
    DYMount(_shotRow, DYStack(@[DYIcon(@"camera", 23, UIColor.secondaryLabelColor), shotText, _shot], YES, 12), 15, 12);
    _footnote = DYLabel(@"", UIFontTextStyleFootnote, UIColor.secondaryLabelColor);
    [self content:@[context, _pageRow, _allRow, _shotRow, _footnote,
                    [self action:@"生成诊断包" selector:@selector(start) primary:YES]] collapse:NO];
    [self selectRow:_pageRow];
}

- (void)selectRow:(DYChoiceRow *)sender {
    BOOL page = sender == self.pageRow;
    self.pageRow.selected = page;
    self.allRow.selected = !page;
    self.shotRow.hidden = !page;
    if (!page) self.shot.on = NO;
    [self updateNotice];
}

- (void)updateNotice {
    self.footnote.text = !self.pageRow.selected ? @"仅用于获准调试的应用。文件较多时可先收起面板。" :
        (self.shot.on ? @"仅本次附图。已识别的输入区域会遮挡，其他画面和文字仍可能含隐私。" :
         @"默认不附图。诊断包仍可能含页面文字，请只分享给可信的人。 ");
}

- (void)showWorking:(BOOL)page {
    _progressTitle = DYLabel(@"准备中", UIFontTextStyleTitle3, UIColor.labelColor);
    _progressTitle.accessibilityTraits = UIAccessibilityTraitHeader;
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.color = UIColor.systemIndigoColor;
    _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _bar.progressTintColor = UIColor.systemIndigoColor;
    _countLabel = DYLabel(@"", UIFontTextStyleBody, UIColor.secondaryLabelColor);
    _countLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
        scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:17 weight:UIFontWeightMedium]];
    UILabel *scope = DYLabel(page ? @"当前页面" : @"全部类", UIFontTextStyleSubheadline, UIColor.systemIndigoColor);
    UIView *meter = [UIView new];
    meter.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    DYRound(meter, 18);
    DYMount(meter, DYStack(@[scope, DYStack(@[_progressTitle, _spinner], YES, 8), _bar, _countLabel], NO, 14), 18, 20);
    [self content:@[meter, DYLabel(@"收起不会中断生成。轻点悬浮球即可查看进度。", UIFontTextStyleFootnote, UIColor.secondaryLabelColor),
                    [self action:@"收起到悬浮球" selector:@selector(dismiss) primary:YES]] collapse:YES];
}

- (void)updateMeter:(DYMeter)meter {
    NSString *title = @"正在准备";
    switch (meter.stage) {
        case DYPreparing: break;
        case DYWriting: title = @"整理文件"; break;
        case DYPackaging: title = @"打包 ZIP"; break;
        case DYVerifying: title = @"检查文件"; break;
    }
    if (![self.progressTitle.text isEqualToString:title]) {
        self.progressTitle.text = title;
        if (self.window) UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, title);
    }
    BOOL known = meter.total > 0;
    self.bar.hidden = self.countLabel.hidden = !known;
    if (!known) { [self.spinner startAnimating]; return; }
    [self.spinner stopAnimating];
    self.bar.progress = (float)((double)meter.done / meter.total);
    self.bar.accessibilityLabel = title;
    self.countLabel.text = meter.stage == DYPackaging
        ? [NSString stringWithFormat:@"%.0f%%", self.bar.progress * 100]
        : [NSString stringWithFormat:@"%llu / %llu", (unsigned long long)meter.done, (unsigned long long)meter.total];
}

- (UIView *)summary:(NSString *)headline body:(NSString *)text symbol:(NSString *)symbol color:(UIColor *)color {
    UIView *box = [UIView new];
    box.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    DYRound(box, 18);
    UILabel *title = DYLabel(headline, UIFontTextStyleTitle3, UIColor.labelColor);
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    DYMount(box, DYStack(@[DYStack(@[DYIcon(symbol, 26, color), title], YES, 10),
          DYLabel(text, UIFontTextStyleBody, UIColor.secondaryLabelColor)], NO, 14), 18, 18);
    return box;
}

- (void)showReady:(TZDebugExportResult *)result page:(BOOL)page notice:(NSString *)notice {
    NSString *size = [NSByteCountFormatter stringFromByteCount:(long long)result.byteCount countStyle:NSByteCountFormatterCountStyleFile];
    NSString *body = [NSString stringWithFormat:@"%@  ·  %@\nZIP  ·  %@  ·  %lu 个文件", page ? @"当前页面" : @"全部类",
        result.includesScreenshot ? @"含截图" : @"无截图", size, (unsigned long)result.fileCount];
    BOOL warnings = result.warningCount > 0;
    NSString *tip = warnings ? [NSString stringWithFormat:@"有 %lu 项未能导出，详情见包内 manifest.json。", (unsigned long)result.warningCount]
                             : @"仅保存在本机。完成或取消系统分享后，会清理本次临时文件。";
    if (notice.length) tip = [NSString stringWithFormat:@"%@\n%@", notice, tip];
    [self content:@[[self summary:warnings ? @"已生成，部分缺失" : @"诊断包已就绪" body:body
        symbol:warnings ? @"exclamationmark.triangle.fill" : @"checkmark.circle.fill"
        color:warnings ? UIColor.systemOrangeColor : UIColor.systemGreenColor],
        DYLabel(tip, UIFontTextStyleFootnote, UIColor.secondaryLabelColor),
        [self action:@"分享 ZIP" selector:@selector(share) primary:YES],
        [self action:@"丢弃本次诊断包" selector:@selector(discard) primary:NO]] collapse:YES];
}

- (void)showFailure:(NSString *)message {
    [self content:@[[self summary:@"未能生成诊断包" body:message symbol:@"exclamationmark.circle.fill" color:UIColor.systemOrangeColor],
        [self action:@"知道了" selector:@selector(dismiss) primary:YES]] collapse:NO];
}

- (void)reveal {
    [self layoutIfNeeded];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, self.titleLabel);
    if (UIAccessibilityIsReduceMotionEnabled()) return;
    self.card.transform = CGAffineTransformMakeTranslation(0, 32);
    self.card.alpha = 0.4;
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ self.card.transform = CGAffineTransformIdentity; self.card.alpha = 1; } completion:nil];
}
@end
