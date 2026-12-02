//
//  VCSettingsEntry.mm
//  DouyinVCam
//
//  识别判据（满足任一即处理）：
//    A. 精确规则（真机探针实测）：控制器类名恰为名单中的类，
//       且 view 层级里能找到 UITableView —— 不查 title（这类页面的
//       title 是内部名或 nil）。名单：
//         - LCSettingViewController（0.0.3 探针：title="LoadControl"，
//           0.0.2 被标题判据挡掉）
//         - AWESettingsTableViewController（0.0.4 探针：title=nil，
//           dataSource 是它自己，极可能才是主设置页）
//    B. 通用兜底：控制器类名包含 "Setting"、导航标题恰为「设置」、
//       且 view 层级里能找到 UITableView。
//  命中与未命中（类名含 Setting 但两条规则都不符）都会记一条探针日志，
//  同一进程内与上一条相同的探针不重复记；探针按历史列表保留最近 8 条。
//
//  插入方式（0.0.5 起）：
//    - AWESettingsTableViewController 先试「原生数据层」注入
//      （VCSettingsNativeEntry：往 AWESettingsViewModel.sectionDataArray
//      里加一节，学 DY778 的做法）；成功就不用卡片，若此前已插过卡片则撤除，
//      保证同一页面只有一个入口。
//    - 原生没成功、或 LC 页（没有 viewModel 模型）时，退回卡片兜底：
//      不碰抖音自己的 dataSource/delegate，只往 tableHeaderView 里叠一张
//      卡片。原 header 已存在时用纵向容器把原 header 挪到卡片下方，不覆盖；
//      table 上打 associated 标记判重。
//  点卡片走悬浮按钮同一条路：[VCFloatingButton showMenu]。
//

#import "VCSettingsEntry.h"
#import "VCSettingsNativeEntry.h"
#import "VCFloatingButton.h"
#import "VCDiagnostics.h"
#import "VCLog.h"
#import <objc/runtime.h>

static NSString * const kVCamEntryVersion = @"0.0.6";
static char kVCamInjectedKey;
static char kVCamCardContainerKey;
static char kVCamOriginalHeaderKey;
static char kVCamNativeActiveKey;

static const CGFloat kCardHeight     = 52.0;
static const CGFloat kCardTopPad     = 10.0;
static const CGFloat kCardBottomPad  = 8.0;
static const CGFloat kCardSideMargin = 16.0;

@implementation VCSettingsEntry

#pragma mark - 入口（viewDidAppear hook 调用）

+ (void)handleViewDidAppear:(UIViewController *)viewController {
    if (!viewController) return;
    // 廉价预筛：viewDidAppear 全 App 都会走，先用类名挡掉绝大多数。
    NSString *className = NSStringFromClass([viewController class]);
    if (![className containsString:@"Setting"]) return;

    // 节流：0.6 秒内只放行一次重检查（设置页出现是低频事件，足够了）。
    static NSTimeInterval sLastCheck = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - sLastCheck < 0.6) return;
    sLastCheck = now;

    dispatch_async(dispatch_get_main_queue(), ^{
        [self inspectViewController:viewController className:className];
    });
}

#pragma mark - 识别与探针日志

