//
//  TZDebugExport.m
//  tz
//
//  只处理不可变采集结果的序列化、类元数据导出与 ZIP 打包。
//
//  两条硬规矩：
//  · 收集到的文件数有上限，超了就截断并在 manifest 标记，不把失败留给打包那一步。
//  · 打包失败时保留工作目录并把路径回传，错误信息里带上 underlying —— 唯一能
//    解释失败原因的东西不能跟着失败一起消失。
//

#ifndef DK_VERSION
#define DK_VERSION @"1.0.1"
#endif

#import "TZDebugExport.h"
#import "TZDebugCapture.h"
#import "TZAudioProbe.h"
#import "TZClassDump.h"
#import "TZZipWriter.h"
#import <dispatch/dispatch.h>

NSString *const TZDebugExportWorkingDirectoryKey = @"TZDebugExportWorkingDirectory";

static NSString *const DKExportErrorDomain = @"com.tz.debug-export";

// 单个导出包的文件数上限。页面导出约 200 个、音频导出约 15 个，
// 这道闸门只用来防止将来某处再写出失控的循环。
static const NSUInteger kDKMaxExportFiles = 500000;

@implementation TZDebugExportResult
@end

#pragma mark - 写入汇集器

// 把「文件清单 + 错误清单 + 关键失败标记 + 截断计数」收在一起，
// 免得每个写入函数都拖着四个 out 参数。
@interface DKExportSink : NSObject
@property (nonatomic, copy) NSString *rootDir;
@property (nonatomic, strong) NSMutableArray<NSString *> *files;
@property (nonatomic, strong) NSMutableSet<NSString *> *writtenPaths;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *errors;
@property (nonatomic, assign) BOOL criticalFailed;
@property (nonatomic, assign) NSUInteger droppedFiles;
@end

@implementation DKExportSink

- (instancetype)initWithRootDir:(NSString *)rootDir {
    if ((self = [super init])) {
        _rootDir = [rootDir copy];
        _files = [NSMutableArray array];
        _writtenPaths = [NSMutableSet set];
        _errors = [NSMutableArray array];
    }
    return self;
}

@end

#pragma mark - 文件工具

static NSError *DKMakeExportError(NSInteger code, NSString *message, NSError *underlying) {
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:message ?: @"导出失败"
                                                                   forKey:NSLocalizedDescriptionKey];
    if (underlying) info[NSUnderlyingErrorKey] = underlying;
    return [NSError errorWithDomain:DKExportErrorDomain code:code userInfo:info];
}

static NSString *DKSafeFileName(NSString *name) {
    if (!name.length) return @"Unknown";
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/\\?%*|\"<>:"];
    NSString *safe = [[name componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"_"];
    if (!safe.length || [safe isEqualToString:@"."] || [safe isEqualToString:@".."]) return @"Unknown";
    // DK_FILENAME_LEN: APFS 单文件名 255 字节上限，超长时截断 + hash 后缀
    if (safe.length > 200) {
        NSUInteger h = (NSUInteger)safe.hash;
        safe = [NSString stringWithFormat:@"%@_%08lx",
                [safe substringToIndex:190], (unsigned long)h];
    }
    return safe;
}

// This is deliberately a conservative collision key, not a claim about exact
// filesystem equivalence: case/diacritic folding can merge distinct names.
// NFC before and after folding also collapses canonically equivalent spellings.
// Keep the original path for output; this key is only used by writtenPaths.
static NSLocale *DKPathCollisionLocale(void) {
    static NSLocale *locale;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    });
    return locale;
}

static NSString *DKPathCollisionKey(NSString *path) {
    NSString *nfcPath = [(path ?: @"") precomposedStringWithCanonicalMapping];
    NSString *foldedPath = [nfcPath stringByFoldingWithOptions:(NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch)
                                                        locale:DKPathCollisionLocale()];
    return foldedPath.precomposedStringWithCanonicalMapping;
}

