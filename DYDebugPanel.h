#pragma once
#import <UIKit/UIKit.h>
#import "DYFlow.h"

@class TZDebugExportResult;

@protocol DYPanelDelegate <NSObject>
- (void)closePanel;
- (void)startPage:(BOOL)page screenshot:(BOOL)screenshot;
- (void)sharePackage;
- (void)discardPackage;
@end

// 面板不持有工作任务，收起后可以从不可变的结果/当前进度重建。
@interface DYDebugPanel : UIView
@property (nonatomic, weak) id<DYPanelDelegate> delegate;
- (void)showOptions;
- (void)showWorking:(BOOL)page;
- (void)updateMeter:(DYMeter)meter;
- (void)showReady:(TZDebugExportResult *)result page:(BOOL)page notice:(NSString *)notice;
- (void)showFailure:(NSString *)message;
- (void)reveal;
@end

@interface DYDebugOverlayController : UIViewController
@property (nonatomic, readonly) BOOL hasTask;
- (BOOL)acceptsPoint:(CGPoint)point event:(UIEvent *)event;
- (void)retire;
- (void)sceneWillResign;
@end
