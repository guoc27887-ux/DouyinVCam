//
//  VCFrameProvider.mm
//  WeChatVCam
//

#import "VCFrameProvider.h"
#import "VCSettings.h"
#import "VCVideoStore.h"
#import "VCLog.h"
#import "VCDiagnostics.h"
#import "VCVideoSampleCursor.h"
#import "VCMediaClock.h"

#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <pthread.h>
#include <atomic>

#pragma mark - 摄像头参数快照

typedef struct {
    int32_t  width;
    int32_t  height;
    OSType   subtype;
    NSInteger connectionOrientation;
    BOOL     connectionMirrored;
    NSInteger interfaceOrientation;
    BOOL     valid;
} VCCameraFormat;

static std::atomic<NSInteger> gInterfaceOrientation{UIInterfaceOrientationPortrait};

static void VCRefreshInterfaceOrientation(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]] ||
                scene.activationState != UISceneActivationStateForegroundActive) continue;
            UIInterfaceOrientation orientation = ((UIWindowScene *)scene).interfaceOrientation;
            if (orientation != UIInterfaceOrientationUnknown) {
                gInterfaceOrientation.store(orientation);
                return;
            }
        }
    });
}

static VCCameraFormat VCCameraFormatFromSampleBuffer(CMSampleBufferRef sb,
                                                     AVCaptureConnection *connection) {
    VCCameraFormat f = {};
    f.interfaceOrientation = gInterfaceOrientation.load();
    f.connectionOrientation = -1;
    if (connection) {
        if (connection.isVideoOrientationSupported) f.connectionOrientation = connection.videoOrientation;
        if (connection.isVideoMirroringSupported) f.connectionMirrored = connection.videoMirrored;
    }
    if (!sb) return f;
    CMFormatDescriptionRef fmt = CMSampleBufferGetFormatDescription(sb);
    if (!fmt) return f;
    if (CMFormatDescriptionGetMediaType(fmt) != kCMMediaType_Video) return f;
    CMVideoDimensions dims = CMVideoFormatDescriptionGetDimensions(fmt);
    f.width   = dims.width;
    f.height  = dims.height;
    f.subtype = CMFormatDescriptionGetMediaSubType(fmt);
    f.valid   = (dims.width > 0 && dims.height > 0);
    return f;
}

static BOOL VCCameraFormatEqualTo(VCCameraFormat a, VCCameraFormat b) {
    return a.valid == b.valid && a.width == b.width &&
           a.height == b.height && a.subtype == b.subtype &&
           a.connectionOrientation == b.connectionOrientation &&
           a.connectionMirrored == b.connectionMirrored &&
           a.interfaceOrientation == b.interfaceOrientation;
}

/// 摄像头像素格式 -> CVPixelBuffer 格式常量
static OSType VCPixelFormatForSubtype(OSType subtype) {
    switch (subtype) {
        case '420f': return kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
        case '420v': return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
        case 'BGRA': return kCVPixelFormatType_32BGRA;
        case '420i': return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
        default:     return kCVPixelFormatType_32BGRA;
    }
}

#pragma mark -

@implementation VCFrameProvider {
    pthread_mutex_t _videoLock;

    // 视频解码
    NSString        *_openedPath;
    VCCameraFormat   _openedCamera;
    NSInteger        _openedRotation;
    VCScaleMode      _openedScaleMode;
    BOOL             _openedMirror;
    OSType           _openedPixelFormat;

    AVAssetReader   *_videoReader;
    AVAssetReaderVideoCompositionOutput *_compositionOutput;   // 正常模式（做分辨率/方向适配）
    AVAsset         *_asset;
    AVAssetTrack    *_videoTrack;

    VCVideoSampleCursor *_sampleCursor;
    CFTimeInterval _playbackStartedAt;
    double _requestedPlaybackTime;
    double _lastMediaTime;

}

