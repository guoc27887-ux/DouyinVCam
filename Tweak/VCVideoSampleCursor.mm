#import "VCVideoSampleCursor.h"

@implementation VCVideoSampleCursor {
    CMSampleBufferRef _held;
    CMSampleBufferRef _next;
    BOOL _ended;
}
- (void)reset {
    if (_held) CFRelease(_held);
    if (_next) CFRelease(_next);
    _held = _next = NULL;
    _ended = NO;
}
- (void)dealloc { [self reset]; }
- (CMSampleBufferRef)newSampleAtTime:(CMTime)time
                          readNext:(CMSampleBufferRef (^)(void))readNext {
    // PTS selects the content; the consumer's callback frequency does not.
    for (NSUInteger count = 0; count < 256; count++) {
        if (!_next && !_ended) {
            _next = readNext();
            if (!_next) _ended = YES;
        }
        if (!_next) break;
        CMTime pts = CMSampleBufferGetPresentationTimeStamp(_next);
        if (_held && CMTIME_IS_NUMERIC(pts) && CMTimeCompare(pts, time) > 0) break;
        if (_held) CFRelease(_held);
        _held = _next;
        _next = NULL;
    }
    return _held ? (CMSampleBufferRef)CFRetain(_held) : NULL;
}
@end
