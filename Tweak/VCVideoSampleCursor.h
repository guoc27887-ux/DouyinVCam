#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>

// readNext returns an owned sample. The cursor owns its lookahead and held frame.
@interface VCVideoSampleCursor : NSObject
- (void)reset;
- (CMSampleBufferRef)newSampleAtTime:(CMTime)time
                          readNext:(CMSampleBufferRef (^)(void))readNext CF_RETURNS_RETAINED;
@end
