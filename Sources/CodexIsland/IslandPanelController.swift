import AppKit
import Combine
import QuartzCore
import SwiftUI

final class IslandPanel: NSPanel {
    var allowsKeyboardInput = false
    var onEscape: (() -> Void)?
    var hasActivePopover = false
    var onPopoverDismissed: (() -> Void)?
    override var canBecomeKey: Bool { allowsKeyboardInput }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // NSWindow normally pushes borderless panels below the menu bar's
        // visibleFrame. This panel intentionally occupies the camera/notch area.
        frameRect
    }
}

@MainActor
final class IslandPanelController: NSObject {
    private let compactSize = NSSize(
        width: IslandLayout.compactFallbackWidth,
        height: IslandLayout.compactFallbackHeight
    )
    private let viewModel: CodexStatusViewModel
    private let navigation: IslandNavigation
    private var subscriptions = Set<AnyCancellable>()
    private let displayGeometry = IslandDisplayGeometry()
    private let displaySelection: IslandDisplaySelectionModel
    private let panel: IslandPanel
    private var expandWorkItem: DispatchWorkItem?
    private var collapseWorkItem: DispatchWorkItem?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var pointerIsInside = false
    private var targetScreen: NSScreen?
    private var screenObserver: NSObjectProtocol?
    private var menuObservers: [NSObjectProtocol] = []
    private var trackingMenus = Set<ObjectIdentifier>()
    private var displayTransitionGeneration = 0

