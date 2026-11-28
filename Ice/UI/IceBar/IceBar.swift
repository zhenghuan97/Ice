//
//  IceBar.swift
//  Ice
//

import Combine
import SwiftUI

// MARK: - IceBarPanel

final class IceBarPanel: NSPanel {
    private weak var appState: AppState?

    private(set) var currentSection: MenuBarSection.Name?

    private lazy var colorManager = IceBarColorManager(iceBarPanel: self)
    private lazy var tooltipPanel = IceBarTooltipPanel()

    var currentColorInfo: MenuBarAverageColorInfo? {
        colorManager.colorInfo
    }

    private var presentationID = UUID()
    private var presentationScreen: NSScreen?
    private var presentationApplication: NSRunningApplication?
    private var horizontalAnchor: CGFloat?
    private var topInset: CGFloat = 0
    private var presentationLocation: IceBarLocation = .dynamic

    private var refreshTask: Task<Void, Never>?

    private var cancellables = Set<AnyCancellable>()

    init(appState: AppState) {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        self.appState = appState
        self.title = "Ice Bar"
        self.titlebarAppearsTransparent = true
        self.isMovableByWindowBackground = false
        self.allowsToolTipsWhenApplicationIsInactive = false
        self.isFloatingPanel = true
        self.animationBehavior = .none
        self.backgroundColor = .clear
        self.hasShadow = false
        self.level = .mainMenu + 1
        self.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .moveToActiveSpace]
    }

    func performSetup() {
        configureCancellables()
    }

    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        // Close the panel when the active space changes, or when the screen parameters change.
        Publishers.Merge(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification),
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
        )
        .sink { [weak self] _ in
            self?.close()
        }
        .store(in: &c)

        // Hide the tooltip when Ice resigns active; dismiss the Ice Bar (and tooltip)
        // when another application activates and auto-rehide is enabled.
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in
                self?.tooltipPanel.hideImmediately()
            }
            .store(in: &c)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self else {
                    return
                }
                guard
                    let activatedApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                    activatedApp != .current,
                    activatedApp == NSWorkspace.shared.frontmostApplication
                else {
                    return
                }
                tooltipPanel.hideImmediately()
                guard
                    isVisible,
                    activatedApp.activationPolicy == .regular,
                    activatedApp != presentationApplication,
                    let appState,
                    !appState.itemManager.isPerformingAXInteraction
                else {
                    return
                }
                let settings = appState.settingsManager.generalSettingsManager
                if settings.autoRehide, settings.rehideStrategy != .timed {
                    close()
                }
            }
            .store(in: &c)

        if
            let section = appState?.menuBarManager.section(withName: .hidden),
            let window = section.controlItem.window
        {
            window.publisher(for: \.frame)
                .debounce(for: 0.1, scheduler: DispatchQueue.main)
                .sink { [weak self, weak window] _ in
                    guard
                        let self,
                        let appState,
                        // Only continue if the menu bar is automatically hidden, as Ice
                        // can't currently display its menu bar items.
                        appState.menuBarManager.isMenuBarHiddenBySystemUserDefaults,
                        let info = window.flatMap({ UInt32(exactly: $0.windowNumber) }).flatMap({ WindowInfo(windowID: $0) }),
                        // Window being offscreen means the menu bar is currently hidden.
                        // Close the bar, as things will start to look weird if we don't.
                        !info.isOnScreen
                    else {
                        return
                    }
                    close()
                }
                .store(in: &c)
        }

        // Update the panel's origin whenever its size changes.
        publisher(for: \.frame)
            .map(\.size)
            .removeDuplicates()
            .sink { [weak self] _ in
                guard
                    let self,
                    let screen = presentationScreen
                else {
                    return
                }
                updateOrigin(for: screen)
            }
            .store(in: &c)

        cancellables = c
    }

    static let hoverPadding: CGFloat = 10

    func containsPointer(_ location: CGPoint) -> Bool {
        isVisible && frame.insetBy(dx: -Self.hoverPadding, dy: -Self.hoverPadding).contains(location)
    }

    private func updateOrigin(for screen: NSScreen) {
        let bounds = screen.frame
        let originY = max(bounds.minY, bounds.maxY - topInset - frame.height - 1)
        let maximumX = max(bounds.minX, bounds.maxX - frame.width)
        let preferredX = switch presentationLocation {
        case .leftAligned: bounds.minX
        case .rightAligned: maximumX
        case .dynamic, .mousePointer, .iceIcon:
            horizontalAnchor.map { $0 - frame.width / 2 } ?? (bounds.midX - frame.width / 2)
        }
        setFrameOrigin(CGPoint(x: preferredX.clamped(to: bounds.minX...maximumX), y: originY))
    }

    func show(section: MenuBarSection.Name, on screen: NSScreen) {
        guard let appState else {
            return
        }

        // Important that we set the navigation state and current section before updating the cache.
        appState.navigationState.isIceBarPresented = true
        let request = UUID()
        presentationID = request
        if let previousSection = currentSection, previousSection != section {
            appState.menuBarManager.section(withName: previousSection)?.iceBarDidClose()
        }
        currentSection = section
        presentationScreen = screen
        presentationApplication = NSWorkspace.shared.frontmostApplication
        let imageCache = appState.imageCache
        let cachedHeight = imageCache.screen?.displayID == screen.displayID ? imageCache.menuBarHeight : nil
        topInset = max(screen.safeAreaInsets.top, cachedHeight ?? screen.getMenuBarHeight() ?? NSStatusBar.system.thickness)
        presentationLocation = appState.settingsManager.generalSettingsManager.iceBarLocation
        let followsPointer = presentationLocation == .mousePointer ||
            (presentationLocation == .dynamic && appState.eventManager.isMouseInsideEmptyMenuBarSpace)
        let iconFrame = appState.menuBarManager.section(withName: .visible)?.controlItem.frame
        let sameScreenIconMidX = iconFrame.flatMap { frame in
            screen.frame.contains(CGPoint(x: frame.midX, y: screen.frame.midY)) ? frame.midX : nil
        }
        let pointerX = MouseCursor.locationAppKit.flatMap { point in
            screen.frame.contains(CGPoint(x: point.x, y: screen.frame.midY)) ? point.x : nil
        }
        horizontalAnchor = followsPointer ? (pointerX ?? sameScreenIconMidX ?? screen.frame.midX) : (sameScreenIconMidX ?? screen.frame.midX)
        refreshTask?.cancel()
        refreshTask = nil

        colorManager.seedColorInfoIfNeeded(appState.menuBarManager.averageColorInfo)
        tooltipPanel.hideImmediately()
        ignoresMouseEvents = false
        let wasVisible = isVisible
        let hostingView = IceBarHostingView(
            appState: appState,
            colorManager: colorManager,
            screen: screen,
            section: section,
            onHoverChange: { [weak self] item, anchorFrame, isHovering in
                guard let self, let activeScreen = self.presentationScreen ?? self.screen else {
                    return
                }
                if isHovering {
                    self.tooltipPanel.show(
                        itemID: item.windowID,
                        title: item.displayName,
                        anchoredTo: anchorFrame,
                        on: activeScreen
                    )
                } else {
                    self.tooltipPanel.scheduleHide(for: item.windowID)
                }
            },
            onItemMouseDown: { [weak self] in
                self?.tooltipPanel.hideImmediately()
            },
            onScroll: { [weak self] in
                self?.tooltipPanel.hideImmediately()
            },
            closePanel: { [weak self] in
                self?.close()
            }
        )
        contentView = hostingView
        updateOrigin(for: screen)
        if wasVisible {
            alphaValue = 1
            orderFrontRegardless()
        } else {
            alphaValue = 0.01
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.11
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 1
            }
        }
        DispatchQueue.main.async { [weak self, weak hostingView] in
            guard let self, self.isVisible, self.presentationID == request else {
                return
            }
            hostingView?.syncPointerHover()
        }

        refreshTask = Task { [weak self, weak appState] in
            guard let self, let appState else { return }
            async let colorUpdate: Void = colorManager.updateAllProperties(with: frame, screen: screen)
            await appState.itemManager.cacheItemsIfNeeded()
            guard !Task.isCancelled, request == presentationID else { return }
            if ScreenCapture.cachedCheckPermissions() {
                await appState.imageCache.updateCache(on: screen)
            }
            _ = await colorUpdate
        }
    }

    override func orderOut(_ sender: Any?) {
        tooltipPanel.hideImmediately()
        super.orderOut(sender)
    }

    override func close() {
        presentationID = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        tooltipPanel.hideImmediately()
        ignoresMouseEvents = true
        if let currentSection {
            appState?.menuBarManager.section(withName: currentSection)?.iceBarDidClose()
        }
        currentSection = nil
        presentationScreen = nil
        presentationApplication = nil
        appState?.navigationState.isIceBarPresented = false
        guard isVisible else { return }
        super.close()
        contentView = nil
    }
}

