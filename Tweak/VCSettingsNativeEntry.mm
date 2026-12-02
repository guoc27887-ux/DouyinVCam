//
//  VCSettingsNativeEntry.mm
//  DouyinVCam
//
//  实现说明见头文件。几个求稳原则：
//   - 抖音私有类（AWESettingsViewModel / AWESettingSectionModel /
//     AWESettingItemModel）一律 NSClassFromString 动态取，取不到就放弃原生路径；
//   - 属性读写一律先用运行时查 property 是否存在，再 KVC + @try；
//   - item 优先 copy 现有条目再改标题与 cellTappedBlock；copy 不行就
//     alloc/init 后按属性清单克隆安全属性；再不行就只设最少字段；
//   - section 同理：优先 copy 现有节换 itemArray，否则 alloc/init 只设 itemArray；
//   - 判重三保险：条目对象上的 associated 标记、标识属性等于
//     "DouyinVCam.Settings"、标题等于「抖音虚拟视频」。
//

#import "VCSettingsNativeEntry.h"
#import "VCFloatingButton.h"
#import "VCDiagnostics.h"
#import "VCLog.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <string.h>
#import <substrate.h>

static NSString * const kVCamSettingsIdentifier = @"DouyinVCam.Settings";
static NSString * const kVCamEntryTitle = @"抖音虚拟视频";
static char kVCamNativeItemTagKey;

static BOOL gHookInstalled = NO;
static BOOL gSchemaDumped = NO;
static BOOL gNativeEverSucceeded = NO;

typedef NSArray *(*VCSectionDataArrayIMP)(id, SEL);
static VCSectionDataArrayIMP gOrigSectionDataArray = NULL;

// hook 函数前向声明（定义在本文件末尾的 @implementation 之后）。
static NSArray *VCSettings_sectionDataArrayHook(id self, SEL _cmd);

@interface VCSettingsNativeEntry (Internal)
/// sectionDataArray 的 hook 读到数组后调用：判重、必要时构造我们的一节并放到顶部
/// （0.0.6 起固定 index 1；已有但位置不对就挪过去，不重复加）。
+ (NSArray *)injectIntoSectionDataArray:(NSArray *)sections;
/// 我们的条目所在 section 的下标；不在数组里返回 -1。
+ (NSInteger)indexOfOurSectionInSections:(NSArray *)sections;
@end

#pragma mark - 运行时小工具

/// 沿继承链查 property 是否存在（class_getProperty 只查本类，这里逐级往上）。
static BOOL VCClassHasProperty(Class cls, NSString *name) {
    if (!cls || !name.length) return NO;
    const char *cname = name.UTF8String;
    for (Class c = cls; c; c = class_getSuperclass(c)) {
        if (class_getProperty(c, cname)) return YES;
    }
    return NO;
}

/// 某对象的类（含父类）是否有这个 property。
static BOOL VCObjectHasProperty(id obj, NSString *name) {
    return obj && VCClassHasProperty([obj class], name);
}

/// 安全读：property 存在才走 KVC，全程 @try。
static id VCSafeGet(id obj, NSString *key) {
    if (!obj || !VCObjectHasProperty(obj, key)) return nil;
    @try {
        return [obj valueForKey:key];
    } @catch (NSException *e) {
        return nil;
    }
}

/// 安全写：property 存在才走 KVC，全程 @try。成功返回 YES。
static BOOL VCSafeSet(id obj, NSString *key, id value) {
    if (!obj || !VCObjectHasProperty(obj, key)) return NO;
    @try {
        [obj setValue:value forKey:key];
        return YES;
    } @catch (NSException *e) {
        return NO;
    }
}

/// 类的全部 property 名（沿继承链到 NSObject 为止），用于 schema 自省与克隆。
static NSArray<NSString *> *VCAllPropertyNames(Class cls) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (Class c = cls; c && c != [NSObject class]; c = class_getSuperclass(c)) {
        unsigned int count = 0;
        objc_property_t *props = class_copyPropertyList(c, &count);
        for (unsigned int i = 0; i < count; i++) {
            NSString *name = @(property_getName(props[i]));
            if (![seen containsObject:name]) {
                [seen addObject:name];
                [names addObject:name];
            }
        }
        free(props);
    }
    return names;
}

