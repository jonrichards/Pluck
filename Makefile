VERSION := $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Pluck/Info.plist)

.PHONY: all generate build test check-concurrency run clean release dmg

all: generate build

generate:
	python3 scripts/generate_icons.py
	python3 generate_xcodeproj.py

build: generate
	xcodebuild -project Pluck.xcodeproj -scheme Pluck -configuration Debug -sdk macosx build CONFIGURATION_BUILD_DIR=$(PWD)/build/Debug
	codesign --force --deep -s - --entitlements Pluck/Pluck.entitlements build/Debug/Pluck.app

test: generate
	xcodebuild -project Pluck.xcodeproj -scheme PluckTests -configuration Debug -sdk macosx -enableThreadSanitizer YES test CONFIGURATION_BUILD_DIR=$(PWD)/build/Debug

# SIL emission catches isolation diagnostics missed by -typecheck
check-concurrency:
	xcrun swiftc -emit-sil -wmo -o /dev/null \
		-sdk "$$(xcrun --show-sdk-path --sdk macosx)" \
		-target arm64-apple-macosx12.0 \
		-strict-concurrency=complete \
		-warnings-as-errors \
		-import-objc-header Pluck/PluckAtomics.h \
		Pluck/*.swift

run: build
	./build/Debug/Pluck.app/Contents/MacOS/Pluck

release: generate
	xcodebuild -project Pluck.xcodeproj -scheme Pluck -configuration Release -sdk macosx -destination 'generic/platform=macOS' ONLY_ACTIVE_ARCH=NO ARCHS="arm64 x86_64" build CONFIGURATION_BUILD_DIR=$(PWD)/build/Release CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
	codesign --force --deep -s - --entitlements Pluck/Pluck.entitlements build/Release/Pluck.app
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
