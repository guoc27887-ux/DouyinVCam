//
//  VCLog.h
//  WeChatVCam
//
//  统一日志前缀，方便在 Console / log show 里过滤：eventMessage CONTAINS "[VCam]"
//

#ifndef VCLog_h
#define VCLog_h

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 由 VCSettings 维护；关闭时 VCLog 不输出，避免每帧打日志拖慢通话。
extern BOOL VCamVerboseLoggingEnabled;

#ifdef __cplusplus
}
#endif

#define VCLog(fmt, ...) \
    do { if (VCamVerboseLoggingEnabled) NSLog(@"[VCam] " fmt, ##__VA_ARGS__); } while (0)

#define VCLogAlways(fmt, ...) NSLog(@"[VCam] " fmt, ##__VA_ARGS__)

#endif /* VCLog_h */