// Shared by production collision resolution and the source-level vectors below.
static NSString *DKPathByAddingCollisionSuffix(NSString *relativePath, NSUInteger duplicateIndex) {
    NSString *directoryPart = relativePath.stringByDeletingLastPathComponent;
    if ([directoryPart isEqualToString:@"."]) directoryPart = @"";
    NSString *fileName = relativePath.lastPathComponent;
    NSString *extension = fileName.pathExtension;
    NSString *stem = extension.length ? fileName.stringByDeletingPathExtension : fileName;
    NSString *uniqueName = extension.length
        ? [NSString stringWithFormat:@"%@-%lu.%@", stem, (unsigned long)duplicateIndex, extension]
        : [NSString stringWithFormat:@"%@-%lu", stem, (unsigned long)duplicateIndex];
    return directoryPart.length
        ? [directoryPart stringByAppendingPathComponent:uniqueName]
        : uniqueName;
}

#if DEBUG
// Static vectors run once on the first write in debug builds. They exercise
// case, canonical Unicode forms, diacritic over-folding, sanitization, and
// multiple suffix collisions without touching the filesystem.
static void DKAssertPathCollisionVectors(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSArray<NSString *> *> *equivalentVectors = @[
            @[@"Foo.h", @"foo.h"],
            @[@"caf\u00e9.h", @"cafe\u0301.h"],
            @[@"resume.txt", @"r\u00e9sum\u00e9.txt"],
            @[[NSString stringWithFormat:@"exports/%@.h", DKSafeFileName(@"A/B")],
              [NSString stringWithFormat:@"exports/%@.h", DKSafeFileName(@"A\\B")]],
        ];
        for (NSArray<NSString *> *vector in equivalentVectors) {
            NSCAssert([DKPathCollisionKey(vector[0]) isEqualToString:DKPathCollisionKey(vector[1])],
                      @"path collision key vector failed: %@", vector);
        }

        NSMutableSet<NSString *> *occupiedKeys = [NSMutableSet set];
        for (NSString *path in @[@"data/REPORT.TXT", @"data/report-2.txt", @"data/Report-3.txt"]) {
            [occupiedKeys addObject:DKPathCollisionKey(path)];
        }
        NSString *candidate = @"data/report.txt";
        NSString *basePath = candidate;
        NSUInteger duplicateIndex = 2;
        while ([occupiedKeys containsObject:DKPathCollisionKey(candidate)]) {
            candidate = DKPathByAddingCollisionSuffix(basePath, duplicateIndex++);
        }
        NSCAssert([candidate isEqualToString:@"data/report-4.txt"],
                  @"multiple suffix collision vector failed: %@", candidate);
    });
}
#endif

static void DKRecordError(DKExportSink *sink,
                          NSString *relativePath,
                          NSString *stage,
                          NSError *error,
                          BOOL critical) {
    [sink.errors addObject:@{
        @"path": relativePath ?: @"",
        @"stage": stage ?: @"write",
        @"critical": @(critical),
        @"domain": error.domain ?: @"",
        @"code": @(error.code),
        // 不把底层错误描述（可能含绝对路径或应用原文）写入分享包。
    }];
}

static BOOL DKWriteData(DKExportSink *sink, NSString *relativePath, NSData *data, BOOL critical) {
    // 为清单预留最后一个名额；清单写不出不能返回“成功”。
    BOOL manifest = [relativePath isEqualToString:@"manifest.json"];
    if (sink.files.count >= kDKMaxExportFiles - (manifest ? 0 : 1)) {
        sink.droppedFiles++;
        if (critical) sink.criticalFailed = YES;
        return NO;
    }

    NSString *root = sink.rootDir.stringByStandardizingPath;
    NSString *rootPrefix = [root hasSuffix:@"/"] ? root : [root stringByAppendingString:@"/"];
    NSString *resolvedRelativePath = [relativePath copy] ?: @"";
    NSString *path = [[root stringByAppendingPathComponent:resolvedRelativePath] stringByStandardizingPath];
    NSError *writeError = nil;
    // Class/probe names can come from loaded code. Keep every generated file
    // lexically inside the fresh export root; never let a name escape via ../.
    if (resolvedRelativePath.length == 0 || resolvedRelativePath.isAbsolutePath ||
        ![path hasPrefix:rootPrefix] || [path isEqualToString:root]) {
        writeError = DKMakeExportError(12, @"导出路径无效或越界", nil);
    }

    // Sanitization can map distinct class/probe names to the same filename.
    // Preserve both outputs by adding a stable, readable suffix before extension.
#if DEBUG
    DKAssertPathCollisionVectors();
#endif
    NSUInteger duplicateIndex = 2;
    NSString *baseRelativePath = resolvedRelativePath;
    while (writeError == nil && [sink.writtenPaths containsObject:DKPathCollisionKey(path)]) {
        resolvedRelativePath = DKPathByAddingCollisionSuffix(baseRelativePath, duplicateIndex++);
        path = [[root stringByAppendingPathComponent:resolvedRelativePath] stringByStandardizingPath];
        if (![path hasPrefix:rootPrefix] || [path isEqualToString:root]) {
            writeError = DKMakeExportError(12, @"导出路径无效或越界", nil);
        }
    }

    NSString *directory = path.stringByDeletingLastPathComponent;
    BOOL ok = (writeError == nil) && data && [NSFileManager.defaultManager createDirectoryAtPath:directory
                                                                     withIntermediateDirectories:YES
                                                                                      attributes:nil
                                                                                           error:&writeError];
    if (ok) ok = [data writeToFile:path options:NSDataWritingAtomic error:&writeError];
    if (ok) {
        [sink.files addObject:path];
        [sink.writtenPaths addObject:DKPathCollisionKey(path)];
        return YES;
    }
    if (!writeError) writeError = DKMakeExportError(10, @"没有可写入的数据", nil);
    DKRecordError(sink, resolvedRelativePath, @"write", writeError, critical);
    if (critical) sink.criticalFailed = YES;
    return NO;
}