+ (instancetype)sharedProvider {
    static VCFrameProvider *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[VCFrameProvider alloc] init]; });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        pthread_mutex_init(&_videoLock, NULL);
        _sampleCursor = [VCVideoSampleCursor new];
        _lastMediaTime = -1;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(settingsChanged:)
                                                     name:VCSettingsChangedNotification
                                                   object:nil];
        VCRefreshInterfaceOrientation();
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)settingsChanged:(NSNotification *)note {
    NSString *key = note.userInfo[@"key"];
    // Render parameters are compared in prepareVideoLockedForCamera. UI/audio
    // changes must not rewind the video or discard its decoder.
    if (!key || [key isEqualToString:@"enabled"]) [VCFrameProvider invalidate];
}

+ (void)invalidate {
    VCFrameProvider *p = [VCFrameProvider sharedProvider];
    pthread_mutex_lock(&p->_videoLock);
    [p teardownVideoLocked];
    p->_playbackStartedAt = 0;
    VCMediaClockReset();
    p->_requestedPlaybackTime = 0;
    pthread_mutex_unlock(&p->_videoLock);
}

+ (BOOL)isReady {
    return [VCSettings sharedSettings].enabled && [VCVideoStore hasVideo];
}

#pragma mark - 解码器生命周期（调用方必须已持有锁）

- (void)teardownVideoLocked {
    [_sampleCursor reset];
    _lastMediaTime = -1;
    if (_videoReader) {
        [_videoReader cancelReading];
        _videoReader = nil;
    }
    _compositionOutput = nil;
    _asset = nil;
    _videoTrack = nil;
    _openedPath = nil;
    _openedCamera = (VCCameraFormat){};

}

#pragma mark - 变换矩阵

/// 计算把视频内容摆进 renderSize 的最终 transform
static CGAffineTransform VCMakeCompositionTransform(AVAssetTrack *track,
                                                    CGSize renderSize,
                                                    NSInteger extraRotation,
                                                    BOOL mirror,
                                                    VCScaleMode mode,
                                                    CGSize *outContentSize,
                                                    NSInteger *outAutoRotation) {
    CGSize natural = track.naturalSize;
    CGAffineTransform preferred = track.preferredTransform;

    CGRect box = CGRectApplyAffineTransform(CGRectMake(0, 0, natural.width, natural.height), preferred);
    // CGAffineTransformConcat(a, b) 表示先做 a，再做 b。
    // 原实现把平移放在旋转/镜像前面，开启镜像后整个画面被移出 renderSize。
    CGAffineTransform t = CGAffineTransformConcat(
        preferred, CGAffineTransformMakeTranslation(-box.origin.x, -box.origin.y));

    CGSize content = CGSizeMake(fabs(box.size.width), fabs(box.size.height));

    // 镜像针对素材的横向轴，在自动转入相机坐标之前完成。
    if (mirror) {
        t = CGAffineTransformConcat(t, CGAffineTransformMakeScale(-1, 1));
        t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(content.width, 0));
    }

    // 小微助手 2.2-10 的 GetFrame 先合成 preferredTransform，再固定旋转
    // -π/2，之后以摄像头帧尺寸做等比填满和居中。微信会在后续链路处理
    // connection 的方向；不能再按 UI 方向推测一个额外角度。
    NSInteger autoRotation = 270;
    if (outAutoRotation) *outAutoRotation = autoRotation;
    NSInteger rot = (((extraRotation + autoRotation) % 360) + 360) % 360;
    if (rot != 0) {
        CGFloat rad = (CGFloat)rot * (CGFloat)M_PI / 180.0;
        CGAffineTransform R = CGAffineTransformMakeRotation(rad);
        CGRect rbox = CGRectApplyAffineTransform(CGRectMake(0, 0, content.width, content.height), R);
        t = CGAffineTransformConcat(t, R);
        t = CGAffineTransformConcat(t,
                                   CGAffineTransformMakeTranslation(-rbox.origin.x, -rbox.origin.y));
        content = CGSizeMake(fabs(rbox.size.width), fabs(rbox.size.height));
    }

    if (outContentSize) *outContentSize = content;

    if (content.width <= 0 || content.height <= 0) return t;

    CGFloat sx, sy;
    switch (mode) {
        case VCScaleModeFit:
            sx = sy = MIN(renderSize.width / content.width, renderSize.height / content.height);
            break;
        case VCScaleModeStretch:
            sx = renderSize.width / content.width;
            sy = renderSize.height / content.height;
            break;
        case VCScaleModeFill:
        default:
            sx = sy = MAX(renderSize.width / content.width, renderSize.height / content.height);
            break;
    }

    t = CGAffineTransformConcat(t, CGAffineTransformMakeScale(sx, sy));

    CGFloat scaledW = content.width * sx;
    CGFloat scaledH = content.height * sy;
    CGFloat tx = (renderSize.width - scaledW) / 2.0;
    CGFloat ty = (renderSize.height - scaledH) / 2.0;

    t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(tx, ty));
    return t;
}

