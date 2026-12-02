//
//  VCAudioMixer.mm
//  WeChatVCam
//

#import "VCAudioMixer.h"
#import "VCSettings.h"
#import "VCVideoStore.h"
#import "VCLog.h"
#import "VCDiagnostics.h"
#import "VCMediaClock.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <QuartzCore/QuartzCore.h>
#import <pthread.h>
#include <atomic>

static std::atomic<bool> gRealtimeFillPending{false};
static std::atomic<uint64_t> gAudioGeneration{0};

static AudioStreamBasicDescription VCGenericPCMFormat(UInt32 rate) {
    AudioStreamBasicDescription format = {};
    format.mSampleRate = rate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    format.mBytesPerPacket = 2;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = 2;
    format.mChannelsPerFrame = 1;
    format.mBitsPerChannel = 16;
    return format;
}

#pragma mark - 工具

static size_t VCAudioBufferListSize(UInt32 channels) {
    if (channels == 0) channels = 1;
    return sizeof(AudioBufferList) + (channels - 1) * sizeof(AudioBuffer);
}

/// 把 AudioBufferList 里的各段数据按顺序拼成一整块内存（交织/非交织都能用）
static void VCAppendAudioBufferList(NSMutableData *dst, const AudioBufferList *abl) {
    if (!abl) return;
    for (UInt32 i = 0; i < abl->mNumberBuffers; i++) {
        const AudioBuffer *b = &abl->mBuffers[i];
        if (b->mData && b->mDataByteSize > 0) {
            [dst appendBytes:b->mData length:b->mDataByteSize];
        }
    }
}

/// 从 CMSampleBuffer 取出 PCM 拼成一整块 NSData
static NSData *VCPCMDataFromSampleBuffer(CMSampleBufferRef sb, UInt32 channelHint) {
    if (!sb) return nil;
    size_t ablSize = VCAudioBufferListSize(channelHint);
    AudioBufferList *abl = (AudioBufferList *)calloc(1, ablSize);
    if (!abl) return nil;

    CMBlockBufferRef bb = NULL;
    OSStatus st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb,
                                                                         NULL,
                                                                         abl,
                                                                         ablSize,
                                                                         NULL,
                                                                         NULL,
                                                                         kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                                                                         &bb);
    NSMutableData *data = nil;
    if (st == noErr) {
        data = [NSMutableData data];
        VCAppendAudioBufferList(data, abl);
    }
    if (bb) CFRelease(bb);
    free(abl);
    return data.length ? data : nil;
}

/// 用 CMBlockBuffer + 格式描述 + 时间轴 重建一个音频 CMSampleBuffer
static CMSampleBufferRef VCCreateAudioSampleBuffer(NSData *pcm,
                                                   CMFormatDescriptionRef fmt,
                                                   CMItemCount numSamples,
                                                   CMSampleBufferRef timingSource) {
    if (pcm.length == 0 || !fmt) return NULL;

    CMBlockBufferRef bb = NULL;
    OSStatus st = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault,
                                                     NULL,
                                                     pcm.length,
                                                     kCFAllocatorDefault,
                                                     NULL,
                                                     0,
                                                     pcm.length,
                                                     0,
                                                     &bb);
    if (st != noErr || !bb) return NULL;

    st = CMBlockBufferReplaceDataBytes(pcm.bytes, bb, 0, pcm.length);
    if (st != noErr) { CFRelease(bb); return NULL; }

    CMSampleTimingInfo timing;
    memset(&timing, 0, sizeof(timing));
    if (timingSource) {
        timing.presentationTimeStamp = CMSampleBufferGetPresentationTimeStamp(timingSource);
        const AudioStreamBasicDescription *asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt);
        timing.duration = CMTimeMake(1, (int32_t)llround(asbd->mSampleRate));
        timing.decodeTimeStamp       = CMSampleBufferGetDecodeTimeStamp(timingSource);
    }
    if (!CMTIME_IS_VALID(timing.duration) || CMTIME_IS_INDEFINITE(timing.duration)) {
        const AudioStreamBasicDescription *asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt);
        timing.duration = CMTimeMake(1, (int32_t)llround(asbd->mSampleRate));
    }
    if (!CMTIME_IS_VALID(timing.decodeTimeStamp)) timing.decodeTimeStamp = kCMTimeInvalid;

    CMSampleBufferRef out = NULL;
    st = CMSampleBufferCreateReady(kCFAllocatorDefault,
                                   bb,
                                   fmt,
                                   numSamples,
                                   1,
                                   &timing,
                                   0,
                                   NULL,
                                   &out);
    CFRelease(bb);
    if (st != noErr) return NULL;
    return out;
}

