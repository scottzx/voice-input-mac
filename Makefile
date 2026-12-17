# transcribe.cpp 源码树，只有 `make native`（从源码重编 xcframework）才需要。
# 日常 `make app` / `make test` 直接复用 TranscribeKit 自带的预编译框架。
# 覆盖方式：make native TRANSCRIBE_CPP=/path/to/transcribe.cpp
TRANSCRIBE_CPP_CANDIDATES := vendor/transcribe.cpp \
	../../_archive/1agents_app/reference_repo/transcribe.cpp \
	$(HOME)/Documents/01-开发项目/一芥产品/voice_type/transcribe.cpp
TRANSCRIBE_CPP ?= $(shell for d in $(TRANSCRIBE_CPP_CANDIDATES); do \
	if [ -f "$$d/include/transcribe.h" ]; then (cd "$$d" && pwd); break; fi; done)
TRANSCRIBEKIT ?= $(abspath ../../../一芥产品/voice_type/Vendor/TranscribeKit)
XCFRAMEWORK := $(CURDIR)/Vendor/TranscribeCpp.xcframework
# 打进 .app 的框架：本地编出来的优先，否则用 TranscribeKit 自带的 xcframework。
BUNDLE_XCFRAMEWORK := $(firstword $(wildcard $(XCFRAMEWORK) $(TRANSCRIBEKIT)/Vendor/TranscribeCpp.xcframework))
APP := $(CURDIR)/VoiceInputMac.app
# 所有目标共用同一个 configuration 与 scratch 目录：一次编译只产出一套可覆盖的
# 产物，不再让 Debug / Release 两棵树各自滚存。
SCRATCH := $(CURDIR)/.build
CONFIG := release
SWIFT_FLAGS := --configuration $(CONFIG) --scratch-path $(SCRATCH)
# SwiftPM 在 scratch 根目录留一个与 configuration 同名的符号链接指向真正的
# 产物目录（out/Products/Release），走这个链接就不用关心它的大小写与布局。
BIN_DIR := $(SCRATCH)/$(CONFIG)
IOS_DERIVED := $(CURDIR)/tmp/ios-derived
export TRANSCRIBE_CPP

DEVELOPER_ID_APPLICATION ?= Developer ID Application: XIAOFENG ZENG (3HJ3R6SXAL)
DMG := $(CURDIR)/dist/VoiceInputMac-$(shell /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist 2>/dev/null || echo 0.0.0).dmg

.PHONY: all setup-llama ios-proj ios-build ios-deploy ios-ipa ios-ota ios-testflight native vendor app test run install dmg signed-dmg notarize release-dmg prune clean

all: app

setup-llama:
	./scripts/fetch_llama_xcframework.sh "$(CURDIR)/Vendor/llama.xcframework"

ios-proj: setup-llama
	python3 scripts/generate_ios_xcodeproj.py

ios-build: ios-proj
	xcodebuild -project iOS/VoiceInputiOS.xcodeproj -scheme VoiceInputiOS -destination 'generic/platform=iOS' -derivedDataPath "$(IOS_DERIVED)" build CODE_SIGNING_ALLOWED=NO

IOS_DEVICE_UDID ?= 00008130-00063D581AFA001C
ios-deploy: ios-proj
	mkdir -p "$$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
	cp -f "/Users/scott/Documents/11-基础设施/ios-dev-signing/profiles/"*.mobileprovision "$$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/" 2>/dev/null || true
	xcodebuild -project iOS/VoiceInputiOS.xcodeproj -scheme VoiceInputiOS -configuration Debug -destination "generic/platform=iOS" -derivedDataPath "$(IOS_DERIVED)" build
	xcrun devicectl device install app --timeout 30 --device "$(IOS_DEVICE_UDID)" "$(IOS_DERIVED)/Build/Products/Debug-iphoneos/VoiceInputiOS.app"
	xcrun devicectl device process launch --timeout 30 --device "$(IOS_DEVICE_UDID)" work.1agents.VoiceInput

IOS_OTA_BASE_URL ?= https://scott-mac.tailfb4720.ts.net:8466
IOS_OTA_DEVICE_FAMILY ?= 1,2
IOS_OTA_ARCHIVE ?= $(CURDIR)/tmp/ios-ota/VoiceInputiOS.xcarchive
IOS_OTA_EXPORT ?= $(CURDIR)/tmp/ios-ota/export
IOS_OTA_UNPACK ?= $(CURDIR)/tmp/ios-ota/unpack
IOS_MARKETING_VERSION ?= 1.0.0
IOS_BUILD_NUMBER ?= $(shell date +%Y%m%d%H%M)

