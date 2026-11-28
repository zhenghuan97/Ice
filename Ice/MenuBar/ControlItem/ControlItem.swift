//
//  ControlItem.swift
//  Ice
//

import Cocoa
import Combine

/// A status item that controls a section in the menu bar.
@MainActor
final class ControlItem {
    /// Possible identifiers for control items.
    enum Identifier: String, CaseIterable {
        case iceIcon = "SItem"
        case hidden = "HItem"
        case alwaysHidden = "AHItem"
    }

    /// Possible hiding states for control items.
    enum HidingState {
        case hideItems, showItems
    }

    /// Possible lengths for control items.
    enum Lengths {
        static let standard: CGFloat = NSStatusItem.variableLength
        static let expanded: CGFloat = 10_000
    }

    /// The control item's hiding state (`@Published`).
    @Published var state = HidingState.hideItems

    /// A Boolean value that indicates whether the control item is visible (`@Published`).
    @Published var isVisible = true

    /// The frame of the control item's window (`@Published`).
    @Published private(set) var windowFrame: CGRect?

    /// The shared app state.
    private weak var appState: AppState?

    /// The control item's underlying status item.
    private let statusItem: NSStatusItem

    /// A horizontal constraint for the control item's content view.
    private let constraint: NSLayoutConstraint?

    /// The control item's identifier.
    private let identifier: Identifier

    /// Storage for internal observers.
    private var cancellables = Set<AnyCancellable>()

    /// The menu bar section associated with the control item.
    private weak var section: MenuBarSection? {
        appState?.menuBarManager.sections.first { $0.controlItem === self }
    }

    /// The control item's window.
    var window: NSWindow? {
        statusItem.button?.window
    }

    /// The identifier of the control item's window.
    var windowID: CGWindowID? {
        guard let window else {
            return nil
        }
        return UInt32(exactly: window.windowNumber)
    }

    /// The current control-item frame in Quartz screen coordinates.
    var frame: CGRect? {
        guard isAddedToMenuBar else {
            return nil
        }
        if let windowID, let frame = Bridging.getWindowFrame(for: windowID) {
            return frame
        }
        guard let frame = window?.frame, let primaryScreen = NSScreen.screens.first else {
            return nil
        }
        return CGRect(x: frame.minX, y: primaryScreen.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    var accessibilitySnapshot: AXMenuBarItemSnapshot? {
        guard let frame else {
            return nil
        }
        return AXMenuBarItemSnapshot(
            element: nil,
            pid: ProcessInfo.processInfo.processIdentifier,
            bundleIdentifier: Constants.bundleIdentifier,
            identifier: identifier.rawValue,
            title: identifier.rawValue,
            detail: nil,
            frame: frame,
            isOverflowed: false
        )
    }

    /// A Boolean value that indicates whether the control item serves as
    /// a divider between sections.
    var isSectionDivider: Bool {
        identifier != .iceIcon
    }

    /// A Boolean value that indicates whether the control item is currently
    /// displayed in the menu bar.
    var isAddedToMenuBar: Bool {
        statusItem.isVisible
    }

    var acceptsButtonClicks: Bool {
        !isSectionDivider || (isVisible && state == .showItems)
    }

    /// Creates a control item with the given identifier and app state.
    init(identifier: Identifier, appState: AppState) {
        let autosaveName = identifier.rawValue

        if #available(macOS 26.0, *) {
            let visibleName = Identifier.iceIcon.rawValue
            let hiddenName = Identifier.hidden.rawValue
            // Position zero does not reserve a right-side slot with scene status items.
            if
                identifier == .iceIcon,
                StatusItemDefaults[.preferredPosition, visibleName] == 0,
                StatusItemDefaults[.preferredPosition, hiddenName] == 1
            {
                StatusItemDefaults[.preferredPosition, visibleName] = 1
                StatusItemDefaults[.preferredPosition, hiddenName] = 2
            }
            if StatusItemDefaults[.preferredPosition, autosaveName] == nil {
                StatusItemDefaults[.preferredPosition, autosaveName] = switch identifier {
                case .iceIcon: 1
                case .hidden: 2
                case .alwaysHidden: 3
                }
            }
        } else if StatusItemDefaults[.preferredPosition, autosaveName] == nil {
            switch identifier {
            case .iceIcon:
                StatusItemDefaults[.preferredPosition, autosaveName] = 0
            case .hidden:
                StatusItemDefaults[.preferredPosition, autosaveName] = 1
            case .alwaysHidden:
                break
            }
        }

        var shouldBeVisible = false
        if #available(macOS 26.0, *) {
            switch identifier {
            case .iceIcon:
                shouldBeVisible = appState.settingsManager.generalSettingsManager.showIceIcon
                Defaults.ifPresent(key: .showIceIcon, assign: &shouldBeVisible)
            case .hidden:
                shouldBeVisible = true
            case .alwaysHidden:
                shouldBeVisible = appState.settingsManager.advancedSettingsManager.enableAlwaysHiddenSection
                Defaults.ifPresent(key: .enableAlwaysHiddenSection, assign: &shouldBeVisible)
            }
            if shouldBeVisible {
                StatusItemDefaults[.visibleCC, autosaveName] = true
            }
        }

        self.statusItem = NSStatusBar.system.statusItem(withLength: 0)
        self.statusItem.autosaveName = autosaveName
        if shouldBeVisible {
            self.statusItem.isVisible = true
        }
        self.identifier = identifier
        self.appState = appState

        // This could break in a new macOS release, but we need this constraint in order to be
        // able to hide the control item when the `ShowSectionDividers` setting is disabled. A
        // previous implementation used the status item's `isVisible` property, which was more
        // robust, but would completely remove the control item. With the current set of
        // features, we need to be able to accurately retrieve the items for each section, so
        // we need the control item to always be present to act as a delimiter. The new solution
        // is to remove the constraint that prevents status items from having a length of zero,
        // then resize the content view. FIXME: Find a replacement for this.
        if #available(macOS 26.0, *) {
            self.constraint = nil
        } else if
            let button = statusItem.button,
            let constraints = button.window?.contentView?.constraintsAffectingLayout(for: .horizontal),
            let constraint = constraints.first(where: Predicates.controlItemConstraint(button: button))
        {
            assert(constraints.filter(Predicates.controlItemConstraint(button: button)).count == 1)
            self.constraint = constraint
        } else {
            self.constraint = nil
        }