#pragma mark -

@implementation VCAudioMixer {
    pthread_mutex_t _lock;

    NSString        *_openedPath;
    NSString        *_unavailablePath;
    AVAssetReader   *_reader;
    AVAssetReaderTrackOutput *_output;

    NSMutableData   *_leftover;      // 上一帧没用完的视频原声 PCM
    NSMutableData   *_realtimePCM;
    uint64_t         _realtimeBaseByte;
    uint64_t         _realtimeTargetByte;
    uint64_t         _realtimeNextByte;
    uint64_t         _clockGeneration;
    BOOL             _clockAligned;
    BOOL             _seekPending;
    uint64_t         _seekByte;
    double           _readerSeekSeconds;
    AudioStreamBasicDescription _asbd;
}

+ (instancetype)sharedMixer {
    static VCAudioMixer *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[VCAudioMixer alloc] init]; });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        pthread_mutex_init(&_lock, NULL);
        _leftover = [NSMutableData data];
        _realtimePCM = [NSMutableData data];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(settingsChanged:)
                                                     name:VCSettingsChangedNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)settingsChanged:(NSNotification *)note {
    NSString *key = note.userInfo[@"key"];
    if (key && ![@[@"enabled", @"originalAudio"] containsObject:key]) return;
    gAudioGeneration.fetch_add(1);
    pthread_mutex_lock(&_lock);
    [self teardownLocked];
    pthread_mutex_unlock(&_lock);
}

+ (instancetype)captureMixer {
    static VCAudioMixer *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = [[VCAudioMixer alloc] init]; });
    return m;
}

+ (void)invalidate {
    gAudioGeneration.fetch_add(1);
    for (VCAudioMixer *m in @[[self sharedMixer], [self captureMixer]]) {
        pthread_mutex_lock(&m->_lock);
        [m teardownLocked];
        pthread_mutex_unlock(&m->_lock);
    }
}

+ (void)prewarmForCall {
    VCSettings *settings = [VCSettings sharedSettings];
    if (!settings.enabled || !settings.originalAudio || ![VCVideoStore hasVideo]) return;
    [self scheduleRealtimeFillForFormat:VCGenericPCMFormat(16000)];
}

- (void)teardownLocked {
    if (_reader) {
        [_reader cancelReading];
        _reader = nil;
    }
    _output = nil;
    _openedPath = nil;
    _unavailablePath = nil;
    [_leftover setLength:0];
    [_realtimePCM setLength:0];
    _realtimeBaseByte = 0;
    _realtimeTargetByte = 0;
    _realtimeNextByte = 0;
    _clockGeneration = 0;
    _clockAligned = NO;
    _seekPending = NO;
    _seekByte = 0;
    _readerSeekSeconds = 0;
    _asbd = {};
}

#pragma mark - 解码器

