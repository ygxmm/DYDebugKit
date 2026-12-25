#import "tzyhbRootListController.h"
#import "../DYAppPolicy.h"
#import <Preferences/PSSwitchTableCell.h>
#import <QuartzCore/CALayer.h>
#import <dlfcn.h>
#import <errno.h>
#import <notify.h>
#import <unistd.h>

static NSString *const DYJSONPath = @"/var/mobile/Library/Preferences/dydebugkit.json";
static NSString *const DYFilterPath = @"/usr/lib/TweakInject/tzyhb.plist";

// 沿用已有路径解析及 AltList 加载方式。仅在串行工作队列执行。
static NSString *DYJBPath(NSString *path) {
    static NSString *jbroot = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray *dirs = [fm contentsOfDirectoryAtPath:@"/var/mobile/Containers/Shared/AppGroup" error:nil];
        for (NSString *d in dirs) {
            if ([d hasPrefix:@".jbroot-"]) {
                jbroot = [@"/var/mobile/Containers/Shared/AppGroup" stringByAppendingPathComponent:d];
                break;
            }
        }
    });
    if (jbroot == nil) return path;
    return [jbroot stringByAppendingPathComponent:path];
}

static void DYLoadAltListOnce(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray *paths = [NSMutableArray arrayWithObjects:
            @"/var/jb/Library/Frameworks/AltList.framework/AltList",
            @"/Library/Frameworks/AltList.framework/AltList", nil];
        NSString *containers = @"/private/var/containers/Bundle/Application";
        NSArray *dirs = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:containers error:nil];
        for (NSString *d in dirs) {
            if ([d hasPrefix:@".jbroot-"]) {
                NSString *p = [containers stringByAppendingPathComponent:
                    [d stringByAppendingString:@"/Library/Frameworks/AltList.framework/AltList"]];
                [paths addObject:p];
            }
        }
        for (NSString *p in paths) {
            if (![[NSFileManager defaultManager] fileExistsAtPath:p]) continue;
            if (dlopen(p.UTF8String, RTLD_LAZY | RTLD_GLOBAL)) return;
        }
    });
}

static dispatch_queue_t DYPreferencesQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.tzyhb.tzyhb.preferences", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

// 仅声明原有的无参对象接口；图标交给 Preferences 按需加载。
@protocol DYAppProxy <NSObject>
- (NSString *)applicationIdentifier;
- (NSString *)bundleIdentifier;
- (NSString *)localizedName;
- (NSString *)itemName;
@end

@protocol DYAppWorkspace <NSObject>
+ (id<DYAppWorkspace>)defaultWorkspace;
- (NSArray *)atl_allInstalledApplications;
- (NSArray *)allApplications;
@end

static BOOL DYHasText(id value) {
    return [value isKindOfClass:NSString.class] && [value length] > 0;
}

static NSDictionary<NSString *, NSString *> *DYAppNames(BOOL *complete) {
    if (complete) *complete = YES;
    DYLoadAltListOnce();
    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary dictionary];
    @try {
        Class<DYAppWorkspace> cls = (Class<DYAppWorkspace>)NSClassFromString(@"LSApplicationWorkspace");
        if (![cls respondsToSelector:@selector(defaultWorkspace)]) { if (complete) *complete = NO; return nil; }
        id<DYAppWorkspace> ws = [cls defaultWorkspace];
        NSArray *apps = [ws respondsToSelector:@selector(atl_allInstalledApplications)] ? [ws atl_allInstalledApplications] : nil;
        if ((![apps isKindOfClass:NSArray.class] || !apps.count) && [ws respondsToSelector:@selector(allApplications)]) apps = [ws allApplications];
        if (![apps isKindOfClass:NSArray.class]) { if (complete) *complete = NO; return nil; }
        for (id<DYAppProxy> app in apps) {
            @try {
                NSString *bid = [app respondsToSelector:@selector(applicationIdentifier)] ? [app applicationIdentifier] : nil;
                if (!DYHasText(bid) && [app respondsToSelector:@selector(bundleIdentifier)]) bid = [app bundleIdentifier];
                if (!DYAllowsBundle(bid)) continue;
                NSString *name = [app respondsToSelector:@selector(localizedName)] ? [app localizedName] : nil;
                if (!DYHasText(name) && [app respondsToSelector:@selector(itemName)]) name = [app itemName];
                names[bid] = DYHasText(name) ? [name copy] : bid;
            } @catch (__unused NSException *exception) {
                if (complete) *complete = NO;
            }
        }
    } @catch (__unused NSException *exception) {
        if (complete) *complete = NO;
    }
    return [names copy];
}