// MARK: - IceBarTooltipPanel

@MainActor
private final class IceBarTooltipPanel: NSPanel {
    private var pendingTask: Task<Void, Never>?
    private var currentTitle: String?
    private var activeItemID: CGWindowID?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        self.title = "Ice Bar Tooltip"
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.ignoresMouseEvents = true
        self.animationBehavior = .none
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = true
        self.level = .mainMenu + 2
        self.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .moveToActiveSpace]
    }

    func show(itemID: CGWindowID, title: String, anchoredTo anchorFrame: CGRect, on screen: NSScreen) {
        pendingTask?.cancel()
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hideImmediately()
            return
        }
        activeItemID = itemID
        if isVisible {
            present(title: trimmed, anchoredTo: anchorFrame, on: screen, animated: false)
            return
        }
        pendingTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.activeItemID == itemID else {
                return
            }
            self.present(title: trimmed, anchoredTo: anchorFrame, on: screen, animated: true)
        }
    }

    func scheduleHide(for itemID: CGWindowID) {
        guard activeItemID == itemID else {
            return
        }
        pendingTask?.cancel()
        guard isVisible else {
            activeItemID = nil
            return
        }
        pendingTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(80))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.activeItemID == itemID else {
                return
            }
            self.hideImmediately()
        }
    }

    func hideImmediately() {
        pendingTask?.cancel()
        pendingTask = nil
        currentTitle = nil
        activeItemID = nil
        guard isVisible else {
            return
        }
        orderOut(nil)
    }

    private func present(title: String, anchoredTo anchorFrame: CGRect, on screen: NSScreen, animated: Bool) {
        if currentTitle != title || contentView == nil {
            currentTitle = title
            let pill = IceBarTooltipView(title: title)
            let hosting = NSHostingView(rootView: pill)
            let fittingSize = hosting.fittingSize
            hosting.frame = CGRect(origin: .zero, size: fittingSize)
            contentView = hosting
            setContentSize(fittingSize)
        }

        let bounds = screen.frame
        let horizontalMargin: CGFloat = 8
        let minX = bounds.minX + horizontalMargin
        let maxX = max(minX, bounds.maxX - frame.width - horizontalMargin)
        let originX = (anchorFrame.midX - frame.width / 2).clamped(to: minX...maxX)
        let gap: CGFloat = 5
        var originY = anchorFrame.minY - frame.height - gap
        if originY < bounds.minY + 4 {
            originY = min(bounds.maxY - frame.height - 4, anchorFrame.maxY + gap)
        }
        setFrameOrigin(CGPoint(x: originX, y: originY))

        if animated {
            alphaValue = 0.01
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.09
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 1
            }
        } else {
            alphaValue = 1
            orderFrontRegardless()
        }
    }
}

