//
//  VCFloatingButton.mm
//  WeChatVCam
//

#import "VCFloatingButton.h"
#import "VCSettings.h"
#import "VCVideoStore.h"
#import "VCPicker.h"
#import "VCFrameProvider.h"
#import "VCLog.h"
#import "VCMenuController.h"

static UIButton *gButton = nil;
static BOOL gGestureInstalled = NO;
static BOOL gMenuOpen = NO;
static NSString * const kPositionXKey = @"floatingButtonX";
static NSString * const kPositionYKey = @"floatingButtonY";

static CGPoint VCClampedButtonOrigin(CGPoint origin, CGSize buttonSize, UIWindow *window) {
    UIEdgeInsets safe = window.safeAreaInsets;
    CGRect bounds = window.bounds;
    origin.x = MAX(CGRectGetMinX(bounds) + 4,
                   MIN(CGRectGetMaxX(bounds) - buttonSize.width - 4, origin.x));
    origin.y = MAX(CGRectGetMinY(bounds) + safe.top + 4,
                   MIN(CGRectGetMaxY(bounds) - safe.bottom - buttonSize.height - 4, origin.y));
    return origin;
}

@implementation VCFloatingButton

#pragma mark - 三指双击

+ (void)installGestureIfNeeded {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [VCPicker keyWindow];
        if (!window) return;

        for (UIGestureRecognizer *g in window.gestureRecognizers) {
            if ([g isKindOfClass:[UITapGestureRecognizer class]]) {
                UITapGestureRecognizer *t = (UITapGestureRecognizer *)g;
                if (t.numberOfTapsRequired == 2 && t.numberOfTouchesRequired == 3) return;   // 已装
            }
        }

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                             action:@selector(handleThreeFingerDoubleTap:)];
        tap.numberOfTapsRequired = 2;
        tap.numberOfTouchesRequired = 3;
        tap.cancelsTouchesInView = NO;
        [window addGestureRecognizer:tap];
        gGestureInstalled = YES;
        VCLog(@"三指双击手势已安装");
        [self refresh];
    });
}

+ (void)handleThreeFingerDoubleTap:(UITapGestureRecognizer *)sender {
    VCSettings *s = [VCSettings sharedSettings];
    s.floatingButtonVisible = !s.floatingButtonVisible;
    [self refresh];
    [self toast:s.floatingButtonVisible ? @"虚拟视频按钮已显示" : @"虚拟视频按钮已隐藏"];
}

#pragma mark - 悬浮按钮

+ (void)refresh {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [VCPicker keyWindow];
        if (!window) return;

        BOOL shouldShow = [VCSettings sharedSettings].floatingButtonVisible;
        if (!shouldShow) {
            [gButton removeFromSuperview];
            gButton = nil;
            return;
        }
        if (!gButton) {
            [self createButtonInWindow:window];
        } else if (gButton.superview != window) {
            [gButton removeFromSuperview];
            [window addSubview:gButton];
        }
        CGRect frame = gButton.frame;
        frame.origin = VCClampedButtonOrigin(frame.origin, frame.size, window);
        gButton.frame = frame;
        [window bringSubviewToFront:gButton];
        gButton.hidden = gMenuOpen;
        [self updateAppearance];
    });
}

+ (void)setVisible:(BOOL)visible {
    [VCSettings sharedSettings].floatingButtonVisible = visible;
    [self refresh];
}

+ (void)createButtonInWindow:(UIWindow *)window {
    CGFloat size = 46.0;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(12, 160, size, size);
    b.layer.cornerRadius = size / 2.0;
    b.layer.masksToBounds = YES;
    b.layer.borderWidth = 1.5;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    b.alpha = 0.85;

    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:@"com.sahil.douyinvcam"];
    CGFloat x = [d objectForKey:kPositionXKey] ? [d doubleForKey:kPositionXKey] : 12;
    CGFloat y = [d objectForKey:kPositionYKey] ? [d doubleForKey:kPositionYKey] : 160;
    CGRect frame = b.frame;
    frame.origin = VCClampedButtonOrigin(CGPointMake(x, y), frame.size, window);
    b.frame = frame;

    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    pan.delaysTouchesBegan = NO;
    [b addGestureRecognizer:pan];
    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showMenu)];
    [tap requireGestureRecognizerToFail:pan];
    [b addGestureRecognizer:tap];

    gButton = b;
    [window addSubview:b];
}

