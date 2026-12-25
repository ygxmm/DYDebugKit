#import "DYDebugPanel.h"
#import "TZDebugCapture.h"
#import "TZDebugExport.h"
#import <QuartzCore/QuartzCore.h>

static NSString *const DYCenterKey = @"DYOverlayButtonCenter";

// 清理大目录不能阻塞分享完成回调或系统转场。
static void DYDispose(TZDebugExportResult *result) {
    if (!result) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        TZDebugCleanupExport(result);
    });
}

@interface DYDebugOverlayController () <DYPanelDelegate, UIAdaptivePresentationControllerDelegate> {
    DYFlow _flow;
    DYMeter _meter;
}
@property (nonatomic, strong) UIButton *button;
@property (nonatomic, strong) CAGradientLayer *gradient;
@property (nonatomic, assign) CGPoint buttonCenter;
@property (nonatomic, assign) BOOL customPosition;
@property (nonatomic, assign) BOOL rightEdge;
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) BOOL page;
@property (nonatomic, strong) DYDebugPanel *panel;
@property (nonatomic, copy) NSString *notice;
@property (nonatomic, strong) TZDebugExportResult *package;
@property (nonatomic, weak) UIActivityViewController *activity;
@end

@implementation DYDebugOverlayController
- (void)loadView {
    self.view = [UIView new];
    self.view.backgroundColor = UIColor.clearColor;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(0, 0, 50, 50);
    button.tintColor = UIColor.whiteColor;
    button.layer.cornerRadius = 25;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.23;
    button.layer.shadowOffset = CGSizeMake(0, 4);
    button.layer.shadowRadius = 9;
    button.layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:button.bounds].CGPath;
    self.gradient = [CAGradientLayer layer];
    self.gradient.frame = button.bounds;
    self.gradient.cornerRadius = 25;
    self.gradient.borderColor = [UIColor colorWithWhite:1 alpha:0.32].CGColor;
    self.gradient.borderWidth = 1;
    self.gradient.startPoint = CGPointMake(0.2, 0);
    self.gradient.endPoint = CGPointMake(0.8, 1);
    self.gradient.colors = @[(id)[UIColor colorWithRed:.47 green:.46 blue:.99 alpha:1].CGColor,
                             (id)[UIColor colorWithRed:.25 green:.21 blue:.79 alpha:1].CGColor];
    [button.layer insertSublayer:self.gradient atIndex:0];
    [button setPreferredSymbolConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightSemibold]
                              forImageInState:UIControlStateNormal];
    [button addTarget:self action:@selector(openPanel) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
    pan.cancelsTouchesInView = YES;
    [button addGestureRecognizer:pan];
    self.button = button;
    [self.view addSubview:button];
    [self refreshButton];

    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:DYCenterKey];
    NSNumber *x = saved[@"x"], *y = saved[@"y"];
    if ([x isKindOfClass:NSNumber.class] && [y isKindOfClass:NSNumber.class] &&
        isfinite(x.doubleValue) && isfinite(y.doubleValue)) {
        self.buttonCenter = CGPointMake(x.doubleValue, y.doubleValue);
        self.customPosition = YES;
        NSNumber *side = saved[@"right"];
        self.rightEdge = [side isKindOfClass:NSNumber.class] ? side.boolValue : x.doubleValue > 80;
    }
}

- (void)refreshButton {
    NSString *symbol = @"waveform.path.ecg", *label = @"打开 DYDebugKit";
    if (_flow.phase == DYRunning) { symbol = @"hourglass"; label = @"查看生成进度"; }
    if (_flow.phase == DYReady) { symbol = @"checkmark"; label = @"诊断包已就绪"; }
    if (_flow.phase == DYFailed) { symbol = @"exclamationmark"; label = @"查看失败原因"; }
    [self.button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    self.button.accessibilityLabel = label;
    self.button.accessibilityHint = @"轻点展开，拖动可调整位置";
    self.button.hidden = _flow.visible;
    self.button.enabled = _flow.phase != DYSharing;
}

- (BOOL)acceptsPoint:(CGPoint)point event:(UIEvent *)event {
    if (_flow.visible || _flow.phase == DYSharing || self.presentedViewController) return YES;
    if (!self.button || self.button.hidden) return NO;
    return [self.button pointInside:[self.button convertPoint:point fromView:self.view.window] withEvent:event];
}

- (CGPoint)bounded:(CGPoint)p snap:(BOOL)snap {
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGRect frame = UIEdgeInsetsInsetRect(self.view.bounds, safe);
    CGFloat dx = MAX(0, CGRectGetWidth(frame) * 0.5 - 33);
    CGFloat dy = MAX(0, CGRectGetHeight(frame) * 0.5 - 33);
    CGFloat x = CGRectGetMidX(frame), y = CGRectGetMidY(frame);
    p.x = snap ? x + (self.rightEdge ? dx : -dx) : MIN(x + dx, MAX(x - dx, p.x));
    p.y = MIN(y + dy, MAX(y - dy, p.y));
    return p;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.dragging) return;
    CGPoint p = self.customPosition ? self.buttonCenter : CGPointMake(CGRectGetWidth(self.view.bounds), self.view.safeAreaInsets.top + 40);
    self.button.center = [self bounded:p snap:self.customPosition];
}