+ (void)inspectViewController:(UIViewController *)vc className:(NSString *)className {
    if (!vc.view.window) return;   // 已不在屏幕上
    NSString *title = vc.navigationItem.title ?: vc.title;
    UITableView *table = [self findTableViewInView:vc.view];
    BOOL titleMatch = [title isEqualToString:@"设置"];
    // 精确规则：名单内的设置页控制器 + 有 table 即命中（title 是内部名或 nil，不查）。
    BOOL exactMatch = ([className isEqualToString:@"LCSettingViewController"] ||
                       [className isEqualToString:@"AWESettingsTableViewController"]) && table != nil;
    BOOL hit = exactMatch || (titleMatch && table);

    NSString *tableDesc = @"(无)";
    if (table) {
        tableDesc = [NSString stringWithFormat:@"%@ ds=%@ delegate=%@",
            NSStringFromClass([table class]),
            table.dataSource ? NSStringFromClass([table.dataSource class]) : @"(nil)",
            table.delegate ? NSStringFromClass([table.delegate class]) : @"(nil)"];
    }

    // AWE 设置页先试原生数据层注入（0.0.5）；成功则不用卡片。
    BOOL isAWEPage = [className isEqualToString:@"AWESettingsTableViewController"];
    BOOL nativeOK = NO;
    if (hit && isAWEPage) {
        nativeOK = [VCSettingsNativeEntry ensureNativeEntryForSettingsViewController:vc];
    }

    NSString *probe = [NSString stringWithFormat:@"vc=%@ title=%@ table=%@ hit=%@",
        className, title ?: @"(nil)", tableDesc,
        hit ? @"YES" : @"NO"];
    if (isAWEPage) {
        probe = [probe stringByAppendingFormat:@" native=%@", nativeOK ? @"YES" : @"NO"];
    }
    static NSString *sLastProbe = nil;
    if (![probe isEqualToString:sLastProbe]) {
        sLastProbe = [probe copy];
        VCLogAlways(@"设置页探测: %@", probe);
        [VCDiagnostics recordSettingsProbe:probe];
    }

    if (!hit) return;
    if (nativeOK) {
        // 原生入口已生效：撤掉可能存在的卡片，保证只有一个入口，再刷新表格。
        objc_setAssociatedObject(table, &kVCamNativeActiveKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self removeCardFromTableView:table];
        [table reloadData];
    } else if (!objc_getAssociatedObject(table, &kVCamNativeActiveKey)) {
        [self injectCardIntoTableView:table];
    }
}

+ (UITableView *)findTableViewInView:(UIView *)root {
    if (!root) return nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger guard = 0;
    while (queue.count && guard++ < 600) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view isKindOfClass:[UITableView class]]) return (UITableView *)view;
        for (UIView *child in view.subviews) [queue addObject:child];
    }
    return nil;
}

#pragma mark - 插入卡片