+ (void)updateAppearance {
    if (!gButton) return;
    BOOL on = [VCSettings sharedSettings].enabled;
    BOOL hasVideo = [VCVideoStore hasVideo];
    UIColor *color = (on && hasVideo) ? [UIColor colorWithRed:0.13 green:0.72 blue:0.36 alpha:1.0]
                                      : [UIColor colorWithWhite:0.25 alpha:1.0];
    gButton.backgroundColor = color;
    [gButton setTitle:hasVideo ? (on ? @"VCAM" : @"OFF") : @"选片"
             forState:UIControlStateNormal];
    gButton.alpha = hasVideo ? 0.9 : 0.75;
    gButton.accessibilityLabel = @"虚拟视频菜单";
}

#pragma mark - 交互

/// 用系统分组列表显示一级菜单，画面、声音、诊断进入各自页面。
+ (void)showMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = gButton.window ?: [VCPicker keyWindow];
        if (!window) return;
        UIViewController *presenter = [VCPicker topViewControllerFrom:window.rootViewController];
        if (!presenter || [presenter isKindOfClass:[VCMenuController class]] ||
            [presenter isKindOfClass:[UIAlertController class]]) return;
        VCMenuController *root = [[VCMenuController alloc] init];
        UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:root];
        navigation.modalPresentationStyle = UIModalPresentationPageSheet;
        navigation.presentationController.delegate = root;
        gMenuOpen = YES;
        gButton.hidden = YES;
        [presenter presentViewController:navigation animated:YES completion:nil];
    });
}

+ (void)menuDidClose {
    gMenuOpen = NO;
    [self refresh];
}

+ (void)handlePan:(UIPanGestureRecognizer *)g {
    UIWindow *window = (UIWindow *)gButton.superview;
    if (!window) return;
    CGPoint t = [g translationInView:window];
    [g setTranslation:CGPointZero inView:window];
    CGPoint center = gButton.center;
    center.x += t.x;
    center.y += t.y;
    CGPoint origin = CGPointMake(center.x - gButton.bounds.size.width / 2.0,
                                 center.y - gButton.bounds.size.height / 2.0);
    CGRect frame = gButton.frame;
    frame.origin = VCClampedButtonOrigin(origin, frame.size, window);
    gButton.frame = frame;

    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:@"com.sahil.douyinvcam"];
        [d setDouble:frame.origin.x forKey:kPositionXKey];
        [d setDouble:frame.origin.y forKey:kPositionYKey];
        [d synchronize];
    }
}

#pragma mark - 小提示

+ (void)toast:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [VCPicker keyWindow];
        if (!window) return;

        UILabel *label = [[UILabel alloc] init];
        label.text = text;
        label.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        label.textColor = [UIColor whiteColor];
        label.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.78];
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 0;
        label.layer.cornerRadius = 10;
        label.layer.masksToBounds = YES;
        label.alpha = 0;

        CGSize maxSize = CGSizeMake(window.bounds.size.width - 80, CGFLOAT_MAX);
        CGRect rect = [label.text boundingRectWithSize:maxSize
                                               options:NSStringDrawingUsesLineFragmentOrigin
                                            attributes:@{ NSFontAttributeName : label.font }
                                               context:nil];
        CGFloat w = ceil(rect.size.width) + 28;
        CGFloat h = ceil(rect.size.height) + 18;
        label.frame = CGRectMake((window.bounds.size.width - w) / 2.0,
                                 window.bounds.size.height - h - 120,
                                 w, h);
        [window addSubview:label];

        [UIView animateWithDuration:0.2 animations:^{ label.alpha = 1.0; } completion:^(BOOL finished) {
            [UIView animateWithDuration:0.3 delay:1.6 options:0 animations:^{
                label.alpha = 0.0;
            } completion:^(BOOL finished2) {
                [label removeFromSuperview];
            }];
        }];
    });
}

@end
