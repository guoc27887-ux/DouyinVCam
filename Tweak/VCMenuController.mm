#import "VCMenuController.h"
#import "VCSettings.h"
#import "VCVideoStore.h"
#import "VCFrameProvider.h"
#import "VCDiagnostics.h"
#import "VCPicker.h"
#import "VCFloatingButton.h"

#import <AVFoundation/AVFoundation.h>

typedef NS_ENUM(NSInteger, VCMenuPage) {
    VCMenuPageHome,
    VCMenuPagePicture,
    VCMenuPageSound,
    VCMenuPageDiagnostics,
};

@interface VCMenuController ()
@property (nonatomic, assign) VCMenuPage page;
@property (nonatomic, strong) UITextView *reportView;
@end

@implementation VCMenuController

- (instancetype)init {
    return [self initWithPage:VCMenuPageHome];
}

- (instancetype)initWithPage:(VCMenuPage)page {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) self.page = page;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @[@"虚拟视频", @"画面", @"声音", @"诊断"][self.page];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 50;
    if (self.page == VCMenuPageHome) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];
    }
    if (self.page == VCMenuPageDiagnostics) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
            initWithTitle:@"复制" style:UIBarButtonItemStylePlain target:self action:@selector(copyReport)];
        self.reportView = [[UITextView alloc] initWithFrame:CGRectZero];
        self.reportView.editable = NO;
        self.reportView.selectable = YES;
        self.reportView.scrollEnabled = NO;
        self.reportView.backgroundColor = UIColor.clearColor;
        self.reportView.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        self.reportView.textColor = UIColor.secondaryLabelColor;
        self.reportView.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
        self.tableView.tableHeaderView = self.reportView;
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[VCSettings sharedSettings] synchronize];
    [self.tableView reloadData];
    if (self.page == VCMenuPageDiagnostics) [self refreshReport];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.page != VCMenuPageDiagnostics || !self.reportView) return;
    CGFloat width = self.tableView.bounds.size.width;
    CGSize size = [self.reportView sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    CGFloat height = MAX(size.height, 200);
    if (fabs(self.reportView.frame.size.height - height) > 1 || fabs(self.reportView.frame.size.width - width) > 1) {
        self.reportView.frame = CGRectMake(0, 0, width, height);
        self.tableView.tableHeaderView = self.reportView;
    }
}

- (void)done {
    [self dismissViewControllerAnimated:YES completion:^{ [VCFloatingButton menuDidClose]; }];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    [VCFloatingButton menuDidClose];
}

- (void)refreshReport {
    self.reportView.text = [[VCDiagnostics sharedDiagnostics] report];
    [self.view setNeedsLayout];
}