#pragma mark - 构建解码器

- (BOOL)prepareVideoLockedForCamera:(VCCameraFormat)camera {
    VCSettings *s = [VCSettings sharedSettings];
    NSString *path = [VCVideoStore videoPath];
    OSType pixelFormat = VCPixelFormatForSubtype(camera.subtype);

    BOOL same = _videoReader &&
                [_openedPath isEqualToString:path] &&
                VCCameraFormatEqualTo(_openedCamera, camera) &&
                _openedRotation == s.extraRotation &&
                _openedScaleMode == s.scaleMode &&
                _openedMirror == s.mirrorFrontCamera &&
                _openedPixelFormat == pixelFormat;
    if (same) return YES;

    [self teardownVideoLocked];

    NSURL *url = [NSURL fileURLWithPath:path];
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
    [VCDiagnostics sharedDiagnostics].sourceAudioTrackCount =
        [asset tracksWithMediaType:AVMediaTypeAudio].count;
    NSArray<AVAssetTrack *> *tracks = [asset tracksWithMediaType:AVMediaTypeVideo];
    if (tracks.count == 0) {
        VCLog(@"视频里没有视频轨: %@", path);
        return NO;
    }
    AVAssetTrack *vTrack = tracks.firstObject;
    double assetDuration = CMTimeGetSeconds(asset.duration);
    double videoDuration = CMTimeGetSeconds(vTrack.timeRange.duration);
    VCDiagnostics *mediaDiagnostics = [VCDiagnostics sharedDiagnostics];
    mediaDiagnostics.sourceAssetDurationSeconds = isfinite(assetDuration) ? assetDuration : 0;
    mediaDiagnostics.sourceVideoTrackDurationSeconds = isfinite(videoDuration) ? videoDuration : 0;
    CGAffineTransform sourceTransform = vTrack.preferredTransform;
    CGRect sourceDisplayBox = CGRectApplyAffineTransform(
        CGRectMake(0, 0, vTrack.naturalSize.width, vTrack.naturalSize.height), sourceTransform);
    CGSize sourceDisplaySize = CGSizeMake(fabs(sourceDisplayBox.size.width),
                                          fabs(sourceDisplayBox.size.height));
    // 参考插件始终通过 AVAssetReaderVideoCompositionOutput 输出与真实摄像头
    // 同尺寸的帧。原来的“竖片自动直通”让 576x1024 原始帧冒充 1440x1080
    // 摄像头帧，且绕过全部画面设置，是本次旋转与局部裁切的直接原因。
    [VCDiagnostics sharedDiagnostics].activeReaderMode = @"composition(reference)";
    [VCDiagnostics sharedDiagnostics].sourceVideoFormat =
        [NSString stringWithFormat:@"%.0fx%.0f preferred=[%.2f %.2f %.2f %.2f %.1f %.1f]",
            vTrack.naturalSize.width, vTrack.naturalSize.height,
            sourceTransform.a, sourceTransform.b, sourceTransform.c, sourceTransform.d,
            sourceTransform.tx, sourceTransform.ty];

    CGSize renderSize = CGSizeMake(MAX(camera.width, 2), MAX(camera.height, 2));
    CGSize contentSize = sourceDisplaySize;
    NSInteger autoRotation = 0;
    CGAffineTransform transform = VCMakeCompositionTransform(vTrack, renderSize,
        s.extraRotation, s.mirrorFrontCamera, s.scaleMode, &contentSize, &autoRotation);
    [VCDiagnostics sharedDiagnostics].sourceVideoFormat =
        [[VCDiagnostics sharedDiagnostics].sourceVideoFormat
            stringByAppendingFormat:@" reader=%@ autoRot=%ld° connection=%ld mirrored=%d interface=%ld render=%.0fx%.0f matrix=[%.3f %.3f %.3f %.3f %.1f %.1f]",
                                     @"composition(reference)",
                                     (long)autoRotation, (long)camera.connectionOrientation,
                                     camera.connectionMirrored, (long)camera.interfaceOrientation,
                                     renderSize.width, renderSize.height,
                                     transform.a, transform.b, transform.c, transform.d,
                                     transform.tx, transform.ty];

    AVMutableVideoComposition *composition = [AVMutableVideoComposition videoComposition];
    composition.renderSize = renderSize;
    composition.renderScale = 1.0;
    CGFloat fps = vTrack.nominalFrameRate > 1 ? vTrack.nominalFrameRate : 30.0;
    composition.frameDuration = CMTimeMakeWithSeconds(1.0 / fps, 60000);

    AVMutableVideoCompositionInstruction *ins =
        [AVMutableVideoCompositionInstruction videoCompositionInstruction];
    ins.timeRange = CMTimeRangeMake(kCMTimeZero, asset.duration);   // 必须落在 asset 时长内，否则 composition 无效

    AVMutableVideoCompositionLayerInstruction *li =
        [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:vTrack];
    [li setTransform:transform atTime:kCMTimeZero];
    ins.layerInstructions = @[li];
    composition.instructions = @[ins];

    NSDictionary *settings = @{
        (id)kCVPixelBufferPixelFormatTypeKey : @(pixelFormat),
        (id)kCVPixelBufferWidthKey           : @((int)renderSize.width),
        (id)kCVPixelBufferHeightKey          : @((int)renderSize.height),
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    };

    NSError *err = nil;
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:&err];
    if (!reader) {
        VCLog(@"创建 AVAssetReader 失败: %@", err.localizedDescription);
        [VCDiagnostics sharedDiagnostics].lastError =
            [NSString stringWithFormat:@"AVAssetReader: %@", err.localizedDescription];
        return NO;
    }

    double duration = CMTimeGetSeconds(asset.duration);
    if (!isfinite(duration) || duration <= 0) {
        [VCDiagnostics sharedDiagnostics].lastError = @"视频时长无效";
        return NO;
    }
    double phase = fmod(MAX(0, _requestedPlaybackTime), duration);
    if (phase > 0) {
        CMTime start = CMTimeMakeWithSeconds(phase, 60000);
        reader.timeRange = CMTimeRangeFromTimeToTime(start, asset.duration);
    }
    BOOL ok = NO;
    AVAssetReaderVideoCompositionOutput *output =
        [[AVAssetReaderVideoCompositionOutput alloc] initWithVideoTracks:@[vTrack]
                                                  videoSettings:settings];
    output.videoComposition = composition;
    output.alwaysCopiesSampleData = YES;
    if ([reader canAddOutput:output]) {
        [reader addOutput:output];
        if ([reader startReading]) { _compositionOutput = output; ok = YES; }
    }

    if (!ok) {
        VCLog(@"解码器启动失败: %@", reader.error.localizedDescription);
        [VCDiagnostics sharedDiagnostics].lastError =
            [NSString stringWithFormat:@"reader: %@", reader.error.localizedDescription ?: @"startReading failed"];
        [reader cancelReading];
        return NO;
    }

    _videoReader    = reader;
    _asset          = asset;
    _videoTrack     = vTrack;
    _openedPath     = [path copy];
    _openedCamera   = camera;
    _openedRotation = s.extraRotation;
    _openedScaleMode= s.scaleMode;
    _openedMirror   = s.mirrorFrontCamera;
    _openedPixelFormat = pixelFormat;
    [VCDiagnostics sharedDiagnostics].lastError = nil;

    VCLog(@"解码器就绪 path=%@ reader=%@ render=%.fx%.f content=%.fx%.f fmt=%c%c%c%c rot=%ld autoRot=%ld mirror=%d mode=%ld",
          path.lastPathComponent, @"composition",
          renderSize.width, renderSize.height,
          contentSize.width, contentSize.height,
          (char)((pixelFormat >> 24) & 0xff), (char)((pixelFormat >> 16) & 0xff),
          (char)((pixelFormat >> 8) & 0xff), (char)(pixelFormat & 0xff),
          (long)s.extraRotation, (long)autoRotation, s.mirrorFrontCamera, (long)s.scaleMode);
    return YES;
}

