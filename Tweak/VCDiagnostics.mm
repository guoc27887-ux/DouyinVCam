//
//  VCDiagnostics.mm
//  WeChatVCam
//

#import "VCDiagnostics.h"
#import "VCSettings.h"
#import "VCVideoStore.h"
#import "VCHookInstaller.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

static void VCCollectVideoViews(UIView *view, NSMutableArray<NSString *> *lines,
                                NSUInteger *visited, NSUInteger depth) {
    if (!view || *visited >= 700 || depth > 20 || lines.count >= 25) return;
    (*visited)++;
    NSString *viewClass = NSStringFromClass([view class]);
    NSString *layerClass = NSStringFromClass([view.layer class]);
    NSString *name = [NSString stringWithFormat:@"%@ %@", viewClass, layerClass].lowercaseString;
    NSArray<NSString *> *keywords = @[@"video", @"camera", @"capture", @"metal",
                                      @"opengl", @"samplebuffer", @"rtc", @"voip", @"player"];
    BOOL candidate = NO;
    for (NSString *key in keywords) {
        if ([name containsString:key]) { candidate = YES; break; }
    }
    if (candidate && !view.hidden && view.alpha > 0.01 &&
        view.bounds.size.width > 40 && view.bounds.size.height > 40) {
        [lines addObject:[NSString stringWithFormat:@"%@ / %@ %.0fx%.0f depth=%lu",
            viewClass, layerClass, view.bounds.size.width, view.bounds.size.height,
            (unsigned long)depth]];
    }
    for (UIView *child in view.subviews) VCCollectVideoViews(child, lines, visited, depth + 1);
}

@implementation VCDiagnostics

+ (void)recordCallCheckpoint:(NSString *)checkpoint {
    if (!checkpoint.length) return;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.vcam.call.checkpoint", DISPATCH_QUEUE_SERIAL); });
    NSString *entry = [NSString stringWithFormat:@"%@ %@", [NSDate date], checkpoint];
    dispatch_async(queue, ^{
        NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.sahil.douyinvcam"];
        [defaults setObject:entry forKey:@"lastCallCheckpoint"];
        [defaults synchronize];
    });
}

+ (void)recordSettingsProbe:(NSString *)info {
    if (!info.length) return;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.vcam.settings.probe", DISPATCH_QUEUE_SERIAL); });
    NSString *entry = [NSString stringWithFormat:@"%@ %@", [NSDate date], info];
    dispatch_async(queue, ^{
        NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.sahil.douyinvcam"];
        // 兼容旧键：最后一条
        [defaults setObject:entry forKey:@"settingsPageProbe"];
        // 历史列表：最多保留最近 8 条（旧在前、新在后）
        NSMutableArray *history = [[defaults arrayForKey:@"settingsPageProbes"] mutableCopy];
        if (!history) history = [NSMutableArray array];
        [history addObject:entry];
        while (history.count > 8) [history removeObjectAtIndex:0];
        [defaults setObject:history forKey:@"settingsPageProbes"];
        [defaults synchronize];
    });
}

+ (instancetype)sharedDiagnostics {
    static VCDiagnostics *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[VCDiagnostics alloc] init]; });
    return shared;
}

static NSString *VCFourCC(uint32_t v) {
    if (v == 0) return @"----";
    char c[5] = { (char)((v >> 24) & 0xff), (char)((v >> 16) & 0xff),
                  (char)((v >> 8) & 0xff),  (char)(v & 0xff), 0 };
    for (int i = 0; i < 4; i++) {
        if (c[i] < 32 || c[i] > 126) c[i] = '?';
    }
    return [NSString stringWithFormat:@"%s", c];
}

- (void)beginCall {
    self.callCount++;
    self.callActive = YES;
    self.lastCallStartedUptime = CACurrentMediaTime();
    self.lastCallEndedUptime = 0;
    self.lastCallVideoPath = [VCVideoStore videoPath];
    self.audioFirstSubmitUptime = 0;
    self.firstVideoReplaceUptime = 0;
    self.firstAudioMixUptime = 0;
    self.audioSubmittedSamples = 0;
    self.audioClockSeekCount = 0;
    self.audioLastClockSeekSeconds = 0;
    self.audioLastClockDriftSeconds = 0;
}

- (void)endCall {
    self.callActive = NO;
    self.lastCallEndedUptime = CACurrentMediaTime();
}

