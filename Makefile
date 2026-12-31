SHELL := /bin/bash
.DEFAULT_GOAL := all
.DELETE_ON_ERROR:

THEOS ?= $(HOME)/theos
TOOLCHAIN := $(THEOS)/toolchain/linux/iphone
BUILD_DIR := build
ARCHITECTURE ?= armv7
SDK_armv7 := $(THEOS)/sdks/iPhoneOS6.1.sdk
SDK_arm64 := $(THEOS)/sdks/iPhoneOS13.7.sdk
ENGINE_SDK_armv7 := $(THEOS)/sdks/iPhoneOS10.3.sdk
ENGINE_SDK_arm64 := $(THEOS)/sdks/iPhoneOS13.7.sdk
TARGET_armv7 := -target armv7-apple-ios4.3 -mthumb -fblocks
TARGET_arm64 := -target arm64-apple-ios7.0 -fblocks
SDK := $(SDK_$(ARCHITECTURE))
ENGINE_SDK := $(ENGINE_SDK_$(ARCHITECTURE))
TARGET := $(TARGET_$(ARCHITECTURE))
SLICE_DIR := $(BUILD_DIR)/$(ARCHITECTURE)
PROGRAMS := OnegramCore onegram-core-service onegram-core-tunnel
EXTENSION := OnegramCoreTunnel
SAFARI := OnegramCoreSafari.dylib
STATUS_BAR := OnegramCoreStatusBar.dylib
EXTRAS_armv7 := $(SAFARI) $(STATUS_BAR)
EXTRAS_arm64 := $(EXTENSION) $(SAFARI) $(STATUS_BAR)

