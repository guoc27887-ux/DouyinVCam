//
//  VCHookInstaller.mm
//  WeChatVCam
//

#import "VCHookInstaller.h"
#import "VCSettings.h"
#import "VCFrameProvider.h"
#import "VCAudioMixer.h"
#import "VCVideoStore.h"
#import "VCLog.h"
#import "VCDiagnostics.h"

#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <os/lock.h>
#import <substrate.h>

typedef void (*VCaptureOutputIMP)(id, SEL, AVCaptureOutput *, CMSampleBufferRef, AVCaptureConnection *);

static os_unfair_lock gOriginalsLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSValue *> *gOriginals = nil;
static NSMutableSet<NSString *> *gHookedNames = nil;

static Class VCMethodOwner(Class cls, SEL selector) {
    for (Class current = cls; current; current = class_getSuperclass(current)) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(current, &count);
        BOOL found = NO;
        for (unsigned int i = 0; i < count; i++) {
            if (method_getName(methods[i]) == selector) { found = YES; break; }
        }
        free(methods);
        if (found) return current;
    }
    return Nil;
}

/// 预留类名（原子），返回是否是第一次
static BOOL VCReserveClass(Class cls) {
    NSString *name = NSStringFromClass(cls);
    if (!name.length) return NO;
    os_unfair_lock_lock(&gOriginalsLock);
    if (!gOriginals) gOriginals = [NSMutableDictionary dictionary];
    if (!gHookedNames) gHookedNames = [NSMutableSet set];
    BOOL isNew = ![gHookedNames containsObject:name];
    if (isNew) [gHookedNames addObject:name];
    os_unfair_lock_unlock(&gOriginalsLock);
    return isNew;
}

static void VCStoreOriginal(Class cls, IMP original) {
    NSString *name = NSStringFromClass(cls);
    if (!name.length || !original) return;
    os_unfair_lock_lock(&gOriginalsLock);
    if (!gOriginals) gOriginals = [NSMutableDictionary dictionary];
    gOriginals[name] = [NSValue valueWithPointer:(const void *)original];
    os_unfair_lock_unlock(&gOriginalsLock);
}

/// 从对象自身往上找最近的、被我们 hook 过的类对应的原 IMP。
/// 表里没有时退一步去父类取实现——绝不能因为查不到就直接 return，
/// 那会把采集回调整个吞掉，表现就是相机完全没画面（黑屏）。
static IMP VCOriginalForObject(id object, SEL sel) {
    Class cls = object_getClass(object);
    IMP imp = NULL;
    Class hooked = nil;
    os_unfair_lock_lock(&gOriginalsLock);
    Class walk = cls;
    while (walk) {
        NSString *name = NSStringFromClass(walk);
        NSValue *v = name ? gOriginals[name] : nil;
        if (v) { imp = (IMP)v.pointerValue; hooked = walk; break; }
        walk = class_getSuperclass(walk);
    }
    os_unfair_lock_unlock(&gOriginalsLock);

    if (!imp && hooked) {
        Class super = class_getSuperclass(hooked);
        Method m = super ? class_getInstanceMethod(super, sel) : NULL;
        if (m) imp = method_getImplementation(m);
    }
    return imp;
}

#pragma mark - 替换回调

static void VCamCaptureOutput(id self,
                              SEL _cmd,
                              AVCaptureOutput *output,
                              CMSampleBufferRef sampleBuffer,
                              AVCaptureConnection *connection) {
    IMP original = VCOriginalForObject(self, _cmd);
    if (!original) {
        // 实在拿不到原实现，也只能什么都不做（调用方自己会超时/回退）
        VCLog(@"找不到原 IMP，丢弃一帧 %@", NSStringFromClass(object_getClass(self)));
        return;
    }

    VCSettings *settings = [VCSettings sharedSettings];
    NSString *className = NSStringFromClass([self class]);

    if (!settings.enabled || !sampleBuffer || ![VCVideoStore hasVideo]) {
        ((VCaptureOutputIMP)original)(self, _cmd, output, sampleBuffer, connection);
        return;
    }

    if ([output isKindOfClass:[AVCaptureVideoDataOutput class]]) {
        if ((settings.voipOnly && ![VCHookInstaller isVoIPDelegateClass:className]) ||
            (!settings.replaceBuiltinCamera &&
             [VCHookInstaller isBuiltinCameraDelegateClass:className])) {
            ((VCaptureOutputIMP)original)(self, _cmd, output, sampleBuffer, connection);
            return;
        }
        CMSampleBufferRef fake = [VCFrameProvider newFrameForReference:sampleBuffer
                                                           connection:connection];
        ((VCaptureOutputIMP)original)(self, _cmd, output, fake ?: sampleBuffer, connection);
        if (fake) CFRelease(fake);
        return;
    }

    if ([output isKindOfClass:[AVCaptureAudioDataOutput class]]) {
        [VCDiagnostics sharedDiagnostics].audioCallbackCount++;
        CMSampleBufferRef mixed = [VCAudioMixer newMixedAudioForReference:sampleBuffer];
        if (mixed) [VCDiagnostics sharedDiagnostics].audioMixCount++;
        if (settings.originalAudio && !mixed) {
            [VCDiagnostics sharedDiagnostics].audioLastError = @"音频替换格式不支持，已丢弃麦克风块";
            return;
        }
        ((VCaptureOutputIMP)original)(self, _cmd, output, mixed ?: sampleBuffer, connection);
        if (mixed) CFRelease(mixed);
        return;
    }

    ((VCaptureOutputIMP)original)(self, _cmd, output, sampleBuffer, connection);
}