static BOOL DYIsToggle(id value) {
    return [value isKindOfClass:NSNumber.class] && ([value isEqualToNumber:@YES] || [value isEqualToNumber:@NO]);
}

static NSDictionary *DYValidSettings(NSDictionary *raw, NSDictionary *names) {
    NSMutableDictionary *valid = [NSMutableDictionary dictionary];
    for (NSString *bid in raw) {
        if (DYAllowsBundle(bid) && names[bid] && DYIsToggle(raw[bid])) valid[bid] = @([raw[bid] boolValue]);
    }
    return [valid copy];
}

static NSData *DYReadSnapshot(NSString *path, NSError **error) {
    NSError *failure = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&failure];
    BOOL absent = [failure.domain isEqualToString:NSCocoaErrorDomain] && failure.code == NSFileReadNoSuchFileError;
    *error = absent ? nil : failure;
    return data;
}

static NSUInteger DYTargetCount(NSDictionary *settings) {
    NSUInteger count = 0;
    for (NSString *bid in settings) if (DYAllowsBundle(bid) && [settings[bid] isEqual:@YES]) count++;
    return count;
}

static NSArray<NSString *> *DYTargets(NSDictionary *settings) {
    NSMutableArray *targets = [NSMutableArray array];
    for (NSString *bid in settings) {
        if (DYAllowsBundle(bid) && [settings[bid] isEqual:@YES]) [targets addObject:bid];
    }
    [targets sortUsingSelector:@selector(compare:)];
    return targets;
}

// 两份数据先生成。仅写入前快照与编辑起点一致时提交，第二步失败则恢复原始字节或原来的缺失状态。
static NSString *DYCommit(NSDictionary *settings, NSArray *targets, NSData *expected, NSData **written) {
    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:settings options:NSJSONWritingSortedKeys error:&error];
    if (!json) return error.localizedDescription ?: @"无法生成应用设置。";
    NSArray *bundles = targets.count ? targets : @[@"invalid.dydebugkit.unconfigured"];
    NSDictionary *filter = @{@"Filter": @{@"Bundles": bundles}};
    NSData *plist = [NSPropertyListSerialization dataWithPropertyList:filter format:NSPropertyListXMLFormat_v1_0 options:0 error:&error];
    if (!plist) return error.localizedDescription ?: @"无法生成应用范围。";

    NSString *path = DYJBPath(DYJSONPath);
    NSData *previous = DYReadSnapshot(path, &error);
    if (error) return [NSString stringWithFormat:@"无法备份当前设置，未写入。\n%@", error.localizedDescription];
    if (expected != previous && ![previous isEqualToData:expected]) return @"设置已在别处更改，未覆盖。请下拉刷新后重试。";
    if (![json writeToFile:path options:NSDataWritingAtomic error:&error]) {
        return [NSString stringWithFormat:@"无法写入应用设置。\n%@", error.localizedDescription];
    }
    if (![plist writeToFile:DYJBPath(DYFilterPath) options:NSDataWritingAtomic error:&error]) {
        NSError *rollback = nil;
        BOOL restored = previous ? [previous writeToFile:path options:NSDataWritingAtomic error:&rollback]
                                 : (unlink(path.fileSystemRepresentation) == 0 || errno == ENOENT);
        if (!restored && !rollback) rollback = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        NSString *status = restored ? @"已恢复原设置，修改仍待保存。"
            : [NSString stringWithFormat:@"回滚也失败：%@。请检查设置文件并下拉刷新。", rollback.localizedDescription];
        return [NSString stringWithFormat:@"无法写入应用范围：%@\n%@", error.localizedDescription, status];
    }
    *written = json;
    notify_post("com.tzyhb.tzyhb/reload");
    return nil;
}