+ (void)injectCardIntoTableView:(UITableView *)table {
    if (objc_getAssociatedObject(table, &kVCamInjectedKey)) return;   // 判重
    objc_setAssociatedObject(table, &kVCamInjectedKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    CGFloat width = CGRectGetWidth(table.bounds);
    if (width <= 0) width = [UIScreen mainScreen].bounds.size.width;
    CGFloat blockHeight = kCardTopPad + kCardHeight + kCardBottomPad;

    UIView *card = [self buildCardWithWidth:width - 2 * kCardSideMargin];
    card.frame = CGRectMake(kCardSideMargin, kCardTopPad,
                            width - 2 * kCardSideMargin, kCardHeight);

    UIView *existing = table.tableHeaderView;
    CGFloat totalHeight = blockHeight + (existing ? CGRectGetHeight(existing.frame) : 0);
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, totalHeight)];
    container.backgroundColor = [UIColor clearColor];
    container.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [container addSubview:card];
    if (existing) {
        CGRect f = existing.frame;
        f.origin = CGPointMake(0, blockHeight);
        f.size.width = width;
        existing.frame = f;
        existing.autoresizingMask |= UIViewAutoresizingFlexibleWidth;
        [container addSubview:existing];
    }
    table.tableHeaderView = container;
    // 记下容器与原 header，原生注入后来成功时要能干净撤卡（见 removeCardFromTableView）。
    objc_setAssociatedObject(table, &kVCamCardContainerKey, container,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(table, &kVCamOriginalHeaderKey,
                             existing ?: (id)[NSNull null],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    VCLogAlways(@"设置页入口卡片已插入 (table=%@)", NSStringFromClass([table class]));
}

/// 原生数据层注入成功后撤卡：把 tableHeaderView 还原成插入前的原 header。
+ (void)removeCardFromTableView:(UITableView *)table {
    UIView *container = objc_getAssociatedObject(table, &kVCamCardContainerKey);
    if (!container) return;
    if (table.tableHeaderView == container) {
        id original = objc_getAssociatedObject(table, &kVCamOriginalHeaderKey);
        UIView *originalView = [original isKindOfClass:[UIView class]] ? (UIView *)original : nil;
        if (originalView) {
            // 原 header 当初被挪进容器并改过 origin，还原位置。
            CGRect f = originalView.frame;
            f.origin = CGPointMake(0, 0);
            originalView.frame = f;
        }
        table.tableHeaderView = originalView;
    }
    objc_setAssociatedObject(table, &kVCamCardContainerKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(table, &kVCamOriginalHeaderKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(table, &kVCamInjectedKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    VCLogAlways(@"设置页入口卡片已撤除（原生入口生效）");
}

+ (UIView *)buildCardWithWidth:(CGFloat)width {
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, kCardHeight)];
    if (@available(iOS 13.0, *)) {
        card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    } else {
        card.backgroundColor = [UIColor whiteColor];
    }
    card.layer.cornerRadius = 12.0;
    card.layer.masksToBounds = YES;
    card.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    card.userInteractionEnabled = YES;

    // 左侧图标：圆角方块 + video.fill 字形（无字形时退化为 "VC" 文字）
    UIView *iconBox = [[UIView alloc] initWithFrame:CGRectMake(12, (kCardHeight - 30) / 2.0, 30, 30)];
    iconBox.backgroundColor = [UIColor colorWithRed:0.13 green:0.72 blue:0.36 alpha:1.0];
    iconBox.layer.cornerRadius = 8.0;
    iconBox.layer.masksToBounds = YES;
    UIImage *glyph = nil;
    if (@available(iOS 13.0, *)) {
        glyph = [UIImage systemImageNamed:@"video.fill"];
    }
    if (glyph) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:glyph];
        iv.tintColor = [UIColor whiteColor];
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.frame = CGRectInset(iconBox.bounds, 6, 7);
        [iconBox addSubview:iv];
    } else {
        UILabel *t = [[UILabel alloc] initWithFrame:iconBox.bounds];
        t.text = @"VC";
        t.textColor = [UIColor whiteColor];
        t.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
        t.textAlignment = NSTextAlignmentCenter;
        [iconBox addSubview:t];
    }
    [card addSubview:iconBox];

    // 标题
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(54, 0, width - 54 - 86, kCardHeight)];
    title.text = @"抖音虚拟视频";
    title.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    if (@available(iOS 13.0, *)) title.textColor = [UIColor labelColor];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [card addSubview:title];

    // 右侧版本号
    UILabel *version = [[UILabel alloc] initWithFrame:CGRectMake(width - 78, 0, 44, kCardHeight)];
    version.text = kVCamEntryVersion;
    version.font = [UIFont systemFontOfSize:14];
    if (@available(iOS 13.0, *)) version.textColor = [UIColor secondaryLabelColor];
    version.textAlignment = NSTextAlignmentRight;
    version.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [card addSubview:version];

    // 右侧箭头
    UIView *chevronHost = [[UIView alloc] initWithFrame:CGRectMake(width - 30, 0, 18, kCardHeight)];
    chevronHost.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    UIImage *chevron = nil;
    if (@available(iOS 13.0, *)) {
        chevron = [UIImage systemImageNamed:@"chevron.right"];
    }
    if (chevron) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:chevron];
        iv.tintColor = [UIColor colorWithWhite:0.75 alpha:1.0];
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.frame = CGRectMake(3, (kCardHeight - 14) / 2.0, 12, 14);
        [chevronHost addSubview:iv];
    } else {
        UILabel *t = [[UILabel alloc] initWithFrame:chevronHost.bounds];
        t.text = @"›";
        t.font = [UIFont systemFontOfSize:22];
        t.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
        t.textAlignment = NSTextAlignmentCenter;
        [chevronHost addSubview:t];
    }
    [card addSubview:chevronHost];

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleCardTap)];
    [card addGestureRecognizer:tap];
    return card;
}

+ (void)handleCardTap {
    // 与悬浮按钮点按完全同一条展示路径
    [VCFloatingButton showMenu];
}

@end