#pragma mark - 取帧

+ (CMSampleBufferRef)newFrameForReference:(CMSampleBufferRef)src {
    return [self newFrameForReference:src connection:nil];
}

+ (CMSampleBufferRef)newFrameForReference:(CMSampleBufferRef)src
                              connection:(AVCaptureConnection *)connection {
    VCFrameProvider *p = [VCFrameProvider sharedProvider];
    if (![self isReady]) return NULL;

    pthread_mutex_lock(&p->_videoLock);
    CMSampleBufferRef result = [p frameLockedForReference:src connection:connection];
    pthread_mutex_unlock(&p->_videoLock);
    return result;
}

- (CMSampleBufferRef)frameLockedForReference:(CMSampleBufferRef)src
                                  connection:(AVCaptureConnection *)connection {
    VCCameraFormat camera = VCCameraFormatFromSampleBuffer(src, connection);
    if (src && !camera.valid) {
        // 不是视频帧（例如音频）→ 原样透传，调用方会拿到同一份
        return NULL;
    }
    if (!camera.valid) {
        // 没有参考帧：沿用上次记录的摄像头参数
        camera = _openedCamera;
        if (!camera.valid) return NULL;
    }

    VCDiagnostics *d = [VCDiagnostics sharedDiagnostics];
    d.lastCameraWidth   = camera.width;
    d.lastCameraHeight  = camera.height;
    d.lastCameraSubtype = camera.subtype;
    d.videoCallbackCount++;
    if (d.videoCallbackCount % 60 == 1) VCRefreshInterfaceOrientation();

    CFTimeInterval now = CACurrentMediaTime();
    if (_playbackStartedAt == 0) {
        _playbackStartedAt = now;
        VCMediaClockStartIfNeeded(now);
    }
    _requestedPlaybackTime = MAX(0, now - _playbackStartedAt);
    if (![self prepareVideoLockedForCamera:camera]) return NULL;
    double duration = CMTimeGetSeconds(_asset.duration);
    double phase = fmod(_requestedPlaybackTime, duration);
    if (_lastMediaTime >= 0 && (phase < _lastMediaTime || phase - _lastMediaTime > 0.5)) {
        // Loop or long capture pause: seek near the required PTS instead of
        // decoding minutes of skipped frames inside a camera callback.
        [self restartVideoLockedForCamera:camera];
    }
    _lastMediaTime = phase;
    CMSampleBufferRef decoded = [_sampleCursor newSampleAtTime:CMTimeMakeWithSeconds(phase, 60000)
        readNext:^CMSampleBufferRef { return [self copyNextVideoSampleBufferLocked]; }];
    if (!decoded) {
        [VCDiagnostics sharedDiagnostics].videoFrameMissCount++;
        return NULL;
    }

    CMSampleBufferRef out = [self makeSampleBufferFromDecoded:decoded reference:src];

    CFRelease(decoded);
    return out;
}

