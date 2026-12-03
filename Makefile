TARGET := iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless
ARCHS = arm64 arm64e
ifeq ($(THEOS_PACKAGE_SCHEME),)
TARGET := iphone:clang:latest:14.0
endif
INSTALL_TARGET_PROCESSES = WeChat

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = WeChatX
WeChatX_FILES = Tweak.x Artwork.S WCXConfig.m WCXDiagnostics.m WCXAboutSection.m WCGSupportPanel.m WCXLogViewerViewController.m WCXSettingsViewController.m WCXContentPopManager.m WCXInviteHideManager.m
WeChatX_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Werror=unguarded-availability-new
ifneq ($(FINALPACKAGE),1)
WeChatX_CFLAGS += -DWCX_DEV_BUILD=1
endif
WeChatX_FRAMEWORKS = UIKit QuartzCore
WeChatX_LOGOS_DEFAULT_GENERATOR = internal

ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
WeChatX_LDFLAGS += -Wl,-rpath,@loader_path/.jbroot/Library/Frameworks -Wl,-rpath,@loader_path/.jbroot/usr/lib
endif

before-package::
	@if [ -z "$(THEOS_PACKAGE_SCHEME)" ]; then \
		sed -i '' -e 's/^Architecture:.*/Architecture: iphoneos-arm/' -e 's/firmware (>= 15.0)/firmware (>= 14.0)/' "$(THEOS_STAGING_DIR)/DEBIAN/control"; \
	fi
	@if [ "$(THEOS_PACKAGE_SCHEME)" = roothide ]; then \
		sed -i '' -e 's/^Package:.*/Package: com.solhk.wechatx.roothide/' -e 's/^Architecture:.*/Architecture: iphoneos-arm64e/' -e 's/^Name:.*/Name: WeChatX (Roothide)/' "$(THEOS_STAGING_DIR)/DEBIAN/control"; \
	fi

include $(THEOS_MAKE_PATH)/tweak.mk
