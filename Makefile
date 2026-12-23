VERSION := $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Pluck/Info.plist)

.PHONY: all deps generate build test check-concurrency run clean release dmg

all: generate build

deps:
	./scripts/fetch_sparkle.sh

generate: deps
	python3 scripts/generate_icons.py
	python3 generate_xcodeproj.py

build: generate
	xcodebuild -project Pluck.xcodeproj -scheme Pluck -configuration Debug -sdk macosx build CONFIGURATION_BUILD_DIR=$(PWD)/build/Debug
	./scripts/codesign_app.sh build/Debug/Pluck.app -

# Builds into its own folder: the Thread Sanitizer build would otherwise replace
# build/Debug/Pluck.app, which then takes seconds to quit.
test: generate
	xcodebuild -project Pluck.xcodeproj -scheme PluckTests -configuration Debug -sdk macosx -enableThreadSanitizer YES test CONFIGURATION_BUILD_DIR=$(PWD)/build/Test

# SIL emission catches isolation diagnostics missed by -typecheck
check-concurrency: deps
	xcrun swiftc -emit-sil -wmo -o /dev/null \
		-sdk "$$(xcrun --show-sdk-path --sdk macosx)" \
		-target arm64-apple-macosx12.0 \
		-strict-concurrency=complete \
		-warnings-as-errors \
		-F vendor/Sparkle \
		-import-objc-header Pluck/PluckAtomics.h \
		Pluck/*.swift

run: build
	./build/Debug/Pluck.app/Contents/MacOS/Pluck

release: generate
	xcodebuild -project Pluck.xcodeproj -scheme Pluck -configuration Release -sdk macosx -destination 'generic/platform=macOS' ONLY_ACTIVE_ARCH=NO ARCHS="arm64 x86_64" build CONFIGURATION_BUILD_DIR=$(PWD)/build/Release CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
	./scripts/codesign_app.sh build/Release/Pluck.app -
	ditto -c -k --sequesterRsrc --keepParent build/Release/Pluck.app Pluck-Release.zip
	@echo "Local release build completed: Pluck-Release.zip"

dmg: release
	rm -rf build/DMG
	mkdir -p build/DMG
	cp -R build/Release/Pluck.app build/DMG/
	ln -s /Applications build/DMG/Applications
	hdiutil create -volname "Pluck" -srcfolder build/DMG -ov -format UDZO Pluck-$(VERSION).dmg
	rm -rf build/DMG
	@echo "Local DMG build completed: Pluck-$(VERSION).dmg"

clean:
	rm -rf build Pluck.xcodeproj HelixPlayer.xcodeproj Pluck-Release.zip HelixPlayer-Release.zip Pluck-*.dmg HelixPlayer-*.dmg Pluck/Assets.xcassets
