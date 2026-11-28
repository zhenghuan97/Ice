//
//  MenuBarManager.swift
//  Ice
//

import AXSwift
import Combine
import SwiftUI

/// Manager for the state of the menu bar.
@MainActor
final class MenuBarManager: ObservableObject {
    /// Information for the menu bar's average color.
    @Published private(set) var averageColorInfo: MenuBarAverageColorInfo?

    /// A Boolean value that indicates whether the menu bar is either always hidden
    /// by the system, or automatically hidden and shown by the system based on the
    /// location of the mouse.
    @Published private(set) var isMenuBarHiddenBySystem = false

    /// A Boolean value that indicates whether the menu bar is hidden by the system
    /// according to a value stored in UserDefaults.
    @Published private(set) var isMenuBarHiddenBySystemUserDefaults = false

    /// The shared app state.
    private weak var appState: AppState?

    /// Storage for internal observers.
    private var wallpaperColorTask: Task<Void, Never>?
    private var applicationMenuFrames = [CGDirectDisplayID: (owner: pid_t?, frame: CGRect?, expires: Date)]()
    private var applicationMenuRefreshes = Set<CGDirectDisplayID>()

    private var cancellables = Set<AnyCancellable>()

    /// A Boolean value that indicates whether the application menus are hidden.
    private var isHidingApplicationMenus = false

    static let nativeOverflowEventMarker: Int64 = 0x4943454F

    private var nativeOverflowObservation: Task<Void, Never>?
    private var nativeOverflowToggleTask: Task<Void, Never>?
    private(set) var isViewingNativeOverflow = false
    private(set) var isNativeOverflowExpandedBySection = false
    private(set) var isTogglingNativeOverflow = false
    private var nativeOverflowExpandedDisplayID: CGDirectDisplayID?
    private(set) var nativeOverflowDividerLength: CGFloat = 0

