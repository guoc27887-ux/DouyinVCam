//
//  VCVideoStore.h
//  WeChatVCam
//
//  视频文件存放。放在当前 App 沙盒的 Documents/VCam/ 下，
//  因此在微信进程里选片最稳（参考插件也是这么做的）。
//  另外支持一个"暂存目录"，让设置面板里选的片子在微信下次启动时被导入。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VCVideoStore : NSObject

/// 当前进程容器里的视频路径（Documents/VCam/video.mov）
+ (NSString *)videoPath;
+ (BOOL)hasVideo;
+ (unsigned long long)videoSize;

/// 从任意 URL 导入（相册选片后调用）。会复制到 videoPath。
+ (BOOL)importFromURL:(NSURL *)url error:(NSError **)error;

/// 删除本地视频
+ (void)removeVideo;

/// 设置面板进程用的暂存路径（/var/mobile/Library/Preferences/VCam/video.mov）
+ (NSString *)stagingPath;
+ (BOOL)stageFromURL:(NSURL *)url error:(NSError **)error;
/// 如果当前进程没有视频而暂存目录有，则导入
+ (void)importStagedVideoIfNeeded;

@end

NS_ASSUME_NONNULL_END
