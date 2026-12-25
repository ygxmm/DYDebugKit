//
//  TZDebugCapture.h
//  tz
//
//  抓取当前页面的运行时快照（窗口/视图树/VC 树/图层/截图/本页类），产出
//  一个只含"已算好数据"的 TZDebugExportContext，交给 TZDebugExport 落盘。
//

#ifndef TZDebugCapture_h
#define TZDebugCapture_h

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class TZAudioProbeCapture;

/// 一次页面快照的产物（纯数据；序列化由 TZDebugExport 负责）。
@interface TZDebugExportContext : NSObject
@property (nonatomic, strong) NSDictionary *metadata;
@property (nonatomic, strong, nullable) NSArray *windowsJSON;
@property (nonatomic, strong, nullable) NSArray *viewTreeJSON;
@property (nonatomic, copy, nullable) NSString *viewTreeText;
@property (nonatomic, strong, nullable) NSDictionary *selectedViewJSON;
@property (nonatomic, copy, nullable) NSString *viewControllersText;
@property (nonatomic, strong, nullable) NSArray *layersJSON;
@property (nonatomic, assign) BOOL screenshotRequested;
/// 未请求或无法安全绘制时均为 nil；不能用截图内容反推用户是否开启。
@property (nonatomic, strong, nullable) NSData *screenshotPNG;
@property (nonatomic, copy, nullable) NSString *summary;
@property (nonatomic, copy, nullable) NSArray<NSString *> *pageClassNames;
@property (nonatomic, copy, nullable) NSArray<NSString *> *pageSwiftClassNames;
@property (nonatomic, copy, nullable) NSString *interactivesText; // DK_FEATURE_INTERACTIVES
@property (nonatomic, copy, nullable) NSString *textsText;        // DK_FEATURE_TEXTS
@property (nonatomic, copy, nullable) NSString *imagesText;        // DK_FEATURE_IMAGES
@property (nonatomic, copy, nullable) NSString *respondersText;    // DK_FEATURE_RESPONDERS
/// 主线程生成的探针文本（probe/tabbar.txt）；后台导出只落盘，不再读 UIKit。
@property (nonatomic, copy, nullable) NSString *probeText;
@property (nonatomic, strong, nullable) NSDictionary<NSString *, NSString *> *probes;
/// 音频专项模式的五秒采样产物；普通页面/全类导出时为 nil。
@property (nonatomic, strong, nullable) TZAudioProbeCapture *audioCapture;
@property (nonatomic, weak, nullable) UIView *sourceView;
@property (nonatomic, weak, nullable) UIViewController *presenter;
@end

typedef NSString * _Nullable (^DKProbeBlock)(UIWindow * _Nullable window);
FOUNDATION_EXPORT void TZRegisterProbe(NSString *name, DKProbeBlock block);

#ifdef __cplusplus
extern "C" {
#endif

/// 清空点击快照，不触碰 UIKit。其余 UIKit 入口只接受主线程调用。
void DKClearHitTest(void);
void DKRecordHitTest(UIView * _Nullable hitView, CGPoint point);

/// 前台全部可见窗口（排除调试自身窗口），按系统返回顺序。
NSArray<UIWindow *> *TZDebugActiveWindows(void);

/// 无法确定唯一前台场景时返回 nil。
UIWindow * _Nullable TZDebugTargetWindow(void);

/// 只在指定前台 scene 中选择普通应用窗口（优先 key）；绝不跨 scene 回退。
UIWindow * _Nullable TZDebugTargetWindowForScene(UIWindowScene * _Nullable scene);

UIViewController * _Nullable TZDebugTopPresenter(UIWindow *window);

/// 仅显式传 YES 时才尝试截图。窗口无效或选中视图不属于目标窗口时返回 nil。
TZDebugExportContext * _Nullable TZDebugCapturePage(UIWindow *targetWindow, CGPoint point,
                                                    UIView * _Nullable selectedView, BOOL includeScreenshot);

/// 兼容入口，一律不截图。
TZDebugExportContext * _Nullable TZDebugCaptureContext(UIWindow *targetWindow, CGPoint point,
                                                       UIView * _Nullable selectedView);
TZDebugExportContext * _Nullable TZDebugCaptureMetadataContext(UIWindow *targetWindow);
TZDebugExportContext * _Nullable TZDebugCaptureMetadataOnlyContext(UIWindow *targetWindow);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END

#endif /* TZDebugCapture_h */
