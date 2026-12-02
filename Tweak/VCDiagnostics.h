//
//  VCDiagnostics.h
//  WeChatVCam
//
//  进程累计诊断；标量计数是近似值（getter/setter 安全，但 ++ 非原子），
//  避免诊断本身拖慢通话。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface VCDiagnostics : NSObject

+ (instancetype)sharedDiagnostics;

/// 视频回调次数 / 成功替换次数 / 取帧失败次数
@property (atomic, assign) uint64_t videoCallbackCount;
@property (atomic, assign) uint64_t videoReplaceCount;
@property (atomic, assign) uint64_t videoFrameMissCount;
/// 音频回调次数 / 成功混音次数
@property (atomic, assign) uint64_t audioCallbackCount;
@property (atomic, assign) uint64_t audioMixCount;
@property (atomic, assign) uint64_t audioUnitRenderCount;
@property (atomic, assign) uint64_t audioUnitMixCount;
@property (atomic, assign) uint64_t audioUnitCallCount;
@property (atomic, assign) uint64_t audioSubmittedSamples;
@property (atomic, assign) CFTimeInterval audioFirstSubmitUptime;
@property (atomic, assign) CFTimeInterval firstVideoReplaceUptime;
@property (atomic, assign) CFTimeInterval firstAudioMixUptime;
@property (atomic, assign) uint64_t audioVOIPSubmitCount;
@property (atomic, assign) uint64_t audioVOIPCSSubmitCount;
@property (atomic, assign) uint64_t audioConferenceSubmitCount;
@property (atomic, assign) uint64_t audioBypassInvalidCount;
@property (atomic, assign) uint64_t audioBypassSettingsCount;
@property (atomic, assign) uint64_t audioOriginalNonzeroCount;
@property (atomic, assign) uint64_t audioClockSeekCount;
@property (atomic, assign) double audioLastClockSeekSeconds;
@property (atomic, assign) double audioLastClockDriftSeconds;
@property (atomic, assign) uint32_t audioMinSamples;
@property (atomic, assign) uint32_t audioMaxSamples;
@property (atomic, copy, nullable) NSString *audioDataSourceClass;
@property (atomic, copy, nullable) NSString *audioFirstDataSourceClass;
@property (atomic, copy, nullable) NSString *decodedAudioFormat;
@property (atomic, assign) uint64_t localMirrorAdjustCount;
@property (atomic, assign) uint64_t localRendererProbeCount;
@property (atomic, copy, nullable) NSString *localRendererClass;
@property (atomic, assign) NSInteger sourceAudioTrackCount;
@property (atomic, assign) double sourceAssetDurationSeconds;
@property (atomic, assign) double sourceVideoTrackDurationSeconds;
@property (atomic, assign) double sourceAudioTrackStartSeconds;
@property (atomic, assign) double sourceAudioTrackDurationSeconds;
@property (atomic, copy, nullable) NSString *audioUnitInputFormat;

/// 最近一次看到的摄像头格式
@property (atomic, assign) int32_t lastCameraWidth;
@property (atomic, assign) int32_t lastCameraHeight;
@property (atomic, assign) uint32_t lastCameraSubtype;
/// 最近一次解码出的视频帧尺寸
@property (atomic, assign) int32_t lastFrameWidth;
@property (atomic, assign) int32_t lastFrameHeight;
@property (atomic, copy, nullable) NSString *sourceVideoFormat;
@property (atomic, copy, nullable) NSString *activeReaderMode;

/// 最近一次解码器失败原因
@property (atomic, copy, nullable) NSString *lastError;
@property (atomic, copy, nullable) NSString *audioLastError;

@property (atomic, assign) uint64_t callCount;
@property (atomic, assign) BOOL callActive;
@property (atomic, assign) CFTimeInterval lastCallStartedUptime;
@property (atomic, assign) CFTimeInterval lastCallEndedUptime;
@property (atomic, copy, nullable) NSString *lastCallVideoPath;

- (void)beginCall;
- (void)endCall;
- (NSString *)report;
+ (void)recordCallCheckpoint:(NSString *)checkpoint;
/// 记录抖音设置页探测结果（VC 类名 / 标题 / table 与 dataSource 类名），
/// 落到 prefs suite 的历史列表（最多最近 8 条），诊断报告里会全部带出，
/// 供设置页入口未命中时对位类名。
+ (void)recordSettingsProbe:(NSString *)info;

@end

NS_ASSUME_NONNULL_END
