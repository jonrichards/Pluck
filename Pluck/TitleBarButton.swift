import SwiftUI
import AppKit

/// Flat icon button for the window's title bar.
///
/// It is drawn without a bezel or Liquid Glass capsule, with a soft rounded highlight on
/// hover and press, and shows a styled tooltip with its keyboard shortcut shortly after the
/// pointer rests on it, instead of the system tooltip's long delay.
struct TitleBarIconButton: View {
    /// SF Symbol name for the icon.
    let systemImage: String
    /// Tooltip and accessibility label.
    let title: String
    /// Keys of the shortcut that does the same thing, drawn as keycaps in the tooltip.
    let shortcut: [String]
    /// Icon colour while the pointer is not over the button; `nil` uses the secondary colour.
    var tint: Color? = nil
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    private var iconColor: Color {
        if let tint { return tint }
        return isHovering && isEnabled ? .primary : .secondary
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(iconColor)
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(FlatToolbarButtonStyle(isHighlighted: isHovering && isEnabled))
        .modifier(TitleBarHoverTooltip(title: title, shortcut: shortcut, isHovering: $isHovering))
        .accessibilityLabel(title)
    }
}

/// Flat text button for the window's title bar, in the same style as `TitleBarIconButton`.
/// A selected button keeps a soft highlight and full-strength text, like the active item of
/// a segmented control.
struct TitleBarTextButton: View {
    /// Text shown on the button.
    let label: String
    /// Tooltip title and accessibility label.
    let title: String
    /// Keys of the shortcut that does the same thing, drawn as keycaps in the tooltip.
    let shortcut: [String]
    var isSelected = false
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    private var textColor: Color {
        isSelected || (isHovering && isEnabled) ? .primary : .secondary
    }

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundColor(textColor)
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(FlatToolbarButtonStyle(isHighlighted: isHovering && isEnabled,
                                            isSelected: isSelected,
                                            width: nil))
        .modifier(TitleBarHoverTooltip(title: title, shortcut: shortcut, isHovering: $isHovering))
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Title-bar buttons that switch between the installed Line 6 plugins (⌘1, ⌘2), in the flat
/// style of the sidebar and engine buttons. The active plugin's button stays highlighted.
struct PluginSwitcherButtons: View {
    @ObservedObject var manager: AudioEngineManager

    var body: some View {
        HStack(spacing: 2) {
            ForEach(manager.availablePlugins) { plugin in
                TitleBarTextButton(label: plugin.shortName,
                                   title: plugin.displayName,
                                   shortcut: ["⌘", String(plugin.menuShortcutKey)],
                                   isSelected: manager.selectedPlugin == plugin) {
                    manager.selectPlugin(plugin)
                }
            }
        }
        .disabled(manager.isBusy)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Active Line 6 Plugin")
    }
}

/// Title-bar button that collapses and expands the main window's sidebar (⌘B).
struct SidebarToggleButton: View {
    /// Whether the sidebar is currently collapsed; toggled by the button.
    @Binding var isCollapsed: Bool

    var body: some View {
        TitleBarIconButton(systemImage: "sidebar.left",
                           title: isCollapsed ? "Show Sidebar" : "Hide Sidebar",
                           shortcut: ["⌘", "B"]) {
            isCollapsed.toggle()
        }
    }
}

/// Title-bar button that starts and stops the audio engine (⌃Space), mirroring the
/// sidebar's Start/Stop Engine button. The stop icon is red while the engine runs.
struct EngineToggleButton: View {
    @ObservedObject var manager: AudioEngineManager

    var body: some View {
        TitleBarIconButton(systemImage: manager.isRunning ? "stop.fill" : "play.fill",
                           title: manager.isRunning ? "Stop Engine" : "Start Engine",
                           shortcut: ["⌃", "Space"],
                           tint: manager.isRunning ? .red : nil) {
            if manager.isRunning {
                manager.stopEngine()
            } else {
                manager.startEngine()
            }
        }
        .disabled(manager.isBusy || !manager.hasAnySupportedPlugin)
    }
}

/// Borderless title-bar button style: no bezel, just a rounded highlight on hover and press,
/// and a steady one while selected.
private struct FlatToolbarButtonStyle: ButtonStyle {
    /// Whether to draw the hover highlight.
    var isHighlighted: Bool
    /// Whether the button shows a selected state, like the active segment of a picker.
    var isSelected = false
    /// Fixed width for icon buttons; `nil` sizes the button to its label plus padding.
    var width: CGFloat? = 30