/// 用麦克风的 ASBD 去配置视频音轨输出，保证两路样本布局一致
- (BOOL)prepareLockedForASBD:(const AudioStreamBasicDescription *)asbd {
    NSString *path = [VCVideoStore videoPath];
    if ([_unavailablePath isEqualToString:path]) return NO;
    BOOL sameFormat = (_asbd.mSampleRate == asbd->mSampleRate &&
                       _asbd.mChannelsPerFrame == asbd->mChannelsPerFrame &&
                       _asbd.mBitsPerChannel == asbd->mBitsPerChannel &&
                       (_asbd.mFormatFlags & kAudioFormatFlagIsFloat) == (asbd->mFormatFlags & kAudioFormatFlagIsFloat));
    if (_reader && [_openedPath isEqualToString:path] && sameFormat && !_seekPending) return YES;

    // A large drift is handled on this background queue. Keep the requested
    // timeline position while discarding the old decoder and stale prefetched PCM.
    BOOL seeking = _seekPending;
    uint64_t seekByte = _seekByte;
    uint64_t clockGeneration = _clockGeneration;
    [self teardownLocked];
    if (seeking && asbd->mSampleRate > 0 && asbd->mBytesPerFrame > 0) {
        _clockGeneration = clockGeneration;
        _clockAligned = YES;
        _realtimeBaseByte = seekByte;
        _realtimeTargetByte = seekByte;
        _realtimeNextByte = seekByte;
        _readerSeekSeconds = (double)seekByte /
            (asbd->mSampleRate * asbd->mBytesPerFrame);
    }

    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
    NSArray<AVAssetTrack *> *tracks = [asset tracksWithMediaType:AVMediaTypeAudio];
    if (tracks.count > 0) {
        double start = CMTimeGetSeconds(tracks.firstObject.timeRange.start);
        double duration = CMTimeGetSeconds(tracks.firstObject.timeRange.duration);
        VCDiagnostics *d = [VCDiagnostics sharedDiagnostics];
        d.sourceAudioTrackStartSeconds = isfinite(start) ? start : 0;
        d.sourceAudioTrackDurationSeconds = isfinite(duration) ? duration : 0;
    }
    if (tracks.count == 0) {
        _unavailablePath = [path copy];
        [VCDiagnostics sharedDiagnostics].audioLastError = @"所选视频没有音轨";
        VCLog(@"所选视频没有音轨");
        return NO;
    }

    UInt32 bits = asbd->mBitsPerChannel ? asbd->mBitsPerChannel : 16;
    BOOL isFloat = (asbd->mFormatFlags & kAudioFormatFlagIsFloat) != 0;

    NSDictionary *settings = @{
        AVFormatIDKey               : @(kAudioFormatLinearPCM),
        AVSampleRateKey             : @(asbd->mSampleRate),
        AVNumberOfChannelsKey       : @(asbd->mChannelsPerFrame),
        AVLinearPCMBitDepthKey      : @(bits),
        AVLinearPCMIsFloatKey       : @(isFloat),
        AVLinearPCMIsBigEndianKey   : @NO,
        AVLinearPCMIsNonInterleaved : @NO,
    };

    NSError *err = nil;
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:&err];
    if (!reader) {
        [VCDiagnostics sharedDiagnostics].audioLastError = err.localizedDescription ?: @"创建音频读取器失败";
        return NO;
    }
    double duration = CMTimeGetSeconds(asset.duration);
    if (_readerSeekSeconds > 0 && isfinite(duration) && duration > 0) {
        double phase = fmod(_readerSeekSeconds, duration);
        // Preserve source-track PTS. The reader starts near the video clock's
        // phase, rather than replaying audio from zero after a late PCM callback.
        if (phase > 0) {
            reader.timeRange = CMTimeRangeFromTimeToTime(
                CMTimeMakeWithSeconds(phase, 60000), asset.duration);
        }
    }
    AVAssetReaderTrackOutput *output =
        [[AVAssetReaderTrackOutput alloc] initWithTrack:tracks.firstObject outputSettings:settings];
    output.alwaysCopiesSampleData = NO;
    if (![reader canAddOutput:output]) {
        [VCDiagnostics sharedDiagnostics].audioLastError = @"音轨输出格式不支持";
        return NO;
    }
    [reader addOutput:output];
    if (![reader startReading]) {
        [VCDiagnostics sharedDiagnostics].audioLastError = reader.error.localizedDescription ?: @"音频读取失败";
        return NO;
    }

    _reader = reader;
    _output = output;
    _openedPath = [path copy];
    [VCDiagnostics sharedDiagnostics].audioLastError = nil;
    _asbd = *asbd;
    [_leftover setLength:0];
    VCLog(@"音频混音器就绪 rate=%.0f ch=%u bits=%u float=%d",
          asbd->mSampleRate, (unsigned)asbd->mChannelsPerFrame,
          (unsigned)bits, (int)isFloat);
    return YES;
}