static BOOL DKWriteString(DKExportSink *sink, NSString *relativePath, NSString *string, BOOL critical) {
    return DKWriteData(sink, relativePath, [(string ?: @"") dataUsingEncoding:NSUTF8StringEncoding], critical);
}

static BOOL DKWriteJSON(DKExportSink *sink, NSString *relativePath, id object, BOOL critical) {
    NSError *jsonError = nil;
    id value = object ?: @{};
    NSData *data = [NSJSONSerialization isValidJSONObject:value]
        ? [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:&jsonError]
        : nil;
    if (!data) {
        DKRecordError(sink, relativePath, @"json",
                      jsonError ?: DKMakeExportError(11, @"JSON 序列化失败", nil), critical);
        if (critical) sink.criticalFailed = YES;
        return NO;
    }
    return DKWriteData(sink, relativePath, data, critical);
}

static NSString *DKModeName(TZDebugExportMode mode) {
    if (mode == TZDebugExportModeAudio) return @"audio";
    if (mode == TZDebugExportModeAllClasses) return @"all-classes";
    return @"page";
}

#pragma mark - README

static NSString *DKReadme(TZDebugExportContext *context, TZDebugExportMode mode, BOOL screenshot) {
    NSDictionary *meta = context.metadata;
    NSMutableString *text = [NSMutableString string];
    
    [text appendFormat:@"DYDebugKit\n"];
    [text appendFormat:@"App: %@ %@ (%@) | System: %@ %@ | Time: %@\n\n",
        meta[@"bundleName"] ?: @"UnknownApp", meta[@"appVersion"], meta[@"buildVersion"], meta[@"deviceModel"], meta[@"systemVersion"], meta[@"generatedAt"]];

    [text appendString:@"============================================================\n"];
    [text appendString:@"文件说明 (Data Dictionary)\n"];
    [text appendString:@"============================================================\n\n"];

    [text appendString:@"[manifest.json]\n"];
    [text appendString:@"- 采集元数据。包含 App 版本、系统版本、屏幕尺寸、目标窗口信息。\n\n"];

    if (mode == TZDebugExportModeAllClasses) {
        [text appendString:@"[page/classes/] 运行时类头文件\n"];
        [text appendString:@"- 按加载镜像分组，包含本次全量类导出生成的头文件。\n"];
        [text appendString:@"- 本模式不生成页面树、交互探针或截图。\n\n"];
    } else {
        [text appendString:@"[page/] UI 主线程快照与本页类\n"];
        [text appendString:@"- view-tree.txt       视图树文本，带层级缩进，含 Class、frame、hidden、alpha。\n"];
        [text appendString:@"- view-tree.json      同上，但为 JSON 格式，适合程序解析。\n"];
        [text appendString:@"- view-controllers.txt VC 树（含 nav.top / tab.selected）。\n"];
        [text appendString:@"- interactives.txt    可点击元素（UIControl / 手势），含 Target-Action。\n"];
        [text appendString:@"- texts.txt           页面上的非编辑文字（可编辑输入值为保护隐私而省略）。\n"];
        [text appendString:@"- images.txt          所有 UIImageView，含尺寸、帧数、scale。\n"];
        [text appendString:@"- responders.txt      可交互元素的响应链（view -> VC -> window）。\n"];
        [text appendString:@"- classes/*.h         运行时 dump 的 Objective-C 头文件。\n"];
        [text appendString:@"  * 注：仅 dump 了当前页面链路出现过的类。\n"];
        [text appendString:@"  * 注：方法参数类型多为 id（Runtime 限制），属性名和类名可信。\n\n"];

        [text appendString:@"[probe/] 专项探针数据\n"];
        [text appendString:@"- tabbar.txt          底栏（TabBar）现场。\n"];
        [text appendString:@"  * === Summary === 段：包含可见/隐藏数量、坐标是否重叠 (visible_overlaps)、总宽。\n"];
        [text appendString:@"  * === TabBar === 段：具体视图层级、按钮名称 (label)、frame。\n\n"];

        if (screenshot) {
            [text appendString:@"[ui/] 视觉辅助\n- screenshot.png      请核对截图和页面文字，留意隐私。\n\n"];
        } else {
            [text appendString:@"本次不含截图，仍可能有页面文字。\n\n"];
        }

        [text appendString:@"[常见排查场景]\n"];
        [text appendString:@"- 按钮不见了：看 view-tree.txt 或 tabbar.txt 里的 hidden 字段。\n"];
        [text appendString:@"- 按钮点不动：看 interactives.txt 里的 targets 列。\n"];
        [text appendString:@"- 布局错乱：看 tabbar.txt 的 Summary，检查 visible_overlaps 和 frame 值。\n"];
    }

    return text;
}
static void DKWritePageClasses(DKExportSink *sink, NSArray<NSString *> *classNames, DYExportProgress progress) {
    if (!classNames || classNames.count == 0) return;
    NSArray *sortedNames = [classNames sortedArrayUsingSelector:@selector(compare:)];
    
    if (sortedNames.count > 1000) {
        NSUInteger batchSize = 2000;
        NSUInteger total = sortedNames.count;
        
        for (NSUInteger i = 0; i < total; i += batchSize) {
            NSUInteger length = MIN(batchSize, total - i);
            NSArray *batch = [sortedNames subarrayWithRange:NSMakeRange(i, length)];
            
            NSMutableString *hugeStr = [NSMutableString stringWithCapacity:1024 * 1024 * 5];
            [hugeStr appendFormat:@"// TZ Universal Class Dump - Part %lu\n\n", (unsigned long)(i/batchSize + 1)];
            
            for (NSString *name in batch) {
                @autoreleasepool {
                    @try {
                        Class cls = NSClassFromString(name);
                        NSString *header = cls ? TZClassDumpHeaderForClass(cls) : nil;
                        if (header.length > 0) {
                            [hugeStr appendString:header];
                            [hugeStr appendString:@"\n\n"];
                        }
                    } @catch (NSException *exception) {
                        DKRecordError(sink, name, @"page-class", DKMakeExportError(20, @"类解析异常", nil), NO);
                    }
                }
            }
            NSString *fileName = [NSString stringWithFormat:@"page/classes/AllClasses_Part%lu.h", (unsigned long)(i/batchSize + 1)];
            DKWriteString(sink, fileName, hugeStr, NO);
            if (progress) progress(DYWriting, i + length, total);
        }
    } else {
        for (NSUInteger i = 0; i < sortedNames.count; i++) {
            NSString *name = sortedNames[i];
            if (progress) progress(DYWriting, i, sortedNames.count);
            @autoreleasepool {
                @try {
                    Class cls = NSClassFromString(name);
                    NSString *header = cls ? TZClassDumpHeaderForClass(cls) : nil;
                    if (!header.length) continue;
                    NSString *relative = [@"page/classes" stringByAppendingPathComponent:[DKSafeFileName(name) stringByAppendingString:@".h"]];
                    DKWriteString(sink, relative, header, NO);
                } @catch (NSException *exception) {
                    DKRecordError(sink, name, @"page-class", DKMakeExportError(20, @"类解析异常", nil), NO);
                }
            }
        }
        if (progress) progress(DYWriting, sortedNames.count, sortedNames.count);
    }
}