// MARK: - IceBarTooltipView

private struct IceBarTooltipView: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String

    var body: some View {
        Text(verbatim: title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(.primary.opacity(colorScheme == .dark ? 0.24 : 0.14), lineWidth: 0.5)
            }
    }
}

// MARK: - IceBarHostingView

private final class IceBarHostingView: NSHostingView<AnyView> {
    private let onScroll: () -> Void

    override var safeAreaInsets: NSEdgeInsets {
        NSEdgeInsets()
    }

    init(
        appState: AppState,
        colorManager: IceBarColorManager,
        screen: NSScreen,
        section: MenuBarSection.Name,
        onHoverChange: @escaping (MenuBarItem, CGRect, Bool) -> Void,
        onItemMouseDown: @escaping () -> Void,
        onScroll: @escaping () -> Void,
        closePanel: @escaping () -> Void
    ) {
        self.onScroll = onScroll
        super.init(
            rootView: IceBarContentView(
                screen: screen,
                section: section,
                onHoverChange: onHoverChange,
                onItemMouseDown: onItemMouseDown,
                closePanel: closePanel
            )
            .environmentObject(appState)
            .environmentObject(appState.appearanceManager)
            .environmentObject(appState.imageCache)
            .environmentObject(appState.itemManager)
            .environmentObject(appState.menuBarManager)
            .environmentObject(colorManager)
            .erasedToAnyView()
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @available(*, unavailable)
    required init(rootView: AnyView) {
        fatalError("init(rootView:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        onScroll()
        super.scrollWheel(with: event)
    }

    func syncPointerHover() {
        func visit(_ view: NSView) {
            if let itemView = view as? IceBarItemClickView.Represented {
                itemView.syncPointerHover()
            }
            for subview in view.subviews {
                visit(subview)
            }
        }
        visit(self)
    }
}

// MARK: - IceBarContentView

private struct IceBarContentView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var appearanceManager: MenuBarAppearanceManager
    @EnvironmentObject var colorManager: IceBarColorManager
    @EnvironmentObject var itemManager: MenuBarItemManager
    @EnvironmentObject var imageCache: MenuBarItemImageCache
    @EnvironmentObject var menuBarManager: MenuBarManager
    @State private var frame = CGRect.zero
    @State private var scrollIndicatorsFlashTrigger = 0

    let screen: NSScreen
    let section: MenuBarSection.Name
    let onHoverChange: (MenuBarItem, CGRect, Bool) -> Void
    let onItemMouseDown: () -> Void
    let closePanel: () -> Void

    private var items: [MenuBarItem] {
        itemManager.itemCache.managedItems(for: section)
    }

    private var configuration: MenuBarAppearanceConfigurationV2 {
        appearanceManager.configuration
    }

    private var horizontalPadding: CGFloat {
        configuration.hasRoundedShape ? 7 : 5
    }

    private var verticalPadding: CGFloat {
        screen.hasNotch ? 0 : 2
    }

    private var screenMenuBarHeight: CGFloat? {
        if imageCache.screen?.displayID == screen.displayID, let height = imageCache.menuBarHeight {
            return height
        }
        return screen.getMenuBarHeight()
    }

    private var contentHeight: CGFloat? {
        guard let menuBarHeight = screenMenuBarHeight else {
            return nil
        }
        if configuration.shapeKind != .none && configuration.isInset && screen.hasNotch {
            return menuBarHeight - appState.appearanceManager.menuBarInsetAmount * 2
        }
        return menuBarHeight
    }

    private var clipShape: AnyInsettableShape {
        if configuration.hasRoundedShape {
            AnyInsettableShape(Capsule())
        } else {
            AnyInsettableShape(RoundedRectangle(cornerRadius: frame.height / 5, style: .continuous))
        }
    }

    private var shadowOpacity: CGFloat {
        configuration.current.hasShadow ? 0.5 : 0.33
    }

    var body: some View {
        ZStack {
            content
                .frame(height: contentHeight)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .layoutBarStyle(appState: appState, averageColorInfo: colorManager.colorInfo)
                .foregroundStyle(colorManager.colorInfo?.color.brightness ?? 0 > 0.67 ? .black : .white)
                .clipShape(clipShape)
                .shadow(color: .black.opacity(shadowOpacity), radius: 2.5)

            if configuration.current.hasBorder {
                clipShape
                    .inset(by: configuration.current.borderWidth / 2)
                    .stroke(lineWidth: configuration.current.borderWidth)
                    .foregroundStyle(Color(cgColor: configuration.current.borderColor))
            } else {
                let isLightBar = (colorManager.colorInfo?.color.brightness ?? 0) > 0.67
                clipShape
                    .strokeBorder(
                        isLightBar ? Color.black.opacity(0.12) : Color.white.opacity(0.18),
                        lineWidth: 0.5
                    )
            }
        }
        .padding(5)
        .frame(maxWidth: screen.frame.width)
        .fixedSize()
        .onFrameChange(update: $frame)
    }

    @ViewBuilder
    private var content: some View {
        if !ScreenCapture.cachedCheckPermissions() {
            HStack {
                Text("The Ice Bar requires screen recording permissions.")

                Button {
                    closePanel()
                    appState.navigationState.settingsNavigationIdentifier = .advanced
                    appState.appDelegate?.openSettingsWindow()
                } label: {
                    Text("Open Ice Settings")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.link)
            }
            .padding(.horizontal, 10)
        } else if menuBarManager.isMenuBarHiddenBySystemUserDefaults {
            Text("Ice cannot display menu bar items for automatically hidden menu bars")
                .padding(.horizontal, 10)
        } else if items.isEmpty {
            Text("No items in this section")
                .padding(.horizontal, 10)
        } else if imageCache.cacheFailed(for: section) {
            Text("Unable to display menu bar items")
                .padding(.horizontal, 10)
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(items, id: \.windowID) { item in
                        IceBarItemView(
                            item: item,
                            onHoverChange: onHoverChange,
                            onItemMouseDown: onItemMouseDown,
                            closePanel: closePanel
                        )
                    }
                }
            }
            .environment(\.isScrollEnabled, frame.width >= screen.frame.width - 1)
            .defaultScrollAnchor(.trailing)
            .scrollIndicatorsFlash(trigger: scrollIndicatorsFlashTrigger)
            .task {
                scrollIndicatorsFlashTrigger += 1
            }
        }
    }
}

