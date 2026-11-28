//
//  EventManager.swift
//  Ice
//

import Cocoa
import Combine

/// Manager for the various event monitors maintained by the app.
@MainActor
final class EventManager {
    /// The shared app state.
    private weak var appState: AppState?

    /// Storage for internal observers.
    private var cancellables = Set<AnyCancellable>()
    private var hoverTask: Task<Void, Never>?
    private var smartRehideTask: Task<Void, Never>?
    private var pendingHoverAction: Bool?
    private var menuBarWindowFrames = [CGDirectDisplayID: (frame: CGRect?, expires: Date)]()
    private var menuBarWindowRefreshes = Set<CGDirectDisplayID>()

    private var isAXInteractionActive: Bool {
        if #available(macOS 26.0, *) {
            return appState?.itemManager.isPerformingAXInteraction == true ||
                appState?.menuBarManager.isTogglingNativeOverflow == true
        }
        return false
    }

    static func isNativeOverflowEvent(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == MenuBarManager.nativeOverflowEventMarker
    }

    func toggleSectionFromClick(_ section: MenuBarSection) {
        smartRehideTask?.cancel()
        cancelPendingHover()
        section.toggle()
        appState?.preventShowOnHover()
    }

    // MARK: Monitors

    /// Monitor for mouse down events.
    private(set) lazy var mouseDownMonitor = UniversalEventMonitor(
        mask: [.leftMouseDown, .rightMouseDown]
    ) { [weak self] event in
        guard let self, !isAXInteractionActive, !Self.isNativeOverflowEvent(event) else {
            return event
        }
        if #available(macOS 26.0, *), isMouseInsideNativeOverflowButton {
            cancelPendingHover()
            if event.type == .leftMouseDown {
                appState?.menuBarManager.handleNativeOverflowButtonClick()
            }
            return event
        }
        switch event.type {
        case .leftMouseDown:
            handleShowOnClick(with: event)
            handleSmartRehide(with: event)
        case .rightMouseDown:
            handleShowRightClickMenu()
        default:
            break
        }
        handlePreventShowOnHover(with: event)
        return event
    }

    /// Monitor for mouse up events.
    private(set) lazy var mouseUpMonitor = UniversalEventMonitor(
        mask: .leftMouseUp
    ) { [weak self] event in
        if self?.isAXInteractionActive == false, !Self.isNativeOverflowEvent(event) {
            self?.handleLeftMouseUp()
        }
        return event
    }

    /// Monitor for mouse dragged events.
    private(set) lazy var mouseDraggedMonitor = UniversalEventMonitor(
        mask: .leftMouseDragged
    ) { [weak self] event in
        if self?.isAXInteractionActive == false {
            self?.handleLeftMouseDragged(with: event)
        }
        return event
    }

    /// Monitor for mouse moved events.
    private(set) lazy var mouseMovedMonitor = UniversalEventMonitor(
        mask: .mouseMoved
    ) { [weak self] event in
        if !Self.isNativeOverflowEvent(event) {
            self?.handleShowOnHover()
        }
        return event
    }

    /// Monitor for scroll wheel events.
    private(set) lazy var scrollWheelMonitor = UniversalEventMonitor(
        mask: .scrollWheel
    ) { [weak self] event in
        self?.handleShowOnScroll(with: event)
        return event
    }

    // MARK: All Monitors

    /// All monitors maintained by the app.
    private lazy var allMonitors = [
        mouseDownMonitor,
        mouseUpMonitor,
        mouseDraggedMonitor,
        mouseMovedMonitor,
        scrollWheelMonitor,
    ]

    // MARK: Initializers

    /// Creates an event manager with the given app state.
    init(appState: AppState) {
        self.appState = appState
    }

    /// Sets up the manager.
    func performSetup() {
        startAll()
        configureCancellables()
    }

    /// Configures the internal observers for the manager.
    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        if let appState {
            if #available(macOS 26.0, *) {
                appState.itemManager.$isPerformingAXInteraction
                    .filter { $0 }
                    .sink { [weak self] _ in
                        self?.cancelPendingHover()
                    }
                    .store(in: &c)
            }
            if let hiddenSection = appState.menuBarManager.section(withName: .hidden) {
                // In fullscreen mode, the menu bar slides down from the top on hover. Observe
                // the frame of the hidden section's control item, which we know will always be
                // in the menu bar, and run the show-on-hover check when it changes.
                Publishers.CombineLatest(
                    hiddenSection.controlItem.$windowFrame,
                    appState.$isActiveSpaceFullscreen
                )
                .sink { [weak self] _, isFullscreen in
                    guard
                        let self,
                        isFullscreen
                    else {
                        return
                    }
                    handleShowOnHover()
                }
                .store(in: &c)
            }
        }

        cancellables = c
    }

    // MARK: Start/Stop

    /// Starts all monitors.
    func startAll() {
        for monitor in allMonitors {
            monitor.start()
        }
    }

    /// Stops all monitors.
    func stopAll() {
        for monitor in allMonitors {
            monitor.stop()
        }
    }
}