static void DKWritePageFiles(DKExportSink *sink,
                             TZDebugExportContext *context,
                             DYExportProgress progress) {
    if (progress) progress(DYWriting, 0, 0);
    DKWriteJSON(sink, @"page/windows.json", context.windowsJSON ?: @[], NO);
    NSArray *swiftArr = context.pageSwiftClassNames;
    if (swiftArr.count > 0) {
        swiftArr = [swiftArr sortedArrayUsingSelector:@selector(compare:)];
        NSString *swiftStr = [swiftArr componentsJoinedByString:@"\n"];
        DKWriteString(sink, @"page/swift_classes.txt", swiftStr, NO);
    } else {
        DKWriteString(sink, @"page/swift_classes.txt", @"(当前页面未抓取到 Swift 类)", NO);
    }

    DKWriteString(sink, @"page/view-tree.txt", context.viewTreeText, NO);
    DKWriteJSON(sink, @"page/view-tree.json", context.viewTreeJSON ?: @[], YES);
    DKWriteJSON(sink, @"page/selected-view.json", context.selectedViewJSON ?: @{}, NO);
    DKWriteString(sink, @"page/view-controllers.txt", context.viewControllersText, NO);
    DKWriteJSON(sink, @"page/layers.json", context.layersJSON ?: @[], NO);
    DKWriteString(sink, @"page/interactives.txt", context.interactivesText ?: @"(empty)\n", NO); // DK_FEATURE_EXPORT
    DKWriteString(sink, @"page/texts.txt", context.textsText ?: @"(empty)\n", NO);
    DKWriteString(sink, @"page/images.txt", context.imagesText ?: @"(empty)\n", NO); // DK_FEATURE_IMAGES
    DKWriteString(sink, @"page/responders.txt", context.respondersText ?: @"(empty)\n", NO); // DK_FEATURE_RESPONDERS
    DKWritePageClasses(sink, context.pageClassNames ?: @[], progress);
}

