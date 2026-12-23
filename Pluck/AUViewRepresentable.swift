import SwiftUI
import AppKit
import AVFoundation
import CoreAudioKit

/// Flipped document view for the editor's scroll view, so the editor is anchored top-left.
@MainActor
private final class AUPluginDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Everything a window-growth attempt is computed from. An attempt is not repeated until one of these changes.
struct EditorWindowGrowthInputs: Equatable {
    var windowFrame: NSRect
    /// The area that shows the editor: the scroll view's clip view, less any content insets.
    var visibleSize: NSSize
    /// Height of the window's content that the title bar does not cover.
    var heightBelowTitleBar: CGFloat
    var minimumSize: NSSize
    var screenVisibleFrame: NSRect?
    var isFullScreen: Bool
}

/// Window frames for hosting a plugin editor, as pure functions of the current geometry.
enum EditorWindowGeometry {
    /// Whether the editor's visible area is smaller than the plugin's minimum editor size.
    static func hasShortfall(visibleSize: NSSize, minimumSize: NSSize) -> Bool {
        visibleSize.width < minimumSize.width - 0.5 || visibleSize.height < minimumSize.height - 0.5
    }

    /// The frame that makes room for the editor's minimum size, or nil when the window already fits or cannot grow.
    /// Never shrinks the window, and leaves it where it is when it cannot grow.
    static func frameGrownToFitMinimum(_ inputs: EditorWindowGrowthInputs) -> NSRect? {
        guard !inputs.isFullScreen else { return nil }
        // When the editor doesn't fit, SwiftUI centres it, so only part of the shortfall shows
        // up as the title-bar inset (half of it, in practice); the rest hangs off the bottom.
        // The area below the title bar gives the whole shortfall in one step.
        let heightBelowTitleBar = min(inputs.visibleSize.height, inputs.heightBelowTitleBar)
        let extraWidth = max(0, ceil(inputs.minimumSize.width - inputs.visibleSize.width))
        let extraHeight = max(0, ceil(inputs.minimumSize.height - heightBelowTitleBar))
        guard extraWidth > 0 || extraHeight > 0 else { return nil }

        // Grow down and to the right, keeping the title bar where it is, within the screen.
        let current = inputs.windowFrame
        var frame = current
        frame.size.width += extraWidth
        frame.size.height += extraHeight
        if let screen = inputs.screenVisibleFrame {
            frame.size.width = max(current.width, min(frame.width, screen.width))
            frame.size.height = max(current.height, min(frame.height, screen.height))
        }
        guard frame.size != current.size else { return nil }

        frame.origin.y = current.maxY - frame.height
        if let screen = inputs.screenVisibleFrame {
            if frame.width <= screen.width {
                frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
            }
            if frame.height <= screen.height {
                frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - frame.height)
            }
        }
        return frame
    }

    /// The frame that shows the plugin's default editor size next to the sidebar, clamped to the screen
    /// but never below the minimum, or nil when the window is already within 2 pt of it.
    /// - Parameter contentLayoutSize: Size of the window's content that the title bar does not cover.
    static func frameFittedToPlugin(
        windowFrame: NSRect,
        contentLayoutSize: NSSize,
        nativeSize: NSSize,
        minimumEditorSize: NSSize,
        sidebarWidth: CGFloat,
        screenVisibleFrame: NSRect?
    ) -> NSRect? {
        let chromeWidth = windowFrame.width - contentLayoutSize.width
        let chromeHeight = windowFrame.height - contentLayoutSize.height
        var target = NSSize(
            width: sidebarWidth + nativeSize.width,
            height: max(minimumEditorSize.height, nativeSize.height)
        )
        if let screen = screenVisibleFrame {
            target.width = min(target.width, max(sidebarWidth + minimumEditorSize.width, screen.width - chromeWidth))
            target.height = min(target.height, max(minimumEditorSize.height, screen.height - chromeHeight))
        }
        guard abs(contentLayoutSize.width - target.width) > 2 ||
              abs(contentLayoutSize.height - target.height) > 2 else {
            return nil
        }

        let size = NSSize(width: target.width + chromeWidth, height: target.height + chromeHeight)
        var origin = NSPoint(x: windowFrame.minX, y: windowFrame.maxY - size.height)
        if let screen = screenVisibleFrame {
            if origin.x + size.width > screen.maxX {
                origin.x = max(screen.minX, screen.maxX - size.width)
            }
            if origin.x < screen.minX {
                origin.x = screen.minX
            }
            if origin.y < screen.minY {
                origin.y = screen.minY
            }
        }
        return NSRect(origin: origin, size: size)
    }
}