/// property 是否只读（attributes 里带 ,R）。
static BOOL VCPropertyIsReadOnly(Class cls, NSString *name) {
    const char *cname = name.UTF8String;
    for (Class c = cls; c; c = class_getSuperclass(c)) {
        objc_property_t p = class_getProperty(c, cname);
        if (p) {
            const char *attrs = property_getAttributes(p);
            return attrs && strstr(attrs, ",R") != NULL;
        }
    }
    return YES;   // 查不到就当只读，别碰
}

/// 把任意值压成一句短描述，写日志用。
static NSString *VCShortDescribe(id value) {
    if (!value) return @"(nil)";
    if ([value isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)value;
        if (s.length > 60) s = [[s substringToIndex:60] stringByAppendingString:@"…"];
        return [NSString stringWithFormat:@"\"%@\"", s];
    }
    if ([value isKindOfClass:[NSNumber class]]) return [(NSNumber *)value stringValue];
    if ([value isKindOfClass:[NSArray class]]) {
        return [NSString stringWithFormat:@"<NSArray %lu>", (unsigned long)[(NSArray *)value count]];
    }
    return [NSString stringWithFormat:@"<%@>", NSStringFromClass([value class])];
}

#pragma mark - VCSettingsNativeEntry

@implementation VCSettingsNativeEntry

+ (BOOL)nativeEntryEverSucceeded {
    return gNativeEverSucceeded;
}

#pragma mark hook 安装

+ (void)installHookIfPossible {
    if (gHookInstalled) return;
    if (!dlsym(RTLD_DEFAULT, "MSHookMessageEx")) return;
    Class vmClass = NSClassFromString(@"AWESettingsViewModel");
    if (!vmClass) return;
    SEL sel = @selector(sectionDataArray);
    if (!class_getInstanceMethod(vmClass, sel)) return;
    MSHookMessageEx(vmClass, sel, (IMP)&VCSettings_sectionDataArrayHook,
                    (IMP *)&gOrigSectionDataArray);
    gHookInstalled = YES;
    VCLogAlways(@"设置页原生入口: AWESettingsViewModel.sectionDataArray hook 已安装");
}

#pragma mark 对外入口

+ (BOOL)ensureNativeEntryForSettingsViewController:(UIViewController *)viewController {
    [self installHookIfPossible];
    if (!gHookInstalled) return NO;

    // 取 viewModel：候选键逐个试（抖音私有，存在哪个用哪个）。
    // 先走 property 检查的 KVC；没有 @property 时再退到 respondsToSelector 直调。
    id viewModel = nil;
    for (NSString *key in @[@"viewModel", @"settingsViewModel", @"model"]) {
        viewModel = VCSafeGet(viewController, key);
        if (!viewModel) {
            SEL sel = NSSelectorFromString(key);
            if ([viewController respondsToSelector:sel]) {
                @try {
                    viewModel = ((id (*)(id, SEL))objc_msgSend)(viewController, sel);
                } @catch (NSException *e) {
                    viewModel = nil;
                }
            }
        }
        if (viewModel) break;
    }
    if (!viewModel) return gNativeEverSucceeded;
    if (![viewModel respondsToSelector:@selector(sectionDataArray)]) return gNativeEverSucceeded;

    NSArray *sections = nil;
    @try {
        // 抖音私有类没有头文件，objc_msgSend 直调（经过 hook，读时即注入）
        sections = ((NSArray *(*)(id, SEL))objc_msgSend)(viewModel,
                                                         @selector(sectionDataArray));
    } @catch (NSException *e) {
        sections = nil;
    }
    if (!sections) return gNativeEverSucceeded;
    return [self arrayContainsOurItem:sections];
}

#pragma mark hook 本体

static NSArray *VCSettings_sectionDataArrayHook(id self, SEL _cmd) {
    NSArray *orig = gOrigSectionDataArray ? gOrigSectionDataArray(self, _cmd) : nil;
    return [VCSettingsNativeEntry injectIntoSectionDataArray:orig];
}