// MARK: - IceBarItemView

private struct IceBarItemView: View {
    @EnvironmentObject var imageCache: MenuBarItemImageCache
    @EnvironmentObject var itemManager: MenuBarItemManager

    let item: MenuBarItem
    let onHoverChange: (MenuBarItem, CGRect, Bool) -> Void
    let onItemMouseDown: () -> Void
    let closePanel: () -> Void

    @State private var hovering = false
    @State private var pressed = false

    private var leftClickAction: () -> Void {
        return { [weak itemManager] in
            guard let itemManager else {
                return
            }
            closePanel()
            itemManager.tempShowItem(item, clickWhenFinished: true, mouseButton: .left)
        }
    }

    private var rightClickAction: () -> Void {
        return { [weak itemManager] in
            guard let itemManager else {
                return
            }
            closePanel()
            itemManager.tempShowItem(item, clickWhenFinished: true, mouseButton: .right)
        }
    }

    private var image: NSImage? {
        guard
            let image = imageCache.images[item.info],
            let scale = imageCache.imageScale(for: item)
        else {
            return nil
        }
        let size = CGSize(
            width: CGFloat(image.width) / scale,
            height: CGFloat(image.height) / scale
        )
        return NSImage(cgImage: image, size: size)
    }

    var body: some View {
        if let image {
            Image(nsImage: image)
                .padding(.horizontal, 3)
                .padding(.vertical, 2)
                .scaleEffect(pressed ? 0.94 : 1)
                .background(
                    .foreground.opacity(pressed ? 0.22 : hovering ? 0.14 : 0),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.08), value: pressed)
                .contentShape(Rectangle())
                .overlay {
                    IceBarItemClickView(
                        hovering: $hovering,
                        pressed: $pressed,
                        item: item,
                        onHoverChange: onHoverChange,
                        onItemMouseDown: onItemMouseDown,
                        leftClickAction: leftClickAction,
                        rightClickAction: rightClickAction
                    )
                }
                .accessibilityLabel(item.displayName)
                .accessibilityAction(named: "left click", leftClickAction)
                .accessibilityAction(named: "right click", rightClickAction)
        }
    }
}