    func makeBody(configuration: Configuration) -> some View {
        let opacity: Double
        if configuration.isPressed {
            opacity = 0.16
        } else if isSelected {
            opacity = isHighlighted ? 0.14 : 0.1
        } else {
            opacity = isHighlighted ? 0.08 : 0
        }
        return configuration.label
            .padding(.horizontal, width == nil ? 10 : 0)
            .frame(width: width, height: 24)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(opacity))
            )
    }
}

/// Hover tracking plus the quick, styled tooltip shared by the title-bar buttons: the tooltip
/// appears 150 ms after the pointer rests on the button, instead of after the system delay.
private struct TitleBarHoverTooltip: ViewModifier {
    let title: String
    let shortcut: [String]
    @Binding var isHovering: Bool
    @State private var isTooltipShown = false

    /// How long the pointer must rest on the button before the tooltip appears.
    private static let tooltipDelayNanoseconds: UInt64 = 150_000_000

    func body(content: Content) -> some View {
        content
            .onHover { isHovering = $0 }
            .task(id: isHovering) {
                guard isHovering else {
                    isTooltipShown = false
                    return
                }
                try? await Task.sleep(nanoseconds: Self.tooltipDelayNanoseconds)
                if !Task.isCancelled {
                    isTooltipShown = true
                }
            }
            .background(
                TooltipPresenter(isPresented: isTooltipShown) {
                    TooltipLabel(title: title, shortcut: shortcut)
                }
            )
    }
}

/// Tooltip content: a title followed by the keys of its shortcut, each drawn as a keycap.
private struct TooltipLabel: View {
    let title: String
    let shortcut: [String]

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.primary)
            HStack(spacing: 3) {
                ForEach(shortcut, id: \.self) { key in
                    Text(key)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, key.count > 1 ? 5 : 0)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.1))
                        )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(NSColor.windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .fixedSize()
    }
}

/// Shows `content` in a borderless, click-through child window centred just below the view
/// it is attached to (as a `.background`). A window is used because toolbar content is
/// clipped to the title bar, so an ordinary overlay could not extend below it.
private struct TooltipPresenter<Content: View>: NSViewRepresentable {
    /// Whether the tooltip is visible.
    var isPresented: Bool
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ anchor: NSView, context: Context) {
        if isPresented {
            context.coordinator.show(AnyView(content()), below: anchor)
        } else {
            context.coordinator.hide()
        }
    }

    static func dismantleNSView(_ anchor: NSView, coordinator: Coordinator) {
        coordinator.hide()
    }

    /// Owns the tooltip window for one anchor view.
    @MainActor
    final class Coordinator {
        /// Gap between the bottom of the anchor and the top of the tooltip, in points.
        private static var gap: CGFloat { 6 }

        private var panel: NSPanel?
        private var hostingView: NSHostingView<AnyView>?

        /// Shows (or updates) the tooltip centred below `anchor`.
        func show(_ view: AnyView, below anchor: NSView) {
            guard let parent = anchor.window else { return }

            let panel = self.panel ?? makePanel()
            if let hostingView {
                hostingView.rootView = view
            } else {
                let hostingView = NSHostingView(rootView: view)
                panel.contentView = hostingView
                self.hostingView = hostingView
            }
            let size = hostingView?.fittingSize ?? .zero

            let anchorRect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            var origin = NSPoint(x: anchorRect.midX - size.width / 2,
                                 y: anchorRect.minY - Self.gap - size.height)
            if let visible = (parent.screen ?? NSScreen.main)?.visibleFrame {
                origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
            }
            panel.setFrame(NSRect(origin: origin, size: size), display: true)

            if panel.parent !== parent {
                panel.parent?.removeChildWindow(panel)
                parent.addChildWindow(panel, ordered: .above)
            }
            panel.orderFront(nil)
            panel.invalidateShadow()
        }

        /// Hides the tooltip if it is showing.
        func hide() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        private func makePanel() -> NSPanel {
            let panel = NSPanel(contentRect: .zero,
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered,
                                defer: true)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = true
            self.panel = panel
            return panel
        }
    }
}
