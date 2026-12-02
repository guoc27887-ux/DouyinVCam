//
//  DouyinVCam.xm
//  DouyinVCam
//
// 抖音 App 进程内虚拟视频：替换采集 delegate 的视频帧。
// 本文件只保留与宿主 App 无关的通用入口：
//   - AVCaptureVideoDataOutput / AVCaptureAudioDataOutput 的
//     setSampleBufferDelegate:queue: → 交给 VCHookInstaller 动态挂钩 delegate 类
//   - AVCaptureSession 起停时复位解码器 / 预热音轨
//   - UINavigationBar 初始化时装三指双击手势（悬浮按钮）
//   - UIViewController viewDidAppear 时由 VCSettingsEntry 侦测抖音
//     「设置」主页：0.0.5 起先试原生数据层注入（VCSettingsNativeEntry
//     往 AWESettingsViewModel.sectionDataArray 里加一节，学 DY778），
//     没成功才往 tableHeaderView 叠插件入口卡片兜底，同一页面只有一个入口
//     （悬浮按钮 / 三指双击 / 系统设置页入口保持不变）
//
// 微信版（WeChatVCam）里针对微信私有类的麦克风 PCM 替换
//（AUAudioDevice / VOIPMgr / VOIPCSMgr / MMConfSDKAudioMgr 的 AudioDevPutData:）
// 与本地预览镜像修正（XImageViewRenderer / VoIPMPFlutterTextureManager）
// 在抖音里没有对应类，已整体摘除。抖音版 v1 只换画面；
// AVCapture 音频 delegate 路径的原声混音（VCAudioMixer）保留，
// 能否覆盖抖音私信视频通话的音频链路需真机验证（抖音走字节自研 RTC）。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>

#import "VCSettings.h"
#import "VCVideoStore.h"
#import "VCFrameProvider.h"
#import "VCAudioMixer.h"
#import "VCHookInstaller.h"
#import "VCFloatingButton.h"
#import "VCSettingsEntry.h"
#import "VCPicker.h"
#import "VCLog.h"
#import "VCDiagnostics.h"

#pragma mark - 辅助

// Use the same scope as frame replacement. An unrelated scanner session must
// not tear down a running call's media state.
static BOOL VCamManagesCaptureSession(AVCaptureSession *session) {
    VCSettings *settings = [VCSettings sharedSettings];
    if (!settings.enabled || ![VCVideoStore hasVideo]) return NO;
    for (AVCaptureOutput *output in session.outputs) {
        if (![output isKindOfClass:[AVCaptureVideoDataOutput class]]) continue;
        id delegate = ((AVCaptureVideoDataOutput *)output).sampleBufferDelegate;
        if (!delegate) continue;
        NSString *name = NSStringFromClass([delegate class]);
        if (settings.voipOnly && ![VCHookInstaller isVoIPDelegateClass:name]) continue;
        if (!settings.replaceBuiltinCamera && [VCHookInstaller isBuiltinCameraDelegateClass:name]) continue;
        return YES;
    }
    return NO;
}
static char gManagedSessionKey;

#pragma mark - Hooks

%group VCamHooks

// ① 视频采集：拿到 delegate 类并挂上回调
%hook AVCaptureVideoDataOutput
- (void)setSampleBufferDelegate:(id)delegate queue:(dispatch_queue_t)queue {
    if (delegate && queue) {
        [VCHookInstaller installForDelegate:delegate];
    }
    %orig;
}
%end

// ③ 音频采集：同一个 selector，同样是把 delegate 类挂上回调
%hook AVCaptureAudioDataOutput
- (void)setSampleBufferDelegate:(id)delegate queue:(dispatch_queue_t)queue {
    if (delegate && queue) {
        [VCHookInstaller installForDelegate:delegate];
    }
    %orig;
}
%end

// 开关相机时把解码器复位，视频从头播
%hook AVCaptureSession
- (void)startRunning {
    if (!self.running && VCamManagesCaptureSession(self)) {
        objc_setAssociatedObject(self, &gManagedSessionKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [[VCDiagnostics sharedDiagnostics] beginCall];
        [VCFrameProvider invalidate];
        [VCAudioMixer invalidate];
        [VCAudioMixer prewarmForCall];
    }
    %orig;
}
- (void)stopRunning {
    BOOL managed = [objc_getAssociatedObject(self, &gManagedSessionKey) boolValue];
    %orig;
    if (managed) {
        objc_setAssociatedObject(self, &gManagedSessionKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [[VCDiagnostics sharedDiagnostics] endCall];
        [VCFrameProvider invalidate];
        [VCAudioMixer invalidate];
    }
}
%end

// 三指双击：界面一起来就把手势装上（参考实现是 hook UINavigationBar）
%hook UINavigationBar
- (instancetype)initWithFrame:(CGRect)frame {
    id result = %orig;
    [VCFloatingButton installGestureIfNeeded];
    return result;
}
%end

// 设置页入口：VCSettingsEntry 内部先按类名（含 "Setting"）廉价预筛，
// 再节流做标题/表格校验，非设置页几乎零开销。
%hook UIViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [VCSettingsEntry handleViewDidAppear:self];
}
%end

%end  // %group VCamHooks

#pragma mark - 入口

static BOOL VCIsDouyin(void) {
    NSString *bundleId = [NSBundle mainBundle].bundleIdentifier;
    if (!bundleId.length) return NO;
    return [bundleId isEqualToString:@"com.ss.iphone.ugc.Aweme"] || [bundleId hasPrefix:@"com.ss.iphone.ugc.Aweme."];
}

static void VCBootstrap(void) {
    // 只做轻量工作：导入暂存视频、装手势。真正的解码在第一次取帧时才建。
    [VCVideoStore importStagedVideoIfNeeded];
    [VCFloatingButton installGestureIfNeeded];
    VCLogAlways(@"已加载 v%d.%d.%d  视频=%@",
               0, 0, 5,
               [VCVideoStore hasVideo] ? [VCVideoStore videoPath] : @"(未选择)");
}

%ctor {
    @autoreleasepool {
        if (!VCIsDouyin()) return;

        if (!dlsym(RTLD_DEFAULT, "MSHookMessageEx")) return;
        %init(VCamHooks);

        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
            VCBootstrap();
        }];

        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
            [[VCSettings sharedSettings] synchronize];
            [VCFloatingButton refresh];
        }];
    }
}
