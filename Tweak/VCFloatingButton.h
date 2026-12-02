//
//  VCFloatingButton.h
//  WeChatVCam
//
//  悬浮按钮 + 三指双击手势（参考 VCAM.dylib 的 UINavigationBar -initWithFrame: + JHDragView）。
//  三指双击：显示 / 隐藏悬浮按钮
//  点按    ：打开分组设置菜单
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface VCFloatingButton : NSObject

/// 在 key window 上装三指双击手势（幂等）
+ (void)installGestureIfNeeded;
/// 根据配置显示 / 隐藏按钮
+ (void)refresh;
+ (void)setVisible:(BOOL)visible;
/// 弹出功能菜单
+ (void)showMenu;
/// 菜单完成或下滑关闭时恢复悬浮按钮
+ (void)menuDidClose;

@end

NS_ASSUME_NONNULL_END
