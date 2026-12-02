//
//  VCSettings.mm
//  WeChatVCam
//

#import "VCSettings.h"
#import "VCLog.h"

BOOL VCamVerboseLoggingEnabled = NO;

static NSString * const kSuiteName = @"com.sahil.douyinvcam";
NSString * const VCSettingsChangedNotification = @"com.sahil.douyinvcam.settingsChanged";

@implementation VCSettings {
    NSUserDefaults *_defaults;
}

+ (instancetype)sharedSettings {
    static VCSettings *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[VCSettings alloc] init]; });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        // 用 suite 而不是 standardUserDefaults：
        // standardUserDefaults 落在微信自己的容器里，设置面板（设置.app 进程）写不到。
        _defaults = [[NSUserDefaults alloc] initWithSuiteName:kSuiteName];
        if (!_defaults) _defaults = [NSUserDefaults standardUserDefaults];
        [self registerDefaults];
        // 旧版本会自动走原始帧直通，旋转/镜像设置实际上没有参与输出。
        // 第一次升级到参考插件的合成链路时清掉这些无效的校准值。
        if (![_defaults boolForKey:@"compositionReferenceMigration110"]) {
            [_defaults setBool:NO forKey:@"mirrorFrontCamera"];
            [_defaults setInteger:0 forKey:@"extraRotation"];
            [_defaults setInteger:VCScaleModeFill forKey:@"scaleMode"];
            [_defaults setBool:YES forKey:@"compositionReferenceMigration110"];
            [_defaults synchronize];
        }
        VCamVerboseLoggingEnabled = self.verboseLog;
    }
    return self;
}

- (void)registerDefaults {
    NSDictionary *d = @{
        @"enabled"            : @NO,
        @"originalAudio"      : @NO,
        @"originalAudioVolume": @0.8,
        @"mirrorFrontCamera"  : @NO,
        @"extraRotation"      : @0,
        @"scaleMode"          : @(VCScaleModeFill),
        @"replaceBuiltinCamera": @NO,
        @"voipOnly"           : @NO,
        @"floatingButton"     : @YES,
        @"verboseLog"         : @NO,
    };
    [_defaults registerDefaults:d];
}

#pragma mark - Accessors

- (BOOL)enabled { return [_defaults boolForKey:@"enabled"]; }
- (void)setEnabled:(BOOL)v { [_defaults setBool:v forKey:@"enabled"]; [self postChangedForKey:@"enabled"]; }

- (BOOL)originalAudio { return [_defaults boolForKey:@"originalAudio"]; }
- (void)setOriginalAudio:(BOOL)v { [_defaults setBool:v forKey:@"originalAudio"]; [self postChangedForKey:@"originalAudio"]; }


- (CGFloat)originalAudioVolume { return [_defaults doubleForKey:@"originalAudioVolume"]; }
- (void)setOriginalAudioVolume:(CGFloat)v { [_defaults setDouble:v forKey:@"originalAudioVolume"]; [self postChangedForKey:@"originalAudioVolume"]; }

- (BOOL)mirrorFrontCamera { return [_defaults boolForKey:@"mirrorFrontCamera"]; }
- (void)setMirrorFrontCamera:(BOOL)v { [_defaults setBool:v forKey:@"mirrorFrontCamera"]; [self postChangedForKey:@"mirrorFrontCamera"]; }

- (NSInteger)extraRotation { return [_defaults integerForKey:@"extraRotation"]; }
- (void)setExtraRotation:(NSInteger)v { [_defaults setInteger:v forKey:@"extraRotation"]; [self postChangedForKey:@"extraRotation"]; }

- (VCScaleMode)scaleMode { return (VCScaleMode)[_defaults integerForKey:@"scaleMode"]; }
- (void)setScaleMode:(VCScaleMode)v { [_defaults setInteger:v forKey:@"scaleMode"]; [self postChangedForKey:@"scaleMode"]; }

- (BOOL)voipOnly { return [_defaults boolForKey:@"voipOnly"]; }
- (void)setVoipOnly:(BOOL)v { [_defaults setBool:v forKey:@"voipOnly"]; [self postChangedForKey:@"voipOnly"]; }

- (BOOL)replaceBuiltinCamera { return [_defaults boolForKey:@"replaceBuiltinCamera"]; }
- (void)setReplaceBuiltinCamera:(BOOL)v { [_defaults setBool:v forKey:@"replaceBuiltinCamera"]; [self postChangedForKey:@"replaceBuiltinCamera"]; }

- (BOOL)floatingButtonVisible { return [_defaults boolForKey:@"floatingButton"]; }
- (void)setFloatingButtonVisible:(BOOL)v { [_defaults setBool:v forKey:@"floatingButton"]; [self postChangedForKey:@"floatingButton"]; }

- (BOOL)verboseLog { return [_defaults boolForKey:@"verboseLog"]; }
- (void)setVerboseLog:(BOOL)v {
    [_defaults setBool:v forKey:@"verboseLog"];
    VCamVerboseLoggingEnabled = v;
}

#pragma mark - Notify

- (void)synchronize {
    [_defaults synchronize];
    VCamVerboseLoggingEnabled = self.verboseLog;
}

- (void)postChanged {
    [self postChangedForKey:nil];
}

- (void)postChangedForKey:(NSString *)key {
    [_defaults synchronize];
    VCamVerboseLoggingEnabled = self.verboseLog;
    [[NSNotificationCenter defaultCenter] postNotificationName:VCSettingsChangedNotification
                                                        object:nil
                                                      userInfo:key ? @{@"key": key} : nil];
}

@end