# OTA 网页分发必须用 Apple Distribution 发行证书签名：开发证书签的包在设备上
# 会报「无法验证完整性」。这里走 archive + exportArchive，导出的是 App Store
# 描述文件，不限制设备 UDID，iPad 无需先注册开发者账号。
ios-ipa: ios-proj
	IOS_TARGETED_DEVICE_FAMILY="$(IOS_OTA_DEVICE_FAMILY)" \
	IOS_BUILD_NUMBER="$(IOS_BUILD_NUMBER)" \
	IOS_MARKETING_VERSION="$(IOS_MARKETING_VERSION)" \
		python3 scripts/generate_ios_xcodeproj.py
	mkdir -p "$$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
	cp -f "/Users/scott/Documents/11-基础设施/ios-dev-signing/profiles/"*.mobileprovision "$$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/" 2>/dev/null || true
	rm -rf "$(IOS_OTA_ARCHIVE)" "$(IOS_OTA_EXPORT)"
	mkdir -p "$(dir $(IOS_OTA_ARCHIVE))"
	xcodebuild -project iOS/VoiceInputiOS.xcodeproj -scheme VoiceInputiOS -configuration Release \
		-destination "generic/platform=iOS" -derivedDataPath "$(CURDIR)/tmp/ios-ota-derived" \
		-archivePath "$(IOS_OTA_ARCHIVE)" archive
	@set -a; [ -f /Users/scott/.appstoreconnect/voiceinput.env ] && . /Users/scott/.appstoreconnect/voiceinput.env; \
	 [ -f "/Users/scott/Documents/11-基础设施/app-store-connect/voiceinput.env" ] && . "/Users/scott/Documents/11-基础设施/app-store-connect/voiceinput.env"; \
	 set +a; \
	 xcodebuild -exportArchive -archivePath "$(IOS_OTA_ARCHIVE)" -exportPath "$(IOS_OTA_EXPORT)" \
		-exportOptionsPlist iOS/ExportOptions-OTA.plist -allowProvisioningUpdates \
		-authenticationKeyPath "$$ASC_KEY_PATH" -authenticationKeyID "$$ASC_KEY_ID" -authenticationKeyIssuerID "$$ASC_ISSUER_ID"
	rm -rf "$(IOS_OTA_UNPACK)" && mkdir -p "$(IOS_OTA_UNPACK)"
	unzip -q -o "$(IOS_OTA_EXPORT)/VoiceInputiOS.ipa" -d "$(IOS_OTA_UNPACK)"
	./scripts/verify_no_dev_capture.sh "$(IOS_OTA_UNPACK)/Payload/VoiceInputiOS.app/VoiceInputiOS" "$(IOS_OTA_UNPACK)/Payload/VoiceInputiOS.app/PlugIns/VoiceInputKeyboard.appex/VoiceInputKeyboard"
	python3 scripts/package_ios_ipa.py --app "$(IOS_OTA_UNPACK)/Payload/VoiceInputiOS.app" --out-dir "$(CURDIR)/dist/ios-ota" --base-url "$(IOS_OTA_BASE_URL)"

# 注册设备并创建 Ad Hoc 描述文件（itms-services 网页分发要求描述文件列出设备 UDID）。
# 用法：make ios-adhoc-profile UDID=<设备UDID> [UDID2=...]
ios-adhoc-profile:
	python3 scripts/create_adhoc_profile.py $(foreach d,$(UDID),--udid $(d)) --name "VoiceInput iOS OTA AdHoc"

ios-ota: ios-ipa
	tailscale serve --bg --https=8466 http://127.0.0.1:18466

ios-testflight:
	./scripts/publish_testflight.sh

vendor:
	@if [ -z "$(TRANSCRIBE_CPP)" ]; then \
		echo "error: transcribe.cpp source not found. Set TRANSCRIBE_CPP=/path/to/transcribe.cpp (only make native needs it)." >&2; \
		exit 1; \
	fi
	mkdir -p vendor
	ln -sfn "$(TRANSCRIBE_CPP)" vendor/transcribe.cpp
	ln -sfn "$(TRANSCRIBE_CPP)/bindings/swift" vendor/transcribe-cpp

native: vendor
	./scripts/build_macos_xcframework.sh "$(XCFRAMEWORK)"

$(XCFRAMEWORK):
	$(MAKE) native

