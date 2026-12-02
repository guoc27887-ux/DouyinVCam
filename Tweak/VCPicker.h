//
//  VCPicker.h
//  WeChatVCam
//
//  从相册选一段视频并复制到当前 App 沙盒（Documents/VCam/video.mov）。
//  刻意用 PHPickerViewController：它是跨进程选择器，不需要相册权限弹窗，
//  注入在微信/设置里都能直接用。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^VCPickerCompletion)(BOOL success, NSString *_Nullable message);

@interface VCPicker : NSObject

/// 用当前 key window 的顶层控制器弹出相册
+ (void)presentWithCompletion:(nullable VCPickerCompletion)completion;

/// 从指定控制器弹出
/// @param staging YES 时把选中的视频放进暂存目录（设置.app 进程用），
///                NO 时直接放进当前 App 沙盒（微信进程里用）
+ (void)presentFromViewController:(UIViewController *)viewController
                          staging:(BOOL)staging
                       completion:(nullable VCPickerCompletion)completion;

/// 当前 key window
+ (UIWindow *_Nullable)keyWindow;

/// 从某个控制器往上找到最顶层的可 present 控制器
+ (UIViewController *_Nullable)topViewControllerFrom:(UIViewController *_Nullable)viewController;

@end

NS_ASSUME_NONNULL_END
