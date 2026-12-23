import Foundation
import CoreGraphics
import AudioToolbox

/// Curated Line 6 Audio Unit plugins supported by Pluck.
public enum SupportedPlugin: String, CaseIterable, Identifiable, Sendable, Hashable {
    case helixNative = "helix-native"
    case helixStadiumNative = "helix-stadium-native"

    public var id: String { rawValue }

    /// Full display name used in status messages, window title, menus, and diagnostics.
    public var displayName: String {
        switch self {
        case .helixNative:
            return "Helix Native"
        case .helixStadiumNative:
            return "Helix Stadium Native"
        }
    }

    /// Compact label for the toolbar segmented switcher.
    public var shortName: String {
        switch self {
        case .helixNative:
            return "Helix Native"
        case .helixStadiumNative:
            return "Helix Stadium"
        }
    }

    /// Smallest editor size, in points, at which the plugin's layout stays complete. The plugins
    /// declare no minimum of their own; see docs/plugin-editor-sizing.md for how these were chosen.
    public var minimumEditorSize: CGSize {
        switch self {
        case .helixNative:
            // Logic Pro's smallest Helix Native window: every header button stays visible.
            return CGSize(width: 954, height: 425)
        case .helixStadiumNative:
            // Stadium's breakpoint where its block browser shows, with three amp knobs beside the
            // default-width amp list. At 852 pt and narrower, Stadium hides the browser when it
            // opens at that size. Deliberately unchanged when Stadium's own sidebar opens.
            return CGSize(width: 853, height: 600)
        }
    }

    /// Minimum editor size when no supported plugin is installed: the smallest in each direction.
    public static var fallbackMinimumEditorSize: CGSize {
        CGSize(width: allCases.map(\.minimumEditorSize.width).min() ?? 0,
               height: allCases.map(\.minimumEditorSize.height).min() ?? 0)
    }

    /// Key that, with ⌘, selects this plugin from the Plugin menu; shown in the title-bar
    /// switcher's tooltips.
    public var menuShortcutKey: Character {
        switch self {
        case .helixNative:
            return "1"
        case .helixStadiumNative:
            return "2"
        }
    }

    /// Audio Unit component description matching the plugin's `Info.plist`.
    public var componentDescription: AudioComponentDescription {
        switch self {
        case .helixNative:
            return AudioComponentDescription(
                componentType: kAudioUnitType_MusicEffect,
                componentSubType: 0x36485041,      // '6HPA'
                componentManufacturer: 0x4c534958, // 'LSIX'
                componentFlags: 0,
                componentFlagsMask: 0
            )
        case .helixStadiumNative:
            return AudioComponentDescription(
                componentType: kAudioUnitType_MusicEffect,
                componentSubType: 0x36433633,      // '6C63'
                componentManufacturer: 0x4c534958, // 'LSIX'
                componentFlags: 0,
                componentFlagsMask: 0
            )
        }
    }

    /// Filename used for per-plugin AU `fullState` persistence under `Application Support/Pluck`.
    public var stateFilename: String {
        switch self {
        case .helixNative:
            return "preset-helix-native.plist"
        case .helixStadiumNative:
            return "preset-helix-stadium.plist"
        }
    }

    /// Legacy single-plugin state filename used prior to multi-plugin support.
    public var legacyStateFilename: String? {
        switch self {
        case .helixNative:
            return "preset.plist"
        case .helixStadiumNative:
            return nil
        }
    }

    /// Resolves which plugin should be active on launch given installed plugins, saved preference,
    /// and whether a legacy `preset.plist` exists from an earlier single-plugin install.
    public static func resolveInitialPlugin(
        available: [SupportedPlugin],
        savedRawValue: String?,
        hasLegacyHelixPreset: Bool
    ) -> SupportedPlugin? {
        guard !available.isEmpty else { return nil }
        if let savedRaw = savedRawValue,
           let saved = SupportedPlugin(rawValue: savedRaw),
           available.contains(saved) {
            return saved
        }
        if available.contains(.helixNative) && available.contains(.helixStadiumNative) {
            return hasLegacyHelixPreset ? .helixNative : .helixStadiumNative
        }
        return available.first
    }
}