#pragma mark -

/// 巨魔注入等没有 Substrate 的环境：弱链接下 MSHookMessageEx 会是 NULL，
/// 这里先判空，插件静默不生效，但 App 不会崩。
static BOOL VCHookingAvailable(void) {
    static BOOL available = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        available = (dlsym(RTLD_DEFAULT, "MSHookMessageEx") != NULL);
        if (!available) VCLogAlways(@"当前环境没有 CydiaSubstrate/MSHookMessageEx，虚拟视频不会生效");
    });
    return available;
}

@implementation VCHookInstaller

+ (NSArray<NSString *> *)voipKeywords {
    return @[ @"VoIP", @"Voip", @"AVVideoDevice", @"OpenVoice", @"MultiTalk" ];
}

+ (NSArray<NSString *> *)builtinCameraKeywords {
    return @[ @"CameraScan", @"CameraScanner", @"NewQRCode", @"QRCodeScanner", @"ScanQRCode",
              @"MMSightCamera", @"SightCamera", @"WCCamera", @"ShortVideoToolbar", @"EmoticonCamera" ];
}

+ (BOOL)className:(NSString *)name containsAny:(NSArray<NSString *> *)keywords {
    if (!name.length) return NO;
    for (NSString *k in keywords) {
        if ([name containsString:k]) return YES;
    }
    return NO;
}

+ (BOOL)isVoIPDelegateClass:(NSString *)className {
    return [self className:className containsAny:[self voipKeywords]];
}

+ (BOOL)isBuiltinCameraDelegateClass:(NSString *)className {
    return [self className:className containsAny:[self builtinCameraKeywords]];
}

+ (NSArray<NSString *> *)hookedClassNames {
    os_unfair_lock_lock(&gOriginalsLock);
    NSArray *all = gHookedNames.allObjects ?: @[];
    os_unfair_lock_unlock(&gOriginalsLock);
    return all;
}

+ (void)installForDelegate:(id)delegate {
    if (!delegate) return;
    if (!VCHookingAvailable()) return;

    Class cls = [delegate class];
    if (!cls) return;
    SEL sel = @selector(captureOutput:didOutputSampleBuffer:fromConnection:);
    // 同一个实现可能被多个子类继承；只 hook 方法的声明类，防止原 IMP 指回本 hook。
    cls = VCMethodOwner(cls, sel);
    if (!cls) return;
    NSString *name = NSStringFromClass(cls);
    if (!name.length) return;
    Method m = class_getInstanceMethod(cls, sel);
    IMP existing = m ? method_getImplementation(m) : NULL;
    if (!existing) {
        // 类（含父类）根本没实现这个方法 → 千万别装，装了就会吞掉回调
        VCLogAlways(@"%@ 没有实现 %@，跳过", name, NSStringFromSelector(sel));
        return;
    }

    // 安装一次，是否替换在每次回调时判断；菜单里切换开关立即生效。
    if (!VCReserveClass(cls)) return;

    IMP previous = NULL;
    MSHookMessageEx(cls, sel, (IMP)&VCamCaptureOutput, &previous);
    VCStoreOriginal(cls, previous ?: existing);

    VCLogAlways(@"已挂钩采集 delegate: %@ (voip=%d, builtin=%d)",
                name, [self isVoIPDelegateClass:name], [self isBuiltinCameraDelegateClass:name]);
}

@end