    @available(macOS 26.0, *)
    func handleNativeOverflowButtonClick() {
        if isNativeOverflowExpandedBySection {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard let self, isNativeOverflowExpandedBySection else {
                    return
                }
                let targetBounds = nativeOverflowExpandedDisplayID.map(CGDisplayBounds)
                let buttons = await AXMenuBarItemProvider.shared.overflowButtonsSnapshot()
                let stillExpanded = buttons.contains {
                    $0.isExpanded == true && (targetBounds?.contains($0.frame) ?? true)
                }
                if
                    !stillExpanded,
                    isNativeOverflowExpandedBySection,
                    nativeOverflowExpandedDisplayID.map(CGDisplayBounds) == targetBounds
                {
                    isNativeOverflowExpandedBySection = false
                    nativeOverflowExpandedDisplayID = nil
                    for section in sections where !section.isHidden {
                        section.hide()
                    }
                }
            }
            return
        }
        observeNativeOverflow()
    }

    @available(macOS 26.0, *)
    func expandNativeOverflowForSection(on screen: NSScreen?) {
        nativeOverflowToggleTask?.cancel()
        let targetDisplayID = (screen ?? NSScreen.screenWithMouse ?? NSScreen.main)?.displayID
        nativeOverflowToggleTask = Task { [weak self] in
            guard let self, let appState else {
                return
            }
            // Allow MenuBarAgent to reflow after Ice shrinks its divider spacer.
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else {
                return
            }

            let targetBounds = targetDisplayID.map(CGDisplayBounds)
            for attempt in 0..<3 {
                guard
                    !Task.isCancelled,
                    !appState.settingsManager.generalSettingsManager.useIceBar,
                    sections.contains(where: { $0.controlItem.state == .showItems })
                else {
                    return
                }

                let buttons = await AXMenuBarItemProvider.shared.overflowButtonsSnapshot()
                guard !Task.isCancelled else { return }
                guard let button = buttons.first(where: {
                    $0.isExpanded != nil && (targetBounds?.contains($0.frame) ?? true)
                }) else {
                    if attempt < 2 {
                        try? await Task.sleep(for: .milliseconds(60))
                    }
                    continue
                }
                guard button.isExpanded == false else { return }

                isNativeOverflowExpandedBySection = true
                nativeOverflowExpandedDisplayID = targetDisplayID
                if let alwaysHidden = section(withName: .alwaysHidden)?.controlItem {
                    alwaysHidden.updateModernLength(isVisible: alwaysHidden.isVisible, state: alwaysHidden.state)
                }
                // Releasing the always-hidden spacer may move the chevron.
                let updated = await AXMenuBarItemProvider.shared.overflowButtonsSnapshot()
                guard !Task.isCancelled else { return }
                if let collapsed = updated.first(where: {
                    $0.isExpanded == false && (targetBounds?.contains($0.frame) ?? true)
                }) {
                    await clickNativeOverflowButton(at: collapsed.frame)
                }
                return
            }
        }
    }

    @available(macOS 26.0, *)
    func collapseNativeOverflowIfNeeded() {
        nativeOverflowToggleTask?.cancel()
        let shouldClose = isNativeOverflowExpandedBySection
        let targetDisplayID = nativeOverflowExpandedDisplayID
        isNativeOverflowExpandedBySection = false
        nativeOverflowExpandedDisplayID = nil
        guard shouldClose else {
            return
        }

        nativeOverflowToggleTask = Task { [weak self] in
            guard let self else { return }
            let targetBounds = targetDisplayID.map(CGDisplayBounds)
            let buttons = await AXMenuBarItemProvider.shared.overflowButtonsSnapshot()
            guard
                !Task.isCancelled,
                !sections.contains(where: { $0.controlItem.state == .showItems }),
                let expanded = buttons.first(where: {
                    $0.isExpanded == true && (targetBounds?.contains($0.frame) ?? true)
                })
            else {
                return
            }
            await clickNativeOverflowButton(at: expanded.frame)
        }
    }

    @available(macOS 26.0, *)
    private func clickNativeOverflowButton(at frame: CGRect) async {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard
            !Task.isCancelled,
            !isTogglingNativeOverflow,
            let source = CGEventSource(stateID: .hidSystemState),
            let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left),
            let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
            let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        else {
            return
        }
        for event in [moved, down, up] {
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: Self.nativeOverflowEventMarker)
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        let cursor = MouseCursor.locationCoreGraphics
        isTogglingNativeOverflow = true
        defer {
            if let cursor {
                MouseCursor.warp(to: cursor)
            }
            isTogglingNativeOverflow = false
        }
        MouseCursor.warp(to: point)
        moved.timestamp = DispatchTime.now().uptimeNanoseconds
        moved.post(tap: .cghidEventTap)
        down.timestamp = DispatchTime.now().uptimeNanoseconds
        down.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(20))
        up.timestamp = DispatchTime.now().uptimeNanoseconds
        up.post(tap: .cghidEventTap)

        // The status-item state can settle before MenuBarAgent finishes reflowing the icons.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            await self?.appState?.itemManager.cacheItemsIfNeeded()
        }
    }

    @available(macOS 26.0, *)
    func observeNativeOverflow() {
        guard
            nativeOverflowObservation == nil,
            !isNativeOverflowExpandedBySection,
            !isTogglingNativeOverflow,
            section(withName: .hidden)?.controlItem.state == .hideItems
        else {
            return
        }
        nativeOverflowObservation = Task {
            defer { nativeOverflowObservation = nil }
            var closedSamples = 0
            var dividerChecked = false
            var openedAt = Date.distantPast
            while !Task.isCancelled {
                let frames = await AXMenuBarItemProvider.shared.expandedOverflowFrames()
                if appState?.itemManager.isPerformingAXInteraction == true || isTogglingNativeOverflow {
                    try? await Task.sleep(for: .milliseconds(200))
                    continue
                }
                if frames.isEmpty {
                    closedSamples += 1
                    if closedSamples == 5 {
                        setViewingNativeOverflow(false)
                        return
                    }
                } else {
                    closedSamples = 0
                    if !isViewingNativeOverflow {
                        openedAt = .now
                        // The spacer moves the chevron. Reusing the new position to size
                        // the same spacer feeds its output back into the next layout pass.
                        setViewingNativeOverflow(true, dividerLength: overflowDividerLength(for: frames))
                    } else if !dividerChecked, Date.now.timeIntervalSince(openedAt) >= 0.5 {
                        dividerChecked = true
                        await appState?.itemManager.cacheItemsIfNeeded()
                        guard !Task.isCancelled else { return }
                        if
                            let divider = AXMenuBarItemProvider.shared.items.first(where: { $0.info == .hiddenControlItem }),
                            let screen = NSScreen.screens.first(where: { screen in
                                frames.contains(where: CGDisplayBounds(screen.displayID).contains)
                            }),
                            let rightArea = screen.auxiliaryTopRightArea,
                            divider.frame.width > 4, divider.frame.minX < rightArea.minX
                        {
                            // MenuBarAgent moved the divider across the notch. Reduce it once.
                            setViewingNativeOverflow(true, dividerLength: floor(nativeOverflowDividerLength / 2))
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(isViewingNativeOverflow ? 180 : 40))
            }
        }
    }

    @available(macOS 26.0, *)
    private func overflowDividerLength(for buttons: [CGRect]) -> CGFloat {
        guard let appState else {
            return 0
        }
        let visibleItems = appState.itemManager.itemCache[.visible]
        for screen in NSScreen.screens {
            let bounds = CGDisplayBounds(screen.displayID)
            guard
                let rightArea = screen.auxiliaryTopRightArea,
                let button = buttons.first(where: bounds.contains),
                let firstVisibleX = visibleItems.lazy.filter({
                    !$0.isOverflowed && $0.frame.minX >= rightArea.minX && bounds.contains($0.frame)
                }).map(\.frame.minX).min()
            else {
                continue
            }
            // Reserve the leading edge after the overflow chevron and the divider's system padding.
            let reservedGap: CGFloat = 32
            return max(0, floor(firstVisibleX - button.maxX - reservedGap))
        }
        return 0
    }

    @available(macOS 26.0, *)
    private func setViewingNativeOverflow(_ viewing: Bool, dividerLength: CGFloat = 0) {
        guard viewing != isViewingNativeOverflow || abs(dividerLength - nativeOverflowDividerLength) > 1 else {
            return
        }
        let changedVisibility = viewing != isViewingNativeOverflow
        isViewingNativeOverflow = viewing
        nativeOverflowDividerLength = dividerLength
        Logger.menuBarManager.info("Native menu bar overflow is \(viewing ? "open" : "closed"); updating Ice dividers")
        for section in sections where section.controlItem.isSectionDivider {
            let control = section.controlItem
            control.updateModernLength(isVisible: control.isVisible, state: control.state)
        }
        if changedVisibility {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, isViewingNativeOverflow == viewing else {
                    return
                }
                await appState?.itemManager.cacheItemsIfNeeded()
                if viewing, isViewingNativeOverflow {
                    await appState?.imageCache.updateCache()
                }
            }
        }
    }

    /// The managed sections in the menu bar.
    private(set) var sections = [MenuBarSection]()

    /// The panel that contains the Ice Bar interface.
    let iceBarPanel: IceBarPanel

    /// The panel that contains the menu bar search interface.
    let searchPanel: MenuBarSearchPanel

    /// A Boolean value that indicates whether the manager can update its stored
    /// information for the menu bar's average color.
    private var canUpdateAverageColorInfo: Bool {
        appState?.settingsWindow?.isVisible == true
    }

    /// Initializes a new menu bar manager instance.
    init(appState: AppState) {
        self.iceBarPanel = IceBarPanel(appState: appState)
        self.searchPanel = MenuBarSearchPanel(appState: appState)
        self.appState = appState
    }

    /// Performs the initial setup of the menu bar manager.
    func performSetup() {
        initializeSections()
        configureCancellables()
        iceBarPanel.performSetup()
    }

    /// Performs the initial setup of the menu bar manager's sections.
    private func initializeSections() {
        // Make sure initialization can only happen once.
        guard sections.isEmpty else {
            Logger.menuBarManager.warning("Sections already initialized")
            return
        }

        guard let appState else {
            Logger.menuBarManager.error("Error initializing menu bar sections: Missing app state")
            return
        }

        sections = [
            MenuBarSection(name: .visible, appState: appState),
            MenuBarSection(name: .hidden, appState: appState),
            MenuBarSection(name: .alwaysHidden, appState: appState),
        ]
    }

    /// Configures the internal observers for the manager.
    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        NSApp.publisher(for: \.currentSystemPresentationOptions)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] options in
                guard let self else {
                    return
                }
                let hidden = options.contains(.hideMenuBar) || options.contains(.autoHideMenuBar)
                isMenuBarHiddenBySystem = hidden
            }
            .store(in: &c)

        if
            let hiddenSection = section(withName: .alwaysHidden),
            let window = hiddenSection.controlItem.window
        {
            window.publisher(for: \.frame)
                .map { $0.origin.y }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard
                        let self,
                        let isMenuBarHidden = Defaults.globalDomain["_HIHideMenuBar"] as? Bool
                    else {
                        return
                    }
                    isMenuBarHiddenBySystemUserDefaults = isMenuBarHidden
                }
                .store(in: &c)
        }

        if #available(macOS 26.0, *) {
            NSWorkspace.shared.publisher(for: \.menuBarOwningApplication)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    for screen in NSScreen.screens {
                        _ = self?.getApplicationMenuFrame(for: screen.displayID)
                    }
                }
                .store(in: &c)
        }

        // Handle the `focusedApp` rehide strategy.
        NSWorkspace.shared.publisher(for: \.frontmostApplication)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if
                    let self,
                    let appState,
                    appState.settingsManager.generalSettingsManager.autoRehide,
                    case .focusedApp = appState.settingsManager.generalSettingsManager.rehideStrategy,
                    sections.contains(where: { !$0.isHidden }),
                    !appState.eventManager.isMouseInsideMenuBar,
                    !appState.eventManager.isMouseInsideIceBar
                {
                    Task {
                        try? await Task.sleep(for: .seconds(0.1))
                        guard
                            !appState.eventManager.isMouseInsideMenuBar,
                            !appState.eventManager.isMouseInsideIceBar
                        else {
                            return
                        }
                        for section in self.sections where !section.isHidden {
                            section.hide()
                        }
                    }
                }
            }
            .store(in: &c)

        appState?.settingsWindow?.publisher(for: \.isVisible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateAverageColorInfo()
            }
            .store(in: &c)

        Timer.publish(every: 10, on: .main, in: .default)
            .autoconnect()
            .sink { [weak self] _ in
                self?.updateAverageColorInfo()
            }
            .store(in: &c)

        appState?.settingsManager.generalSettingsManager.$useIceBar
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for section in sections where !section.isHidden {
                    section.hide()
                }
            }
            .store(in: &c)

        // Hide application menus when a section is shown (if applicable).
        Publishers.MergeMany(sections.map { $0.controlItem.$state })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard
                    let self,
                    let appState
                else {
                    return
                }

                // Don't continue if:
                //   * The "HideApplicationMenus" setting isn't enabled.
                //   * The menu bar is hidden by the system.
                //   * The active space is fullscreen.
                //   * The settings window is visible.
                guard
                    appState.settingsManager.advancedSettingsManager.hideApplicationMenus,
                    !isMenuBarHiddenBySystem,
                    !appState.isActiveSpaceFullscreen,
                    appState.settingsWindow?.isVisible == false
                else {
                    return
                }

                if sections.contains(where: { $0.controlItem.state == .showItems }) {
                    guard let screen = NSScreen.main else {
                        return
                    }

                    let displayID = screen.displayID

                    // Get the application menu frame for the display.
                    guard let applicationMenuFrame = getApplicationMenuFrame(for: displayID) else {
                        return
                    }

                    if #available(macOS 26.0, *) {
                        // Scene status items in native overflow have no visible footprint.
                        // Activating Ice for an offscreen item dismisses native overflow.
                        if visibleAXItemFrames(for: displayID).contains(where: {
                            $0.intersects(applicationMenuFrame) && $0.width > 1
                        }) {
                            hideApplicationMenus()
                        }
                        return
                    }

                    var items = MenuBarItem.getMenuBarItems(on: displayID, onScreenOnly: false, activeSpaceOnly: true)

                    // Filter the items down according to the currently enabled/shown sections.
                    if
                        let alwaysHiddenSection = section(withName: .alwaysHidden),
                        alwaysHiddenSection.isEnabled
                    {
                        if alwaysHiddenSection.controlItem.state == .hideItems {
                            if let alwaysHiddenControlItem = items.firstIndex(matching: .alwaysHiddenControlItem).map({ items.remove(at: $0) }) {
                                items.trimPrefix { $0.frame.maxX <= alwaysHiddenControlItem.frame.minX }
                            }
                        }
                    } else {
                        if let hiddenControlItem = items.firstIndex(matching: .hiddenControlItem).map({ items.remove(at: $0) }) {
                            items.trimPrefix { $0.frame.maxX <= hiddenControlItem.frame.minX }
                        }
                    }

                    // Get the leftmost item on the screen.
                    guard let leftmostItem = items.min(by: { $0.frame.minX < $1.frame.minX }) else {
                        return
                    }

                    // If the minX of the item is less than or equal to the maxX of the
                    // application menu frame, activate the app to hide the menu.
                    if leftmostItem.frame.minX <= applicationMenuFrame.maxX {
                        hideApplicationMenus()
                    }
                } else if isHidingApplicationMenus {
                    showApplicationMenus()
                }
            }
            .store(in: &c)

        cancellables = c
    }

    /// Updates the ``averageColorInfo`` property with the current average color
    /// of the menu bar.
    func updateAverageColorInfo() {
        guard
            canUpdateAverageColorInfo,
            let screen = appState?.settingsWindow?.screen
        else {
            return
        }

        if #available(macOS 26.0, *) {
            updateWallpaperAverageColor(for: screen.displayID)
            return
        }

        let displayID = screen.displayID
        wallpaperColorTask?.cancel()
        wallpaperColorTask = Task { [weak self] in
            let info = await Task.detached(priority: .utility) { () -> MenuBarAverageColorInfo? in
                let image: CGImage?
                let source: MenuBarAverageColorInfo.Source

                let windows = WindowInfo.getOnScreenWindows(excludeDesktopWindows: false)

                if let window = WindowInfo.getMenuBarWindow(from: windows, for: displayID) {
                    var bounds = window.frame
                    bounds.size.height = 1
                    bounds.origin.x = bounds.maxX - (bounds.width / 4)
                    bounds.size.width /= 4

                    image = ScreenCapture.captureWindow(window.windowID, screenBounds: bounds, option: .nominalResolution)
                    source = .menuBarWindow
                } else if let window = WindowInfo.getWallpaperWindow(from: windows, for: displayID) {
                    var bounds = window.frame
                    bounds.size.height = 1
                    bounds.origin.x = bounds.midX
                    bounds.size.width /= 2

                    image = ScreenCapture.captureWindow(window.windowID, screenBounds: bounds, option: .nominalResolution)
                    source = .desktopWallpaper
                } else {
                    return nil
                }

                guard
                    let image,
                    let color = image.averageColor(makeOpaque: true)
                else {
                    return nil
                }

                return MenuBarAverageColorInfo(color: color, source: source)
            }.value

            guard
                let self,
                !Task.isCancelled,
                let info,
                appState?.settingsWindow?.screen?.displayID == displayID
            else {
                return
            }

            if averageColorInfo != info {
                averageColorInfo = info
            }
        }
    }

    @available(macOS 26.0, *)
    private func updateWallpaperAverageColor(for displayID: CGDirectDisplayID) {
        wallpaperColorTask?.cancel()
        wallpaperColorTask = Task { [weak self] in
            let info = await Task.detached(priority: .utility) {
                guard let capture = await ScreenCapture.captureWallpaperStrip(for: displayID) else {
                    return nil as MenuBarAverageColorInfo?
                }
                var sample = capture.windowFrame
                sample.origin.x = sample.maxX - sample.width / 4
                sample.size.width /= 4
                sample.size.height = 1
                return capture.crop(to: sample)?.averageColor(makeOpaque: true).map {
                    MenuBarAverageColorInfo(color: $0, source: .desktopWallpaper)
                }
            }.value
            guard let self, !Task.isCancelled, appState?.settingsWindow?.screen?.displayID == displayID else {
                return
            }
            if averageColorInfo != info {
                averageColorInfo = info
            }
        }
    }

    /// Returns a Boolean value that indicates whether the given display
    /// has a valid menu bar.
    func hasValidMenuBar(in windows: [WindowInfo], for display: CGDirectDisplayID) -> Bool {
        guard let menuBarWindow = WindowInfo.getMenuBarWindow(from: windows, for: display) else {
            return false
        }
        let position = menuBarWindow.frame.origin
        do {
            let uiElement = try systemWideElement.elementAtPosition(Float(position.x), Float(position.y))
            return try uiElement?.role() == .menuBar
        } catch {
            return false
        }
    }

    /// Current menu extra and control icon geometry in Quartz screen coordinates.
    @available(macOS 26.0, *)
    func visibleAXItemFrames(for display: CGDirectDisplayID) -> [CGRect] {
        let displayBounds = CGDisplayBounds(display)
        let pid = ProcessInfo.processInfo.processIdentifier
        let frames = AXMenuBarItemProvider.shared.items.compactMap { item -> CGRect? in
            guard item.ownerPID != pid, !item.isOverflowed else {
                return nil
            }
            return item.axFrame
        }
        let controls = sections.compactMap { section -> CGRect? in
            let control = section.controlItem
            guard control.acceptsButtonClicks else {
                return nil
            }
            return control.frame
        }
        return (frames + controls).filter {
            !$0.isEmpty && displayBounds.contains(CGPoint(x: $0.midX, y: $0.midY))
        }
    }

    /// Returns the frame of the application menu for the given display.
    func getApplicationMenuFrame(for displayID: CGDirectDisplayID) -> CGRect? {
        if #available(macOS 26.0, *) {
            return cachedApplicationMenuFrame(for: displayID)
        }
        let displayBounds = CGDisplayBounds(displayID)

        guard
            let menuBar = try? systemWideElement.elementAtPosition(Float(displayBounds.origin.x), Float(displayBounds.origin.y)),
            let role = try? menuBar.role(),
            role == .menuBar,
            let items: [UIElement] = try? menuBar.arrayAttribute(.children)?.filter({ (try? $0.attribute(.enabled)) == true })
        else {
            return nil
        }

        let itemFrames = items.lazy.compactMap { try? $0.attribute(.frame) as CGRect? }
        let applicationMenuFrame = itemFrames.reduce(.null, CGRectUnion)

        if applicationMenuFrame.width <= 0 {
            return nil
        }

        // The Accessibility API returns the menu bar for the active screen, regardless of the
        // display origin used. This workaround prevents an incorrect frame from being returned
        // for inactive displays in multi-display setups where one display has a notch.
        if
            let mainScreen = NSScreen.main,
            let thisScreen = NSScreen.screens.first(where: { $0.displayID == displayID }),
            thisScreen != mainScreen,
            let notchedScreen = NSScreen.screens.first(where: { $0.hasNotch }),
            let leftArea = notchedScreen.auxiliaryTopLeftArea,
            applicationMenuFrame.width >= leftArea.maxX
        {
            return nil
        }

        return applicationMenuFrame
    }

    @available(macOS 26.0, *)
    private func cachedApplicationMenuFrame(for displayID: CGDirectDisplayID) -> CGRect? {
        guard let owner = NSWorkspace.shared.menuBarOwningApplication?.processIdentifier else {
            return nil
        }
        let cached = applicationMenuFrames[displayID]
        if
            cached?.owner != owner || cached?.expires ?? .distantPast <= .now,
            applicationMenuRefreshes.insert(displayID).inserted
        {
            let display = CGDisplayBounds(displayID)
            Task {
                defer { applicationMenuRefreshes.remove(displayID) }
                let frame = await AXMenuBarItemProvider.shared.applicationMenuFrame(for: owner, on: display)
                applicationMenuFrames[displayID] = (owner, frame, .now.addingTimeInterval(0.25))
            }
        }
        return cached?.owner == owner ? cached?.frame : nil
    }

    /// Shows the right-click menu.
    func showRightClickMenu(at point: CGPoint) {
        let menu = NSMenu(title: String(localized: "Ice"))

        let editItem = NSMenuItem(
            title: String(localized: "Edit Menu Bar Appearance…"),
            action: #selector(showAppearanceEditorPopover),
            keyEquivalent: ""
        )
        editItem.target = self
        menu.addItem(editItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: String(localized: "Ice Settings…"),
            action: #selector(AppDelegate.openSettingsWindow),
            keyEquivalent: ","
        )
        menu.addItem(settingsItem)

        menu.popUp(positioning: nil, at: point, in: nil)
    }

    /// Hides the application menus.
    func hideApplicationMenus() {
        guard !isHidingApplicationMenus else { return }
        guard let appState else {
            Logger.menuBarManager.error("Error hiding application menus: Missing app state")
            return
        }
        Logger.menuBarManager.info("Hiding application menus")
        isHidingApplicationMenus = true
        appState.activate(withPolicy: .regular)
    }

    /// Shows the application menus.
    func showApplicationMenus() {
        guard let appState else {
            Logger.menuBarManager.error("Error showing application menus: Missing app state")
            return
        }
        Logger.menuBarManager.info("Showing application menus")
        appState.deactivate(withPolicy: .accessory)
        isHidingApplicationMenus = false
    }

    /// Toggles the visibility of the application menus.
    func toggleApplicationMenus() {
        if isHidingApplicationMenus {
            showApplicationMenus()
        } else {
            hideApplicationMenus()
        }
    }

    /// Shows the appearance editor popover, centered under the menu bar.
    @objc private func showAppearanceEditorPopover() {
        guard let appState else {
            Logger.menuBarManager.error("Error showing appearance editor popover: Missing app state")
            return
        }
        let panel = MenuBarAppearanceEditorPanel(appState: appState)
        panel.orderFrontRegardless()
        panel.showAppearanceEditorPopover()
    }

    /// Returns the menu bar section with the given name.
    func section(withName name: MenuBarSection.Name) -> MenuBarSection? {
        sections.first { $0.name == name }
    }
}

// MARK: MenuBarManager: BindingExposable
extension MenuBarManager: BindingExposable { }

// MARK: - MenuBarAverageColorInfo

/// Information for the menu bar's average color.
struct MenuBarAverageColorInfo: Hashable {
    enum Source: Hashable {
        case menuBarWindow
        case desktopWallpaper
    }

    var color: CGColor
    var source: Source
}

// MARK: - Logger
private extension Logger {
    /// Logger to use for the menu bar manager.
    static let menuBarManager = Logger(category: "MenuBarManager")
}