/// 取一块视频原声 PCM
- (NSData *)nextVideoPCMChunkLocked {
    if (!_output) return nil;

    CMSampleBufferRef sb = [_output copyNextSampleBuffer];
    if (!sb) {
        // 放完了 → 重开
        NSString *path = _openedPath;
        AudioStreamBasicDescription asbd = _asbd;
        NSMutableData *pending = [_realtimePCM mutableCopy];
        uint64_t baseByte = _realtimeBaseByte;
        uint64_t targetByte = _realtimeTargetByte;
        uint64_t nextByte = _realtimeNextByte;
        BOOL clockAligned = _clockAligned;
        uint64_t clockGeneration = _clockGeneration;
        [self teardownLocked];
        if (path && [self prepareLockedForASBD:&asbd]) {
            // 音轨循环时保留已预读的数据和播放时钟，不在片尾突然跳回麦克风。
            _realtimePCM = pending;
            _realtimeBaseByte = baseByte;
            _realtimeTargetByte = targetByte;
            _realtimeNextByte = nextByte;
            _clockAligned = clockAligned;
            _clockGeneration = clockGeneration;
            sb = [_output copyNextSampleBuffer];
        }
        if (!sb) return nil;
    }

    NSData *data = VCPCMDataFromSampleBuffer(sb, _asbd.mChannelsPerFrame);
    if (![VCDiagnostics sharedDiagnostics].decodedAudioFormat.length) {
        CMFormatDescriptionRef desc = CMSampleBufferGetFormatDescription(sb);
        const AudioStreamBasicDescription *actual = desc ?
            CMAudioFormatDescriptionGetStreamBasicDescription(desc) : NULL;
        if (actual) {
            [VCDiagnostics sharedDiagnostics].decodedAudioFormat =
                [NSString stringWithFormat:@"%.0f Hz %u 声道 %u bit 样本=%ld",
                 actual->mSampleRate, (unsigned)actual->mChannelsPerFrame,
                 (unsigned)actual->mBitsPerChannel, (long)CMSampleBufferGetNumSamples(sb)];
        }
    }
    CFRelease(sb);
    return data;
}