// MARK: - Handlers

extension EventManager {

    // MARK: Handle Show On Click

    private func handleShowOnClick(with event: NSEvent) {
        guard
            let appState,
            appState.settingsManager.generalSettingsManager.showOnClick,
            isMouseInsideEmptyMenuBarSpace
        else {
            return
        }

        if #available(macOS 26.0, *) {
            // A delivered status-item click belongs to AppKit, even during an AX layout update.
            guard !appState.menuBarManager.sections.contains(where: {
                let control = $0.controlItem
                return control.acceptsButtonClicks && control.window === event.window && event.window != nil
            }) else { return }
        }

        cancelPendingHover()
        if NSEvent.modifierFlags == .control {
            handleShowRightClickMenu()
        } else if
            NSEvent.modifierFlags == .option,
            appState.settingsManager.advancedSettingsManager.canToggleAlwaysHiddenSection
        {
            if let alwaysHiddenSection = appState.menuBarManager.section(withName: .alwaysHidden) {
                toggleSectionFromClick(alwaysHiddenSection)
            }
        } else {
            if let hiddenSection = appState.menuBarManager.section(withName: .hidden) {
                toggleSectionFromClick(hiddenSection)
            }
        }
    }

    // MARK: Handle Smart Rehide

    private func handleSmartRehide(with event: NSEvent) {
        guard
            let appState,
            !appState.menuBarManager.isViewingNativeOverflow,
            appState.settingsManager.generalSettingsManager.autoRehide,
            case .smart = appState.settingsManager.generalSettingsManager.rehideStrategy
        else {
            return
        }

        if let visibleSection = appState.menuBarManager.section(withName: .visible) {
            guard event.window !== visibleSection.controlItem.window else {
                return
            }
        }

        // Make sure clicking the Ice Bar doesn't trigger rehide.
        guard event.window !== appState.menuBarManager.iceBarPanel else {
            return
        }

        // Only continue if a section is currently visible.
        guard appState.menuBarManager.sections.contains(where: { !$0.isHidden }) else {
            return
        }

        // Make sure the mouse is not in the menu bar.
        guard !isMouseInsideMenuBar else {
            return
        }

        smartRehideTask?.cancel()
        let mouseLocation = MouseCursor.locationCoreGraphics
        smartRehideTask = Task {
            let initialSpaceID = Bridging.activeSpaceID

            // Sleep for a bit to give the window under the mouse a chance to focus.
            try? await Task.sleep(for: .seconds(0.25))
            guard !Task.isCancelled, !isAXInteractionActive else {
                return
            }

            // If clicking caused a space change, don't bother with the window check.
            if Bridging.activeSpaceID != initialSpaceID {
                for section in appState.menuBarManager.sections {
                    section.hide()
                }
                return
            }

            // Get the window that the user has clicked into.
            guard let mouseLocation else {
                return
            }
            let windowUnderMouse = await Task.detached(priority: .userInitiated) {
                WindowInfo.getOnScreenWindows(excludeDesktopWindows: false).first {
                    $0.layer < CGWindowLevelForKey(.cursorWindow) &&
                        $0.frame.contains(mouseLocation) && $0.title?.isEmpty == false
                }
            }.value
            guard !Task.isCancelled, !isAXInteractionActive, let owningApplication = windowUnderMouse?.owningApplication else {
                return
            }

            // The dock is an exception to the following check.
            if owningApplication.bundleIdentifier != "com.apple.dock" {
                // Only continue if the user has clicked into an active window with
                // a regular activation policy.
                guard
                    owningApplication.isActive,
                    owningApplication.activationPolicy == .regular
                else {
                    return
                }
            }

            // If all the above checks have passed, hide all sections.
            for section in appState.menuBarManager.sections {
                section.hide()
            }
        }
    }

    // MARK: Handle Show Right Click Menu

    private func handleShowRightClickMenu() {
        guard
            let appState,
            appState.settingsManager.advancedSettingsManager.showContextMenuOnRightClick,
            isMouseInsideEmptyMenuBarSpace,
            let mouseLocation = MouseCursor.locationAppKit
        else {
            return
        }
        appState.menuBarManager.showRightClickMenu(at: mouseLocation)
    }

    // MARK: Handle Prevent Show On Hover

    private func handlePreventShowOnHover(with event: NSEvent) {
        guard
            let appState,
            appState.settingsManager.generalSettingsManager.showOnHover,
            isMouseInsideMenuBar
        else {
            return
        }

        if isMouseInsideMenuBarItem {
            switch event.type {
            case .leftMouseDown:
                if appState.menuBarManager.sections.contains(where: { !$0.isHidden }) || isMouseInsideIceIcon {
                    // We have a left click that is inside the menu bar while at least one
                    // section is visible or the mouse is inside the Ice icon.
                    appState.preventShowOnHover()
                }
            case .rightMouseDown:
                if appState.menuBarManager.sections.contains(where: { !$0.isHidden }) {
                    // We have a right click that is inside the menu bar while at least one
                    // section is visible.
                    appState.preventShowOnHover()
                }
            default:
                break
            }
        } else if !isMouseInsideApplicationMenu {
            // We have a left or right click that is inside the menu bar, outside
            // a menu bar item, and outside the application menu, so it _must_ be
            // inside an empty menu bar space.
            appState.preventShowOnHover()
        }
    }

    // MARK: Handle Left Mouse Up

    private func handleLeftMouseUp() {
        guard let appearanceManager = appState?.appearanceManager else {
            return
        }
        appearanceManager.setIsDraggingMenuBarItem(false)
    }

    // MARK: Handle Left Mouse Dragged

    private func handleLeftMouseDragged(with event: NSEvent) {
        guard
            let appState,
            event.modifierFlags.contains(.command),
            isMouseInsideMenuBar
        else {
            return
        }

        // Notify each overlay panel that a menu bar item is being dragged.
        appState.appearanceManager.setIsDraggingMenuBarItem(true)

        // Don't continue if the setting to show the sections is disabled.
        guard appState.settingsManager.advancedSettingsManager.showAllSectionsOnUserDrag else {
            return
        }

        // Show all items, including section dividers.
        for section in appState.menuBarManager.sections {
            section.controlItem.state = .showItems
            guard
                section.controlItem.isSectionDivider,
                !section.controlItem.isVisible
            else {
                continue
            }
            section.controlItem.isVisible = true
        }
    }

    // MARK: Handle Show On Hover

    private func handleShowOnHover() {
        if #available(macOS 26.0, *) {
            handleModernHover()
            return
        }
        guard let appState else {
            return
        }

        // Make sure the "ShowOnHover" feature is enabled.
        guard appState.settingsManager.generalSettingsManager.showOnHover else {
            cancelPendingHover()
            return
        }

        if appState.isShowOnHoverPrevented {
            if
                appState.menuBarManager.sections.allSatisfy(\.isHidden),
                !isMouseInsideMenuBar,
                !isMouseInsideIceBar
            {
                appState.allowShowOnHover()
            } else {
                cancelPendingHover()
                return
            }
        }

        // Only continue if we have a hidden section (we should).
        guard let hiddenSection = appState.menuBarManager.section(withName: .hidden) else {
            cancelPendingHover()
            return
        }

        let shouldShow = hiddenSection.isHidden
        let eligible = shouldShow ? isMouseInsideEmptyMenuBarSpace : !isMouseInsideMenuBar && !isMouseInsideIceBar
        guard eligible else {
            cancelPendingHover()
            return
        }
        guard pendingHoverAction != shouldShow else {
            return
        }

        cancelPendingHover()
        pendingHoverAction = shouldShow
        let delay = appState.settingsManager.advancedSettingsManager.showOnHoverDelay

        hoverTask = Task { [weak self, weak hiddenSection] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self else {
                return
            }
            defer { cancelPendingHover() }
            guard
                let hiddenSection,
                hiddenSection.isHidden == shouldShow,
                appState.settingsManager.generalSettingsManager.showOnHover,
                !appState.isShowOnHoverPrevented
            else {
                return
            }
            if shouldShow && isMouseInsideEmptyMenuBarSpace {
                hiddenSection.show()
            } else if !shouldShow && !isMouseInsideMenuBar && !isMouseInsideIceBar {
                hiddenSection.hide()
            }
        }
    }

    private func cancelPendingHover() {
        hoverTask?.cancel()
        hoverTask = nil
        pendingHoverAction = nil
    }

    @available(macOS 26.0, *)
    private func handleModernHover() {
        if appState?.menuBarManager.isViewingNativeOverflow == true {
            cancelPendingHover()
            return
        }
        guard
            let appState,
            !isAXInteractionActive,
            appState.settingsManager.generalSettingsManager.showOnHover,
            let section = appState.menuBarManager.section(withName: .hidden),
            !isMouseInsideNativeOverflowButton
        else {
            cancelPendingHover()
            return
        }

        if appState.isShowOnHoverPrevented {
            if
                appState.menuBarManager.sections.allSatisfy(\.isHidden),
                !isMouseInsideMenuBar,
                !isMouseInsideIceBar
            {
                appState.allowShowOnHover()
            } else {
                cancelPendingHover()
                return
            }
        }

        let shouldShow = section.isHidden
        let eligible = shouldShow ? isMouseInsideEmptyMenuBarSpace : !isMouseInsideMenuBar && !isMouseInsideIceBar
        guard eligible else {
            cancelPendingHover()
            return
        }
        guard pendingHoverAction != shouldShow else {
            return
        }

        cancelPendingHover()
        pendingHoverAction = shouldShow
        let delay = appState.settingsManager.advancedSettingsManager.showOnHoverDelay
        hoverTask = Task { [weak self, weak section] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self else {
                return
            }
            defer { cancelPendingHover() }
            guard
                !isAXInteractionActive,
                !appState.menuBarManager.isViewingNativeOverflow,
                let section,
                section.isHidden == shouldShow,
                appState.settingsManager.generalSettingsManager.showOnHover,
                !appState.isShowOnHoverPrevented,
                !isMouseInsideNativeOverflowButton
            else {
                return
            }
            if shouldShow && isMouseInsideEmptyMenuBarSpace {
                section.show()
            } else if !shouldShow && !isMouseInsideMenuBar && !isMouseInsideIceBar {
                section.hide()
            }
        }
    }

    // MARK: Handle Show On Scroll

    private func handleShowOnScroll(with event: NSEvent) {
        guard let appState else {
            return
        }

        // Make sure the "ShowOnScroll" feature is enabled.
        guard appState.settingsManager.generalSettingsManager.showOnScroll else {
            return
        }

        // Make sure the mouse is inside the menu bar.
        if #available(macOS 26.0, *) {
            guard !isAXInteractionActive, isMouseInsideEmptyMenuBarSpace else {
                return
            }
        } else if !isMouseInsideMenuBar {
            return
        }

        // Only continue if we have a hidden section (we should).
        guard let hiddenSection = appState.menuBarManager.section(withName: .hidden) else {
            return
        }

        let averageDelta = (event.scrollingDeltaX + event.scrollingDeltaY) / 2

        if averageDelta > 5 {
            cancelPendingHover()
            hiddenSection.show()
            if appState.settingsManager.generalSettingsManager.showOnHover {
                appState.preventShowOnHover()
            }
        } else if averageDelta < -5 {
            cancelPendingHover()
            hiddenSection.hide()
            if appState.settingsManager.generalSettingsManager.showOnHover {
                appState.preventShowOnHover()
            }
        }
    }
}

