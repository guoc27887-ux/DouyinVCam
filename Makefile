THEOS ?= $(HOME)/theos
ARCHS = arm64 arm64e
TARGET = iphone:clang:16.5:15.0
THEOS_PACKAGE_SCHEME ?= rootless
FINALPACKAGE = 1
DEBUG = 0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = DouyinVCam
DouyinVCam_FILES = Tweak/DouyinVCam.xm \
                   Tweak/VCSettings.mm \
                   Tweak/VCVideoStore.mm \
                   Tweak/VCFrameProvider.mm \
                   Tweak/VCMediaClock.mm \
                   Tweak/VCVideoSampleCursor.mm \
                   Tweak/VCAudioMixer.mm \
                   Tweak/VCHookInstaller.mm \
                   Tweak/VCMenuController.mm \
                   Tweak/VCPicker.mm \
                   Tweak/VCFloatingButton.mm \
                   Tweak/VCSettingsEntry.mm \
                   Tweak/VCSettingsNativeEntry.mm \
                   Tweak/VCDiagnostics.mm
DouyinVCam_CFLAGS = -fobjc-arc -I$(THEOS_PROJECT_DIR) -I$(THEOS_PROJECT_DIR)/Tweak
DouyinVCam_CCFLAGS = -std=c++17 -Wno-deprecated-declarations
DouyinVCam_FRAMEWORKS = Foundation UIKit AVFoundation CoreMedia CoreVideo CoreGraphics QuartzCore CoreImage Photos PhotosUI
DouyinVCam_PRIVATE_FRAMEWORKS = MobileCoreServices
DouyinVCam_WEAK_FRAMEWORKS = CydiaSubstrate

# CydiaSubstrate 弱链接：即使注入环境没有 Substrate，
# 也只是插件不生效，不会让抖音启动即崩。代码里会先判空再调用。

# roothide：Theos 只为 rootless 自动补 rpath，缺了会导致目标 App 启动即崩
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
DouyinVCam_LDFLAGS += -Wl,-rpath,@loader_path/.jbroot/Library/Frameworks \
                      -Wl,-rpath,@loader_path/.jbroot/usr/lib
endif

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += Preferences
include $(THEOS_MAKE_PATH)/aggregate.mk

before-package::
	find "$(THEOS_STAGING_DIR)" -type f -name '*.plist' -exec chmod 644 {} +

# 注意：Theos 在 internal-package 阶段会把 staging 里的 plist 统一转成二进制格式，
# 这是标准行为，MobileSubstrate / ElleKit / roothide 都能正常读，不要试图改回 XML。

after-install::
	install.exec "killall -9 Aweme 2>/dev/null; exit 0"