+ (BOOL)mixIntoAudioBufferList:(AudioBufferList *)buffers
                       format:(const AudioStreamBasicDescription *)format
                       frames:(UInt32)frames {
    VCSettings *settings = [VCSettings sharedSettings];
    if (!settings.enabled || !settings.originalAudio || ![VCVideoStore hasVideo] ||
        !buffers || !format || frames == 0) return NO;
    if (format->mFormatID != kAudioFormatLinearPCM || buffers->mNumberBuffers != 1 ||
        format->mChannelsPerFrame == 0 || format->mChannelsPerFrame > 2 ||
        (format->mFormatFlags & kAudioFormatFlagIsNonInterleaved)) return NO;
    if ((format->mFormatFlags & kAudioFormatFlagIsBigEndian) ||
        !(format->mFormatFlags & kAudioFormatFlagIsPacked) ||
        !isfinite(format->mSampleRate) || format->mSampleRate < 8000 || format->mSampleRate > 96000 ||
        format->mBytesPerFrame != format->mChannelsPerFrame * (format->mBitsPerChannel / 8)) return NO;
    BOOL isFloat = (format->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    if (!((isFloat && format->mBitsPerChannel == 32) ||
          (!isFloat && format->mBitsPerChannel == 16))) return NO;
    AudioBuffer *target = &buffers->mBuffers[0];
    size_t wanted = (size_t)frames * format->mChannelsPerFrame * (format->mBitsPerChannel / 8);
    if (!target->mData || target->mDataByteSize < wanted) return NO;

    VCAudioMixer *m = [VCAudioMixer sharedMixer];
    if (pthread_mutex_trylock(&m->_lock) != 0) return NO;
    BOOL result = NO;
    double videoStart = VCMediaClockStartUptime();
    uint64_t clockGeneration = VCMediaClockGeneration();
    if (m->_clockGeneration != clockGeneration) {
        m->_clockGeneration = clockGeneration;
        m->_clockAligned = NO;
    }
    if (videoStart > 0) {
        double elapsed = fmax(0, CACurrentMediaTime() - videoStart);
        uint64_t desiredFrame = (uint64_t)floor(elapsed * format->mSampleRate);
        uint64_t desiredByte = desiredFrame * format->mBytesPerFrame;
        uint64_t nextByte = m->_realtimeNextByte;
        uint64_t driftBytes = desiredByte > nextByte ? desiredByte - nextByte : nextByte - desiredByte;
        uint64_t limit = (uint64_t)(format->mSampleRate * format->mBytesPerFrame / 2);
        if (!m->_clockAligned || (!m->_seekPending && driftBytes > limit)) {
            m->_clockAligned = YES;
            m->_seekPending = YES;
            m->_seekByte = desiredByte;
            [m->_realtimePCM setLength:0];
            m->_realtimeBaseByte = desiredByte;
            m->_realtimeTargetByte = desiredByte;
            m->_realtimeNextByte = desiredByte;
            VCDiagnostics *d = [VCDiagnostics sharedDiagnostics];
            d.audioClockSeekCount++;
            d.audioLastClockSeekSeconds = (double)desiredFrame / format->mSampleRate;
            d.audioLastClockDriftSeconds = (double)driftBytes /
                (format->mSampleRate * format->mBytesPerFrame);
        }
    }
    // Format changes must never reinterpret an old-rate buffer as new-rate PCM.
    BOOL sameFormat = m->_asbd.mSampleRate == format->mSampleRate &&
        m->_asbd.mChannelsPerFrame == format->mChannelsPerFrame &&
        m->_asbd.mBitsPerChannel == format->mBitsPerChannel &&
        m->_asbd.mFormatFlags == format->mFormatFlags;
    if (!sameFormat || m->_seekPending) {
        pthread_mutex_unlock(&m->_lock);
        [self scheduleRealtimeFillForFormat:*format];
        return NO;
    }
    // Consume exactly the requested sample frames. Callback arrival jitter is not
    // a source timestamp: using it here caused overlapping/skipped PCM windows.
    size_t bytesPerFrame = format->mBytesPerFrame;
    uint64_t targetByte = m->_realtimeNextByte;
    uint64_t offset = targetByte >= m->_realtimeBaseByte ? targetByte - m->_realtimeBaseByte : 0;
    if (offset <= m->_realtimePCM.length && wanted <= m->_realtimePCM.length - offset) {
        CGFloat volume = settings.originalAudioVolume;
        size_t count = (size_t)frames * format->mChannelsPerFrame;
        const uint8_t *bytes = (const uint8_t *)m->_realtimePCM.bytes + offset;
        if (isFloat) {
            float *out = (float *)target->mData;
            const float *src = (const float *)bytes;
            for (size_t i = 0; i < count; i++) {
                out[i] = fmaxf(-1.0f, fminf(1.0f, src[i] * (float)volume));
            }
        } else {
            int16_t *out = (int16_t *)target->mData;
            const int16_t *src = (const int16_t *)bytes;
            for (size_t i = 0; i < count; i++) {
                int32_t v = (int32_t)(src[i] * volume);
                out[i] = (int16_t)MAX(-32768, MIN(32767, v));
            }
        }
        result = YES;
    }
    m->_realtimeTargetByte = targetByte;
    // A not-yet-ready block emits silence and does not discard unread source PCM.
    if (result) m->_realtimeNextByte = targetByte + wanted;
    BOOL canFill = ![m->_unavailablePath isEqualToString:[VCVideoStore videoPath]];
    uint64_t bufferedEnd = m->_realtimeBaseByte + m->_realtimePCM.length;
    pthread_mutex_unlock(&m->_lock);
    if (canFill && bufferedEnd < targetByte + wanted +
                                    (uint64_t)(format->mSampleRate * bytesPerFrame / 4)) {
        [self scheduleRealtimeFillForFormat:*format];
    }
    return result;
}

+ (void)scheduleRealtimeFillForFormat:(AudioStreamBasicDescription)format {
    uint64_t generation = gAudioGeneration.load();
    if (gRealtimeFillPending.exchange(true)) return;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.vcam.audio.prefetch", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(queue, ^{
        @autoreleasepool {
            VCAudioMixer *m = [VCAudioMixer sharedMixer];
            pthread_mutex_lock(&m->_lock);
            if (generation == gAudioGeneration.load() &&
                [VCSettings sharedSettings].enabled && [VCSettings sharedSettings].originalAudio &&
                [VCVideoStore hasVideo] && [m prepareLockedForASBD:&format]) {
                uint64_t keepBack = (uint64_t)(format.mSampleRate *
                                               format.mChannelsPerFrame *
                                               (format.mBitsPerChannel / 8) / 4);
                uint64_t trimUntil = m->_realtimeTargetByte > keepBack ?
                    m->_realtimeTargetByte - keepBack : 0;
                uint64_t used = trimUntil > m->_realtimeBaseByte ?
                    trimUntil - m->_realtimeBaseByte : 0;
                NSUInteger trim = (NSUInteger)MIN(used, m->_realtimePCM.length);
                NSUInteger bytesPerFrame = format.mChannelsPerFrame * (format.mBitsPerChannel / 8);
                if (bytesPerFrame) trim -= trim % bytesPerFrame;
                if (trim) {
                    [m->_realtimePCM replaceBytesInRange:NSMakeRange(0, trim)
                                               withBytes:NULL length:0];
                    m->_realtimeBaseByte += trim;
                }
                uint64_t target = m->_realtimeNextByte +
                    (uint64_t)(format.mSampleRate * bytesPerFrame / 2);
                // 不在后台队列无限追赶长时间暂停的通话。
                uint64_t limit = m->_realtimeBaseByte + (uint64_t)(format.mSampleRate * bytesPerFrame * 2);
                target = MIN(target, limit);
                while (m->_realtimeBaseByte + m->_realtimePCM.length < target) {
                    NSData *chunk = [m nextVideoPCMChunkLocked];
                    if (!chunk.length) break;
                    [m->_realtimePCM appendData:chunk];
                }
            }
            pthread_mutex_unlock(&m->_lock);
        }
        gRealtimeFillPending.store(false);
    });
}

