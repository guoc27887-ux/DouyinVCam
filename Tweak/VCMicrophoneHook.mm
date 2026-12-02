#import "VCMicrophoneHook.h"
#import "VCAudioMixer.h"
#import "VCDiagnostics.h"
#import "VCLog.h"

#import <AudioToolbox/AudioToolbox.h>
#import <dlfcn.h>

typedef OSStatus (*VCAudioUnitRenderIMP)(AudioUnit, AudioUnitRenderActionFlags *,
                                        const AudioTimeStamp *, UInt32, UInt32, AudioBufferList *);
typedef void (*VCMSHookFunctionIMP)(void *, void *, void **);
static VCAudioUnitRenderIMP gOriginalAudioUnitRender = NULL;

static OSStatus VCAudioUnitRender(AudioUnit unit, AudioUnitRenderActionFlags *flags,
                                  const AudioTimeStamp *timeStamp, UInt32 bus,
                                  UInt32 frames, AudioBufferList *buffers) {
    if (!gOriginalAudioUnitRender) return kAudio_ParamError;
    OSStatus status = gOriginalAudioUnitRender(unit, flags, timeStamp, bus, frames, buffers);
    [VCDiagnostics sharedDiagnostics].audioUnitCallCount++;
    if (status != noErr || bus != 1 || !buffers || !frames) return status;

    // RemoteIO / VoiceProcessingIO 的输入总线是 1；其他 AudioUnit 保持原样。
    AudioComponent component = AudioComponentInstanceGetComponent(unit);
    AudioComponentDescription description = {};
    if (!component || AudioComponentGetDescription(component, &description) != noErr ||
        description.componentType != kAudioUnitType_Output ||
        (description.componentSubType != kAudioUnitSubType_RemoteIO &&
         description.componentSubType != kAudioUnitSubType_VoiceProcessingIO)) return status;

    VCDiagnostics *diagnostics = [VCDiagnostics sharedDiagnostics];
    diagnostics.audioUnitRenderCount++;
    AudioStreamBasicDescription format = {};
    UInt32 size = sizeof(format);
    if (AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat,
                             kAudioUnitScope_Output, bus, &format, &size) != noErr ||
        size != sizeof(format)) return status;
    if (!diagnostics.audioUnitInputFormat) {
        diagnostics.audioUnitInputFormat =
            [NSString stringWithFormat:@"rate=%.0f ch=%u bits=%u flags=0x%x buffers=%u",
             format.mSampleRate, (unsigned)format.mChannelsPerFrame,
             (unsigned)format.mBitsPerChannel, (unsigned)format.mFormatFlags,
             (unsigned)buffers->mNumberBuffers];
    }
    if ([VCAudioMixer mixIntoAudioBufferList:buffers format:&format frames:frames]) {
        diagnostics.audioUnitMixCount++;
    }
    return status;
}

@implementation VCMicrophoneHook
+ (void)install {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *target = dlsym(RTLD_DEFAULT, "AudioUnitRender");
        VCMSHookFunctionIMP hook = (VCMSHookFunctionIMP)dlsym(RTLD_DEFAULT, "MSHookFunction");
        if (!target || !hook) {
            VCLogAlways(@"AudioUnitRender hook 不可用");
            return;
        }
        hook(target, (void *)&VCAudioUnitRender, (void **)&gOriginalAudioUnitRender);
        VCLogAlways(@"AudioUnitRender 麦克风入口 %@",
                    gOriginalAudioUnitRender ? @"已安装" : @"安装失败");
    });
}
@end