/// 从 composition 输出取一帧
- (CMSampleBufferRef)copyNextVideoSampleBufferLocked {
    if (_compositionOutput) return [_compositionOutput copyNextSampleBuffer];
    return NULL;
}

- (void)restartVideoLockedForCamera:(VCCameraFormat)camera {
    VCCameraFormat keep = _openedCamera.valid ? _openedCamera : camera;
    [self teardownVideoLocked];
    [self prepareVideoLockedForCamera:keep];
}

/// 用参考帧（真实摄像头）的时间轴与附件，重建一个承载虚拟画面的 CMSampleBuffer
- (CMSampleBufferRef)makeSampleBufferFromDecoded:(CMSampleBufferRef)decoded
                                       reference:(CMSampleBufferRef)src {
    CVImageBufferRef image = CMSampleBufferGetImageBuffer(decoded);
    if (!image) return NULL;

    CMVideoFormatDescriptionRef vfmt = NULL;
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, image, &vfmt) != noErr || !vfmt) {
        return NULL;
    }

    CMSampleTimingInfo timing;
    memset(&timing, 0, sizeof(timing));
    if (src) {
        timing.presentationTimeStamp = CMSampleBufferGetPresentationTimeStamp(src);
        timing.duration              = CMSampleBufferGetDuration(src);
        timing.decodeTimeStamp       = CMSampleBufferGetDecodeTimeStamp(src);
    } else {
        timing.presentationTimeStamp = CMTimeMakeWithSeconds(CACurrentMediaTime(), 600);
        timing.duration              = CMTimeMake(1, 30);
        timing.decodeTimeStamp       = kCMTimeInvalid;
    }
    if (!CMTIME_IS_VALID(timing.duration) || CMTIME_IS_INDEFINITE(timing.duration)) {
        timing.duration = CMTimeMake(1, 30);
    }
    if (!CMTIME_IS_VALID(timing.presentationTimeStamp)) {
        timing.presentationTimeStamp = CMTimeMakeWithSeconds(CACurrentMediaTime(), 600);
    }
    if (!CMTIME_IS_VALID(timing.decodeTimeStamp)) {
        timing.decodeTimeStamp = kCMTimeInvalid;
    }

    CMSampleBufferRef out = NULL;
    OSStatus st = CMSampleBufferCreateForImageBuffer(kCFAllocatorDefault,
                                                     image,
                                                     true,
                                                     NULL,
                                                     NULL,
                                                     vfmt,
                                                     &timing,
                                                     &out);
    CFRelease(vfmt);
    if (st != noErr || !out) {
        VCLog(@"CMSampleBufferCreateForImageBuffer 失败: %d", (int)st);
        return NULL;
    }

    VCDiagnostics *diag = [VCDiagnostics sharedDiagnostics];
    diag.lastFrameWidth  = (int32_t)CVPixelBufferGetWidth(image);
    diag.lastFrameHeight = (int32_t)CVPixelBufferGetHeight(image);
    diag.videoReplaceCount++;
    if (diag.firstVideoReplaceUptime == 0) diag.firstVideoReplaceUptime = CACurrentMediaTime();

    // 拷贝 attachment（方向、镜像等标志位），少了这个画面会歪 / 微信端可能不认
    if (src) {
        CFDictionaryRef attachments =
            CMCopyDictionaryOfAttachments(kCFAllocatorDefault, src, kCMAttachmentMode_ShouldPropagate);
        if (attachments) {
            CMSetAttachments(out, attachments, kCMAttachmentMode_ShouldPropagate);
            CFRelease(attachments);
        }
    }
    return out;
}

@end