#pragma mark - 全部类导出

static void DKWriteAllClasses(DKExportSink *sink, DYExportProgress progress) {
    if (progress) progress(DYWriting, 0, 0);
    
    extern NSDictionary<NSString *, NSArray<NSValue *> *> *TZClassDumpGroupedClasses(void);
    NSDictionary<NSString *, NSArray<NSValue *> *> *groupedClasses = TZClassDumpGroupedClasses();
    
    NSUInteger totalImages = groupedClasses.count;
    NSUInteger currentImage = 0;
    
    for (NSString *imageName in groupedClasses.allKeys) {
        currentImage++;
        NSArray<NSValue *> *classValues = groupedClasses[imageName];
        
        // 直接使用原有的镜像名字，不替换后缀，和标准工具一模一样
        NSString *safeImageName = [DKSafeFileName(imageName) stringByReplacingOccurrencesOfString:@" " withString:@"_"];
        
        // 如果某个 image 名字特别长或者空，兜个底
        if (!safeImageName.length) safeImageName = @"Unknown";
        
        NSUInteger totalClasses = classValues.count;
        
        if (progress) progress(DYWriting, currentImage - 1, totalImages);
        for (NSUInteger i = 0; i < totalClasses; i++) {
            Class cls = (__bridge Class)[classValues[i] pointerValue];
            if (!cls) continue;
            
            NSString *className = TZSafeClassName(cls);
            if (!className.length) continue;
            
            @autoreleasepool {
                @try {
                    extern NSString *TZClassDumpHeaderForClass(Class cls);
                    NSString *header = TZClassDumpHeaderForClass(cls);
                    if (header.length > 0) {
                        // 标准的：page/classes/ImageName/ClassName.h
                        NSString *safeClassName = DKSafeFileName(className);
                        NSString *relative = [NSString stringWithFormat:@"page/classes/%@/%@.h", safeImageName, safeClassName];
                        DKWriteString(sink, relative, header, NO);
                    }
                } @catch (NSException *e) {
                    DKRecordError(sink, @"page/classes", @"class", DKMakeExportError(20, @"类解析异常", nil), NO);
                }
            }
        }
    }
    
    if (progress) progress(DYWriting, totalImages, totalImages);
}