- (void)drag:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        self.dragging = YES;
        CGPoint p = self.button.center, delta = [pan translationInView:self.view];
        self.button.center = [self bounded:CGPointMake(p.x + delta.x, p.y + delta.y) snap:NO];
        [pan setTranslation:CGPointZero inView:self.view];
        return;
    }
    self.dragging = NO;
    if (pan.state != UIGestureRecognizerStateEnded) { [self.view setNeedsLayout]; return; }
    self.rightEdge = self.button.center.x >= CGRectGetMidX(self.view.bounds);
    self.customPosition = YES;
    CGPoint c = [self bounded:self.button.center snap:YES];
    self.buttonCenter = c;
    [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.2 animations:^{ self.button.center = c; }];
    [NSUserDefaults.standardUserDefaults setObject:@{@"x":@(c.x), @"y":@(c.y), @"right":@(self.rightEdge)} forKey:DYCenterKey];
}

#pragma mark - 单个任务与单个面板

- (BOOL)hasTask { return _flow.phase != DYIdle || self.presentedViewController != nil; }

- (BOOL)ownsWindow {
    UIWindow *window = self.viewIfLoaded.window;
    return window && !window.hidden && window.rootViewController == self;
}

- (BOOL)active {
    if (![self ownsWindow]) return NO;
    UIWindowScene *scene = self.view.window.windowScene;
    return scene ? scene.activationState == UISceneActivationStateForegroundActive
                 : UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}

- (void)render {
    [self refreshButton];
    if (!_flow.visible) {
        self.panel.delegate = nil;
        [self.panel removeFromSuperview];
        self.panel = nil;
        return;
    }
    BOOL first = !self.panel;
    if (first) {
        self.panel = [[DYDebugPanel alloc] initWithFrame:self.view.bounds];
        self.panel.delegate = self;
        [self.view addSubview:self.panel];
    }
    switch (_flow.phase) {
        case DYOptions: [self.panel showOptions]; break;
        case DYRunning:
            [self.panel showWorking:self.page];
            [self.panel updateMeter:_meter];
            break;
        case DYReady: [self.panel showReady:self.package page:self.page notice:self.notice]; break;
        case DYFailed: [self.panel showFailure:self.notice]; break;
        default: break;
    }
    if (first) [self.panel reveal];
}

- (void)openPanel {
    if (self.dragging || self.presentedViewController || ![self active]) return;
    if (DYApply(&_flow, DYOpen, _flow.generation)) [self render];
}

- (void)closePanel {
    if (!DYApply(&_flow, DYClose, _flow.generation)) return;
    [self render];
    if ([self active]) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.button);
}

- (void)sceneWillResign {
    // 不延续未提交的截图许可。正在运行的任务、已生成的文件依然可从悬浮球找回。
    if (_flow.visible) [self closePanel];
}

- (void)retire {
    DYApply(&_flow, DYReset, _flow.generation);
    DYDispose(self.package);
    self.package = nil;
    self.activity = nil;
    [self render];
}

- (void)complete:(TZDebugExportResult *)result owner:(uint64_t)owner error:(NSString *)reason {
    if (![self ownsWindow] || !DYApply(&_flow, result ? DYSuccess : DYError, owner)) {
        if (self.package != result) DYDispose(result);
        return;
    }
    self.package = result;
    self.notice = result ? nil : (reason.length ? reason : @"请检查剩余空间，回到原页面再试。");
    [self render];
    if (!_flow.visible && [self active]) UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, self.button.accessibilityLabel);
}