// 保留 PS 原生开关的读写、辅助功能值及懒加载图标；副标题显示可检索的完整标识符。
@interface DYAppSwitchCell : PSSwitchTableCell
@end
@implementation DYAppSwitchCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuse specifier:(PSSpecifier *)spec {
    self = [super initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuse specifier:spec];
    if (self) [self dy_configure:spec];
    return self;
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)spec {
    [super refreshCellContentsWithSpecifier:spec];
    [self dy_configure:spec];
}
- (void)dy_configure:(PSSpecifier *)spec {
    NSString *bid = [spec propertyForKey:@"bundleID"];
    // PS 管理旧式 cell 的 imageView / control，替换 contentConfiguration 会打断该链路。
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    UILabel *title = self.textLabel, *subtitle = self.detailTextLabel;
#pragma clang diagnostic pop
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    subtitle.text = [bid isEqualToString:spec.name] ? nil : bid;
    subtitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    subtitle.adjustsFontForContentSizeCategory = YES;
    subtitle.numberOfLines = 0;
    subtitle.lineBreakMode = NSLineBreakByCharWrapping;
    subtitle.textColor = UIColor.secondaryLabelColor;
    if ([self.control isKindOfClass:UISwitch.class]) ((UISwitch *)self.control).onTintColor = UIColor.systemIndigoColor;
    self.control.accessibilityLabel = subtitle.text.length ? [NSString stringWithFormat:@"%@，%@", spec.name, bid] : spec.name;
    self.control.accessibilityHint = @"修改后请轻点右上角的保存。";
}
@end

static UILabel *DYLabel(UIFontTextStyle style, UIColor *color) {
    UILabel *label = [UILabel new];
    label.font = [UIFont preferredFontForTextStyle:style];
    label.textColor = color;
    label.numberOfLines = 0;
    label.adjustsFontForContentSizeCategory = YES;
    return label;
}

// 待保存草稿只属于当前控制器实例；刷新或保存后不会被另一个页面重新注入。

static void DYSetChange(NSMutableDictionary *edits, NSDictionary *saved, NSString *bid, BOOL on) {
    if (on == [saved[bid] boolValue]) [edits removeObjectForKey:bid];
    else edits[bid] = @(on);
}

// PSSpecifier.target 是 retain；经弱引用转发，避免每次进入都留下控制器和整份列表。
@interface DYAppBinding : NSObject
@property (nonatomic, weak) tzyhbRootListController *owner;
@end
@implementation DYAppBinding
- (id)readPreferenceValue:(PSSpecifier *)spec { return [self.owner readPreferenceValue:spec]; }
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)spec { [self.owner setPreferenceValue:value specifier:spec]; }
@end

@interface tzyhbRootListController () <UISearchResultsUpdating>
@property (nonatomic, strong) DYAppBinding *dyBinding;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *dyEdits;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *dyNames;
@property (nonatomic, copy) NSArray<NSString *> *dySortedIDs;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *dySaved;
@property (nonatomic, copy) NSData *dySource;
@property (nonatomic, copy) NSString *dyError;
@property (nonatomic, copy) NSString *dyQuery;
@property (nonatomic, copy) NSString *dyNotice;
@property (nonatomic) NSUInteger dySearchGeneration;
@property (nonatomic) BOOL dyBusy;
@property (nonatomic) BOOL dyIgnored;
@property (nonatomic, strong) UILabel *dyCount;
@property (nonatomic, strong) UILabel *dyStatus;
@property (nonatomic, strong) UISegmentedControl *dyScope;
@property (nonatomic, strong) UIStackView *dyHeader;
@end

@implementation tzyhbRootListController

- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"DYDebugKit";
    self.definesPresentationContext = YES;
    UITableView *table = self.tableView;
    table.backgroundColor = UIColor.systemGroupedBackgroundColor;
    table.tintColor = UIColor.systemIndigoColor;
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 64;
    table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    table.refreshControl = [UIRefreshControl new];
    [table.refreshControl addTarget:self action:@selector(dy_load) forControlEvents:UIControlEventValueChanged];

    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = self;
    search.obscuresBackgroundDuringPresentation = NO;
    search.hidesNavigationBarDuringPresentation = NO;
    search.searchBar.placeholder = @"搜索名称或 Bundle ID";
    search.searchBar.searchTextField.accessibilityLabel = @"按应用名称或 Bundle ID 搜索";
    search.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    search.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    search.searchBar.tintColor = UIColor.systemIndigoColor;
    self.navigationItem.searchController = search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    UIBarButtonItem *save = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(dy_save)];
    save.tintColor = UIColor.systemIndigoColor;
    save.accessibilityHint = @"写入当前选择。即使未修改，也可重新保存应用范围。";
    self.navigationItem.rightBarButtonItem = save;
    self.dyBinding = [DYAppBinding new];
    self.dyBinding.owner = self;
    self.dyEdits = [NSMutableDictionary dictionary];
    [self dy_buildHeader];
    [self dy_load];
}