// MARK: - IceBarItemClickView

private struct IceBarItemClickView: NSViewRepresentable {
    final class Represented: NSView {
        var hovering: Binding<Bool>
        var pressed: Binding<Bool>
        var item: MenuBarItem
        private var hoverTrackingArea: NSTrackingArea?

        var onHoverChange: (MenuBarItem, CGRect, Bool) -> Void
        var onItemMouseDown: () -> Void
        var leftClickAction: () -> Void
        var rightClickAction: () -> Void

        private var lastLeftMouseDownDate = Date.now
        private var lastRightMouseDownDate = Date.now

        private var lastLeftMouseDownLocation = CGPoint.zero
        private var lastRightMouseDownLocation = CGPoint.zero

        override var mouseDownCanMoveWindow: Bool { false }

        init(configuration: IceBarItemClickView) {
            self.hovering = configuration.$hovering
            self.pressed = configuration.$pressed
            self.item = configuration.item
            self.onHoverChange = configuration.onHoverChange
            self.onItemMouseDown = configuration.onItemMouseDown
            self.leftClickAction = configuration.leftClickAction
            self.rightClickAction = configuration.rightClickAction
            super.init(frame: .zero)
            self.toolTip = nil
            setAccessibilityElement(true)
            setAccessibilityLabel(item.displayName)
            setAccessibilityHelp(item.displayName)
        }