#pragma mark - 音频内容

static void DKWriteAudioFiles(DKExportSink *sink,
                              TZAudioProbeCapture *capture,
                              DYExportProgress progress) {
    if (progress) progress(DYWriting, 0, 0);
    // 这九项是音频导出的全部意义所在，任何一项写不出去都该让导出失败，
    // 而不是交出一个看起来成功、其实缺内容的包。
    DKWriteString(sink, @"probe/audio-summary.txt", capture.summaryText, YES);
    DKWriteJSON(sink, @"audio/session.json", capture.sessionJSON ?: @{}, YES);
    DKWriteJSON(sink, @"audio/backends.json", capture.backendsJSON ?: @[], YES);
    DKWriteString(sink, @"audio/timeline.jsonl", capture.timelineJSONL, YES);
    DKWriteString(sink, @"audio/signal.jsonl", capture.signalJSONL, YES);
    DKWriteJSON(sink, @"audio/media-snapshots.json", capture.mediaSnapshotsJSON ?: @[], YES);
    DKWriteJSON(sink, @"audio/glass-target.json", capture.glassTargetJSON ?: @{}, YES);
    DKWriteJSON(sink, @"audio/diagnostics.json", capture.diagnosticsJSON ?: @{}, YES);

    for (NSDictionary *pcm in capture.pcmFiles ?: @[]) {
        NSString *fileName = DKSafeFileName([pcm[@"fileName"] description]);
        NSData *data = [pcm[@"data"] isKindOfClass:NSData.class] ? pcm[@"data"] : nil;
        NSDictionary *metadata = [pcm[@"metadata"] isKindOfClass:NSDictionary.class] ? pcm[@"metadata"] : @{};
        DKWriteData(sink, [@"audio/pcm" stringByAppendingPathComponent:fileName], data, NO);
        NSString *jsonName = [[fileName stringByDeletingPathExtension] stringByAppendingPathExtension:@"json"];
        DKWriteJSON(sink, [@"audio/pcm" stringByAppendingPathComponent:jsonName], metadata, NO);
    }
}

#pragma mark - 工作目录与清单

// 只认本版生成的 UUID 名称，不清扫相邻目录，也不把同一秒的两个任务当成同一份。
static NSString *DKJobKey(NSString *name) {
    NSString *stem = [name.pathExtension isEqualToString:@"zip"] ? name.stringByDeletingPathExtension : name;
    NSString *prefix = @"DYDebugKit-";
    if (![stem hasPrefix:prefix] || stem.length != prefix.length + 36) return nil;
    NSUUID *uid = [[NSUUID alloc] initWithUUIDString:[stem substringFromIndex:prefix.length]];
    return uid ? stem : nil;
}

// 以结果对象作租约。生成中、已就绪、系统分享中的对象仍有强引用，不能被后续任务回收。
static NSHashTable<TZDebugExportResult *> *DKLeases(void) {
    static NSHashTable *leases;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ leases = NSHashTable.weakObjectsHashTable; });
    return leases;
}

static void DKPruneInactive(NSString *dir) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableSet *busy = [NSMutableSet set];
    for (TZDebugExportResult *job in DKLeases().allObjects) [busy addObject:job.workingDirectoryURL.lastPathComponent];
    NSMutableDictionary<NSString *, NSDate *> *dates = [NSMutableDictionary dictionary];
    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil]) {
        NSString *key = DKJobKey(name);
        if (!key || [busy containsObject:key]) continue;
        NSDictionary *info = [fm attributesOfItemAtPath:[dir stringByAppendingPathComponent:name] error:nil];
        if (![info[NSFileType] isEqual:name.pathExtension.length ? NSFileTypeRegular : NSFileTypeDirectory]) continue;
        NSDate *date = info[NSFileModificationDate];
        if (date && (!dates[key] || [date compare:dates[key]] == NSOrderedDescending)) dates[key] = date;
    }
    NSArray *sorted = [dates keysSortedByValueUsingComparator:^NSComparisonResult(NSDate *a, NSDate *b) {
        return [b compare:a];
    }];
    // 仅在下次生成时回收；给新任务留一个位置，最多保留两个未过期旧现场。
    NSUInteger kept = 0;
    for (NSString *key in sorted) {
        if (++kept <= 2 && dates[key].timeIntervalSinceNow > -86400) continue;
        NSString *root = [dir stringByAppendingPathComponent:key];
        [fm removeItemAtPath:root error:nil];
        [fm removeItemAtPath:[root stringByAppendingPathExtension:@"zip"] error:nil];
    }
}