        configureStatusItem()
    }

    /// Removes the status item without clearing its stored position.
    deinit {
        // Removing the status item has the unwanted side effect of deleting
        // the preferredPosition. Cache and restore it.
        let autosaveName = statusItem.autosaveName as String
        let cached = StatusItemDefaults[.preferredPosition, autosaveName]
        NSStatusBar.system.removeStatusItem(statusItem)
        StatusItemDefaults[.preferredPosition, autosaveName] = cached
    }

    /// Configures the internal observers for the control item.
    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        $state
            .sink { [weak self] state in
                self?.updateStatusItem(with: state)
            }
            .store(in: &c)

        Publishers.CombineLatest($isVisible, $state)
            .sink { [weak self] (isVisible, state) in
                guard
                    let self,
                    let section
                else {
                    return
                }
                if #available(macOS 26.0, *) {
                    updateModernLength(isVisible: isVisible, state: state)
                    return
                }
                if isVisible {
                    statusItem.length = switch section.name {
                    case .visible: Lengths.standard
                    case .hidden, .alwaysHidden:
                        switch state {
                        case .hideItems: Lengths.expanded
                        case .showItems: Lengths.standard
                        }
                    }
                    constraint?.isActive = true
                } else {
                    statusItem.length = 0
                    constraint?.isActive = false
                    if let window {
                        var size = window.frame.size
                        size.width = 1
                        window.setContentSize(size)
                    }
                }
            }
            .store(in: &c)

        if #available(macOS 26.0, *) {
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .merge(with: NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification))
                // Debounce retains its most recent value, including the notifying window.
                .mapToVoid()
                .debounce(for: 0.15, scheduler: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else {
                        return
                    }
                    updateModernLength(isVisible: isVisible, state: state)
                }
                .store(in: &c)
        }

        constraint?.publisher(for: \.isActive)
            .removeDuplicates()
            .sink { [weak self] isActive in
                self?.isVisible = isActive
            }
            .store(in: &c)

        statusItem.publisher(for: \.isVisible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isVisible in
                guard
                    let self,
                    let appState,
                    let section
                else {
                    return
                }

                let manager = appState.settingsManager.hotkeySettingsManager

                let hotkey: Hotkey? = switch section.name {
                case .visible: nil
                case .hidden: manager.hotkey(withAction: .toggleHiddenSection)
                case .alwaysHidden: manager.hotkey(withAction: .toggleAlwaysHiddenSection)
                }

                guard let hotkey else {
                    return
                }

                if isVisible {
                    hotkey.enable()
                } else {
                    hotkey.disable()
                }
            }
            .store(in: &c)

        window?.publisher(for: \.frame)
            .sink { [weak self] frame in
                guard
                    let self,
                    let screen = window?.screen,
                    screen.frame.intersects(frame)
                else {
                    return
                }
                windowFrame = frame
            }
            .store(in: &c)

        if let appState {
            appState.settingsManager.generalSettingsManager.$showIceIcon
                .receive(on: DispatchQueue.main)
                .sink { [weak self] showIceIcon in
                    guard
                        let self,
                        !isSectionDivider
                    else {
                        return
                    }
                    if showIceIcon {
                        addToMenuBar()
                    } else {
                        removeFromMenuBar()
                    }
                }
                .store(in: &c)

            appState.settingsManager.generalSettingsManager.$iceIcon
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else {
                        return
                    }
                    updateStatusItem(with: state)
                }
                .store(in: &c)

            appState.settingsManager.generalSettingsManager.$customIceIconIsTemplate
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else {
                        return
                    }
                    updateStatusItem(with: state)
                }
                .store(in: &c)

            appState.settingsManager.generalSettingsManager.$useIceBar
                .receive(on: DispatchQueue.main)
                .sink { [weak self] useIceBar in
                    guard
                        let self,
                        let button = statusItem.button
                    else {
                        return
                    }
                    if useIceBar {
                        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
                    } else {
                        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                    }
                }
                .store(in: &c)

            appState.settingsManager.advancedSettingsManager.$showSectionDividers
                .receive(on: DispatchQueue.main)
                .sink { [weak self] shouldShow in
                    guard
                        let self,
                        isSectionDivider,
                        state == .showItems
                    else {
                        return
                    }
                    isVisible = shouldShow
                }
                .store(in: &c)

            appState.settingsManager.advancedSettingsManager.$enableAlwaysHiddenSection
                .receive(on: DispatchQueue.main)
                .sink { [weak self] enable in
                    guard
                        let self,
                        identifier == .alwaysHidden
                    else {
                        return
                    }
                    if enable {
                        addToMenuBar()
                    } else {
                        removeFromMenuBar()
                    }
                }
                .store(in: &c)
        }

        cancellables = c
    }

    @available(macOS 26.0, *)
    func updateModernLength(isVisible: Bool, state: HidingState) {
        let length: CGFloat
        if !isVisible {
            length = 0
        } else if isSectionDivider && state == .hideItems {
            if let manager = appState?.menuBarManager, manager.isViewingNativeOverflow {
                length = identifier == .hidden ? manager.nativeOverflowDividerLength : 0
            } else if appState?.itemManager.hasInitialAXSnapshot == false && AXIsProcessTrusted() {
                // Establish section order before the spacer can remove items from the AX tree.
                length = 0
            } else if
                identifier == .alwaysHidden,
                appState?.menuBarManager.isNativeOverflowExpandedBySection == true ||
                appState?.menuBarManager.section(withName: .hidden)?.controlItem.state == .hideItems
            {
                // The rightmost spacer or native overflow already separates the always-hidden section.
                length = 0
            } else if let screen = window?.screen ?? NSScreen.main {
                length = safeExpandedLength(for: screen)
            } else {
                length = 0
            }
        } else {
            length = Lengths.standard
        }
        if statusItem.length != length {
            statusItem.length = length
        }
    }

    @available(macOS 26.0, *)
    private func safeExpandedLength(for screen: NSScreen) -> CGFloat {
        let bounds = screen.frame
        let margin: CGFloat = 24 // Scene status-item padding and room for system layout.
        let rightEdge = window.map { $0.frame.maxX }
        let leftEdge: CGFloat
        let maximum: CGFloat
        if let rightArea = screen.auxiliaryTopRightArea {
            leftEdge = rightArea.minX
            maximum = rightArea.width - margin
        } else {
            let applicationMenu = appState?.menuBarManager.getApplicationMenuFrame(for: screen.displayID)
            leftEdge = applicationMenu?.maxX ?? bounds.minX + bounds.width * 0.3
            maximum = bounds.width * 0.65
        }

        if let rightEdge, rightEdge > leftEdge, rightEdge <= bounds.maxX {
            return max(0, min(maximum, rightEdge - leftEdge - margin))
        }
        if identifier == .alwaysHidden {
            return 0
        }
        return max(0, min(maximum, bounds.maxX - leftEdge - 200 - margin))
    }

    /// Sets the initial configuration for the status item.
    private func configureStatusItem() {
        defer {
            configureCancellables()
            updateStatusItem(with: state)
        }
        guard let button = statusItem.button else {
            return
        }
        button.target = self
        button.action = #selector(performAction)
    }

    /// Updates the appearance of the status item using the given hiding state.
    private func updateStatusItem(with state: HidingState) {
        guard
            let appState,
            let section,
            let button = statusItem.button
        else {
            return
        }

        switch section.name {
        case .visible:
            isVisible = true
            // Enable the cell, as it may have been previously disabled.
            button.cell?.isEnabled = true
            let icon = appState.settingsManager.generalSettingsManager.iceIcon
            // We can usually just set the image directly from the icon.
            button.image = switch state {
            case .hideItems: icon.hidden.nsImage(for: appState)
            case .showItems: icon.visible.nsImage(for: appState)
            }
            if
                case .custom = icon.name,
                let originalImage = button.image
            {
                // Custom icons need to be resized to fit inside the button.
                let originalWidth = originalImage.size.width
                let originalHeight = originalImage.size.height
                let ratio = max(originalWidth / 25, originalHeight / 17)
                let newSize = CGSize(width: originalWidth / ratio, height: originalHeight / ratio)
                button.image = originalImage.resized(to: newSize)
            }
        case .hidden, .alwaysHidden:
            switch state {
            case .hideItems:
                isVisible = true
                // Prevent the cell from highlighting while expanded.
                button.cell?.isEnabled = false
                // Cell still sometimes briefly flashes on expansion unless manually unhighlighted.
                button.isHighlighted = false
                button.image = nil
            case .showItems:
                isVisible = appState.settingsManager.advancedSettingsManager.showSectionDividers
                // Enable the cell, as it may have been previously disabled.
                button.cell?.isEnabled = true
                // Set the image based on the section name and the hiding state.
                switch section.name {
                case .hidden:
                    button.image = ControlItemImage.builtin(.chevronLarge).nsImage(for: appState)
                case .alwaysHidden:
                    button.image = ControlItemImage.builtin(.chevronSmall).nsImage(for: appState)
                case .visible: break
                }
            }
        }
    }

    /// Performs the control item's action.
    @objc private func performAction() {
        guard
            let appState,
            let event = NSApp.currentEvent,
            !EventManager.isNativeOverflowEvent(event)
        else {
            return
        }
        switch event.type {
        case .leftMouseDown, .leftMouseUp:
            guard acceptsButtonClicks else { return }
            if NSEvent.modifierFlags == .control {
                showMenu(with: appState)
            } else if
                NSEvent.modifierFlags == .option,
                appState.settingsManager.advancedSettingsManager.canToggleAlwaysHiddenSection
            {
                if let alwaysHiddenSection = appState.menuBarManager.section(withName: .alwaysHidden) {
                    appState.eventManager.toggleSectionFromClick(alwaysHiddenSection)
                }
            } else if let section {
                appState.eventManager.toggleSectionFromClick(section)
            }
        case .rightMouseUp:
            showMenu(with: appState)
        default:
            break
        }
    }

    /// Presents the status menu and skips AppKit's selection animation for Search.
    private func showMenu(with appState: AppState) {
        let menu = createMenu(with: appState)
        let tap = EventTap(
            label: "Search menu selection",
            options: .defaultTap,
            location: .sessionEventTap,
            place: .headInsertEventTap,
            types: [.leftMouseUp],
            additionalModes: [.eventTracking]
        ) { [weak self] _, type, event in
            guard
                type == .leftMouseUp,
                let item = menu.highlightedItem,
                item.action == #selector(ControlItem.showSearchPanel(_:))
            else {
                return event
            }
            self?.showSearchPanel(item)
            return nil
        }
        tap.enable()
        defer { tap.disable() }
        statusItem.showMenu(menu)
    }

    /// Creates a menu to show under the control item.
    private func createMenu(with appState: AppState) -> NSMenu {
        func hotkey(withAction action: HotkeyAction) -> Hotkey? {
            let hotkeySettingsManager = appState.settingsManager.hotkeySettingsManager
            return hotkeySettingsManager.hotkey(withAction: action)
        }

        let menu = NSMenu(title: String(localized: "Ice"))

        let settingsItem = NSMenuItem(
            title: String(localized: "Ice Settings…"),
            action: #selector(AppDelegate.openSettingsWindow),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = .command
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let searchItem = NSMenuItem(
            title: String(localized: "Search Menu Bar Items"),
            action: #selector(showSearchPanel(_:)),
            keyEquivalent: ""
        )
        searchItem.target = self
        if
            let hotkey = hotkey(withAction: .searchMenuBarItems),
            let keyCombination = hotkey.keyCombination
        {
            searchItem.keyEquivalent = keyCombination.key.keyEquivalent
            searchItem.keyEquivalentModifierMask = keyCombination.modifiers.nsEventFlags
        }
        menu.addItem(searchItem)

        menu.addItem(.separator())

        // Add menu items to toggle the hidden and always-hidden sections.
        let sectionNames: [MenuBarSection.Name] = [.hidden, .alwaysHidden]
        for name in sectionNames {
            guard
                let section = appState.menuBarManager.section(withName: name),
                section.controlItem.isAddedToMenuBar
            else {
                // Section doesn't exist, or is disabled.
                continue
            }
            let title: String
            switch (name, section.isHidden) {
            case (.visible, _): continue
            case (.hidden, true): title = String(localized: "Show the Hidden Section")
            case (.hidden, false): title = String(localized: "Hide the Hidden Section")
            case (.alwaysHidden, true): title = String(localized: "Show the Always-Hidden Section")
            case (.alwaysHidden, false): title = String(localized: "Hide the Always-Hidden Section")
            }
            let item = NSMenuItem(
                title: title,
                action: #selector(toggleMenuBarSection),
                keyEquivalent: ""
            )
            item.target = self
            Self.sectionStorage.weakSet(section, for: item)
            switch name {
            case .visible:
                break
            case .hidden:
                if
                    let hotkey = hotkey(withAction: .toggleHiddenSection),
                    let keyCombination = hotkey.keyCombination
                {
                    item.keyEquivalent = keyCombination.key.keyEquivalent
                    item.keyEquivalentModifierMask = keyCombination.modifiers.nsEventFlags
                }
            case .alwaysHidden:
                if
                    let hotkey = hotkey(withAction: .toggleAlwaysHiddenSection),
                    let keyCombination = hotkey.keyCombination
                {
                    item.keyEquivalent = keyCombination.key.keyEquivalent
                    item.keyEquivalentModifierMask = keyCombination.modifiers.nsEventFlags
                }
            }
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let checkForUpdatesItem = NSMenuItem(
            title: String(localized: "Check for Updates…"),
            action: #selector(checkForUpdates),
            keyEquivalent: ""
        )
        checkForUpdatesItem.target = self
        menu.addItem(checkForUpdatesItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: String(localized: "Quit Ice"),
            action: #selector(NSApp.terminate),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = .command
        menu.addItem(quitItem)

        return menu
    }

    /// Toggles the menu bar section associated with the given menu item.
    @objc private func toggleMenuBarSection(for menuItem: NSMenuItem) {
        Self.sectionStorage.value(for: menuItem)?.toggle()
    }

    /// Opens the menu bar search panel.
    @objc private func showSearchPanel(_ sender: NSMenuItem) {
        guard
            let appState,
            let screen = MenuBarSearchPanel.defaultScreen
        else {
            return
        }
        sender.menu?.cancelTrackingWithoutAnimation()
        DispatchQueue.main.async {
            appState.menuBarManager.searchPanel.show(on: screen)
        }
    }

    /// Opens the settings window and checks for app updates.
    @objc private func checkForUpdates() {
        guard let appState else {
            return
        }
        appState.updatesManager.checkForUpdates()
    }

    /// Adds the control item to the menu bar.
    func addToMenuBar() {
        if #available(macOS 26.0, *) {
            StatusItemDefaults[.visibleCC, identifier.rawValue] = true
        }
        guard !isAddedToMenuBar else {
            return
        }
        statusItem.isVisible = true
    }

    /// Removes the control item from the menu bar.
    func removeFromMenuBar() {
        guard isAddedToMenuBar else {
            return
        }
        // Setting `statusItem.isVisible` to `false` has the unwanted side
        // effect of deleting the preferredPosition. Cache and restore it.
        let autosaveName = statusItem.autosaveName as String
        let cached = StatusItemDefaults[.preferredPosition, autosaveName]
        statusItem.isVisible = false
        StatusItemDefaults[.preferredPosition, autosaveName] = cached
    }
}

private extension ControlItem {
    /// Storage for menu items that toggle a menu bar section.
    ///
    /// When one of these menu items is created, its section is stored here.
    /// When its action is invoked, the section is retrieved from storage.
    static let sectionStorage = ObjectStorage<MenuBarSection>()
}

// MARK: - Logger
private extension Logger {
    /// The logger to use for control items.
    static let controlItem = Logger(category: "ControlItem")
}