- (void)copyReport {
    UIPasteboard.generalPasteboard.string = [[VCDiagnostics sharedDiagnostics] report];
    self.navigationItem.rightBarButtonItem.title = @"已复制";
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    switch (self.page) {
        case VCMenuPageHome: return 4;
        case VCMenuPagePicture: return 3;
        case VCMenuPageSound: return 2;
        case VCMenuPageDiagnostics: return 1;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (self.page) {
        case VCMenuPageHome: return (NSInteger[]){2, 2, 1, 2}[section];
        case VCMenuPagePicture: return (NSInteger[]){3, 4, 1}[section];
        case VCMenuPageSound: return (NSInteger[]){1, 1}[section];
        case VCMenuPageDiagnostics: return 1;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    NSArray<NSArray<NSString *> *> *titles = @[
        @[@"视频", @"配置", @"诊断", @"其他"],
        @[@"适配方式", @"额外旋转", @"方向"],
        @[@"通话声音", @"视频原声音量"],
        @[@"操作"]
    ];
    return titles[self.page][section];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.page == VCMenuPageHome && section == 0)
        return [VCVideoStore hasVideo] ? @"当前视频保存在抖音的文稿目录。" : @"请先选择视频，通话时才会替换摄像头画面。";
    if (self.page == VCMenuPagePicture && section == 2)
        return @"这里调整发送给对方的画面。抖音本地小窗可能额外做前摄镜像。";
    if (self.page == VCMenuPageSound && section == 0)
        return @"开启后将视频音轨写入抖音通话音频。";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    VCSettings *s = [VCSettings sharedSettings];
    NSInteger section = path.section, row = path.row;

    if (self.page == VCMenuPageHome) {
        if (section == 0 && row == 0) {
            cell.textLabel.text = @"启用虚拟视频";
            [self addSwitchToCell:cell value:s.enabled action:@selector(enabledChanged:)];
        } else if (section == 0) {
            cell.textLabel.text = @"选择视频";
            cell.detailTextLabel.text = [VCVideoStore hasVideo] ? [VCVideoStore videoPath].lastPathComponent : @"未选择";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (section == 1) {
            cell.textLabel.text = row == 0 ? @"画面" : @"声音";
            cell.detailTextLabel.text = row == 0 ? @[@"填满", @"完整显示", @"拉伸"][MIN(MAX((NSInteger)s.scaleMode, 0), 2)]
                                                   : (s.originalAudio ? @"视频原声" : @"麦克风");
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (section == 2) {
            cell.textLabel.text = @"查看诊断信息";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cell.textLabel.text = row == 0 ? @"移除已选视频" : @"隐藏悬浮按钮";
            if (row == 0) cell.textLabel.textColor = UIColor.systemRedColor;
            if (row == 0 && ![VCVideoStore hasVideo]) {
                cell.textLabel.textColor = UIColor.tertiaryLabelColor;
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            }
        }
    } else if (self.page == VCMenuPagePicture) {
        if (section == 0) {
            cell.textLabel.text = @[@"填满（裁切边缘）", @"完整显示（留黑边）", @"拉伸铺满"][row];
            cell.accessoryType = s.scaleMode == row ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        } else if (section == 1) {
            cell.textLabel.text = [NSString stringWithFormat:@"%ld°", (long)(row * 90)];
            cell.accessoryType = s.extraRotation == row * 90 ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        } else {
            cell.textLabel.text = @"镜像发送画面";
            [self addSwitchToCell:cell value:s.mirrorFrontCamera action:@selector(mirrorChanged:)];
        }
    } else if (self.page == VCMenuPageSound) {
        if (section == 0) {
            cell.textLabel.text = @"使用视频原声";
            [self addSwitchToCell:cell value:s.originalAudio action:@selector(audioChanged:)];
        } else {
            cell.textLabel.text = @"音量";
            UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 170, 32)];
            slider.minimumValue = 0;
            slider.maximumValue = 1;
            slider.value = s.originalAudioVolume;
            slider.enabled = s.originalAudio;
            slider.accessibilityLabel = @"视频原声音量";
            [slider addTarget:self action:@selector(volumeChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = slider;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
    } else {
        cell.textLabel.text = @"刷新诊断";
    }
    return cell;
}

- (void)addSwitchToCell:(UITableViewCell *)cell value:(BOOL)value action:(SEL)action {
    UISwitch *toggle = [[UISwitch alloc] init];
    toggle.on = value;
    [toggle addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
}

- (void)enabledChanged:(UISwitch *)sender {
    [VCSettings sharedSettings].enabled = sender.on;
    [VCFloatingButton refresh];
}

- (void)mirrorChanged:(UISwitch *)sender { [VCSettings sharedSettings].mirrorFrontCamera = sender.on; }
- (void)audioChanged:(UISwitch *)sender {
    [VCSettings sharedSettings].originalAudio = sender.on;
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone];
}
- (void)volumeChanged:(UISlider *)sender { [VCSettings sharedSettings].originalAudioVolume = sender.value; }

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    VCSettings *s = [VCSettings sharedSettings];
    NSInteger section = path.section, row = path.row;
    if (self.page == VCMenuPageHome) {
        if (section == 0 && row == 1) {
            [VCPicker presentFromViewController:self staging:NO completion:^(BOOL success, NSString *message) {
                if (success) {
                    [VCFrameProvider invalidate];
                    [VCSettings sharedSettings].enabled = YES;
                    [VCFloatingButton refresh];
                }
                [self.tableView reloadData];
                if (!success && message.length && ![message isEqualToString:@"已取消"]) {
                    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"选择视频失败" message:message preferredStyle:UIAlertControllerStyleAlert];
                    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
                    [self presentViewController:alert animated:YES completion:nil];
                }
            }];
        } else if (section == 1) {
            [self.navigationController pushViewController:[[VCMenuController alloc] initWithPage:row == 0 ? VCMenuPagePicture : VCMenuPageSound] animated:YES];
        } else if (section == 2) {
            [self.navigationController pushViewController:[[VCMenuController alloc] initWithPage:VCMenuPageDiagnostics] animated:YES];
        } else if (section == 3 && row == 0 && [VCVideoStore hasVideo]) {
            [VCVideoStore removeVideo];
            [VCFrameProvider invalidate];
            s.enabled = NO;
            [VCFloatingButton refresh];
            [tableView reloadData];
        } else if (section == 3 && row == 1) {
            s.floatingButtonVisible = NO;
            [self dismissViewControllerAnimated:YES completion:^{ [VCFloatingButton menuDidClose]; }];
        }
    } else if (self.page == VCMenuPagePicture) {
        if (section == 0) s.scaleMode = (VCScaleMode)row;
        else if (section == 1) s.extraRotation = row * 90;
        else return;
        [tableView reloadSections:[NSIndexSet indexSetWithIndex:section] withRowAnimation:UITableViewRowAnimationNone];
    } else if (self.page == VCMenuPageDiagnostics) {
        [self refreshReport];
    }
}

@end