/// Scroll view that keeps its document (the AU editor) filling the visible area, but never
/// smaller than the plugin's minimum editor size: below that the editor scrolls instead of
/// being squeezed or clipped. Sizing happens in `tile()`, in step with the window.
@MainActor
final class AUPluginScrollView: NSScrollView {
    var minimumDocumentSize: NSSize = .zero {
        didSet { tile() }
    }

    /// Runs a window-growth attempt after a delay; replaced in tests.
    var scheduleAfter: (TimeInterval, @escaping @Sendable () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The usable area of the screen a window is on; replaced in tests.
    var screenVisibleFrame: (NSWindow) -> NSRect? = { ($0.screen ?? NSScreen.main)?.visibleFrame }

    /// The area that shows the editor: the clip view, less any content insets. When the scroll
    /// view extends up under the window's title bar, AppKit insets its content by the title
    /// bar's height, so the clip view is taller than what's actually visible.
    private var visibleSize: NSSize {
        let insets = contentInsets
        return NSSize(width: contentView.bounds.width - insets.left - insets.right,
                      height: contentView.bounds.height - insets.top - insets.bottom)
    }

    override func tile() {
        super.tile()
        guard let documentView else { return }
        let visible = visibleSize
        let target = NSSize(
            width: max(visible.width, minimumDocumentSize.width),
            height: max(visible.height, minimumDocumentSize.height)
        )
        if documentView.frame.size != target {
            documentView.setFrameSize(target)
        }
        scheduleWindowGrowthIfNeeded()
    }

    // MARK: - Keeping the window large enough

    /// How long to wait before growing the window, so layout and the sidebar slide settle first.
    static let windowGrowthDelay: TimeInterval = 0.3

    private var isWindowGrowthPending = false
    private var attemptedGrowthInputs: EditorWindowGrowthInputs?
    private weak var observedWindow: NSWindow?

    private func growthInputs(for window: NSWindow) -> EditorWindowGrowthInputs {
        EditorWindowGrowthInputs(
            windowFrame: window.frame,
            visibleSize: visibleSize,
            heightBelowTitleBar: window.contentLayoutRect.height,
            minimumSize: minimumDocumentSize,
            screenVisibleFrame: screenVisibleFrame(window),
            isFullScreen: window.styleMask.contains(.fullScreen)
        )
    }

    /// The window's minimum size should keep the editor at least `minimumDocumentSize`, but
    /// it can still end up smaller: when a relaunch restores a window that was sized for the
    /// other plugin, it sometimes settles at 600 pt overall. The editor's scroll view then
    /// extends up under the 40 pt title bar, AppKit insets it by the title bar's height, and
    /// only 560 pt of Stadium's 600 pt editor shows. Grow the window by the shortfall instead
    /// of leaving the editor cut off.
    /// Skipped during a live resize, where the window's own minimum applies, and in full screen.
    ///
    /// Fires once, 0.3 s after the shortfall is first seen, and is not pushed back by later
    /// layout passes: with Stadium loaded the editor lays out about every 0.1 s even when
    /// idle, so a delay restarted on each pass would never fire. The shortfall is measured
    /// again when it fires.
    ///
    /// Each geometry gets one attempt. When the window cannot grow, the editor scrolls, and
    /// nothing is scheduled again until the window, viewport, minimum or screen changes.
    private func scheduleWindowGrowthIfNeeded() {
        guard !isWindowGrowthPending, let window, !window.inLiveResize else { return }
        let inputs = growthInputs(for: window)
        guard EditorWindowGeometry.hasShortfall(visibleSize: inputs.visibleSize, minimumSize: inputs.minimumSize) else {
            attemptedGrowthInputs = nil
            return
        }
        guard inputs != attemptedGrowthInputs else { return }
        isWindowGrowthPending = true
        scheduleAfter(Self.windowGrowthDelay) { [weak self] in
            MainActor.assumeIsolated { self?.growWindowToFitMinimum() }
        }
    }

    private func growWindowToFitMinimum() {
        guard let window, !window.inLiveResize else {
            isWindowGrowthPending = false
            return
        }
        let inputs = growthInputs(for: window)
        attemptedGrowthInputs = inputs
        if let frame = EditorWindowGeometry.frameGrownToFitMinimum(inputs) {
            window.setFrame(frame, display: true, animate: false)
        }
        // Layout passes during the resize were still held back; look again now it has settled.
        isWindowGrowthPending = false
        scheduleWindowGrowthIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        if let observedWindow {
            center.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: observedWindow)
        }
        center.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        observedWindow = window
        if let window {
            center.addObserver(self, selector: #selector(screenDidChange), name: NSWindow.didChangeScreenNotification, object: window)
            center.addObserver(self, selector: #selector(screenDidChange), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
        scheduleWindowGrowthIfNeeded()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        scheduleWindowGrowthIfNeeded()
    }

    @objc private func screenDidChange(_ notification: Notification) {
        scheduleWindowGrowthIfNeeded()
    }
}

/// Decides whether a window may be fitted to a plugin's default editor size: once per launch, and
/// only when macOS had no saved frame for that window, so a size the user left is never overridden.
@MainActor
final class EditorWindowFitPolicy {
    /// The policy for Pluck's own windows, from the window frames saved before this launch.
    static let shared = EditorWindowFitPolicy(savedFrameNames: savedFrameNames(in: .standard))

    private let savedFrameNames: Set<String>
    private var hasFitted = false

    init(savedFrameNames: Set<String>) {
        self.savedFrameNames = savedFrameNames
    }

    /// Whether `window` may be fitted now. Returns true at most once.
    func claimFit(for window: NSWindow) -> Bool {
        guard !hasFitted, !savedFrameNames.contains(window.frameAutosaveName) else { return false }
        hasFitted = true
        return true
    }

    /// Autosave names of the window frames stored in `defaults`.
    static func savedFrameNames(in defaults: UserDefaults) -> Set<String> {
        let prefix = "NSWindow Frame "
        let names = defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
        return Set(names)
    }
}

/// Fits the window to the plugin's default editor size once the editor has loaded and its host
/// view is in a window, whichever happens last.
@MainActor
final class EditorWindowFitter {
    var minimumEditorSize: NSSize = .zero
    var sidebarWidth: CGFloat = 0
    var animatesFit = true

    /// The usable area of the screen a window is on; replaced in tests.
    var screenVisibleFrame: (NSWindow) -> NSRect? = { ($0.screen ?? NSScreen.main)?.visibleFrame }

    private let policy: EditorWindowFitPolicy
    private var loadedNativeSize: NSSize?
    private weak var window: NSWindow?

    init(policy: EditorWindowFitPolicy) {
        self.policy = policy
    }

    /// Drops a fit still waiting for the previous editor.
    func editorWillLoad() {
        loadedNativeSize = nil
    }

    func editorDidLoad(nativeSize: NSSize) {
        loadedNativeSize = nativeSize
        fitIfReady()
    }

    /// Records the window the host view is in; nil once it has left, so that window is never fitted afterwards.
    func containerDidMove(to window: NSWindow?) {
        self.window = window
        fitIfReady()
    }

    private func fitIfReady() {
        guard let nativeSize = loadedNativeSize, let window else { return }
        loadedNativeSize = nil
        guard nativeSize.width > 0, nativeSize.height > 0, policy.claimFit(for: window) else { return }
        let frame = EditorWindowGeometry.frameFittedToPlugin(
            windowFrame: window.frame,
            contentLayoutSize: window.contentLayoutRect.size,
            nativeSize: nativeSize,
            minimumEditorSize: minimumEditorSize,
            sidebarWidth: sidebarWidth,
            screenVisibleFrame: screenVisibleFrame(window)
        )
        if let frame {
            window.setFrame(frame, display: true, animate: animatesFit)
        }
    }
}

/// Root view of the editor host, which reports the window it joins and nil when it leaves one.
@MainActor
final class EditorContainerView: NSView {
    var onMoveToWindow: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMoveToWindow?(window)
    }
}

/// Hosts an `AVAudioUnit`'s native Cocoa `NSViewController` inside SwiftUI, scrolling the
/// editor when the window shows less than the plugin's minimum editor size.
public struct AUViewRepresentable: NSViewControllerRepresentable {
    public let audioUnit: AVAudioUnit?
    /// Smallest size the editor is laid out at; below it the editor scrolls instead of shrinking.
    private let minimumEditorSize: CGSize
    private let sidebarWidth: CGFloat
    private let fitPolicy: EditorWindowFitPolicy?

    public init(audioUnit: AVAudioUnit?, minimumEditorSize: CGSize = .zero, sidebarWidth: CGFloat = 291) {
        self.init(audioUnit: audioUnit, minimumEditorSize: minimumEditorSize, sidebarWidth: sidebarWidth, fitPolicy: nil)
    }

    init(audioUnit: AVAudioUnit?, minimumEditorSize: CGSize, sidebarWidth: CGFloat, fitPolicy: EditorWindowFitPolicy?) {
        self.audioUnit = audioUnit
        self.minimumEditorSize = minimumEditorSize
        self.sidebarWidth = sidebarWidth
        self.fitPolicy = fitPolicy
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(fitPolicy: fitPolicy ?? .shared)
    }

    public func makeNSViewController(context: Context) -> NSViewController {
        let containerVC = NSViewController()
        let fitter = context.coordinator.windowFitter
        fitter.minimumEditorSize = minimumEditorSize
        fitter.sidebarWidth = sidebarWidth
        let rootView = EditorContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        rootView.onMoveToWindow = { fitter.containerDidMove(to: $0) }
        rootView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rootView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        rootView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        rootView.setContentHuggingPriority(.defaultLow, for: .vertical)
        containerVC.view = rootView
        loadEditor(into: containerVC, coordinator: context.coordinator)
        return containerVC
    }

    @available(macOS 13.0, *)
    public func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: NSViewController, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 800, height: 600))
    }

    public static func dismantleNSViewController(_ nsViewController: NSViewController, coordinator: Coordinator) {
        coordinator.invalidate()
    }

    public func updateNSViewController(_ nsViewController: NSViewController, context: Context) {
        context.coordinator.windowFitter.minimumEditorSize = minimumEditorSize
        context.coordinator.windowFitter.sidebarWidth = sidebarWidth
        let currentID = audioUnit.map(ObjectIdentifier.init)
        if context.coordinator.loadedAudioUnitID != currentID {
            loadEditor(into: nsViewController, coordinator: context.coordinator)
        }
    }

    private func loadEditor(into containerVC: NSViewController, coordinator: Coordinator) {
        coordinator.requestGeneration += 1
        let generation = coordinator.requestGeneration
        coordinator.loadedAudioUnitID = audioUnit.map(ObjectIdentifier.init)
        coordinator.windowFitter.editorWillLoad()

        for child in containerVC.children {
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        for subview in containerVC.view.subviews {
            subview.removeFromSuperview()
        }

        guard let auNode = audioUnit else {
            showEmptyMessage(vc: containerVC, message: "No Audio Unit Loaded")
            return
        }

        auNode.auAudioUnit.requestViewController { vc in
            DispatchQueue.main.async {
                guard coordinator.requestGeneration == generation else { return }

                guard let viewController = vc else {
                    self.showEmptyMessage(
                        vc: containerVC,
                        message: "Plugin loaded, but it did not provide a custom editor interface."
                    )
                    return
                }

                let preferred = viewController.preferredContentSize
                let frameSize = viewController.view.frame.size
                let nativeSize = NSSize(
                    width: preferred.width > 0 ? preferred.width : frameSize.width,
                    height: preferred.height > 0 ? preferred.height : frameSize.height
                )

                let scrollView = AUPluginScrollView(frame: containerVC.view.bounds)
                scrollView.translatesAutoresizingMaskIntoConstraints = false
                scrollView.hasVerticalScroller = true
                scrollView.hasHorizontalScroller = true
                scrollView.autohidesScrollers = true
                scrollView.drawsBackground = false
                scrollView.borderType = .noBorder
                scrollView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                scrollView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

                let documentView = AUPluginDocumentView(frame: containerVC.view.bounds)

                containerVC.addChild(viewController)
                let pluginView = viewController.view
                pluginView.translatesAutoresizingMaskIntoConstraints = false
                documentView.addSubview(pluginView)

                NSLayoutConstraint.activate([
                    pluginView.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
                    pluginView.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
                    pluginView.topAnchor.constraint(equalTo: documentView.topAnchor),
                    pluginView.bottomAnchor.constraint(equalTo: documentView.bottomAnchor)
                ])

                scrollView.documentView = documentView
                containerVC.view.addSubview(scrollView)

                NSLayoutConstraint.activate([
                    scrollView.leadingAnchor.constraint(equalTo: containerVC.view.leadingAnchor),
                    scrollView.trailingAnchor.constraint(equalTo: containerVC.view.trailingAnchor),
                    scrollView.topAnchor.constraint(equalTo: containerVC.view.topAnchor),
                    scrollView.bottomAnchor.constraint(equalTo: containerVC.view.bottomAnchor)
                ])

                // The plugin's default size isn't a minimum (both Helix editors lay out at any
                // size), so the floor is the plugin's minimum editor size instead.
                scrollView.minimumDocumentSize = minimumEditorSize

                coordinator.windowFitter.editorDidLoad(nativeSize: nativeSize)
            }
        }
    }

    private func showEmptyMessage(vc: NSViewController, message: String) {
        let textField = NSTextField(labelWithString: message)
        textField.alignment = .center
        textField.font = NSFont.systemFont(ofSize: 16, weight: .medium)
        textField.textColor = .secondaryLabelColor
        textField.frame = vc.view.bounds
        textField.autoresizingMask = [.width, .height]
        vc.view.addSubview(textField)
    }

    @MainActor
    public final class Coordinator {
        var loadedAudioUnitID: ObjectIdentifier?
        var requestGeneration: Int = 0
        let windowFitter: EditorWindowFitter

        init(fitPolicy: EditorWindowFitPolicy) {
            windowFitter = EditorWindowFitter(policy: fitPolicy)
        }

        /// Makes an editor request that is still in flight obsolete and lets go of the window.
        func invalidate() {
            requestGeneration += 1
            windowFitter.editorWillLoad()
            windowFitter.containerDidMove(to: nil)
        }
    }
}