- (void)dy_buildHeader {
    self.dyCount = DYLabel(UIFontTextStyleTitle2, UIColor.labelColor);
    self.dyCount.accessibilityTraits |= UIAccessibilityTraitHeader;
    self.dyStatus = DYLabel(UIFontTextStyleSubheadline, UIColor.secondaryLabelColor);
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"square.stack.3d.up.fill"]];
    icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleTitle2];
    icon.tintColor = UIColor.systemIndigoColor;
    icon.isAccessibilityElement = NO;
    [icon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *heading = [[UIStackView alloc] initWithArrangedSubviews:@[icon, self.dyCount]];
    heading.alignment = UIStackViewAlignmentCenter;
    heading.spacing = 10;
    UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:@[heading, self.dyStatus]];
    card.axis = UILayoutConstraintAxisVertical;
    card.spacing = 6;
    card.layoutMarginsRelativeArrangement = YES;
    card.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(16, 16, 16, 16);
    card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    card.layer.cornerRadius = 14;
    UILabel *hint = DYLabel(UIFontTextStyleFootnote, UIColor.secondaryLabelColor);
    hint.text = @"保存后，请完全退出并重新打开相关 App，修改才会生效。";
    self.dyScope = [[UISegmentedControl alloc] initWithItems:@[@"全部", @"已选"]];
    self.dyScope.selectedSegmentIndex = 0;
    [self.dyScope setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.systemIndigoColor} forState:UIControlStateSelected];
    [self.dyScope addTarget:self action:@selector(dy_filter) forControlEvents:UIControlEventValueChanged];
    self.dyHeader = [[UIStackView alloc] initWithArrangedSubviews:@[card, hint, self.dyScope]];
    self.dyHeader.axis = UILayoutConstraintAxisVertical;
    self.dyHeader.spacing = 12;
    self.dyHeader.layoutMarginsRelativeArrangement = YES;
    self.dyHeader.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 20, 0, 20);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self dy_sizeHeader];
}