+ (NSArray *)injectIntoSectionDataArray:(NSArray *)sections {
    if (!sections) return sections;
    @synchronized (self) {
        if (!gSchemaDumped && sections.count > 0) {
            gSchemaDumped = YES;
            [self dumpSchemaForSections:sections];
        }
        // 0.0.6：我们的节固定放在 index 1，第一节保留原位（可能是搜索/头部区）。
        // 新插入时下标 = MIN(1, count)：空数组插 0，只有一节时插 1（即末尾）。
        // 已在数组里时目标下标 = MIN(1, count-1)：count 含我们的节，
        // count>=2 时目标是 1，count==1 时只能是 0（已在位）。
        NSInteger ourIndex = [self indexOfOurSectionInSections:sections];
        if (ourIndex >= 0) {
            gNativeEverSucceeded = YES;
            NSUInteger target = sections.count >= 2 ? 1 : 0;
            if ((NSUInteger)ourIndex == target) return sections;
            id ourSection = sections[(NSUInteger)ourIndex];
            NSMutableArray *work = [sections isKindOfClass:[NSMutableArray class]]
                ? (NSMutableArray *)sections : [sections mutableCopy];
            [work removeObjectAtIndex:(NSUInteger)ourIndex];
            [work insertObject:ourSection atIndex:MIN(target, work.count)];
            VCLogAlways(@"设置页原生入口: 已把我们的节从 index %ld 挪到 index %lu%@",
                        (long)ourIndex, (unsigned long)target,
                        work == sections ? @"" : @"（副本）");
            return work;
        }
        id section = [self buildOurSectionWithTemplateSections:sections];
        if (!section) {
            VCLogAlways(@"设置页原生入口: 构造 section 失败，本次不注入");
            return sections;
        }
        gNativeEverSucceeded = YES;
        NSUInteger insertIndex = MIN((NSUInteger)1, sections.count);
        if ([sections isKindOfClass:[NSMutableArray class]]) {
            [(NSMutableArray *)sections insertObject:section atIndex:insertIndex];
            VCLogAlways(@"设置页原生入口: 已往 sectionDataArray index %lu 原地插入一节",
                        (unsigned long)insertIndex);
            return sections;
        }
        NSMutableArray *copy = [sections mutableCopy];
        [copy insertObject:section atIndex:MIN(insertIndex, copy.count)];
        VCLogAlways(@"设置页原生入口: 已以副本方式在 index %lu 插入一节（数组不可变）",
                    (unsigned long)insertIndex);
        return copy;
    }
}

+ (NSInteger)indexOfOurSectionInSections:(NSArray *)sections {
    for (NSUInteger i = 0; i < sections.count; i++) {
        id items = VCSafeGet(sections[i], @"itemArray");
        if (![items isKindOfClass:[NSArray class]]) continue;
        for (id item in (NSArray *)items) {
            if ([self itemIsOurs:item]) return (NSInteger)i;
        }
    }
    return -1;
}

#pragma mark 判重

+ (BOOL)itemIsOurs:(id)item {
    if (!item) return NO;
    if (objc_getAssociatedObject(item, &kVCamNativeItemTagKey)) return YES;
    for (NSString *key in @[@"identifier", @"itemIdentifier", @"uniqueIdentifier",
                            @"itemID", @"itemId", @"key"]) {
        id v = VCSafeGet(item, key);
        if ([v isKindOfClass:[NSString class]] && [v isEqualToString:kVCamSettingsIdentifier]) {
            return YES;
        }
    }
    for (NSString *key in @[@"title", @"itemTitle", @"name"]) {
        id v = VCSafeGet(item, key);
        if ([v isKindOfClass:[NSString class]] && [v isEqualToString:kVCamEntryTitle]) {
            return YES;
        }
    }
    return NO;
}

+ (BOOL)arrayContainsOurItem:(NSArray *)sections {
    for (id section in sections) {
        id items = VCSafeGet(section, @"itemArray");
        if (![items isKindOfClass:[NSArray class]]) continue;
        for (id item in (NSArray *)items) {
            if ([self itemIsOurs:item]) return YES;
        }
    }
    return NO;
}

#pragma mark 构造 item / section

+ (id)firstItemInSections:(NSArray *)sections {
    for (id section in sections) {
        id items = VCSafeGet(section, @"itemArray");
        if ([items isKindOfClass:[NSArray class]] && [(NSArray *)items count]) {
            return [(NSArray *)items firstObject];
        }
    }
    return nil;
}

/// 克隆时不碰的属性：块（单独处理）、delegate、视图/格子类、索引类、内省类。
+ (BOOL)propertySafeToClone:(NSString *)name {
    static NSSet<NSString *> *exactSkip;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        exactSkip = [NSSet setWithObjects:
            @"hash", @"superclass", @"description", @"debugDescription",
            @"indexPath", @"sectionIndex", @"delegate", @"cell", @"tableView",
            @"cellTappedBlock", nil];
    });
    if ([exactSkip containsObject:name]) return NO;
    if ([name hasSuffix:@"Block"]) return NO;          // 各种回调块不克隆
    if ([name hasSuffix:@"Delegate"]) return NO;
    return YES;
}