    init(viewModel: CodexStatusViewModel, configurationService: CodexConfigurationService, navigation: IslandNavigation) {
        self.viewModel = viewModel
        self.navigation = navigation
        displaySelection = IslandDisplaySelectionModel()
        panel = IslandPanel(
            contentRect: NSRect(origin: .zero, size: compactSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        configurePanel(panel)
        let hostingView = NSHostingView(
            rootView: IslandView(
                viewModel: viewModel,
                displayGeometry: displayGeometry,
                displaySelection: displaySelection,
                configurationService: configurationService,
                navigation: navigation,
                onCopyScreenshot: { [weak self] in
                    guard let contentView = self?.panel.contentView else {
                        return false
                    }
                    return IslandScreenshotService.copyPNG(from: contentView)
                },
                readContextPointer: { [weak self] in self?.contextPointer }
            )
        )
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.isOpaque = false
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView
        panel.onEscape = { [weak navigation] in navigation?.back() }
        panel.onPopoverDismissed = { [weak self] in
            self?.evaluatePointerPosition(forceHoverUpdate: true)
        }
        navigation.$page
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                // Published emits before the new value is installed.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.viewModel.isExpanded else { return }
                    self.reposition(animated: true)
                    self.updatePageInteraction()
                }
            }
            .store(in: &subscriptions)

        navigation.$isActivityChartExpanded
            .dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.viewModel.isExpanded, self.navigation.page == .dashboard else { return }
                    // Chart disclosure changes only the space below the accounts.
                    self.reposition(animated: false)
                }
            }
            .store(in: &subscriptions)

        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
            menuObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] notification in
                guard let menu = notification.object as? NSMenu else { return }
                MainActor.assumeIsolated {
                    self?.menuTrackingChanged(menu, isTracking: name == NSMenu.didBeginTrackingNotification)
                }
            })
        }

        displaySelection.onPreferenceChange = { [weak self] in
            guard let self else { return }
            self.scheduleDisplayPreferenceChange()
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.targetScreen = self.initialTargetScreen()
                self.displaySelection.refresh()
                if self.panel.isVisible {
                    self.reposition(animated: false)
                }
                self.evaluatePointerPosition()
            }
        }
    }

    deinit {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        menuObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func start() {
        displaySelection.refresh()
        targetScreen = initialTargetScreen()
        reposition(animated: false)
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        installPointerMonitoring()
        evaluatePointerPosition()
    }

    func stop() {
        displayTransitionGeneration &+= 1
        expandWorkItem?.cancel()
        collapseWorkItem?.cancel()
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        panel.orderOut(nil)
    }

    private func scheduleDisplayPreferenceChange() {
        // A display choice is made while the expanded panel is tracking the
        // pointer on the old screen. Cancel that interaction before moving the
        // panel so a pending collapse animation cannot race the cross-screen
        // frame update.
        expandWorkItem?.cancel()
        expandWorkItem = nil
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        pointerIsInside = false
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
        viewModel.isExpanded = false
        navigation.reset()

        // Moving an NSHostingView-backed window synchronously from the SwiftUI
        // button action can re-enter AppKit's constraint update cycle when the
        // target screen changes its safe-area insets. Wait until the picker
        // animation and the current display cycle have finished before setting
        // the cross-screen frame.
        displayTransitionGeneration &+= 1
        let generation = displayTransitionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self,
                  self.displayTransitionGeneration == generation else {
                return
            }
            self.completeDisplayPreferenceChange()
        }
    }

    private func completeDisplayPreferenceChange() {
        // Rebuild the NSScreen mapping before resolving the saved display, then
        // reattach the nonactivating panel to the target display's active Space.
        displaySelection.refresh()
        reposition(animated: false)
        panel.orderFrontRegardless()
        evaluatePointerPosition()
    }

    private func installPointerMonitoring() {
        guard globalMouseMonitor == nil, localMouseMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .leftMouseUp,
            .rightMouseUp,
            .otherMouseUp
        ]

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let released = [.leftMouseUp, .rightMouseUp, .otherMouseUp].contains(event.type)
            Task { @MainActor in self?.evaluatePointerPosition(forceHoverUpdate: released) }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let released = [.leftMouseUp, .rightMouseUp, .otherMouseUp].contains(event.type)
            Task { @MainActor in self?.evaluatePointerPosition(forceHoverUpdate: released) }
            return event
        }
    }

    private func configurePanel(_ panel: IslandPanel) {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.tabbingMode = .disallowed
        panel.acceptsMouseMovedEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .canJoinAllApplications,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]
        // Keep this assignment last. Setting isFloatingPanel afterwards resets
        // the effective Core Graphics layer to the ordinary floating level (3),
        // which lets the menu bar (24/25) cover the top of the expanded island.
        panel.level = NSWindow.Level(
            rawValue: NSWindow.Level.popUpMenu.rawValue + 1
        )
    }

    private func handleHover(_ hovering: Bool) {
        expandWorkItem?.cancel()
        expandWorkItem = nil
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        guard trackingMenus.isEmpty else { return }

        if hovering {
            let workItem = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self, self.isPointerInsideInteractionRegion else { return }
                    self.setExpanded(true, animated: true)
                    self.viewModel.refreshIfStale()
                }
            }
            expandWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: workItem)
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.trackingMenus.isEmpty,
                      !self.panel.hasActivePopover,
                      NSEvent.pressedMouseButtons == 0,
                      !self.isPointerInsideInteractionRegion else { return }
                self.setExpanded(false, animated: true)
            }
        }
        collapseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: workItem)
    }

    private func evaluatePointerPosition(forceHoverUpdate: Bool = false) {
        let mouse = NSEvent.mouseLocation
        if !(viewModel.isExpanded && navigation.page.isModelInformationPage),
           let screen = screen(containing: mouse) {
            let targetChanged = targetScreen !== screen
            targetScreen = screen

            // Automatic mode follows the display containing the pointer. Do not
            // require a physical notch: most external displays do not expose one.
            if targetChanged,
               displaySelection.preference == .automatic,
               panel.isVisible {
                reposition(animated: false)
            }
        }

        let isInside = isPointerInsideInteractionRegion
        // Re-evaluate after releasing a slider drag outside the island even
        // when the pointer has not crossed the boundary a second time.
        guard isInside != pointerIsInside || forceHoverUpdate else { return }
        pointerIsInside = isInside
        handleHover(isInside)
    }

    private func setExpanded(_ expanded: Bool, animated: Bool) {
        guard expanded || trackingMenus.isEmpty else { return }
        if !panel.isVisible {
            reposition(animated: false)
            panel.orderFrontRegardless()
        }

        panel.ignoresMouseEvents = !expanded
        guard viewModel.isExpanded != expanded else { return }

        viewModel.isExpanded = expanded
        if !expanded {
            // Reset before the next hover can reopen the panel, independently
            // of when SwiftUI observes the collapsed state.
            navigation.reset()
        }
        updateKeyboardInteraction()
        reposition(animated: animated)
    }

    private func reposition(animated: Bool) {
        guard let screen = preferredScreen() else { return }
        let notch = notchGeometry(on: screen)
        let topRegionHeight = topRegionHeight(on: screen, hasNotch: notch != nil)
        displayGeometry.update(
            hasNotch: notch != nil,
            notchWidth: notch?.width ?? compactSize.width,
            topRegionHeight: topRegionHeight
        )
        let size = size(for: screen, topRegionHeight: topRegionHeight)
        let frame = frame(for: size, on: screen)

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    ? 0
                    : (viewModel.isExpanded ? 0.28 : 0.20)
                context.timingFunction = CAMediaTimingFunction(
                    controlPoints: 0.16,
                    1.00,
                    0.30,
                    1.00
                )
                panel.animator().setFrame(frame, display: true)
            } completionHandler: { [weak self] in
                // Collapsing the configuration page can move the compact island
                // to another display. A pointer already resting on its new
                // position must not need another mouse move to reopen it.
                Task { @MainActor in
                    guard let self, self.panel.isVisible else { return }
                    self.evaluatePointerPosition()
                }
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func preferredScreen() -> NSScreen? {
        if viewModel.isExpanded && navigation.page.isModelInformationPage,
           let current = panel.screen,
           NSScreen.screens.contains(where: { $0 === current }) {
            return current
        }
        return displaySelection.resolveScreen(
            automaticScreen: automaticPreferredScreen()
        )
    }

    private func automaticPreferredScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screen(containing: mouse)
            ?? targetScreen
            ?? panel.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func initialTargetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screen(containing: mouse)
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(point) })
    }

    private func frame(for size: NSSize, on screen: NSScreen) -> NSRect {
        let notchGeometry = notchGeometry(on: screen)
        let anchorX = notchGeometry?.centerX ?? screen.frame.midX
        let top = panelTop(on: screen)
        let scale = screen.backingScaleFactor
        func aligned(_ value: CGFloat) -> CGFloat {
            (value * scale).rounded() / scale
        }
        let origin = NSPoint(
            x: aligned(anchorX - size.width / 2),
            y: aligned(top - size.height)
        )
        return NSRect(
            origin: origin,
            size: NSSize(width: aligned(size.width), height: aligned(size.height))
        )
    }

    private func size(for screen: NSScreen, topRegionHeight: CGFloat) -> NSSize {
        if viewModel.isExpanded {
            return NSSize(
                width: min(IslandLayout.expandedWidth, screen.visibleFrame.width - 24),
                height: IslandLayout.expandedBodyHeight(
                    for: navigation.page, isActivityChartExpanded: navigation.isActivityChartExpanded
                )
                    + IslandLayout.expandedHeaderHeight(
                        forTopRegionHeight: topRegionHeight
                    )
            )
        }

        guard let notch = notchGeometry(on: screen) else {
            return NSSize(width: compactSize.width, height: topRegionHeight)
        }
        return NSSize(
            width: min(
                IslandLayout.compactWidth(forNotchWidth: notch.width),
                screen.visibleFrame.width - 24
            ),
            height: IslandLayout.compactHeight(
                forTopRegionHeight: topRegionHeight
            )
        )
    }

    private func updatePageInteraction() {
        expandWorkItem?.cancel()
        collapseWorkItem?.cancel()
        updateKeyboardInteraction()
        pointerIsInside = isPointerInsideInteractionRegion
        handleHover(pointerIsInside)
    }

    private func updateKeyboardInteraction() {
        let allowsInput = viewModel.isExpanded && navigation.page.isModelInformationPage
        panel.allowsKeyboardInput = allowsInput
        panel.becomesKeyOnlyIfNeeded = !allowsInput
        if allowsInput {
            panel.makeKey()
        } else {
            panel.makeFirstResponder(nil)
            if panel.isKeyWindow { panel.resignKey() }
        }
    }

    private func menuTrackingChanged(_ menu: NSMenu, isTracking: Bool) {
        if isTracking {
            guard viewModel.isExpanded else { return }
            trackingMenus.insert(ObjectIdentifier(menu))
            collapseWorkItem?.cancel()
            collapseWorkItem = nil
            return
        }
        guard trackingMenus.remove(ObjectIdentifier(menu)) != nil, trackingMenus.isEmpty else { return }
        pointerIsInside = isPointerInsideInteractionRegion
        handleHover(pointerIsInside)
    }

    private func topRegionHeight(on screen: NSScreen, hasNotch: Bool) -> CGFloat {
        if hasNotch {
            return IslandLayout.compactHeight(
                forTopRegionHeight: screen.safeAreaInsets.top
            )
        }

        // NSStatusBar.system.thickness describes status-item content, not the
        // full menu-bar reservation, and can differ substantially under display
        // scaling. visibleFrame gives the actual top edge available to windows.
        let measuredMenuBarHeight = max(
            0,
            screen.frame.maxY - screen.visibleFrame.maxY
        )
        let scale = max(1, screen.backingScaleFactor)
        let pixelAlignedHeight =
            (measuredMenuBarHeight * scale).rounded() / scale
        return IslandLayout.compactHeight(
            forTopRegionHeight: pixelAlignedHeight
        )
    }

    private func panelTop(on screen: NSScreen) -> CGFloat {
        screen.frame.maxY
    }

    private var isPointerInsideInteractionRegion: Bool {
        let mouse = NSEvent.mouseLocation
        let isInsideNotch = preferredScreen().flatMap(notchRect)?.contains(mouse) == true
        let isInsidePanel = panel.isVisible && panel.frame.contains(mouse)
        return isInsideNotch || isInsidePanel
    }

    private var contextPointer: CGPoint? {
        let frame = panel.frame
        let mouse = NSEvent.mouseLocation
        let yFromBottom = mouse.y - frame.minY
        let bottom = IslandLayout.expandedBottomPadding
        guard panel.isVisible, frame.contains(mouse),
              yFromBottom >= bottom,
              yFromBottom < bottom + IslandLayout.recentConversationsHeight else { return nil }
        return CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)
    }

    private func notchRect(on screen: NSScreen) -> NSRect? {
        guard let notch = notchGeometry(on: screen) else { return nil }
        let top = screen.frame.maxY
        let bottom = top - screen.safeAreaInsets.top
        return NSRect(
            x: notch.centerX - notch.width / 2,
            y: bottom,
            width: notch.width,
            height: top - bottom
        )
    }

    private func notchGeometry(on screen: NSScreen) -> (centerX: CGFloat, width: CGFloat)? {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else {
            return nil
        }
        let width = max(0, right.minX - left.maxX)
        guard width > 0 else { return nil }
        return ((left.maxX + right.minX) / 2, width)
    }
}
