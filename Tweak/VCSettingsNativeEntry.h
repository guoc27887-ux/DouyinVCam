//
//  VCSettingsNativeEntry.h
//  DouyinVCam
//
//  设置页入口的「原生数据层」做法（0.0.5 新增，学 DY778）：
//  抖音设置页是数据模型驱动 —— AWESettingsTableViewController 渲染
//  AWESettingsViewModel 的 sectionDataArray（AWESettingSectionModel 数组，
//  每节 itemArray 装 AWESettingItemModel）。DY778 就是往这个数组里注入
//  自己的一节（条目标识 "DY778.Settings"，点开自家设置页）。
//
//  本类 hook AWESettingsViewModel 的 -sectionDataArray 读取路径：
//  每次读到数组时先扫描判重，没有我们的条目就构造一节插入进去
// （标识 "DouyinVCam.Settings"，cellTappedBlock 打开现有菜单）。
//  0.0.6 起我们的节固定放在 index 1（第一节保留原位）；
//  已在数组里但位置不对时挪过去，不重复加。
//  所有抖音私有类的访问都走运行时自省 + @try，属性存在才设，宁可少设不可崩。
//  首次拿到非空数组时把第一个 section / item 的类名、属性清单和
//  主要属性值写进探针历史（VCDiagnostics recordSettingsProbe），
//  万一本版插入失败，下一版靠这份 schema 精确修。
//
//  与 VCSettingsEntry 的分工：设置页命中时先试原生，原生没成功
//  才退回 tableHeaderView 卡片；同一页面只出现一个入口。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface VCSettingsNativeEntry : NSObject

/// 在 AWESettingsTableViewController 出现时调用：
/// 装 sectionDataArray 的 hook、取该控制器的 viewModel 触发一次读取，
/// 并校验我们的条目是否已经在数组里。成功返回 YES。
+ (BOOL)ensureNativeEntryForSettingsViewController:(UIViewController *)viewController;

/// 是否曾经成功注入过（供 VCSettingsEntry 决定是否还要走卡片兜底）。
+ (BOOL)nativeEntryEverSucceeded;

@end

NS_ASSUME_NONNULL_END
