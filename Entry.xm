#import <UIKit/UIKit.h>
#import "DYAppPolicy.h"
#import "DYDebugPanel.h"
#import "TZDebugCapture.h"

@interface DYDebugOverlayWindow : UIWindow
@end

static DYDebugOverlayWindow *gWindow;

@implementation DYDebugOverlayWindow
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return [(DYDebugOverlayController *)self.rootViewController acceptsPoint:point event:event];
}
@end

static void DYRemoveOverlay(void) {
    [(DYDebugOverlayController *)gWindow.rootViewController retire];
    gWindow.hidden = YES;
    gWindow.rootViewController = nil;
    gWindow = nil;
}

static void DYShowOverlayInScene(UIWindowScene *scene) {
    if (!scene || scene.activationState != UISceneActivationStateForegroundActive) return;
    if (gWindow.windowScene == scene && !gWindow.hidden) return;
    if ([(DYDebugOverlayController *)gWindow.rootViewController hasTask]) return;
    DYRemoveOverlay();
    gWindow = [[DYDebugOverlayWindow alloc] initWithWindowScene:scene];
    gWindow.backgroundColor = UIColor.clearColor;
    gWindow.opaque = NO;
    gWindow.windowLevel = UIWindowLevelAlert + 100.0;
    gWindow.rootViewController = [DYDebugOverlayController new];
    gWindow.hidden = NO;
}

static void DYShowOverlay(void) {
    if (gWindow.windowScene && gWindow.windowScene.activationState == UISceneActivationStateForegroundActive) return;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive || ![scene isKindOfClass:UIWindowScene.class]) continue;
        DYShowOverlayInScene((UIWindowScene *)scene);
        return;
    }
}
static void DYRefreshWindows(void) {
    DYShowOverlay();
}

// 原有点击诊断随资格检查一起启用，不允许 Logos 另生成无条件初始化入口。
%group DYSelectedApp
%hook UIWindow
- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches && self != gWindow) {
        UITouch *latestTouch = nil;
        UIView *latestHitView = nil;
        CGPoint latestPoint = CGPointZero;
        NSTimeInterval latestTimestamp = 0.0;

        for (UITouch *touch in event.allTouches) {
            if (touch.phase != UITouchPhaseEnded || touch.window != self) continue;
            UIView *hitView = touch.view;
            if (hitView == nil) continue;

            CGPoint point = [touch locationInView:self];
            BOOL isLater = latestTouch == nil || touch.timestamp > latestTimestamp;
            BOOL winsTie = latestTouch != nil && touch.timestamp == latestTimestamp &&
                (point.x < latestPoint.x ||
                 (point.x == latestPoint.x && point.y < latestPoint.y));
            if (isLater || winsTie) {
                latestTouch = touch;
                latestHitView = hitView;
                latestPoint = point;
                latestTimestamp = touch.timestamp;
            }
        }

        // Snapshot before UIKit dispatches the event: app actions may replace
        // the hit view or change its responder chain during %orig.
        if (latestHitView != nil) DKRecordHitTest(latestHitView, latestPoint);
    }
    %orig;
}
%end

%end

%ctor {
    @autoreleasepool {
        NSBundle *app = NSBundle.mainBundle;
        if (!DYAllowsBundle(app.bundleIdentifier) || [app.bundlePath.pathExtension isEqualToString:@"appex"]) return;
        %init(DYSelectedApp);
        dispatch_async(dispatch_get_main_queue(), ^{
            NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
            NSOperationQueue *main = NSOperationQueue.mainQueue;
            [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:main usingBlock:^(__unused NSNotification *note) {
                DYRefreshWindows();
            }];
            [center addObserverForName:UISceneDidActivateNotification object:nil queue:main usingBlock:^(__unused NSNotification *note) {
                DYRefreshWindows();
            }];
            [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:main usingBlock:^(__unused NSNotification *note) {
                DKClearHitTest();
                [(DYDebugOverlayController *)gWindow.rootViewController sceneWillResign];
            }];
            [center addObserverForName:UISceneWillDeactivateNotification object:nil queue:main usingBlock:^(NSNotification *note) {
                DKClearHitTest();
                if (note.object == gWindow.windowScene) [(DYDebugOverlayController *)gWindow.rootViewController sceneWillResign];
            }];
            [center addObserverForName:UISceneDidDisconnectNotification object:nil queue:main usingBlock:^(NSNotification *note) {
                if (note.object != gWindow.windowScene) return;
                DYRemoveOverlay();
                DYShowOverlay();
            }];
            DYRefreshWindows();
        });
    }
}