static TZDebugExportResult *DKReserveJob(NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *cache = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject] ?: NSTemporaryDirectory();
    NSString *appDir = [[cache stringByAppendingPathComponent:@"tz"] stringByAppendingPathComponent:DKSafeFileName(NSBundle.mainBundle.bundleIdentifier)];
    appDir = appDir.stringByStandardizingPath;
    NSString *key = [@"DYDebugKit-" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *root = [appDir stringByAppendingPathComponent:key];
    NSString *zip = [root stringByAppendingPathExtension:@"zip"];
    NSError *failure = nil;
    @synchronized (DKLeases()) {
        if (![appDir isAbsolutePath] || ![root.stringByDeletingLastPathComponent isEqual:appDir] ||
            ![fm createDirectoryAtPath:appDir withIntermediateDirectories:YES attributes:nil error:&failure] ||
            [fm fileExistsAtPath:zip] ||
            ![fm createDirectoryAtPath:root withIntermediateDirectories:NO attributes:nil error:&failure]) {
            if (error) *error = DKMakeExportError(2, @"无法创建本地目录，请检查可用空间。", failure);
            return nil;
        }
        TZDebugExportResult *job = [TZDebugExportResult new];
        job.workingDirectoryURL = [NSURL fileURLWithPath:root isDirectory:YES];
        job.zipURL = [NSURL fileURLWithPath:zip];
        [DKLeases() addObject:job];
        DKPruneInactive(appDir);
        return job;
    }
}

