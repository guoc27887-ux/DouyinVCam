//
//  VCPicker.mm
//  WeChatVCam
//

#import "VCPicker.h"
#import "VCVideoStore.h"
#import "VCLog.h"

#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>

@interface VCPicker () <PHPickerViewControllerDelegate>
@property (nonatomic, copy, nullable) VCPickerCompletion completion;
@property (nonatomic, assign) BOOL staging;   // 设置面板进程里选的片子进暂存目录
@end

/// 弹窗期间保住 delegate
static VCPicker *gActivePicker = nil;

@implementation VCPicker

+ (UIWindow *)keyWindow {
    if (@available(iOS 13.0, *)) {
        UIWindow *fallback = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            if (scene.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.hidden || w.windowLevel != UIWindowLevelNormal || !w.rootViewController) continue;
                if (w.isKeyWindow) return w;
                if (!fallback) fallback = w;
            }
        }
        if (fallback) return fallback;
    }
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        if (!w.hidden && w.windowLevel == UIWindowLevelNormal && w.rootViewController) return w;
    }
    return UIApplication.sharedApplication.keyWindow;
}

+ (UIViewController *)topViewControllerFrom:(UIViewController *)vc {
    if (!vc) return nil;
    if (vc.presentedViewController) return [self topViewControllerFrom:vc.presentedViewController];
    if ([vc isKindOfClass:[UINavigationController class]])
        return [self topViewControllerFrom:((UINavigationController *)vc).visibleViewController];
    if ([vc isKindOfClass:[UITabBarController class]])
        return [self topViewControllerFrom:((UITabBarController *)vc).selectedViewController];
    return vc;
}

+ (void)presentWithCompletion:(VCPickerCompletion)completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [self keyWindow];
        UIViewController *root = [self topViewControllerFrom:window.rootViewController];
        if (!root || root.presentedViewController) {
            // 有些界面不允许再弹，等一拍再试一次
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                UIWindow *w2 = [self keyWindow];
                UIViewController *r2 = [self topViewControllerFrom:w2.rootViewController];
                if (!r2 || r2.presentedViewController) {
                    if (completion) completion(NO, @"当前界面无法打开相册，请回到抖音主界面再试");
                    return;
                }
                [self presentFromViewController:r2 staging:NO completion:completion];
            });
            return;
        }
        [self presentFromViewController:root staging:NO completion:completion];
    });
}

+ (void)presentFromViewController:(UIViewController *)viewController
                          staging:(BOOL)staging
                       completion:(VCPickerCompletion)completion {
    if (!viewController) {
        if (completion) completion(NO, @"没有可弹出相册的界面");
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        VCPicker *delegate = [[VCPicker alloc] init];
        delegate.completion = completion;
        delegate.staging = staging;

        PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
        config.filter = [PHPickerFilter videosFilter];
        config.selectionLimit = 1;
        config.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCurrent;

        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
        picker.delegate = delegate;

        gActivePicker = delegate;   // 保住生命周期
        [viewController presentViewController:picker animated:YES completion:nil];
    });
}

#pragma mark - PHPickerViewControllerDelegate

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];

    if (results.count == 0) {
        [self finish:NO message:@"已取消"];
        return;
    }

    PHPickerResult *result = results.firstObject;
    NSItemProvider *provider = result.itemProvider;
    NSString *typeIdentifier = UTTypeMovie.identifier;

    if (![provider hasItemConformingToTypeIdentifier:typeIdentifier]) {
        [self finish:NO message:@"选中的不是视频文件"];
        return;
    }

    __weak VCPicker *weakSelf = self;
    [provider loadFileRepresentationForTypeIdentifier:typeIdentifier
                                    completionHandler:^(NSURL *url, NSError *error) {
        VCPicker *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error || !url) {
            [self finish:NO message:[NSString stringWithFormat:@"读取视频失败：%@",
                                     error.localizedDescription ?: @"未知错误"]];
            return;
        }

        // loadFileRepresentation 给的临时文件只在回调内有效，必须立刻拷贝
        NSError *copyError = nil;
        BOOL ok;
        if (strongSelf.staging) {
            ok = [VCVideoStore stageFromURL:url error:&copyError];
        } else {
            ok = [VCVideoStore importFromURL:url error:&copyError];
        }

        if (ok) {
            [strongSelf finish:YES message:@"已选中视频，虚拟摄像头已启用"];
        } else {
            [strongSelf finish:NO message:[NSString stringWithFormat:@"保存视频失败：%@",
                                           copyError.localizedDescription ?: @"未知错误"]];
        }
    }];
}

- (void)finish:(BOOL)success message:(NSString *)message {
    VCPickerCompletion done = self.completion;
    self.completion = nil;
    if (done) {
        dispatch_async(dispatch_get_main_queue(), ^{ done(success, message); });
    }
    if (gActivePicker == self) gActivePicker = nil;
}

@end
