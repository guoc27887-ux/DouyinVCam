//
//  VCFrameProvider.h
//  WeChatVCam
//
//  核心：把本地视频解码成与"真实摄像头 CMSampleBuffer"同尺寸/同像素格式/同时间轴的一帧。
//
//  参考实现（VCAM.dylib / 小微助手）的做法：
//    1. AVAssetReader 解码本地视频
//    2. 按 src 的像素格式（420f / 420v / BGRA）挑一路输出
//    3. 用 src 的 PTS / Duration / DTS 重建 CMSampleBuffer，保证时间轴连续
//    4. 把 src 上的 attachment 抄过去（方向/镜像等标志位）
//  本实现额外用 AVMutableVideoComposition 把 renderSize 设成摄像头尺寸，
//  让 AVFoundation 直接渲染出目标分辨率与方向的帧，省掉自己缩放/旋转。
//

#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VCFrameProvider : NSObject

+ (instancetype)sharedProvider;

/// 根据播放时间选取素材帧，保留真实摄像头的输出时间戳。
/// 返回的对象由调用方 CFRelease。
/// @param src 真实摄像头 CMSampleBuffer；为 NULL 时用最近记录的摄像头参数
+ (CMSampleBufferRef _Nullable)newFrameForReference:(CMSampleBufferRef _Nullable)src CF_RETURNS_RETAINED;
+ (CMSampleBufferRef _Nullable)newFrameForReference:(CMSampleBufferRef _Nullable)src
                                       connection:(AVCaptureConnection * _Nullable)connection CF_RETURNS_RETAINED;

/// 配置/视频路径变化时调用，销毁解码器
+ (void)invalidate;

/// 虚拟摄像头当前是否可用（开关打开 + 视频文件存在）
+ (BOOL)isReady;

@end

NS_ASSUME_NONNULL_END
