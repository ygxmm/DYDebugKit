//
//  TZZipWriter.h
//  tz
//
//  调试导出使用的最小 ZIP 写入器。
//  以不压缩方式写入文件，使用 zlib 计算 CRC32，并支持 ZIP64 条目计数。
//

#ifndef TZZipWriter_h
#define TZZipWriter_h

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^TZZipProgressBlock)(CGFloat progress);

@interface TZZipWriter : NSObject

/// 调用约定：传入 rootDir 下普通文件的完整路径；同一路径重复出现时仅写入一次。
/// 导出方至少提供一个条目；允许空文件。仅条目数支持 ZIP64，大小和偏移仍用 ZIP32。
/// 同步进度按输入项计，不能以进度代替返回值判断打包是否成功。
+ (BOOL)createZipAtPath:(NSString *)zipPath
                rootDir:(NSString *)rootDir
                  files:(NSArray<NSString *> *)files
               progress:(TZZipProgressBlock _Nullable)progress
                  error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END

#endif /* TZZipWriter_h */