static BOOL DKWritePackage(TZDebugExportResult *job, TZDebugExportContext *context, TZDebugExportMode mode,
                           DYExportProgress progress, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *rootDir = job.workingDirectoryURL.path;
    NSString *zipPath = job.zipURL.path;
    DKExportSink *sink = [[DKExportSink alloc] initWithRootDir:rootDir];
    if (mode != TZDebugExportModeAllClasses && context.screenshotRequested) {
        job.includesScreenshot = DKWriteData(sink, @"ui/screenshot.png", context.screenshotPNG.length ? context.screenshotPNG : nil, NO);
    }
    DKWriteString(sink, @"README.txt", DKReadme(context, mode, job.includesScreenshot), mode == TZDebugExportModeAudio);
    if (mode != TZDebugExportModeAllClasses) {
        NSDictionary<NSString *, NSString *> *probes = context.probes;
        if (probes.count == 0 && context.probeText.length) {
            probes = @{@"tabbar": context.probeText};
        }
        if (probes.count == 0) {
            DKWriteString(sink, @"probe/README.txt", @"本次没有可用的探针输出。\n", NO);
        } else {
            for (NSString *name in probes) {
                NSString *safeProbeName = DKSafeFileName([name description]);
                NSString *path = [NSString stringWithFormat:@"probe/%@.txt", safeProbeName];
                DKWriteString(sink, path, probes[name], NO);
            }
        }
    }

    if (mode == TZDebugExportModeAudio) {
        DKWriteAudioFiles(sink, context.audioCapture, progress);
    } else if (mode == TZDebugExportModeAllClasses) {
        NSUInteger before = sink.files.count;
        DKWriteAllClasses(sink, progress);
        if (sink.files.count == before) sink.criticalFailed = YES;
    } else {
        DKWritePageFiles(sink, context, progress);
    }

    NSDictionary *manifest = @{
        @"schemaVersion": mode == TZDebugExportModeAudio ? @"tz.audio-probe.v2" : @"tz.debug.v2",
        @"mode": DKModeName(mode),
        @"tzVersion": DK_VERSION,
        @"device": context.metadata ?: @{},
        @"screenshot": job.includesScreenshot ? @"included" :
            ((mode != TZDebugExportModeAllClasses && context.screenshotRequested) ? @"unavailable" : @"off"),
        @"declaredState": context.audioCapture.declaredState ?: @"not-applicable",
        @"actualState": context.audioCapture.actualState ?: @"not-applicable",
        @"sampling": mode == TZDebugExportModeAudio ? @{
            @"totalSeconds": @(TZAudioProbeTotalSeconds),
            @"warmupSeconds": @(TZAudioProbeWarmupSeconds),
            @"recordSeconds": @(TZAudioProbeRecordSeconds),
            @"snapshotsAtSeconds": @[ @0, @2.5, @5 ],
        } : @{},
        @"integrity": @{
            @"complete": @(!sink.criticalFailed && sink.droppedFiles == 0 && !sink.errors.count),
            @"status": sink.criticalFailed ? @"critical-failure"
                     : (sink.droppedFiles ? @"truncated"
                     : (sink.errors.count ? @"complete-with-recoverable-errors" : @"complete")),
            @"fileCount": @(sink.files.count),
            @"fileLimit": @(kDKMaxExportFiles),
            @"truncated": @(sink.droppedFiles > 0),
            @"droppedFiles": @(sink.droppedFiles),
            @"errorCount": @(sink.errors.count),
            @"errors": [sink.errors copy],
        },
    };
    DKWriteJSON(sink, @"manifest.json", manifest, YES);

    if (sink.criticalFailed) {
        if (error) *error = [NSError errorWithDomain:DKExportErrorDomain code:3 userInfo:@{
            NSLocalizedDescriptionKey: @"关键内容缺失，未生成 ZIP。请检查存储空间或重新选择范围。",
            TZDebugExportWorkingDirectoryKey: rootDir,
        }];
        return NO;
    }

    if (progress) progress(DYPackaging, 0, 0);
    NSError *zipError = nil;
    BOOL zipped = sink.files.count > 0 && [TZZipWriter createZipAtPath:zipPath rootDir:rootDir
        files:sink.files progress:^(CGFloat fraction) {
            if (progress && isfinite(fraction) && fraction >= 0 && fraction <= 1)
                progress(DYPackaging, (NSUInteger)(fraction * 1000), 1000);
        } error:&zipError];
    if (progress) progress(DYVerifying, 0, 0);
    NSError *attributeError = nil;
    NSDictionary *attributes = zipped ? [fm attributesOfItemAtPath:zipPath error:&attributeError] : nil;
    NSNumber *zipSize = attributes[NSFileSize];
    if (!zipped || zipError || attributeError || zipSize.unsignedLongLongValue <= 22) {
        NSError *underlying = zipError ?: attributeError;
        NSString *message = @"ZIP 打包失败，请检查剩余空间后重试。";
        [fm removeItemAtPath:zipPath error:nil];
        // 工作目录留着：它是唯一能解释这次失败的现场。
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:@{
            NSLocalizedDescriptionKey: message,
            TZDebugExportWorkingDirectoryKey: rootDir,
        }];
        if (underlying) info[NSUnderlyingErrorKey] = underlying;
        if (error) *error = [NSError errorWithDomain:DKExportErrorDomain code:4 userInfo:info];
        return NO;
    }
    job.fileCount = sink.files.count;
    job.byteCount = zipSize.unsignedLongLongValue;
    job.warningCount = sink.droppedFiles + sink.errors.count;
    return YES;
}

TZDebugExportResult *TZDebugCreateExport(TZDebugExportContext *context, TZDebugExportMode mode,
                                         DYExportProgress progress, NSError **error) {
    if (!context || mode > TZDebugExportModeAllClasses ||
        (mode == TZDebugExportModeAudio && !context.audioCapture) ||
        (mode == TZDebugExportModePage && !context.viewTreeJSON.count)) {
        if (error) *error = DKMakeExportError(1, @"导出上下文不完整，请重新选择页面。", nil);
        return nil;
    }
    @try {
        TZRefreshValidClassSet();
        TZDebugExportResult *job = DKReserveJob(error);
        if (!job || !DKWritePackage(job, context, mode, progress, error)) return nil;
        return job;
    } @catch (__unused NSException *exception) {
        if (error) *error = DKMakeExportError(5, @"整理诊断数据时发生异常，未分享任何文件。", nil);
        return nil;
    }
}

void TZDebugCleanupExport(TZDebugExportResult *result) {
    if (!result) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (result.workingDirectoryURL.isFileURL) [fm removeItemAtURL:result.workingDirectoryURL error:nil];
    if (result.zipURL.isFileURL) [fm removeItemAtURL:result.zipURL error:nil];
}