- (void)dy_sizeHeader {
    UITableView *table = self.tableView;
    CGFloat width = CGRectGetWidth(table.bounds);
    if (!self.dyHeader || width <= 0) return;
    CGSize size = [self.dyHeader systemLayoutSizeFittingSize:CGSizeMake(width, 0)
        withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGSize fitted = CGSizeMake(width, ceil(size.height));
    if (table.tableHeaderView == self.dyHeader && CGSizeEqualToSize(self.dyHeader.frame.size, fitted)) return;
    self.dyHeader.frame = (CGRect){ CGPointZero, fitted };
    table.tableHeaderView = self.dyHeader;
}

- (NSDictionary *)dy_settings {
    NSMutableDictionary *settings = [self.dySaved mutableCopy];
    [settings addEntriesFromDictionary:self.dyEdits];
    return [settings copy];
}

- (void)dy_summary {
    BOOL ready = self.dySaved && !self.dyError;
    // 重装可能只重置 Filter。即使没有差异，也允许按当前选择重新生成。
    self.navigationItem.rightBarButtonItem.enabled = ready && !self.dyBusy;
    self.tableView.userInteractionEnabled = !self.dyBusy;
    self.dyScope.enabled = ready && !self.dyBusy;
    self.dyStatus.textColor = UIColor.secondaryLabelColor;
    if (!ready) {
        self.dyCount.text = self.dyError && !self.dyBusy ? @"暂时无法载入" : @"正在载入…";
        self.dyStatus.text = self.dyError && !self.dyBusy ? self.dyError : @"正在读取设置和应用列表。";
    } else {
        NSUInteger count = DYTargetCount([self dy_settings]);
        self.dyCount.text = [NSString stringWithFormat:@"已选 %lu 个 App", (unsigned long)count];
        NSString *state = self.dyEdits.count ? [NSString stringWithFormat:@"%lu 项更改待保存", (unsigned long)self.dyEdits.count] : @"无待保存更改";
        self.dyStatus.text = [NSString stringWithFormat:@"共 %lu 个可选 · %@%@%@", (unsigned long)self.dyNames.count, state,
            self.dyIgnored ? @"\n已忽略无效设置；保存将清理。" : @"",
            self.dyNotice.length ? [@"\n" stringByAppendingString:self.dyNotice] : @""];
        if (self.dyEdits.count) self.dyStatus.textColor = UIColor.systemIndigoColor;
    }
    [self dy_sizeHeader];
}

- (void)dy_load {
    if (self.dyBusy) { [self.tableView.refreshControl endRefreshing]; return; }
    self.dyBusy = YES;
    [self dy_summary];
    __weak typeof(self) weakSelf = self;
    dispatch_async(DYPreferencesQueue(), ^{
        NSError *error = nil;
        NSData *source = DYReadSnapshot(DYJBPath(DYJSONPath), &error);
        id raw = source ? [NSJSONSerialization JSONObjectWithData:source options:0 error:&error] : @{};
        if (!source && [raw isKindOfClass:NSDictionary.class]) {
            raw = @{ DYDefaultBundleID: @YES };
        }
        NSString *issue = nil;
        if (error || ![raw isKindOfClass:NSDictionary.class]) issue = @"无法读取设置或格式有误。未覆盖原文件，请检查后下拉刷新。";
        BOOL complete = NO;
        NSDictionary *names = issue ? nil : DYAppNames(&complete);
        if (!issue && !complete) issue = @"应用列表读取不完整。为避免误删已有选择，本次未开放保存，请重试。";
        if (!issue && !names.count) issue = @"暂时没有可用的 App。请下拉刷新，原设置不会被覆盖。";
        NSDictionary *valid = issue ? nil : DYValidSettings(raw, names);
        NSArray *ordered = [names.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSComparisonResult result = [names[a] localizedStandardCompare:names[b]];
            return result == NSOrderedSame ? [a compare:b] : result;
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) owner = weakSelf;
            if (!owner) return;
            owner.dyBusy = NO;
            owner.dyError = issue;
            if (!issue) {
                owner.dyNames = names;
                owner.dySortedIDs = ordered;
                owner.dySaved = valid;
                owner.dySource = source;
                owner.dyIgnored = valid.count != [raw count];
                NSMutableDictionary *edits = [NSMutableDictionary dictionary];
                NSDictionary *draft = owner.dyEdits ?: @{};
                for (NSString *bid in draft) {
                    if (names[bid]) DYSetChange(edits, valid, bid, [draft[bid] boolValue]);
                }
                owner.dyEdits = edits;
            }
            [owner.tableView.refreshControl endRefreshing];
            [owner dy_summary];
            [owner dy_filter];
        });
    });
}

- (void)dy_save {
    if (self.dyBusy || !self.dySaved || self.dyError) return;
    NSDictionary *settings = [self dy_settings];
    NSData *source = self.dySource;
    NSArray *targets = DYTargets(settings);
    self.dyBusy = YES;
    [self dy_summary];
    self.dyStatus.text = @"正在保存…";
    dispatch_async(DYPreferencesQueue(), ^{
        NSData *written = nil;
        NSString *problem = DYCommit(settings, targets, source, &written);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.dyBusy = NO;
            if (!problem) {
                self.dySaved = settings;
                self.dySource = written;
                self.dyIgnored = NO;
                self.dyNotice = [NSString stringWithFormat:@"已保存 %lu 个 App。请完全退出并重开相关 App。", (unsigned long)targets.count];
                [self.dyEdits removeAllObjects];
            } else {
                self.dyNotice = problem;
            }
            [self dy_summary];
            if (!self.viewIfLoaded.window || self.isBeingDismissed || self.isMovingFromParentViewController ||
                self.transitionCoordinator || self.presentedViewController) return;
            NSString *message = self.dyNotice;
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:problem ? @"保存失败" : @"已保存"
                message:message preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
        });
    });
}

- (void)updateSearchResultsForSearchController:(UISearchController *)search {
    NSString *query = [search.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if ([(self.dyQuery ?: @"") isEqualToString:query]) return;
    self.dySearchGeneration++;
    NSUInteger generation = self.dySearchGeneration;
    self.dyQuery = query;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation == self.dySearchGeneration && !self.dyBusy) [self dy_filter];
    });
}