/// 把 tpl 的安全属性克隆到 target（同类或同接口时用）。
+ (void)cloneSafePropertiesFrom:(id)tpl to:(id)target {
    if (!tpl || !target) return;
    for (NSString *name in VCAllPropertyNames([tpl class])) {
        if (![self propertySafeToClone:name]) continue;
        if (VCPropertyIsReadOnly([tpl class], name)) continue;
        if (!VCObjectHasProperty(target, name)) continue;
        id value = VCSafeGet(tpl, name);
        if (value) VCSafeSet(target, name, value);
    }
}

/// 生成一张小图标（绿底圆角 + 白色 video 字形；不行就 "VC" 字样）。
+ (UIImage *)entryIconImage {
    CGFloat side = 60.0;
    CGRect rect = CGRectMake(0, 0, side, side);
    UIImage *result = nil;
    @try {
        UIGraphicsImageRenderer *renderer =
            [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
        result = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            UIBezierPath *bg = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:14.0];
            [[UIColor colorWithRed:0.13 green:0.72 blue:0.36 alpha:1.0] setFill];
            [bg fill];
            UIImage *glyph = nil;
            if (@available(iOS 13.0, *)) glyph = [UIImage systemImageNamed:@"video.fill"];
            if (glyph) {
                UIImage *white = [glyph imageWithTintColor:[UIColor whiteColor]
                                              renderingMode:UIImageRenderingModeAlwaysOriginal];
                CGSize gs = CGSizeMake(30, 22);
                [white drawInRect:CGRectMake((side - gs.width) / 2.0, (side - gs.height) / 2.0,
                                             gs.width, gs.height)];
            } else {
                NSDictionary *attrs = @{
                    NSFontAttributeName: [UIFont systemFontOfSize:20 weight:UIFontWeightBold],
                    NSForegroundColorAttributeName: [UIColor whiteColor],
                };
                [@"VC" drawInRect:CGRectMake(0, 18, side, 24)
                   withAttributes:attrs];
            }
        }];
    } @catch (NSException *e) {
        result = nil;
    }
    return result;
}