- (NSString *)report {
    NSMutableString *s = [NSMutableString string];
    [s appendFormat:@"DouyinVCam 0.0.4 诊断（本次抖音进程累计）\n"];
    [s appendFormat:@"进程: %@\n", [NSBundle mainBundle].bundleIdentifier ?: @"?"];
    [s appendFormat:@"开关: enabled=%d mirror=%d rot=%ld scale=%ld voipOnly=%d replaceBuiltin=%d\n",
        [VCSettings sharedSettings].enabled,
        [VCSettings sharedSettings].mirrorFrontCamera,
        (long)[VCSettings sharedSettings].extraRotation,
        (long)[VCSettings sharedSettings].scaleMode,
        [VCSettings sharedSettings].voipOnly,
        [VCSettings sharedSettings].replaceBuiltinCamera];
    [s appendFormat:@"视频: %@\n", [VCVideoStore hasVideo] ? [VCVideoStore videoPath] : @"(未选择)"];
    [s appendFormat:@"最近通话: 序号=%llu 状态=%@ 素材=%@\n",
        self.callCount, self.callActive ? @"进行中" : @"已结束",
        self.lastCallVideoPath ?: @"(无)"];
    [s appendFormat:@"已挂钩 delegate: %@\n", [[VCHookInstaller hookedClassNames] componentsJoinedByString:@", "] ?: @"(无)"];
    [s appendFormat:@"摄像头: %dx%d 格式=%@\n", self.lastCameraWidth, self.lastCameraHeight,
        VCFourCC(self.lastCameraSubtype)];
    [s appendFormat:@"解码帧: %dx%d\n", self.lastFrameWidth, self.lastFrameHeight];
    if (self.sourceVideoFormat.length) [s appendFormat:@"素材轨道: %@\n", self.sourceVideoFormat];
    if (self.sourceAssetDurationSeconds > 0) {
        [s appendFormat:@"素材时长: 文件=%.2f秒 视频轨=%.2f秒 音轨起点=%.2f秒 音轨=%.2f秒\n",
            self.sourceAssetDurationSeconds, self.sourceVideoTrackDurationSeconds,
            self.sourceAudioTrackStartSeconds, self.sourceAudioTrackDurationSeconds];
    }
    [s appendFormat:@"视频回调=%llu 替换=%llu 取帧失败=%llu\n",
        self.videoCallbackCount, self.videoReplaceCount, self.videoFrameMissCount];
    [s appendFormat:@"视频音轨=%ld 原声开关=%d AVCapture音频=%llu 混音=%llu 微信音频提交=%llu PCM输入=%llu PCM混音=%llu\n",
        (long)self.sourceAudioTrackCount, [VCSettings sharedSettings].originalAudio,
        self.audioCallbackCount, self.audioMixCount,
        self.audioUnitCallCount, self.audioUnitRenderCount, self.audioUnitMixCount];
    if (self.audioUnitInputFormat.length) {
        [s appendFormat:@"微信麦克风格式: %@\n", self.audioUnitInputFormat];
    }
    if (self.decodedAudioFormat.length) [s appendFormat:@"素材解码音频: %@\n", self.decodedAudioFormat];
    [s appendFormat:@"微信音频 dataSource=首个 %@ / 当前 %@ 入口: VOIP=%llu VOIPCS=%llu Conf=%llu\n",
        self.audioFirstDataSourceClass ?: @"(未设置)",
        self.audioDataSourceClass ?: @"(未设置)", self.audioVOIPSubmitCount,
        self.audioVOIPCSSubmitCount, self.audioConferenceSubmitCount];
    [s appendFormat:@"PCM 块帧数=%u..%u 丢弃异常块=%llu 设置关闭透传=%llu 微信原方法非零返回=%llu\n",
        self.audioMinSamples, self.audioMaxSamples,
        self.audioBypassInvalidCount, self.audioBypassSettingsCount,
        self.audioOriginalNonzeroCount];
    [s appendFormat:@"音频按视频时钟重定位=%llu 最近目标=%.2f秒 之前偏差=%.2f秒\n",
        self.audioClockSeekCount, self.audioLastClockSeekSeconds,
        self.audioLastClockDriftSeconds];
    if (self.firstVideoReplaceUptime > 0 && self.audioFirstSubmitUptime > 0) {
        [s appendFormat:@"最近通话首个 PCM 相对首帧=%+.2f秒 首次视频音轨相对首帧=%+.2f秒\n",
            self.audioFirstSubmitUptime - self.firstVideoReplaceUptime,
            self.firstAudioMixUptime > 0 ? self.firstAudioMixUptime - self.firstVideoReplaceUptime : 0.0];
    }
    [s appendFormat:@"本地渲染器探测=%llu 类=%@ 镜像修正=%llu\n",
        self.localRendererProbeCount, self.localRendererClass ?: @"(未发现)", self.localMirrorAdjustCount];
    if (self.lastError.length) [s appendFormat:@"最近错误: %@\n", self.lastError];
    if (self.audioLastError.length) [s appendFormat:@"音频错误: %@\n", self.audioLastError];
    NSString *checkpoint = [[[NSUserDefaults alloc] initWithSuiteName:@"com.sahil.douyinvcam"]
                            stringForKey:@"lastCallCheckpoint"];
    if (checkpoint.length) [s appendFormat:@"上次通话阶段: %@\n", checkpoint];
    NSUserDefaults *probeDefaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.sahil.douyinvcam"];
    NSArray *probeHistory = [probeDefaults arrayForKey:@"settingsPageProbes"];
    if (probeHistory.count) {
        [s appendFormat:@"设置页探测（最近 %lu 条）:\n", (unsigned long)probeHistory.count];
        for (id item in probeHistory) {
            [s appendFormat:@"  %@\n", item];
        }
    } else {
        NSString *settingsProbe = [probeDefaults stringForKey:@"settingsPageProbe"];
        if (settingsProbe.length) [s appendFormat:@"设置页探测: %@\n", settingsProbe];
    }
    if ([NSThread isMainThread]) {
        NSMutableArray<NSString *> *views = [NSMutableArray array];
        NSUInteger visited = 0;
        for (UIWindow *window in UIApplication.sharedApplication.windows) {
            if (!window.hidden && window.windowLevel == UIWindowLevelNormal) {
                VCCollectVideoViews(window, views, &visited, 0);
            }
        }
        [s appendFormat:@"预览候选视图: %@\n",
            views.count ? [views componentsJoinedByString:@"; "] : @"(无)"];
    }
    return s;
}

@end