#pragma mark - 混音

+ (CMSampleBufferRef)newMixedAudioForReference:(CMSampleBufferRef)micBuffer {
    VCSettings *s = [VCSettings sharedSettings];
    if (!s.enabled || !s.originalAudio || !micBuffer) return NULL;
    if (![VCVideoStore hasVideo]) return NULL;

    CMFormatDescriptionRef micFmt = CMSampleBufferGetFormatDescription(micBuffer);
    const AudioStreamBasicDescription *asbd =
        micFmt ? CMAudioFormatDescriptionGetStreamBasicDescription(micFmt) : NULL;
    if (!asbd || asbd->mBitsPerChannel == 0) return NULL;

    VCAudioMixer *m = [VCAudioMixer captureMixer];
    pthread_mutex_lock(&m->_lock);
    CMSampleBufferRef result = [m mixLockedMicBuffer:micBuffer micFormat:micFmt micASBD:asbd];
    pthread_mutex_unlock(&m->_lock);
    return result;
}

- (CMSampleBufferRef)mixLockedMicBuffer:(CMSampleBufferRef)micBuffer
                              micFormat:(CMFormatDescriptionRef)micFmt
                                 micASBD:(const AudioStreamBasicDescription *)asbd {
    // Never seed the replacement with microphone bytes. Short/missing tracks
    // must leave silence, including the tail of a block larger than one decode chunk.
    CMItemCount frames = CMSampleBufferGetNumSamples(micBuffer);
    BOOL isFloat = (asbd->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    if (asbd->mFormatID != kAudioFormatLinearPCM || frames <= 0 ||
        (asbd->mFormatFlags & (kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsBigEndian)) ||
        !isfinite(asbd->mSampleRate) || asbd->mSampleRate < 8000 || asbd->mSampleRate > 96000 ||
        asbd->mChannelsPerFrame < 1 || asbd->mChannelsPerFrame > 2 ||
        !((isFloat && asbd->mBitsPerChannel == 32) || (!isFloat && asbd->mBitsPerChannel == 16)) ||
        asbd->mBytesPerFrame != asbd->mChannelsPerFrame * (asbd->mBitsPerChannel / 8)) return NULL;
    size_t wanted = (size_t)frames * asbd->mBytesPerFrame;
    NSMutableData *replacement = [NSMutableData dataWithLength:wanted];
    if ([self prepareLockedForASBD:asbd]) {
        NSUInteger copied = 0;
        while (copied < wanted) {
            if (!_leftover.length) {
                NSData *chunk = [self nextVideoPCMChunkLocked];
                if (!chunk.length) break;
                [_leftover appendData:chunk];
            }
            NSUInteger n = MIN(wanted - copied, _leftover.length);
            memcpy((uint8_t *)replacement.mutableBytes + copied, _leftover.bytes, n);
            [_leftover replaceBytesInRange:NSMakeRange(0, n) withBytes:NULL length:0];
            copied += n;
        }
        float volume = fmaxf(0, fminf(1, [VCSettings sharedSettings].originalAudioVolume));
        size_t count = wanted / (asbd->mBitsPerChannel / 8);
        if (isFloat) {
            float *out = (float *)replacement.mutableBytes;
            for (size_t i = 0; i < count; i++) out[i] = fmaxf(-1, fminf(1, out[i] * volume));
        } else {
            int16_t *out = (int16_t *)replacement.mutableBytes;
            for (size_t i = 0; i < count; i++) out[i] = (int16_t)(out[i] * volume);
        }
    }
    return VCCreateAudioSampleBuffer(replacement, micFmt, frames, micBuffer);
}

@end
