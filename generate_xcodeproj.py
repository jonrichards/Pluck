import os

xcodeproj_path = "Pluck.xcodeproj"
os.makedirs(xcodeproj_path, exist_ok=True)

pbxproj_content = """// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 54;
	objects = {

/* Begin PBXBuildFile section */
		00000001 /* Info.plist in Resources */ = {isa = PBXBuildFile; fileRef = 00000005 /* Info.plist */; };
		00000002 /* PluckApp.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000006 /* PluckApp.swift */; };
		00000003 /* ContentView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000007 /* ContentView.swift */; };
		00000004 /* PluckTests.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000008 /* PluckTests.swift */; };
		00000010 /* CoreAudioHelper.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000011 /* CoreAudioHelper.swift */; };
		00000012 /* AudioEngineManager.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000013 /* AudioEngineManager.swift */; };
		00000014 /* AUViewRepresentable.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000015 /* AUViewRepresentable.swift */; };
		00000017 /* Assets.xcassets in Resources */ = {isa = PBXBuildFile; fileRef = 00000016 /* Assets.xcassets */; };
		00000019 /* AudioRingBuffer.swift in Sources */ = {isa = PBXBuildFile; fileRef = 0000001a /* AudioRingBuffer.swift */; };
		0000001b /* AudioInputCapturer.swift in Sources */ = {isa = PBXBuildFile; fileRef = 0000001c /* AudioInputCapturer.swift */; };
		0000001d /* LevelMeterView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 0000001e /* LevelMeterView.swift */; };
		00000028 /* TitleBarButton.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000029 /* TitleBarButton.swift */; };
		0000002a /* MIDIHelper.swift in Sources */ = {isa = PBXBuildFile; fileRef = 0000002b /* MIDIHelper.swift */; };
		0000002c /* MIDIManager.swift in Sources */ = {isa = PBXBuildFile; fileRef = 0000002d /* MIDIManager.swift */; };
		0000002e /* MIDIControlView.swift in Sources */ = {isa = PBXBuildFile; fileRef = 0000002f /* MIDIControlView.swift */; };
		00000032 /* AppRelauncher.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000033 /* AppRelauncher.swift */; };
		00000021 /* SupportedPlugin.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000022 /* SupportedPlugin.swift */; };
		00000023 /* UpdateController.swift in Sources */ = {isa = PBXBuildFile; fileRef = 00000024 /* UpdateController.swift */; };
		00000025 /* Sparkle.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = 00000027 /* Sparkle.framework */; };
		00000026 /* Sparkle.framework in Embed Frameworks */ = {isa = PBXBuildFile; fileRef = 00000027 /* Sparkle.framework */; settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }; };
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
		00000020 /* PBXContainerItemProxy */ = {
			isa = PBXContainerItemProxy;
			containerPortal = 00000030 /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = 00000040 /* Pluck */;
			remoteInfo = Pluck;
		};
/* End PBXContainerItemProxy section */

/* Begin PBXFileReference section */
		00000005 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>"; };
		00000006 /* PluckApp.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = PluckApp.swift; sourceTree = "<group>"; };
		00000007 /* ContentView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = ContentView.swift; sourceTree = "<group>"; };
		00000008 /* PluckTests.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = PluckTests.swift; sourceTree = "<group>"; };
		00000011 /* CoreAudioHelper.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = CoreAudioHelper.swift; sourceTree = "<group>"; };
		00000013 /* AudioEngineManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AudioEngineManager.swift; sourceTree = "<group>"; };
		00000015 /* AUViewRepresentable.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AUViewRepresentable.swift; sourceTree = "<group>"; };
		00000016 /* Assets.xcassets */ = {isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = Assets.xcassets; path = Assets.xcassets; sourceTree = "<group>"; };
		00000018 /* Pluck.entitlements */ = {isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = Pluck.entitlements; sourceTree = "<group>"; };
		0000001a /* AudioRingBuffer.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AudioRingBuffer.swift; sourceTree = "<group>"; };
		0000001c /* AudioInputCapturer.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AudioInputCapturer.swift; sourceTree = "<group>"; };
		0000001e /* LevelMeterView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = LevelMeterView.swift; sourceTree = "<group>"; };
		00000029 /* TitleBarButton.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = TitleBarButton.swift; sourceTree = "<group>"; };
		0000002b /* MIDIHelper.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = MIDIHelper.swift; sourceTree = "<group>"; };
		0000002d /* MIDIManager.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = MIDIManager.swift; sourceTree = "<group>"; };
		0000002f /* MIDIControlView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = MIDIControlView.swift; sourceTree = "<group>"; };
		00000033 /* AppRelauncher.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppRelauncher.swift; sourceTree = "<group>"; };
		0000001f /* PluckAtomics.h */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; path = PluckAtomics.h; sourceTree = "<group>"; };
		00000022 /* SupportedPlugin.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SupportedPlugin.swift; sourceTree = "<group>"; };
		00000024 /* UpdateController.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = UpdateController.swift; sourceTree = "<group>"; };
		00000027 /* Sparkle.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = Sparkle.framework; path = vendor/Sparkle/Sparkle.framework; sourceTree = "<group>"; };
		00000050 /* Pluck.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = Pluck.app; sourceTree = BUILT_PRODUCTS_DIR; };
		00000060 /* PluckTests.xctest */ = {isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = PluckTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; };
/* End PBXFileReference section */

/* Begin PBXCopyFilesBuildPhase section */
		000000c2 /* Embed Frameworks */ = {
			isa = PBXCopyFilesBuildPhase;
			buildActionMask = 2147483647;
			dstPath = "";
			dstSubfolderSpec = 10;
			files = (
				00000026 /* Sparkle.framework in Embed Frameworks */,
			);
			name = "Embed Frameworks";
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXCopyFilesBuildPhase section */

/* Begin PBXFrameworksBuildPhase section */
		00000070 /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				00000025 /* Sparkle.framework in Frameworks */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		00000071 /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		00000080 /* Main Group */ = {
			isa = PBXGroup;
			children = (
				00000090 /* Pluck */,
				00000091 /* PluckTests */,
				00000092 /* Products */,
				00000027 /* Sparkle.framework */,
			);
			sourceTree = "<group>";
		};
		00000090 /* Pluck */ = {
			isa = PBXGroup;
			children = (
				00000005 /* Info.plist */,
				00000006 /* PluckApp.swift */,
				00000007 /* ContentView.swift */,
				00000011 /* CoreAudioHelper.swift */,
				00000013 /* AudioEngineManager.swift */,
				00000022 /* SupportedPlugin.swift */,
				00000024 /* UpdateController.swift */,
				0000001a /* AudioRingBuffer.swift */,
				0000001c /* AudioInputCapturer.swift */,
				0000001e /* LevelMeterView.swift */,
				00000029 /* TitleBarButton.swift */,
				0000002b /* MIDIHelper.swift */,
				0000002d /* MIDIManager.swift */,
				0000002f /* MIDIControlView.swift */,
				00000033 /* AppRelauncher.swift */,
				0000001f /* PluckAtomics.h */,
				00000015 /* AUViewRepresentable.swift */,
				00000016 /* Assets.xcassets */,
				00000018 /* Pluck.entitlements */,
			);
			path = Pluck;
			sourceTree = "<group>";
		};
		00000091 /* PluckTests */ = {
			isa = PBXGroup;
			children = (
				00000008 /* PluckTests.swift */,
			);
			path = PluckTests;
			sourceTree = "<group>";
		};
		00000092 /* Products */ = {
			isa = PBXGroup;
			children = (
				00000050 /* Pluck.app */,
				00000060 /* PluckTests.xctest */,
			);
			name = Products;
			sourceTree = "<group>";
		};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		00000040 /* Pluck */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 000000a0 /* Build configuration list for PBXNativeTarget "Pluck" */;
			buildPhases = (
				000000b0 /* Sources */,
				00000070 /* Frameworks */,
				000000c1 /* Resources */,
				000000c2 /* Embed Frameworks */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = Pluck;
			productName = Pluck;
			productReference = 00000050 /* Pluck.app */;
			productType = "com.apple.product-type.application";
		};
		00000041 /* PluckTests */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 000000a1 /* Build configuration list for PBXNativeTarget "PluckTests" */;
			buildPhases = (
				000000b1 /* Sources */,
				00000071 /* Frameworks */,
			);
			buildRules = (
			);
			dependencies = (
				000000c0 /* TargetDependency */,
			);
			name = PluckTests;
			productName = PluckTests;
			productReference = 00000060 /* PluckTests.xctest */;
			productType = "com.apple.product-type.bundle.unit-test";
		};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		00000030 /* Project object */ = {
			isa = PBXProject;
			attributes = {
				LastSwiftUpdateCheck = 1300;
				LastUpgradeCheck = 1300;
				TargetAttributes = {
					00000040 = {
						CreatedOnToolsVersion = 13.0;
					};
					00000041 = {
						CreatedOnToolsVersion = 13.0;
						TestTargetID = 00000040 /* Pluck */;
					};
				};
			};
			buildConfigurationList = 000000d0 /* Build configuration list for PBXProject "Pluck" */;
			compatibilityVersion = "Xcode 9.3";
			developmentRegion = en;
			hasScannedForEncodings = 0;
			knownRegions = (
				en,
				Base,
			);
			mainGroup = 00000080 /* Main Group */;
			productRefGroup = 00000092 /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				00000040 /* Pluck */,
				00000041 /* PluckTests */,
			);
		};
/* End PBXProject section */

/* Begin PBXSourcesBuildPhase section */
		000000b0 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				00000002 /* PluckApp.swift in Sources */,
				00000003 /* ContentView.swift in Sources */,
				00000010 /* CoreAudioHelper.swift in Sources */,
				00000012 /* AudioEngineManager.swift in Sources */,
				00000021 /* SupportedPlugin.swift in Sources */,
				00000023 /* UpdateController.swift in Sources */,
				00000019 /* AudioRingBuffer.swift in Sources */,
				0000001b /* AudioInputCapturer.swift in Sources */,
				0000001d /* LevelMeterView.swift in Sources */,
				00000028 /* TitleBarButton.swift in Sources */,
				0000002a /* MIDIHelper.swift in Sources */,
				0000002c /* MIDIManager.swift in Sources */,
				0000002e /* MIDIControlView.swift in Sources */,
				00000032 /* AppRelauncher.swift in Sources */,
				00000014 /* AUViewRepresentable.swift in Sources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
		000000b1 /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				00000004 /* PluckTests.swift in Sources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXSourcesBuildPhase section */

/* Begin PBXResourcesBuildPhase section */
		000000c1 /* Resources */ = {
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				00000017 /* Assets.xcassets in Resources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXResourcesBuildPhase section */

/* Begin PBXTargetDependency section */
		000000c0 /* TargetDependency */ = {
			isa = PBXTargetDependency;
			target = 00000040 /* Pluck */;
			targetProxy = 00000020 /* PBXContainerItemProxy */;
		};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
		000000e0 /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ANALYZER_NONNULL = YES;
				CLANG_CXX_LANGUAGE_STANDARD = "gnu++17";
				CLANG_CXX_LIBRARY = "libc++";
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				CLANG_ENABLE_OBJC_WEAK = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = dwarf;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				ENABLE_TESTABILITY = YES;
				GCC_C_LANGUAGE_STANDARD = gnu11;
				GCC_DYNAMIC_NO_PIC = NO;
				GCC_NO_COMMON_BLOCKS = YES;
				GCC_OPTIMIZATION_LEVEL = 0;
				GCC_PREPROCESSOR_DEFINITIONS = (
					"DEBUG=1",
					"$(inherited)",
				);
				GCC_WARN_64_TO_32_BIT_CONVERSION = YES;
				GCC_WARN_ABOUT_RETURN_TYPE = YES_ERROR;
				GCC_WARN_UNDECLARED_SELECTOR = YES;
				GCC_WARN_UNINITIALIZED_AUTOS = YES_AGGRESSIVE;
				GCC_WARN_UNUSED_FUNCTION = YES;
				GCC_WARN_UNUSED_VARIABLE = YES;
				MACOSX_DEPLOYMENT_TARGET = 12.0;
				MTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;
				MTL_FAST_MATH = YES;
				ONLY_ACTIVE_ARCH = YES;
				SDKROOT = macosx;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;
				SWIFT_OPTIMIZATION_LEVEL = "-Onone";
			};
			name = Debug;
		};
		000000e1 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ANALYZER_NONNULL = YES;
				CLANG_CXX_LANGUAGE_STANDARD = "gnu++17";
				CLANG_CXX_LIBRARY = "libc++";
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				CLANG_ENABLE_OBJC_WEAK = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
				ENABLE_NS_ASSERTIONS = NO;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				GCC_C_LANGUAGE_STANDARD = gnu11;
				GCC_NO_COMMON_BLOCKS = YES;
				GCC_WARN_64_TO_32_BIT_CONVERSION = YES;
				GCC_WARN_ABOUT_RETURN_TYPE = YES_ERROR;
				GCC_WARN_UNDECLARED_SELECTOR = YES;
				GCC_WARN_UNINITIALIZED_AUTOS = YES_AGGRESSIVE;
				GCC_WARN_UNUSED_FUNCTION = YES;
				GCC_WARN_UNUSED_VARIABLE = YES;
				MACOSX_DEPLOYMENT_TARGET = 12.0;
				MTL_ENABLE_DEBUG_INFO = NO;
				MTL_FAST_MATH = YES;
				ONLY_ACTIVE_ARCH = NO;
				ARCHS = "arm64 x86_64";
				SDKROOT = macosx;
				SWIFT_COMPILATION_MODE = wholemodule;
				SWIFT_OPTIMIZATION_LEVEL = "-O";
			};
			name = Release;
		};
		000000e2 /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = Pluck/Pluck.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CODE_SIGNING_ALLOWED = NO;
				CODE_SIGNING_REQUIRED = NO;
				CODE_SIGN_IDENTITY = "";
				COMBINE_HIDPI_IMAGES = YES;
				FRAMEWORK_SEARCH_PATHS = (
					"$(inherited)",
					"$(PROJECT_DIR)/vendor/Sparkle",
				);
				INFOPLIST_FILE = Pluck/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/../Frameworks",
				);
				PRODUCT_BUNDLE_IDENTIFIER = pl.tepper.Pluck;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SWIFT_OBJC_BRIDGING_HEADER = Pluck/PluckAtomics.h;
				SWIFT_STRICT_CONCURRENCY = complete;
				SWIFT_VERSION = 5.0;
			};
			name = Debug;
		};
		000000e3 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = Pluck/Pluck.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CODE_SIGNING_ALLOWED = NO;
				CODE_SIGNING_REQUIRED = NO;
				CODE_SIGN_IDENTITY = "";
				COMBINE_HIDPI_IMAGES = YES;
				FRAMEWORK_SEARCH_PATHS = (
					"$(inherited)",
					"$(PROJECT_DIR)/vendor/Sparkle",
				);
				INFOPLIST_FILE = Pluck/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/../Frameworks",
				);
				PRODUCT_BUNDLE_IDENTIFIER = pl.tepper.Pluck;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SWIFT_OBJC_BRIDGING_HEADER = Pluck/PluckAtomics.h;
				SWIFT_STRICT_CONCURRENCY = complete;
				SWIFT_VERSION = 5.0;
			};
			name = Release;
		};
		000000e4 /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				BUNDLE_LOADER = "$(TEST_HOST)";
				FRAMEWORK_SEARCH_PATHS = (
					"$(inherited)",
					"$(PROJECT_DIR)/vendor/Sparkle",
				);
				CODE_SIGN_STYLE = Automatic;
				CODE_SIGNING_ALLOWED = NO;
				CODE_SIGNING_REQUIRED = NO;
				CODE_SIGN_IDENTITY = "";
				GENERATE_INFOPLIST_FILE = YES;
				PRODUCT_BUNDLE_IDENTIFIER = pl.tepper.PluckTests;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SWIFT_OBJC_BRIDGING_HEADER = Pluck/PluckAtomics.h;
				SWIFT_STRICT_CONCURRENCY = complete;
				SWIFT_VERSION = 5.0;
				TEST_HOST = "$(BUILT_PRODUCTS_DIR)/Pluck.app/Contents/MacOS/Pluck";
			};
			name = Debug;
		};
		000000e5 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				BUNDLE_LOADER = "$(TEST_HOST)";
				FRAMEWORK_SEARCH_PATHS = (
					"$(inherited)",
					"$(PROJECT_DIR)/vendor/Sparkle",
				);
				CODE_SIGN_STYLE = Automatic;
				CODE_SIGNING_ALLOWED = NO;
				CODE_SIGNING_REQUIRED = NO;
				CODE_SIGN_IDENTITY = "";
				GENERATE_INFOPLIST_FILE = YES;
				PRODUCT_BUNDLE_IDENTIFIER = pl.tepper.PluckTests;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SWIFT_OBJC_BRIDGING_HEADER = Pluck/PluckAtomics.h;
				SWIFT_STRICT_CONCURRENCY = complete;
				SWIFT_VERSION = 5.0;
				TEST_HOST = "$(BUILT_PRODUCTS_DIR)/Pluck.app/Contents/MacOS/Pluck";
			};
			name = Release;
		};
  /* End XCBuildConfiguration section */

  /* Begin XCConfigurationList section */
  		000000d0 /* Build configuration list for PBXProject "Pluck" */ = {
  			isa = XCConfigurationList;
  			buildConfigurations = (
  				000000e0 /* Debug */,
  				000000e1 /* Release */,
  			);
  			defaultConfigurationIsVisible = 0;
  			defaultConfigurationName = Release;
  		};
  		000000a0 /* Build configuration list for PBXNativeTarget "Pluck" */ = {
  			isa = XCConfigurationList;
  			buildConfigurations = (
  				000000e2 /* Debug */,
  				000000e3 /* Release */,
  			);
  			defaultConfigurationIsVisible = 0;
  			defaultConfigurationName = Release;
  		};
  		000000a1 /* Build configuration list for PBXNativeTarget "PluckTests" */ = {
  			isa = XCConfigurationList;
  			buildConfigurations = (
  				000000e4 /* Debug */,
  				000000e5 /* Release */,
  			);
  			defaultConfigurationIsVisible = 0;
  			defaultConfigurationName = Release;
  		};
  /* End XCConfigurationList section */
  	};
  	rootObject = 00000030 /* Project object */;
  }
  """

with open(os.path.join(xcodeproj_path, "project.pbxproj"), "w") as f:
    f.write(pbxproj_content)
print("Pluck.xcodeproj generated successfully.")