- (void)startPage:(BOOL)page screenshot:(BOOL)screenshot {
    if (![self active] || !DYApply(&_flow, DYStart, _flow.generation)) return;
    self.page = page;
    self.notice = nil;
    _meter = (DYMeter){ .stage = DYPreparing };
    [self render];
    uint64_t owner = _flow.generation;
    UIWindowScene *scene = self.view.window.windowScene;
    UIWindow *target = scene ? TZDebugTargetWindowForScene(scene) : TZDebugTargetWindow();
    if (!target || target.windowScene != scene) {
        [self complete:nil owner:owner error:@"当前场景没有可用窗口，请回到原页面重试。"];
        return;
    }
    // 采集始终在 UI 线程；不跨场景回退，不把实时视图传给后台回调。
    TZDebugExportContext *context = nil;
    @try {
        context = page ? TZDebugCapturePage(target, CGPointZero, nil, screenshot)
                       : TZDebugCaptureMetadataOnlyContext(target);
    } @catch (__unused NSException *exception) {
        context = nil;
    }
    if (!context || ![self active] || _flow.generation != owner || target.windowScene != scene) {
        [self complete:nil owner:owner error:@"页面已切换或快照不可用，请返回后重试。"];
        return;
    }
    TZDebugExportMode mode = page ? TZDebugExportModePage : TZDebugExportModeAllClasses;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            __block DYMeter last = { .stage = DYPreparing };
            NSError *error = nil;
            TZDebugExportResult *result = TZDebugCreateExport(context, mode, ^(DYStage stage, NSUInteger done, NSUInteger total) {
                DYMeter meter = {stage, done, total, CACurrentMediaTime()};
                if (!DYAcceptMeter(&last, meter)) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    DYDebugOverlayController *live = weakSelf;
                    if (!live || live->_flow.generation != owner || live->_flow.phase != DYRunning) return;
                    live->_meter = meter;
                    [live.panel updateMeter:meter];
                });
            }, &error);
            dispatch_async(dispatch_get_main_queue(), ^{
                DYDebugOverlayController *live = weakSelf;
                if (!live) { DYDispose(result); return; }
                [live complete:result owner:owner error:error.localizedDescription];
            });
        }
    });
}

#pragma mark - 手动分享与回收

- (void)discardPackage {
    if (!DYApply(&_flow, DYDiscard, _flow.generation)) return;
    DYDispose(self.package);
    self.package = nil;
    [self render];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.button);
}

- (void)shareFinished:(uint64_t)owner rejected:(BOOL)rejected {
    if (!DYApply(&_flow, rejected ? DYShareRejected : DYFinishShare, owner)) return;
    self.activity = nil;
    if (rejected) {
        self.notice = @"未能完成分享。可重试，或丢弃本次文件。";
        if (![self active]) DYApply(&_flow, DYClose, owner);
    } else {
        DYDispose(self.package);
        self.package = nil;
    }
    [self render];
    if (!_flow.visible && [self active]) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.button);
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (self.activity && presentationController.presentedViewController == self.activity)
        [self shareFinished:_flow.generation rejected:NO];
}

- (void)sharePackage {
    if (![self active] || _flow.phase != DYReady || self.presentedViewController) return;
    NSURL *url = self.package.zipURL;
    NSNumber *size = nil;
    if (!url.isFileURL || ![url getResourceValue:&size forKey:NSURLFileSizeKey error:nil] ||
        !size || size.unsignedLongLongValue != self.package.byteCount) {
        if (DYApply(&_flow, DYExpired, _flow.generation)) {
            DYDispose(self.package);
            self.package = nil;
            self.notice = @"临时文件已失效，请重新生成。";
            [self render];
        }
        return;
    }
    if (!DYApply(&_flow, DYShare, _flow.generation)) return;
    uint64_t owner = _flow.generation;
    [self render];
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    self.activity = activity;
    UIPopoverPresentationController *popover = activity.popoverPresentationController;
    popover.sourceView = self.view;
    popover.sourceRect = self.button.frame;
    popover.permittedArrowDirections = 0;
    __weak typeof(self) weakSelf = self;
    activity.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *returned, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf shareFinished:owner rejected:error != nil];
        });
    };
    // 保持应用的 keyWindow。系统面板退出后不再抢走键盘和触摸焦点。
    [self presentViewController:activity animated:YES completion:nil];
    activity.presentationController.delegate = self;
    if (self.presentedViewController != activity && !activity.presentingViewController)
        [self shareFinished:owner rejected:YES];
}
@end
