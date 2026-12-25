//
//  TZDebugExport.h
//  tz
//
//  把主线程采集完成的调试上下文序列化并打包。
//

#ifndef TZDebugExport_h
#define TZDebugExport_h

#import <Foundation/Foundation.h>
#import "TZDebugCapture.h"
#import "DYFlow.h"

typedef void (^DYExportProgress)(DYStage stage, NSUInteger completed, NSUInteger total);

typedef NS_ENUM(NSUInteger, TZDebugExportMode) {
    TZDebugExportModePage,
    TZDebugExportModeAudio,
    TZDebugExportModeAllClasses,
};

/// ZIP 生成失败时，工作目录会被保留，路径放在 error.userInfo 的这个键上。
extern NSString *const TZDebugExportWorkingDirectoryKey;

@interface TZDebugExportResult : NSObject
@property (nonatomic, strong) NSURL *zipURL;
@property (nonatomic, strong) NSURL *workingDirectoryURL;
@property (nonatomic, assign) NSUInteger fileCount;
@property (nonatomic, assign) unsigned long long byteCount;
@property (nonatomic, assign) NSUInteger warningCount;
@property (nonatomic, assign) BOOL includesScreenshot;
@end

#ifdef __cplusplus
extern "C" {
#endif

/// 在后台线程生成导出包。失败时返回 nil，并通过 error 返回真实原因。
TZDebugExportResult *TZDebugCreateExport(TZDebugExportContext *context,
                                         TZDebugExportMode mode,
                                         DYExportProgress progress,
                                         NSError **error);

/// 分享完成或取消后删除工作目录和 zip。
void TZDebugCleanupExport(TZDebugExportResult *result);

#ifdef __cplusplus
}
#endif

#endif /* TZDebugExport_h */
