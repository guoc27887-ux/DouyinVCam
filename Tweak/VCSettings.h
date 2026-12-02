//
//  VCSettings.h
//  WeChatVCam
//
//  配置读写。使用 NSUserDefaults suite，跨进程（设置面板 ↔ 微信进程）共享，
//  不同沙盒间的共享仍依赖越狱环境的偏好域访问能力，不能等同于 App Group。
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// 配置变化通知（解码器会重建）
extern NSString * const VCSettingsChangedNotification;

/// 画面适配方式
typedef NS_ENUM(NSInteger, VCScaleMode) {
    VCScaleModeFill    = 0,   // 填满（裁切）
    VCScaleModeFit     = 1,   // 完整显示（留黑边）
    VCScaleModeStretch = 2,   // 拉伸
};

@interface VCSettings : NSObject

+ (instancetype)sharedSettings;

/// 总开关。关闭时所有 hook 原样透传。
@property (nonatomic, assign) BOOL enabled;
/// 是否用视频原声替代麦克风
@property (nonatomic, assign) BOOL originalAudio;
/// 视频原声音量 0.0 ~ 1.0
@property (nonatomic, assign) CGFloat originalAudioVolume;
/// 前摄镜像（微信前摄预览通常是镜像的）
@property (nonatomic, assign) BOOL mirrorFrontCamera;
/// 额外旋转角度，0 / 90 / 180 / 270
@property (nonatomic, assign) NSInteger extraRotation;
/// 画面适配方式
@property (nonatomic, assign) VCScaleMode scaleMode;
/// 是否只对视频通话相关的 delegate 生效（按类名白名单）
@property (nonatomic, assign) BOOL voipOnly;
/// 是否也替换扫码 / 微信自带相机
@property (nonatomic, assign) BOOL replaceBuiltinCamera;
/// 悬浮按钮是否显示
@property (nonatomic, assign) BOOL floatingButtonVisible;
/// 详细日志
@property (nonatomic, assign) BOOL verboseLog;

/// 通知配置发生变化（会重建解码器 / 刷新界面）
- (void)synchronize;
- (void)postChanged;

@end

NS_ASSUME_NONNULL_END
