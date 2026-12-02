//
//  VCVideoStore.mm
//  WeChatVCam
//

#import "VCVideoStore.h"
#import "VCLog.h"
#import <errno.h>
#import <stdio.h>

static NSString * const kVideoDirName = @"VCam";
static NSString * const kVideoFileName = @"video.mov";

@implementation VCVideoStore

+ (NSString *)containerDocuments {
    // tweak 注入在目标 App 内，NSHomeDirectory() 即该 App 的沙盒根
    NSString *home = NSHomeDirectory();
    return [home stringByAppendingPathComponent:@"Documents"];
}

+ (NSString *)videoPath {
    return [[[self containerDocuments] stringByAppendingPathComponent:kVideoDirName]
            stringByAppendingPathComponent:kVideoFileName];
}

+ (BOOL)hasVideo {
    NSString *p = [self videoPath];
    BOOL isDir = NO;
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:p isDirectory:&isDir];
    return exists && !isDir;
}

+ (unsigned long long)videoSize {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:[self videoPath] error:nil];
    return [attrs fileSize];
}

+ (BOOL)ensureDirectory:(NSString *)dir error:(NSError **)error {
    return [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                     withIntermediateDirectories:YES
                                                      attributes:nil
                                                           error:error];
}

+ (BOOL)copyFromURL:(NSURL *)url toPath:(NSString *)dst error:(NSError **)error {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *src = url.isFileURL ? url.path : nil;
    if (!src) {
        if (error) *error = [NSError errorWithDomain:@"VCam" code:-1
                                            userInfo:@{NSLocalizedDescriptionKey: @"不是本地文件 URL"}];
        return NO;
    }
    NSString *dir = [dst stringByDeletingLastPathComponent];
    if (![self ensureDirectory:dir error:error]) return NO;
    NSString *temp = [dir stringByAppendingPathComponent:
                      [NSString stringWithFormat:@".vcam-%@.tmp", NSUUID.UUID.UUIDString]];
    if (![fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:temp] error:error]) return NO;

    // 同目录重命名是原子操作；导入失败时保留旧视频，也避免解码器读到半份文件。
    if (rename(temp.fileSystemRepresentation, dst.fileSystemRepresentation) != 0) {
        int code = errno;
        [fm removeItemAtPath:temp error:nil];
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
        return NO;
    }
    return YES;
}

+ (BOOL)importFromURL:(NSURL *)url error:(NSError **)error {
    BOOL ok = [self copyFromURL:url toPath:[self videoPath] error:error];
    if (ok) VCLogAlways(@"已导入视频 -> %@", [self videoPath]);
    return ok;
}

+ (void)removeVideo {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:[self videoPath] error:nil];
    [fm removeItemAtPath:[self stagingPath] error:nil];
}

#pragma mark - Staging（设置.app 进程里选的片子）

+ (NSString *)stagingPath {
    // 这个路径不属于任何 App 沙盒，设置进程与微信进程都能访问
    return @"/var/mobile/Library/Preferences/VCam/video.mov";
}

+ (BOOL)stageFromURL:(NSURL *)url error:(NSError **)error {
    NSError *e = nil;
    if (![self ensureDirectory:[@"/var/mobile/Library/Preferences/VCam" copy] error:&e]) {
        // 权限不足时退回到自己的 Documents
        VCLog(@"暂存目录不可写(%@)，改为写入本进程容器", e.localizedDescription);
        return [self importFromURL:url error:error];
    }
    return [self copyFromURL:url toPath:[self stagingPath] error:error];
}

+ (void)importStagedVideoIfNeeded {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *staged = [self stagingPath];
    if (![fm fileExistsAtPath:staged]) return;
    if ([self hasVideo]) {
        // 已经有一份了，比较修改时间，取新的
        NSDate *a = [[fm attributesOfItemAtPath:[self videoPath] error:nil] fileModificationDate];
        NSDate *b = [[fm attributesOfItemAtPath:staged error:nil] fileModificationDate];
        if (a && b && [a compare:b] != NSOrderedAscending) return;
    }
    NSError *e = nil;
    if ([self copyFromURL:[NSURL fileURLWithPath:staged] toPath:[self videoPath] error:&e]) {
        VCLogAlways(@"已从暂存目录导入视频");
    } else {
        VCLog(@"导入暂存视频失败: %@", e.localizedDescription);
    }
}

@end