        private var isPointerInside: Bool {
            guard let window, window.isVisible, !bounds.isEmpty else {
                return false
            }
            let pointerInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let localPoint = convert(pointerInWindow, from: nil)
            return bounds.contains(localPoint)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncPointerHover()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverTrackingArea {
                removeTrackingArea(hoverTrackingArea)
            }
            var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
            let inside = isPointerInside
            if inside {
                options.insert(.assumeInside)
            }
            let area = NSTrackingArea(rect: .zero, options: options, owner: self)
            addTrackingArea(area)
            hoverTrackingArea = area
            if inside {
                syncPointerHover()
            }
        }

        func syncPointerHover() {
            guard isPointerInside else {
                return
            }
            if !hovering.wrappedValue {
                hovering.wrappedValue = true
            }
            onHoverChange(item, screenFrame, true)
        }

        private var screenFrame: CGRect {
            let rectInWindow = convert(bounds, to: nil)
            return window?.convertToScreen(rectInWindow) ?? rectInWindow
        }

        override func mouseEntered(with event: NSEvent) {
            hovering.wrappedValue = true
            onHoverChange(item, screenFrame, true)
        }

        override func mouseExited(with event: NSEvent) {
            hovering.wrappedValue = false
            onHoverChange(item, screenFrame, false)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private func absoluteDistance(_ p1: CGPoint, _ p2: CGPoint) -> CGFloat {
            hypot(p1.x - p2.x, p1.y - p2.y).magnitude
        }

        override func mouseDown(with event: NSEvent) {
            pressed.wrappedValue = true
            onItemMouseDown()
            lastLeftMouseDownDate = .now
            lastLeftMouseDownLocation = NSEvent.mouseLocation
        }

        override func rightMouseDown(with event: NSEvent) {
            pressed.wrappedValue = true
            onItemMouseDown()
            lastRightMouseDownDate = .now
            lastRightMouseDownLocation = NSEvent.mouseLocation
        }

        override func mouseUp(with event: NSEvent) {
            pressed.wrappedValue = false
            guard
                Date.now.timeIntervalSince(lastLeftMouseDownDate) < 0.75,
                absoluteDistance(lastLeftMouseDownLocation, NSEvent.mouseLocation) < 10
            else {
                return
            }
            leftClickAction()
        }

        override func rightMouseUp(with event: NSEvent) {
            pressed.wrappedValue = false
            guard
                Date.now.timeIntervalSince(lastRightMouseDownDate) < 0.75,
                absoluteDistance(lastRightMouseDownLocation, NSEvent.mouseLocation) < 10
            else {
                return
            }
            rightClickAction()
        }
    }

    @Binding var hovering: Bool
    @Binding var pressed: Bool
    let item: MenuBarItem

    let onHoverChange: (MenuBarItem, CGRect, Bool) -> Void
    let onItemMouseDown: () -> Void
    let leftClickAction: () -> Void
    let rightClickAction: () -> Void

    func makeNSView(context: Context) -> Represented {
        Represented(configuration: self)
    }

    func updateNSView(_ nsView: Represented, context: Context) {
        nsView.hovering = $hovering
        nsView.pressed = $pressed
        nsView.onHoverChange = onHoverChange
        nsView.onItemMouseDown = onItemMouseDown
        nsView.leftClickAction = leftClickAction
        nsView.rightClickAction = rightClickAction
        if nsView.item != item {
            nsView.item = item
            nsView.setAccessibilityLabel(item.displayName)
            nsView.setAccessibilityHelp(item.displayName)
        }
    }
}
