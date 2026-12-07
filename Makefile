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
SWIFT_FLAGS := --configuration release
export TRANSCRIBE_CPP

DEVELOPER_ID_APPLICATION ?= Developer ID Application: XIAOFENG ZENG (3HJ3R6SXAL)
DMG := $(CURDIR)/dist/VoiceInputMac-$(shell /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist 2>/dev/null || echo 0.0.0).dmg

.PHONY: all setup-llama ios-proj ios-build native vendor app test run install dmg signed-dmg notarize release-dmg clean

all: app

setup-llama:
	./scripts/fetch_llama_xcframework.sh "$(CURDIR)/Vendor/llama.xcframework"

ios-proj: setup-llama
	python3 scripts/generate_ios_xcodeproj.py

ios-build: ios-proj
	xcodebuild -project iOS/VoiceInputiOS.xcodeproj -scheme VoiceInputiOS -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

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
	TRANSCRIBE_XCFRAMEWORK_PATH="$(BUNDLE_XCFRAMEWORK)" LLAMA_XCFRAMEWORK_PATH="$(CURDIR)/Vendor/llama.xcframework" ./scripts/bundle_app.sh .build/release/VoiceInputMac "$(APP)"

test:
	swift test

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
	rm -rf .build tmp Vendor/TranscribeCpp.xcframework VoiceInputMac.app dist
	rm -f vendor/transcribe.cpp