+ (id)buildOurItemWithTemplate:(id)tpl {
    id item = nil;

    // 路线 1：copy 现有条目（DY778 同类模型通常可 copy）。
    if (tpl) {
        @try { item = [tpl copy]; } @catch (NSException *e) { item = nil; }
        if (item && [item class] != [tpl class]) item = nil;
    }
    // 路线 2：alloc/init + 克隆安全属性。
    if (!item && tpl) {
        @try { item = [[[tpl class] alloc] init]; } @catch (NSException *e) { item = nil; }
        if (item) [self cloneSafePropertiesFrom:tpl to:item];
    }
    // 路线 3：直接 alloc AWESettingItemModel，只设最少字段。
    if (!item) {
        Class itemClass = NSClassFromString(@"AWESettingItemModel");
        if (itemClass) {
            @try { item = [[itemClass alloc] init]; } @catch (NSException *e) { item = nil; }
        }
    }
    if (!item) return nil;

    // 标题：title / itemTitle / name 里第一个真实存在的。
    for (NSString *key in @[@"title", @"itemTitle", @"name"]) {
        if (VCObjectHasProperty(item, key)) {
            VCSafeSet(item, key, kVCamEntryTitle);
            break;
        }
    }
    // 标识：存在的标识类属性写成我们的标识，判重靠它 + associated 标记。
    for (NSString *key in @[@"identifier", @"itemIdentifier", @"uniqueIdentifier",
                            @"itemID", @"itemId", @"key"]) {
        if (VCObjectHasProperty(item, key)) {
            VCSafeSet(item, key, kVCamSettingsIdentifier);
            break;
        }
    }
    // cellType：有模板就沿用模板的（路线 1/2 已经带过来了）；
    // 路线 3 没模板值时不动它，保持模型默认值。
    // 图标：specificIconImage 存在才设（自己生成）；svgIconImageName 不认识名字，不设。
    if (VCObjectHasProperty(item, @"specificIconImage")) {
        UIImage *icon = [self entryIconImage];
        if (icon) VCSafeSet(item, @"specificIconImage", icon);
    }
    // 可用状态。
    VCSafeSet(item, @"isEnable", @YES);
    // 点击：打开与悬浮按钮同一个菜单。
    if (VCObjectHasProperty(item, @"cellTappedBlock")) {
        void (^tapBlock)(void) = ^{
            [VCFloatingButton showMenu];
        };
        VCSafeSet(item, @"cellTappedBlock", [tapBlock copy]);
    }
    objc_setAssociatedObject(item, &kVCamNativeItemTagKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return item;
}

+ (id)buildOurSectionWithTemplateSections:(NSArray *)sections {
    id templateItem = [self firstItemInSections:sections];
    id item = [self buildOurItemWithTemplate:templateItem];
    if (!item) return nil;

    id section = nil;
    id templateSection = sections.firstObject;
    // 路线 1：copy 现有节，再换 itemArray。
    if (templateSection) {
        @try { section = [templateSection copy]; } @catch (NSException *e) { section = nil; }
        if (section && [section class] != [templateSection class]) section = nil;
        if (section && !VCSafeSet(section, @"itemArray", @[item])) section = nil;
        if (section) {
            // 复制来的节头标题会和原节重复，存在且可写就清掉。
            if (VCObjectHasProperty(section, @"sectionHeaderTitle") &&
                !VCPropertyIsReadOnly([section class], @"sectionHeaderTitle")) {
                @try { [section setValue:nil forKey:@"sectionHeaderTitle"]; }
                @catch (NSException *e) { /* 清不掉就算了，不致命 */ }
            }
        }
    }
    // 路线 2：alloc AWESettingSectionModel，只设 itemArray。
    if (!section) {
        Class sectionClass = NSClassFromString(@"AWESettingSectionModel");
        if (!sectionClass && templateSection) sectionClass = [templateSection class];
        if (sectionClass) {
            @try { section = [[sectionClass alloc] init]; } @catch (NSException *e) { section = nil; }
            if (section && !VCSafeSet(section, @"itemArray", @[item])) section = nil;
        }
    }
    return section;
}

#pragma mark schema 自省（首次拿到非空数组时记一次）

+ (void)dumpSchemaForSections:(NSArray *)sections {
    id section = sections.firstObject;
    if (!section) return;

    NSMutableString *s1 = [NSMutableString stringWithFormat:@"原生schema section类=%@ 属性=[%@]",
        NSStringFromClass([section class]),
        [VCAllPropertyNames([section class]) componentsJoinedByString:@","]];
    id headerTitle = VCSafeGet(section, @"sectionHeaderTitle");
    if (headerTitle) [s1 appendFormat:@" sectionHeaderTitle=%@", VCShortDescribe(headerTitle)];
    id headerHeight = VCSafeGet(section, @"sectionHeaderHeight");
    if (headerHeight) [s1 appendFormat:@" sectionHeaderHeight=%@", VCShortDescribe(headerHeight)];
    id items = VCSafeGet(section, @"itemArray");
    [s1 appendFormat:@" itemArray=%@", VCShortDescribe(items)];
    if (s1.length > 900) s1 = [[s1 substringToIndex:900] mutableCopy];
    VCLogAlways(@"%@", s1);
    [VCDiagnostics recordSettingsProbe:s1];

    id item = [self firstItemInSections:sections];
    if (!item) return;
    NSMutableString *s2 = [NSMutableString stringWithFormat:@"原生schema item类=%@ 属性=[%@]",
        NSStringFromClass([item class]),
        [VCAllPropertyNames([item class]) componentsJoinedByString:@","]];
    for (NSString *key in @[@"title", @"itemTitle", @"name",
                            @"identifier", @"itemIdentifier", @"uniqueIdentifier",
                            @"itemID", @"itemId", @"key",
                            @"cellType", @"colorStyle", @"isEnable", @"svgIconImageName"]) {
        id v = VCSafeGet(item, key);
        if (v) [s2 appendFormat:@" %@=%@", key, VCShortDescribe(v)];
    }
    if (VCObjectHasProperty(item, @"cellTappedBlock")) {
        [s2 appendFormat:@" cellTappedBlock=%@", VCSafeGet(item, @"cellTappedBlock") ? @"(有)" : @"(无)"];
    }
    if (VCObjectHasProperty(item, @"specificIconImage")) {
        [s2 appendFormat:@" specificIconImage=%@", VCSafeGet(item, @"specificIconImage") ? @"(有)" : @"(无)"];
    }
    if (s2.length > 900) s2 = [[s2 substringToIndex:900] mutableCopy];
    VCLogAlways(@"%@", s2);
    [VCDiagnostics recordSettingsProbe:s2];
}

@end
