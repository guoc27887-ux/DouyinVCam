//
//  VCamRootListController.mm
//  WeChatVCamPrefs
//

#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSListItemsController.h>
#import <Preferences/PSTableCell.h>

#import "VCSettings.h"
#import "VCVideoStore.h"
#import "VCPicker.h"

@interface VCamRootListController : PSListController
@end

@implementation VCamRootListController

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;

    NSMutableArray *specs = [NSMutableArray array];

    // ---------- 状态 ----------
    [specs addObject:[self groupWithTitle:@"状态" footer:[self statusText]]];
    [specs addObject:[self switchCell:@"启用虚拟视频" key:@"enabled"]];

    PSSpecifier *pick = [PSSpecifier preferenceSpecifierNamed:@"从相册选择视频"
                                                      target:self
                                                         set:nil
                                                         get:nil
                                                      detail:nil
                                                        cell:PSButtonCell
                                                        edit:nil];
    pick.buttonAction = @selector(pickVideo);
    [specs addObject:pick];

    PSSpecifier *clear = [PSSpecifier preferenceSpecifierNamed:@"清除已选视频"
                                                       target:self
                                                          set:nil
                                                          get:nil
                                                       detail:nil
                                                         cell:PSButtonCell
                                                         edit:nil];
    clear.buttonAction = @selector(clearVideo);
    [specs addObject:clear];

    // ---------- 画面 ----------
    [specs addObject:[self groupWithTitle:@"画面"
                                   footer:@"新安装默认关闭镜像；素材左右反了再开启。竖屏素材会自动适配抖音横向摄像头缓冲区；方向仍不对时再用「额外旋转」。"]];
    [specs addObject:[self switchCell:@"镜像发送画面" key:@"mirrorFrontCamera"]];

    PSSpecifier *scale = [PSSpecifier preferenceSpecifierNamed:@"画面适配"
                                                        target:self
                                                           set:@selector(setPreferenceValue:specifier:)
                                                           get:@selector(readPreferenceValue:)
                                                        detail:[PSListItemsController class]
                                                          cell:PSLinkListCell
                                                          edit:nil];
    scale.properties[@"key"] = @"scaleMode";
    scale.properties[@"validValues"] = @[ @0, @1, @2 ];
    scale.properties[@"validTitles"] = @[ @"填满（裁切边缘）", @"完整显示（留黑边）", @"拉伸铺满" ];
    [specs addObject:scale];

    PSSpecifier *rot = [PSSpecifier preferenceSpecifierNamed:@"额外旋转"
                                                      target:self
                                                         set:@selector(setPreferenceValue:specifier:)
                                                         get:@selector(readPreferenceValue:)
                                                      detail:[PSListItemsController class]
                                                        cell:PSLinkListCell
                                                        edit:nil];
    rot.properties[@"key"] = @"extraRotation";
    rot.properties[@"validValues"] = @[ @0, @90, @180, @270 ];
    rot.properties[@"validTitles"] = @[ @"0°", @"90°", @"180°", @"270°" ];
    [specs addObject:rot];

    // ---------- 声音 ----------
    [specs addObject:[self groupWithTitle:@"声音"
                                   footer:@"开启后将视频原声送入通话，替代麦克风声音；音量作用在视频原声上。"]];
    [specs addObject:[self switchCell:@"仅视频原声（麦克风静音）" key:@"originalAudio"]];

    PSSpecifier *vol = [PSSpecifier preferenceSpecifierNamed:@"原声音量"
                                                      target:self
                                                         set:@selector(setPreferenceValue:specifier:)
                                                         get:@selector(readPreferenceValue:)
                                                      detail:nil
                                                        cell:PSSliderCell
                                                        edit:nil];
    vol.properties[@"key"] = @"originalAudioVolume";
    vol.properties[@"min"] = @0.0;
    vol.properties[@"max"] = @1.0;
    vol.properties[@"default"] = @0.8;
    [specs addObject:vol];

    // ---------- 其他 ----------
    [specs addObject:[self groupWithTitle:@"其他"
                                   footer:@"抖音里三指双击可显示或隐藏悬浮按钮；点按打开分组设置菜单。通话实际画面请以抖音通话为准。"]];
    [specs addObject:[self switchCell:@"显示悬浮按钮" key:@"floatingButtonVisible"]];
    [specs addObject:[self switchCell:@"详细日志" key:@"verboseLog"]];

    _specifiers = specs;
    return _specifiers;
}

#pragma mark - 构造辅助

- (PSSpecifier *)groupWithTitle:(NSString *)title footer:(NSString *)footer {
    PSSpecifier *g = [PSSpecifier groupSpecifierWithName:title];
    if (footer.length) g.properties[@"footerText"] = footer;
    return g;
}

- (PSSpecifier *)switchCell:(NSString *)name key:(NSString *)key {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name
                                                    target:self
                                                       set:@selector(setPreferenceValue:specifier:)
                                                       get:@selector(readPreferenceValue:)
                                                    detail:nil
                                                      cell:PSSwitchCell
                                                      edit:nil];
    s.properties[@"key"] = key;
    return s;
}

- (NSString *)statusText {
    if ([VCVideoStore hasVideo]) {
        unsigned long long size = [VCVideoStore videoSize];
        return [NSString stringWithFormat:@"已选视频：%@（%.1f MB）",
                [VCVideoStore videoPath], (double)size / 1024.0 / 1024.0];
    }
    return @"尚未选择视频。点下面的「从相册选择视频」。";
}

#pragma mark - KVC 桥接

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = specifier.properties[@"key"];
    if (!key.length) return nil;
    @try {
        id v = [[VCSettings sharedSettings] valueForKey:key];
        return v ?: specifier.properties[@"default"];
    } @catch (NSException *e) {
        return specifier.properties[@"default"];
    }
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = specifier.properties[@"key"];
    if (!key.length) return;
    @try {
        [[VCSettings sharedSettings] setValue:value forKey:key];
    } @catch (NSException *e) {
        NSLog(@"[VCam] 写配置失败 %@: %@", key, e.reason);
    }
    [[VCSettings sharedSettings] synchronize];
}

#pragma mark - 按钮

- (void)pickVideo {
    [VCPicker presentFromViewController:self staging:YES completion:^(BOOL success, NSString *message) {
        if (success) {
            [[VCSettings sharedSettings] setEnabled:YES];
            [[VCSettings sharedSettings] synchronize];
        }
        [self reloadSpecifiers];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:(success ? @"已选择" : @"失败")
                                                                      message:message
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }];
}

- (void)clearVideo {
    [VCVideoStore removeVideo];
    [[VCSettings sharedSettings] setEnabled:NO];
    [[VCSettings sharedSettings] synchronize];
    [self reloadSpecifiers];
}

@end
