//
//  VCSettingsEntry.h
//  DouyinVCam
//
//  把插件入口卡片插进抖音 App 自己的「设置」主页顶部
//  （DySkin / Aweme Pro 等插件就是这么做的）。
//  由 DouyinVCam.xm 里 UIViewController -viewDidAppear: 的 hook 调用；
//  内部先用类名做廉价预筛，再节流到主队列做标题 / 表格校验与插入。
//  侦测到的类名会写进诊断（VCLogAlways + VCDiagnostics 探针记录），
//  万一本版没命中，下一版可以按真实类名精确对位。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface VCSettingsEntry : NSObject

/// 任意控制器 viewDidAppear 时调用；非设置页会立即返回。
+ (void)handleViewDidAppear:(UIViewController *)viewController;

@end

NS_ASSUME_NONNULL_END