// MARK: - Helpers

extension EventManager {
    /// Returns the best screen to use for event manager calculations.
    var bestScreen: NSScreen? {
        guard let appState else {
            return nil
        }
        if #available(macOS 26.0, *), let location = MouseCursor.locationCoreGraphics {
            return NSScreen.screens.first { CGDisplayBounds($0.displayID).contains(location) } ?? NSScreen.main
        }
        if appState.isActiveSpaceFullscreen {
            return NSScreen.screenWithMouse ?? NSScreen.main
        } else {
            return NSScreen.main
        }
    }

    /// A Boolean value that indicates whether the mouse pointer is within
    /// the bounds of the menu bar.
    var isMouseInsideMenuBar: Bool {
        guard
            let screen = bestScreen,
            let appState
        else {
            return false
        }
        if appState.menuBarManager.isMenuBarHiddenBySystem || appState.isActiveSpaceFullscreen {
            guard let mouseLocation = MouseCursor.locationCoreGraphics else {
                return false
            }
            if #available(macOS 26.0, *) {
                return cachedMenuBarWindowFrame(for: screen.displayID)?.contains(mouseLocation) == true
            }
            return WindowInfo.getMenuBarWindow(for: screen.displayID)?.frame.contains(mouseLocation) == true
        } else if let mouseLocation = MouseCursor.locationAppKit {
            if #available(macOS 26.0, *) {
                guard mouseLocation.x >= screen.frame.minX, mouseLocation.x < screen.frame.maxX else {
                    return false
                }
            }
            return mouseLocation.y > screen.visibleFrame.maxY && mouseLocation.y <= screen.frame.maxY
        }
        return false
    }

    @available(macOS 26.0, *)
    private func cachedMenuBarWindowFrame(for displayID: CGDirectDisplayID) -> CGRect? {
        let cached = menuBarWindowFrames[displayID]
        if cached?.expires ?? .distantPast <= .now, menuBarWindowRefreshes.insert(displayID).inserted {
            Task {
                let frame = await Task.detached(priority: .userInitiated) {
                    WindowInfo.getMenuBarWindow(for: displayID)?.frame
                }.value
                menuBarWindowFrames[displayID] = (frame, .now.addingTimeInterval(0.12))
                menuBarWindowRefreshes.remove(displayID)
            }
        }
        return cached?.frame
    }

    /// A Boolean value that indicates whether the mouse pointer is within
    /// the bounds of the current application menu.
    var isMouseInsideApplicationMenu: Bool {
        guard
            let mouseLocation = MouseCursor.locationCoreGraphics,
            let screen = bestScreen,
            let appState
        else {
            return false
        }
        guard var applicationMenuFrame = appState.menuBarManager.getApplicationMenuFrame(for: screen.displayID) else {
            if #available(macOS 26.0, *) {
                // Until the AX boundary is known, keep native menu clicks intact.
                return screen.frameOfNotch.map { mouseLocation.x < $0.minX } ?? true
            }
            return false
        }
        applicationMenuFrame.size.width += applicationMenuFrame.origin.x - screen.frame.origin.x
        applicationMenuFrame.origin.x = screen.frame.origin.x
        return applicationMenuFrame.contains(mouseLocation)
    }

    /// A Boolean value that indicates whether the mouse pointer is within
    /// the bounds of a menu bar item.
    var isMouseInsideMenuBarItem: Bool {
        guard
            let screen = bestScreen,
            let mouseLocation = MouseCursor.locationCoreGraphics
        else {
            return false
        }
        if #available(macOS 26.0, *) {
            let frames = appState?.menuBarManager.visibleAXItemFrames(for: screen.displayID) ?? []
            return frames.contains { $0.contains(mouseLocation) }
        }
        let menuBarItems = MenuBarItem.getMenuBarItems(on: screen.displayID, onScreenOnly: true, activeSpaceOnly: true)
        return menuBarItems.contains { $0.frame.contains(mouseLocation) }
    }

    @available(macOS 26.0, *)
    private var isMouseInsideNativeOverflowButton: Bool {
        guard let mouseLocation = MouseCursor.locationCoreGraphics else {
            return false
        }
        return AXMenuBarItemProvider.shared.overflowButtonFrames.contains { $0.contains(mouseLocation) }
    }

    /// A Boolean value that indicates whether the mouse pointer is within
    /// the bounds of the screen's notch, if it has one.
    ///
    /// If the screen returned from ``bestScreen`` does not have a notch,
    /// this property returns `false`.
    var isMouseInsideNotch: Bool {
        guard
            let screen = bestScreen,
            let mouseLocation = MouseCursor.locationAppKit,
            let frameOfNotch = screen.frameOfNotch
        else {
            return false
        }
        return frameOfNotch.contains(mouseLocation)
    }

    /// A Boolean value that indicates whether the mouse pointer is within
    /// the bounds of an empty space in the menu bar.
    var isMouseInsideEmptyMenuBarSpace: Bool {
        if #available(macOS 26.0, *) {
            return appState?.itemManager.hasInitialAXSnapshot == true &&
                isMouseInsideMenuBar && !isMouseInsideNativeOverflowButton &&
                !isMouseInsideMenuBarItem && !isMouseInsideNotch && !isMouseInsideApplicationMenu
        }
        return isMouseInsideMenuBar &&
            !isMouseInsideApplicationMenu &&
            !isMouseInsideMenuBarItem &&
            !isMouseInsideNotch
    }

    /// A Boolean value that indicates whether the mouse pointer is within
    /// the bounds of the Ice Bar panel.
    var isMouseInsideIceBar: Bool {
        guard
            let appState,
            let mouseLocation = MouseCursor.locationAppKit
        else {
            return false
        }
        return appState.menuBarManager.iceBarPanel.containsPointer(mouseLocation)
    }

    /// A Boolean value that indicates whether the mouse pointer is within
    /// the bounds of the Ice icon.
    var isMouseInsideIceIcon: Bool {
        guard
            let appState,
            let visibleSection = appState.menuBarManager.section(withName: .visible),
            let iceIconFrame = visibleSection.controlItem.windowFrame,
            let mouseLocation = MouseCursor.locationAppKit
        else {
            return false
        }
        return iceIconFrame.contains(mouseLocation)
    }
}

// MARK: - Logger
private extension Logger {
    static let eventManager = Logger(category: "EventManager")
}