app: setup-llama
	swift build $(SWIFT_FLAGS) --product VoiceInputMac
	TRANSCRIBE_XCFRAMEWORK_PATH="$(BUNDLE_XCFRAMEWORK)" LLAMA_XCFRAMEWORK_PATH="$(CURDIR)/Vendor/llama.xcframework" ./scripts/bundle_app.sh "$(BIN_DIR)/VoiceInputMac" "$(APP)"
	@if [ "$(CONFIG)" = "release" ]; then ./scripts/verify_no_dev_capture.sh "$(APP)/Contents/MacOS/VoiceInputMac"; fi
	@$(MAKE) prune

test:
	swift test $(SWIFT_FLAGS)
	@$(MAKE) prune

# 覆盖式收尾，只留当前 configuration 这一份：
# - 其它 configuration 的 Products 树（历史遗留的 Debug 树约 218MB）
# - 预编译第三方框架的 dSYM（llama.dSYM 单个 147MB，每次编译重新生成，本机
#   没有 llama.cpp / transcribe.cpp 源码可对，纯占盘）
# - 上一轮编译遗留、本次没有再引用的模块缓存副本（同一模块会按 flag 组合
#   留下多份 .pcm）
# 自己的 VoiceInputMac.dSYM 保留，崩溃仍可符号化。
prune:
	@if [ -d "$(SCRATCH)/out/Products" ]; then \
		find "$(SCRATCH)/out/Products" -mindepth 1 -maxdepth 1 -type d ! -iname '$(CONFIG)' -exec rm -rf {} + ; \
	fi 2>/dev/null || true
	@rm -rf "$(SCRATCH)/out/Products"/*/llama.dSYM "$(SCRATCH)/out/Products"/*/CTranscribe.dSYM
	@for d in SDKStatCaches.noindex; do \
		if [ -d "$(SCRATCH)/out/$$d" ]; then find "$(SCRATCH)/out/$$d" -mindepth 1 -mtime +0 -delete 2>/dev/null; fi; \
	done || true
	@# 模块缓存会按 flag 组合为同一个模块留下多份 .pcm（实测 471 个文件只对应 79
	@# 个模块）。按修改时间排序，每种模块只保留最新的一份，其余覆盖式删除。
	@if [ -d "$(SCRATCH)/out/SDKExplicitPrecompiledModules" ]; then \
		cd "$(SCRATCH)/out/SDKExplicitPrecompiledModules" \
			&& ls -t1 *.pcm 2>/dev/null \
			| awk '{n=$$1; sub(/-[0-9A-Z]*\.pcm$$/,"",n); if(!(n in keep)){keep[n]=1; next} print}' \
			| xargs rm -f; \
	fi || true
	@if [ -d "$(SCRATCH)/out/ModuleCache.noindex" ]; then \
		find "$(SCRATCH)/out/ModuleCache.noindex" -name '*.pcm' -print0 | xargs -0 ls -t1 2>/dev/null \
			| awk '{n=$$1; sub(/.*\//,"",n); sub(/-[0-9A-Z]*\.pcm$$/,"",n); if(!(n in keep)){keep[n]=1; next} print}' \
			| xargs rm -f; \
		find "$(SCRATCH)/out/ModuleCache.noindex" -mindepth 1 -type d -empty -delete 2>/dev/null; \
	fi || true
	@echo "prune: kept one $(CONFIG) product set; scratch now $$(du -sh '$(SCRATCH)' 2>/dev/null | cut -f1)"

run: app
	open "$(APP)"

install: app
	mkdir -p "$(HOME)/Applications"
	rm -rf "$(HOME)/Applications/VoiceInputMac.app"
	rsync -a "$(APP)/" "$(HOME)/Applications/VoiceInputMac.app/"
	@echo "installed $(HOME)/Applications/VoiceInputMac.app"

dmg: app
	./scripts/make_dmg.sh "$(APP)" "$(CURDIR)/dist"

signed-dmg:
	CODESIGN_IDENTITY="$(DEVELOPER_ID_APPLICATION)" RELEASE_SIGN=1 $(MAKE) app
	./scripts/make_dmg.sh "$(APP)" "$(CURDIR)/dist"

notarize:
	./scripts/notarize.sh "$(DMG)"

release-dmg: signed-dmg
	./scripts/notarize.sh "$(DMG)"

clean:
	rm -rf .build .swiftpm tmp Vendor/TranscribeCpp.xcframework VoiceInputMac.app dist
	rm -f vendor/transcribe.cpp