APP_SOURCES := $(sort $(wildcard app/*.m client/*.m shared/*.m shared/*.c) service/OGDirectNetwork.c)
SERVICE_SOURCES := $(sort $(wildcard service/*.m service/*.c shared/*.m shared/*.c) app/OGAppStatus.m app/OGMark.m app/OGCoreHost.m)
HELPER_SOURCES := $(sort $(wildcard helper/*.c)) shared/OGUpdateManifest.c shared/OGWakeHold.c
ENGINE_SOURCES := $(sort $(wildcard engine/*.m engine/*.c))
SAFARI_SOURCES := $(sort $(wildcard safari/*.c))
SAFARI_LIBRARIES = $(addprefix third_party/lib/$(ARCHITECTURE)/lib,ssl.a crypto.a) $(filter %clang_rt.ios.a,$(RUNTIME))
EXTENSION_SOURCES := $(sort $(wildcard extension/*.m)) shared/OGServiceChannel.m
PLATFORM_SOURCES := $(sort $(wildcard platform/*.m))
LIBRARY_SOURCES := $(sort $(wildcard third_party/quirc/*.c))
COMMON_OBJECTS := $(patsubst %,$(SLICE_DIR)/%.o,$(ENGINE_SOURCES) $(PLATFORM_SOURCES) $(LIBRARY_SOURCES))
APP_OBJECTS := $(patsubst %,$(SLICE_DIR)/%.o,$(APP_SOURCES)) $(COMMON_OBJECTS)
SERVICE_OBJECTS := $(patsubst %,$(SLICE_DIR)/%.o,$(SERVICE_SOURCES)) $(COMMON_OBJECTS)
OBJECTS := $(sort $(APP_OBJECTS) $(SERVICE_OBJECTS))
INCLUDES := -Iapp -Iengine -Iplatform -Ithird_party/telegram -Ithird_party/webrtc -Ithird_party/quirc \
    -Ithird_party/mlkem-native -Ithird_party/include/openssl -Ithird_party/include/tor
LIBRARIES := $(addprefix third_party/lib/$(ARCHITECTURE)/lib,tor.a event.a TgVoipWebrtcIOS6Core.a sodium.a ssl.a crypto.a)
RUNTIME_armv7 := third_party/toolchain/libclang_rt.ios.a third_party/toolchain/libarclite_iphoneos.a
RUNTIME := $(RUNTIME_$(ARCHITECTURE))
FRAMEWORKS := CoreMedia CoreVideo Foundation UIKit CoreFoundation CoreGraphics QuartzCore AVFoundation Security SystemConfiguration CFNetwork CoreTelephony
RESOURCES := $(filter-out %.svg resources/ModeIcons,$(wildcard resources/*))
RESOURCE_FILES := $(shell find resources package -type f)
BUILD := $(shell sed -n '/CFBundleVersion/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' Info.plist)
VERSION := $(shell sed -n '/CFBundleShortVersionString/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' Info.plist)
UPDATE_KEY ?= $(HOME)/.config/onegram-core/update.pem
UPDATE_MANIFEST := $(BUILD_DIR)/core-update.txt
ROOTFUL_DEB := $(BUILD_DIR)/Core_$(VERSION)_iphoneos-arm.deb
ROOTLESS_DEB := $(BUILD_DIR)/Core_$(VERSION)_iphoneos-arm64.deb
ARMV7_PROGRAMS := $(addprefix $(BUILD_DIR)/armv7/,$(PROGRAMS) $(EXTRAS_armv7))
ARM64_PROGRAMS := $(addprefix $(BUILD_DIR)/arm64/,$(PROGRAMS) $(EXTRAS_arm64))

export LD_LIBRARY_PATH := $(TOOLCHAIN)/lib:$(LD_LIBRARY_PATH)
CLANG := "$(TOOLCHAIN)/bin/clang"
APP_FLAGS := -isysroot "$(SDK)" -Os -Wall -Wextra -Werror -Wno-deprecated-declarations

$(SLICE_DIR)/app/%.m.o $(SLICE_DIR)/client/%.m.o $(SLICE_DIR)/service/%.m.o $(SLICE_DIR)/shared/%.m.o: FLAGS := $(APP_FLAGS) -fobjc-arc
$(SLICE_DIR)/service/%.c.o $(SLICE_DIR)/shared/%.c.o: FLAGS := $(APP_FLAGS)
$(SLICE_DIR)/engine/%.o: FLAGS := -isysroot "$(ENGINE_SDK)" -O3 -Werror=objc-method-access
$(SLICE_DIR)/platform/%.o: FLAGS := -isysroot "$(ENGINE_SDK)" -O3 -fobjc-arc
$(SLICE_DIR)/third_party/%.o: FLAGS := -isysroot "$(ENGINE_SDK)" -O3

.PHONY: all clean slice armv7 arm64 release
all: $(ROOTFUL_DEB) $(ROOTLESS_DEB)
release: $(UPDATE_MANIFEST)
$(UPDATE_MANIFEST): $(ROOTFUL_DEB) $(ROOTLESS_DEB) tools/update-manifest
	tools/update-manifest "$(UPDATE_KEY)" "$(VERSION)" "$(BUILD)" $(ROOTFUL_DEB) $(ROOTLESS_DEB) > "$@"
slice: $(addprefix $(SLICE_DIR)/,$(PROGRAMS) $(EXTRAS_$(ARCHITECTURE)))
armv7 arm64:
	@$(MAKE) ARCHITECTURE=$@ slice

$(SLICE_DIR)/%.o: % Makefile
	@mkdir -p "$(@D)"
	@echo "$<"
	@$(CLANG) $(TARGET) $(FLAGS) -std=gnu99 $(INCLUDES) -MMD -MP -c "$<" -o "$@"

ifneq ($(filter slice,$(MAKECMDGOALS)),)
$(SLICE_DIR)/OnegramCore: $(APP_OBJECTS)
$(SLICE_DIR)/onegram-core-service: $(SERVICE_OBJECTS)
$(SLICE_DIR)/OnegramCore $(SLICE_DIR)/onegram-core-service: $(LIBRARIES) $(RUNTIME) Makefile
	$(CLANG) $(TARGET) -isysroot "$(SDK)" -Wl,-dead_strip $(filter %.o,$^) $(LIBRARIES) $(foreach archive,$(RUNTIME),-Wl,-force_load,"$(archive)") \
	    $(addprefix -framework ,$(FRAMEWORKS)) -lobjc -lstdc++ -lz -lresolv -o "$@"
	"$(TOOLCHAIN)/bin/strip" "$@"

$(SLICE_DIR)/onegram-core-tunnel: $(HELPER_SOURCES) $(wildcard helper/*.h shared/*.h) third_party/lib/$(ARCHITECTURE)/libsodium.a Info.plist Makefile
	@mkdir -p "$(@D)"
	$(CLANG) $(TARGET) $(APP_FLAGS) -std=gnu99 -DOGInstalledBuild=$(BUILD) $(HELPER_SOURCES) third_party/lib/$(ARCHITECTURE)/libsodium.a -Wl,-dead_strip -framework CoreFoundation -framework SystemConfiguration -o "$@"
	"$(TOOLCHAIN)/bin/strip" "$@"

$(SLICE_DIR)/$(EXTENSION): $(EXTENSION_SOURCES) $(wildcard extension/*.h shared/*.h) Makefile
	@mkdir -p "$(@D)"
	$(CLANG) -target arm64-apple-ios9.0 -isysroot "$(SDK)" -Os -Wall -Wextra -Werror -Wno-deprecated-declarations -fobjc-arc -fapplication-extension -std=gnu99 $(EXTENSION_SOURCES) \
	    -framework Foundation -framework NetworkExtension -Wl,-e,_NSExtensionMain -Wl,-dead_strip -o "$@"
	"$(TOOLCHAIN)/bin/strip" "$@"

$(SLICE_DIR)/$(SAFARI): $(SAFARI_SOURCES) $(wildcard safari/*.h engine/*Roots.h) $(SAFARI_LIBRARIES) Makefile
	@mkdir -p "$(@D)"
	$(CLANG) $(TARGET) $(APP_FLAGS) -std=gnu99 -fvisibility=hidden -Ithird_party/include/openssl $(SAFARI_SOURCES) $(SAFARI_LIBRARIES) \
	    -dynamiclib -install_name /Library/MobileSubstrate/DynamicLibraries/$(SAFARI) -Wl,-dead_strip -Wl,-exported_symbols_list,/dev/null \
	    -framework CoreFoundation -framework Security -o "$@"
	"$(TOOLCHAIN)/bin/strip" -x "$@"

$(SLICE_DIR)/$(STATUS_BAR): $(wildcard statusbar/*.m) shared/OGStatusBarMode.h Makefile
	@mkdir -p "$(@D)"
	$(CLANG) $(TARGET) $(APP_FLAGS) -std=gnu99 -fvisibility=hidden $(filter %.m,$^) \
	    -dynamiclib -install_name /Library/MobileSubstrate/DynamicLibraries/$(STATUS_BAR) -Wl,-dead_strip -Wl,-exported_symbols_list,/dev/null \
	    -framework Foundation -framework UIKit -framework CoreGraphics -framework QuartzCore -lobjc -o "$@"
	"$(TOOLCHAIN)/bin/strip" -x "$@"
else
$(ARMV7_PROGRAMS): armv7 ;
$(ARM64_PROGRAMS): arm64 ;
endif

$(ROOTFUL_DEB): PREFIX :=
$(ROOTFUL_DEB): SLICES := armv7 arm64
$(ROOTFUL_DEB): FIRMWARE := 4.3
$(ROOTFUL_DEB): SUBSTRATE = $(ROOT_DIR)/Library/MobileSubstrate/DynamicLibraries
$(ROOTFUL_DEB): PACKAGE_ARCHITECTURE := iphoneos-arm
$(ROOTFUL_DEB): $(ARMV7_PROGRAMS) $(ARM64_PROGRAMS)
$(ROOTLESS_DEB): PREFIX := /var/jb
$(ROOTLESS_DEB): SLICES := arm64
$(ROOTLESS_DEB): FIRMWARE := 15.0
$(ROOTLESS_DEB): PACKAGE_ARCHITECTURE := iphoneos-arm64
$(ROOTLESS_DEB): $(ARM64_PROGRAMS)
$(ROOTFUL_DEB) $(ROOTLESS_DEB): ROOT_DIR = $(BUILD_DIR)/root-$(PACKAGE_ARCHITECTURE)
$(ROOTFUL_DEB) $(ROOTLESS_DEB): BUNDLE = $(ROOT_DIR)$(PREFIX)/Applications/OnegramCore.app
$(ROOTFUL_DEB) $(ROOTLESS_DEB): TOOLS = $(ROOT_DIR)$(PREFIX)/usr/libexec
$(ROOTFUL_DEB) $(ROOTLESS_DEB): DAEMONS = $(ROOT_DIR)$(PREFIX)/Library/LaunchDaemons
$(ROOTFUL_DEB) $(ROOTLESS_DEB): FILL = sed -e 's|@PREFIX@|$(PREFIX)|g' -e 's|@VERSION@|$(VERSION)|' -e 's|@BUILD@|$(BUILD)|' -e 's|@ARCHITECTURE@|$(PACKAGE_ARCHITECTURE)|' -e 's|@FIRMWARE@|$(FIRMWARE)|'
$(ROOTFUL_DEB) $(ROOTLESS_DEB): $(RESOURCE_FILES) Info.plist entitlements.plist entitlements-tunnel.plist extension/Info.plist extension/entitlements.plist safari/OnegramCoreSafari.plist statusbar/OnegramCoreStatusBar.plist Makefile
	rm -rf "$(ROOT_DIR)" "$@"
	mkdir -p "$(BUNDLE)/LiveIcon" "$(TOOLS)" "$(DAEMONS)" "$(ROOT_DIR)/DEBIAN"
	cp -R $(RESOURCES) resources/ModeIcons/*.png Info.plist "$(BUNDLE)/"
	"$(TOOLCHAIN)/bin/lipo" -create $(foreach slice,$(SLICES),"$(BUILD_DIR)/$(slice)/OnegramCore") -output "$(BUNDLE)/OnegramCore"
	mkdir -p "$(BUNDLE)/PlugIns/$(EXTENSION).appex"
	cp "$(BUILD_DIR)/arm64/$(EXTENSION)" "$(BUNDLE)/PlugIns/$(EXTENSION).appex/"
	$(FILL) extension/Info.plist > "$(BUNDLE)/PlugIns/$(EXTENSION).appex/Info.plist"
	"$(TOOLCHAIN)/bin/ldid" -Sextension/entitlements.plist -Idev.IllyaGIF.OnegramCore.tunnel "$(BUNDLE)/PlugIns/$(EXTENSION).appex/$(EXTENSION)"
	for tool in onegram-core-service onegram-core-tunnel; do \
	    "$(TOOLCHAIN)/bin/lipo" -create $(foreach slice,$(SLICES),"$(BUILD_DIR)/$(slice)/$$tool") -output "$(TOOLS)/$$tool" || exit 1; \
	done
	mkdir -p "$(ROOT_DIR)$(PREFIX)/usr/bin"
	ln -s ../libexec/onegram-core-service "$(ROOT_DIR)$(PREFIX)/usr/bin/onegram-core"
	for file in package/*.plist; do $(FILL) "$$file" > "$(DAEMONS)/$${file##*/}" || exit 1; done
	for file in control preinst postinst prerm postrm; do $(FILL) "package/$$file" > "$(ROOT_DIR)/DEBIAN/$$file" || exit 1; done
	$(if $(SUBSTRATE),mkdir -p "$(SUBSTRATE)" && cp safari/OnegramCoreSafari.plist statusbar/OnegramCoreStatusBar.plist "$(SUBSTRATE)/" && \
	    for library in $(SAFARI) $(STATUS_BAR); do \
	        "$(TOOLCHAIN)/bin/lipo" -create $(foreach slice,$(SLICES),"$(BUILD_DIR)/$(slice)/$$library") -output "$(SUBSTRATE)/$$library" && "$(TOOLCHAIN)/bin/ldid" -S "$(SUBSTRATE)/$$library" || exit 1; \
	    done)
	"$(TOOLCHAIN)/bin/ldid" -Sentitlements.plist "$(BUNDLE)/OnegramCore"
	"$(TOOLCHAIN)/bin/ldid" -Sentitlements.plist "$(TOOLS)/onegram-core-service"
	"$(TOOLCHAIN)/bin/ldid" -Sentitlements-tunnel.plist "$(TOOLS)/onegram-core-tunnel"
	find "$(ROOT_DIR)" -type d -exec chmod 755 {} +
	find "$(ROOT_DIR)" -type f -exec chmod 644 {} +
	chmod 755 "$(BUNDLE)/PlugIns/$(EXTENSION).appex/$(EXTENSION)" "$(BUNDLE)/OnegramCore" "$(TOOLS)"/* "$(ROOT_DIR)"/DEBIAN/p*
	dpkg-deb --root-owner-group -Zgzip -b "$(ROOT_DIR)" "$@"

clean:
	rm -rf "$(BUILD_DIR)"

-include $(OBJECTS:.o=.d)