- (void)dy_filter {
    _specifiers = nil;
    [self reloadSpecifiers];
}

// PS 会在生命周期转换中丢弃缓存。getter 只按内存重建，不触发查询、写盘或递归 setSpecifiers:。
- (NSMutableArray *)specifiers {
    if (_specifiers) return _specifiers;
    _specifiers = [NSMutableArray array];
    if (!self.dySaved || self.dyError) return _specifiers;
    BOOL selected = self.dyScope.selectedSegmentIndex == 1;
    NSString *query = self.dyQuery;
    BOOL grouped = !selected && !query.length;
    UILocalizedIndexedCollation *collation = UILocalizedIndexedCollation.currentCollation;
    NSArray *titles = grouped ? collation.sectionTitles : @[@""];
    NSMutableArray<NSMutableArray *> *groups = [NSMutableArray array];
    for (NSUInteger i = 0; i < titles.count; i++) [groups addObject:[NSMutableArray array]];
    for (NSString *bid in self.dySortedIDs) {
        NSString *name = self.dyNames[bid];
        if (selected && ![(self.dyEdits[bid] ?: self.dySaved[bid]) boolValue]) continue;
        if (query.length && ![name localizedCaseInsensitiveContainsString:query] && ![bid localizedCaseInsensitiveContainsString:query]) continue;
        NSInteger index = grouped ? [collation sectionForObject:name collationStringSelector:@selector(description)] : 0;
        if (index < 0 || index >= (NSInteger)groups.count) index = (NSInteger)groups.count - 1;
        PSSpecifier *row = [PSSpecifier preferenceSpecifierNamed:name target:self.dyBinding set:@selector(setPreferenceValue:specifier:)
            get:@selector(readPreferenceValue:) detail:nil cell:PSSwitchCell edit:nil];
        [row setProperty:bid forKey:@"bundleID"];
        [row setProperty:DYAppSwitchCell.class forKey:@"cellClass"];
        [row setProperty:@YES forKey:@"useLazyIcons"];
        [row setProperty:bid forKey:@"appIDForLazyIcon"];
        [groups[index] addObject:row];
    }
    for (NSUInteger i = 0; i < groups.count; ++i) {
        if (!groups[i].count) continue;
        NSString *title = grouped ? titles[i] : [NSString stringWithFormat:@"%@ · %lu", query.length ? @"搜索结果" : @"已选 App", (unsigned long)groups[i].count];
        [_specifiers addObject:[PSSpecifier groupSpecifierWithName:title]];
        [_specifiers addObjectsFromArray:groups[i]];
    }
    if (!_specifiers.count) {
        PSSpecifier *group = [PSSpecifier emptyGroupSpecifier];
        [group setProperty:query.length ? @"试试其他名称或 Bundle ID。" : @"切换到「全部」，打开需要的 App 开关。" forKey:@"footerText"];
        [_specifiers addObject:group];
        NSString *text = query.length ? @"没有匹配的 App" : @"还没有选择 App";
        [_specifiers addObject:[PSSpecifier preferenceSpecifierNamed:text target:nil set:NULL get:NULL detail:nil cell:PSStaticTextCell edit:nil]];
    }
    return _specifiers;
}

- (CGFloat)tableView:(UITableView *)table heightForRowAtIndexPath:(NSIndexPath *)path {
    return UITableViewAutomaticDimension;
}

- (id)readPreferenceValue:(PSSpecifier *)spec {
    NSString *bid = [spec propertyForKey:@"bundleID"];
    if (!DYAllowsBundle(bid) || !self.dyNames[bid]) return @NO;
    return self.dyEdits[bid] ?: self.dySaved[bid] ?: @NO;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)spec {
    NSString *bid = [spec propertyForKey:@"bundleID"];
    if (self.dyBusy || self.dyError || !DYAllowsBundle(bid) || !self.dyNames[bid] || !DYIsToggle(value)) return;
    BOOL on = [value boolValue];
    DYSetChange(self.dyEdits, self.dySaved, bid, on);
    [self dy_summary];
    if (self.dyScope.selectedSegmentIndex == 1) {
        // 等开关当前的 controlChanged: 完成后再从「已选」移除该行。
        dispatch_async(dispatch_get_main_queue(), ^{ [self dy_filter]; });
    }
}
@end
