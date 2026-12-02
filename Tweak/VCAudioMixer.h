//
//  VCAudioMixer.h
//  WeChatVCam
//
//  把素材音轨转换成目标 PCM，替代麦克风内容。
//  微信专用入口与 AVCapture 入口各自持有解码器；微信入口按视频媒体时钟对齐。

#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMedia/CoreMedia.h>

NS_ASSUME_NONNULL_BEGIN

@interface VCAudioMixer : NSObject

+ (instancetype)sharedMixer;

/// 返回视频原声或静音的替换 CMSampleBuffer；不支持的格式返回 NULL，调用方丢弃。
/// 返回对象由调用方 CFRelease。
+ (CMSampleBufferRef _Nullable)newMixedAudioForReference:(CMSampleBufferRef)micBuffer CF_RETURNS_RETAINED;

+ (void)invalidate;
/// 微信开始通话时后台预读音轨，首个麦克风回调即可取到素材声音。
+ (void)prewarmForCall;
+ (BOOL)mixIntoAudioBufferList:(AudioBufferList *)buffers
                       format:(const AudioStreamBasicDescription *)format
                       frames:(UInt32)frames;

@end

NS_ASSUME_NONNULL_END
