//
//  VCHookInstaller.h
//  WeChatVCam
//
//  微信的采集 delegate 类是私有的，拿不到类名，所以走参考实现的路子：
//    1. hook -[AVCaptureVideoDataOutput setSampleBufferDelegate:queue:]
//       hook -[AVCaptureAudioDataOutput setSampleBufferDelegate:queue:]
//    2. 从参数里把 delegate 对象抓出来
//    3. 对 [delegate class] 动态 MSHookMessageEx
//         -captureOutput:didOutputSampleBuffer:fromConnection:
//    4. 在这个回调里按 output 类型分流：视频换帧 / 音频混原声
//
//  注意：原 IMP 必须按"类"分开存。多个 delegate 类各有一份原实现，
//  只用一个全局变量会在第二次 hook 时被覆盖，导致 A 的实例调用到 B 的实现。
//

#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>

NS_ASSUME_NONNULL_BEGIN

@interface VCHookInstaller : NSObject

/// 给 delegate 的类安装 captureOutput:didOutputSampleBuffer:fromConnection: 钩子（幂等）
+ (void)installForDelegate:(id _Nullable)delegate;

/// 类名是否属于微信的视频/语音通话链路（VoIP / Voip / AVVideoDevice / OpenVoice / MultiTalk）
+ (BOOL)isVoIPDelegateClass:(NSString *)className;

/// 类名是否属于微信自带相机 / 扫码 / 表情相机（这类默认不拦截）
+ (BOOL)isBuiltinCameraDelegateClass:(NSString *)className;

+ (NSArray<NSString *> *)hookedClassNames;

@end

NS_ASSUME_NONNULL_END
