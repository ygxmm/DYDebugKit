// macOS，从源码目录：
// mkdir -p /tmp/dydk-zip
// TMPDIR=/tmp/dydk-zip clang -fobjc-arc -fblocks -framework Foundation -framework CoreGraphics -lz TZZipWriter.m Tests/ZipWriterAPI.m -o /tmp/dydk-zip/api && /tmp/dydk-zip/api
#import "../TZZipWriter.h"
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#ifdef NDEBUG
#error Assertions must be enabled
#endif

int main(void) {
    @autoreleasepool {
        char dir[] = "/tmp/dydk-zip/API-XXXXXX";
        assert(mkdtemp(dir));
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *base = [NSString stringWithUTF8String:dir];
        NSString *root = [base stringByAppendingPathComponent:@"files/"];
        NSString *zip = [base stringByAppendingPathComponent:@"out.zip"];
        NSString *file = [root stringByAppendingPathComponent:@"输入.txt"];
        NSString *missing = [root stringByAppendingPathComponent:@"missing"];
        assert([fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL]);
        assert([@"123456789" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        NSError *error = nil;
        __block CGFloat last = 0;
        __block NSUInteger reports = 0;
        TZZipProgressBlock progress = ^(CGFloat x) {
            assert(x > last && x <= 1);
            if (x == 1) assert([fm fileExistsAtPath:zip]);
            last = x;
            reports++;
        };
        BOOL ok = [TZZipWriter createZipAtPath:zip rootDir:root files:@[file, file]
                                     progress:progress error:&error];
        // 现有写入器跳过重复项，进度不承诺抵达 1；完成依据是返回值和实际载荷。
        assert(ok && !error && reports >= 1 && last > 0 && last <= 1);
        NSData *original = [NSData dataWithContentsOfFile:zip];
        assert(original.length >= 30 + 9 + 46 + 22);
        const unsigned char *p = original.bytes;
        assert(!memcmp(p, "PK\3\4", 4) && !memcmp(p + 14, "\x26\x39\xf4\xcb", 4)); // CRC32(123456789)
        NSUInteger nameLength = p[26] + 256u * p[27];
        assert(30 + nameLength + 9 <= original.length && !memcmp(p + 30 + nameLength, "123456789", 9));
        const unsigned char *end = p + original.length - 22;
        assert(!memcmp(end, "PK\5\6", 4) && end[10] == 1 && end[11] == 0); // 重复项只写一次
        NSString *failed = [base stringByAppendingPathComponent:@"failed.zip"];
        for (NSArray *files in @[@[file, missing], @[root]]) {
            last = 0;
            error = nil;
            ok = [TZZipWriter createZipAtPath:failed rootDir:root files:files progress:progress error:&error];
            assert(!ok && error && last < 1);
            assert([original isEqualToData:[NSData dataWithContentsOfFile:zip]]);
            // 部分文件由调用者清理，不复用成功任务的路径。
            if ([fm fileExistsAtPath:failed]) assert([fm removeItemAtPath:failed error:NULL]);
            assert([fm fileExistsAtPath:file]);
        }
        assert([fm removeItemAtPath:base error:NULL]);
    }
    return 0;
}
