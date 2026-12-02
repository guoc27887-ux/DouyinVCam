include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = DouyinVCamPrefs
DouyinVCamPrefs_FILES = VCamRootListController.mm \
                        ../Tweak/VCSettings.mm \
                        ../Tweak/VCVideoStore.mm \
                        ../Tweak/VCPicker.mm
DouyinVCamPrefs_CFLAGS = -fobjc-arc -I$(THEOS_PROJECT_DIR) -I$(THEOS_PROJECT_DIR)/Tweak
DouyinVCamPrefs_CCFLAGS = -std=c++17 -Wno-deprecated-declarations
DouyinVCamPrefs_FRAMEWORKS = UIKit Foundation PhotosUI UniformTypeIdentifiers
DouyinVCamPrefs_PRIVATE_FRAMEWORKS = Preferences
DouyinVCamPrefs_INSTALL_PATH = /Library/PreferenceBundles

include $(THEOS_MAKE_PATH)/bundle.mk
