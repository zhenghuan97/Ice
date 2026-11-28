//
//  MenuBarSection.swift
//  Ice
//

import Cocoa

/// A representation of a section in a menu bar.
@MainActor
final class MenuBarSection {
    /// The name of a menu bar section.
    enum Name: CaseIterable {
        case visible
        case hidden
        case alwaysHidden

        /// A string to show in the interface.
        var displayString: String {
            switch self {
            case .visible: "Visible"
            case .hidden: "Hidden"
            case .alwaysHidden: "Always-Hidden"
            }
        }

        /// The localized section title.
        var localizedDisplayString: String {
            switch self {
            case .visible: String(localized: "Visible Section")
            case .hidden: String(localized: "Hidden Section")
            case .alwaysHidden: String(localized: "Always-Hidden Section")
            }
        }

        /// A string to use for logging purposes.
        var logString: String {
            switch self {
            case .visible: "visible section"
            case .hidden: "hidden section"
            case .alwaysHidden: "always-hidden section"
            }
        }
    }

    /// The name of the section.
    let name: Name

    /// The control item that manages the section.
    let controlItem: ControlItem

    /// The shared app state.
    private weak var appState: AppState?

    /// A timer that manages rehiding the section.
    private var rehideTimer: Timer?

    /// An event monitor that handles starting the rehide timer when the mouse
    /// is outside of the menu bar.
    private var rehideMonitor: UniversalEventMonitor?

    /// A Boolean value that indicates whether the Ice Bar should be used.
    private var useIceBar: Bool {
        appState?.settingsManager.generalSettingsManager.useIceBar ?? false
    }

    /// A weak reference to the menu bar manager's Ice Bar panel.
    private weak var iceBarPanel: IceBarPanel? {
        appState?.menuBarManager.iceBarPanel
    }

    /// The best screen to show the Ice Bar on.
    private weak var screenForIceBar: NSScreen? {
        guard let appState else {
            return nil
        }
        let location = appState.settingsManager.generalSettingsManager.iceBarLocation
        if appState.isActiveSpaceFullscreen || location == .mousePointer ||
            (location == .dynamic && appState.eventManager.isMouseInsideEmptyMenuBarSpace) {
            return NSScreen.screenWithMouse ?? NSScreen.main
        }
        return NSScreen.main
    }

    /// A Boolean value that indicates whether the section is hidden.
    var isHidden: Bool {
        let panelSection: Name = name == .alwaysHidden ? .alwaysHidden : .hidden
        return iceBarPanel?.currentSection != panelSection && controlItem.state == .hideItems
    }

    /// A Boolean value that indicates whether the section is enabled.
    var isEnabled: Bool {
        if case .visible = name {
            // The visible section should always be enabled.
            return true
        }
        return controlItem.isAddedToMenuBar
    }

    /// Creates a section with the given name, control item, and app state.
    init(name: Name, controlItem: ControlItem, appState: AppState) {
        self.name = name
        self.controlItem = controlItem
        self.appState = appState
    }

    /// Creates a section with the given name and app state.
    convenience init(name: Name, appState: AppState) {
        let controlItem = switch name {
        case .visible:
            ControlItem(identifier: .iceIcon, appState: appState)
        case .hidden:
            ControlItem(identifier: .hidden, appState: appState)
        case .alwaysHidden:
            ControlItem(identifier: .alwaysHidden, appState: appState)
        }
        self.init(name: name, controlItem: controlItem, appState: appState)
    }

    /// Shows the section.
    func show() {
        if #available(macOS 26.0, *), appState?.itemManager.isPerformingAXInteraction == true {
            return
        }
        guard
            let appState,
            isHidden
        else {
            return
        }
        guard controlItem.isAddedToMenuBar else {
            // The section is disabled.
            // TODO: Can we use isEnabled for this check?
            return
        }
        if useIceBar, let screen = screenForIceBar, let iceBarPanel {
            let panelName: Name = name == .alwaysHidden ? .alwaysHidden : .hidden
            for section in appState.menuBarManager.sections where section.controlItem.state != .hideItems {
                section.controlItem.state = .hideItems
                section.stopRehideChecks()
            }
            iceBarPanel.show(section: panelName, on: screen)
            appState.menuBarManager.section(withName: panelName)?.startRehideChecks()
            return
        }
        iceBarPanel?.close()
        let sections = appState.menuBarManager.sections
        for section in sections where section.name != .alwaysHidden || name == .alwaysHidden {
            if section.controlItem.state != .showItems {
                section.controlItem.state = .showItems
            }
        }
        if #available(macOS 26.0, *) {
            if
                name != .alwaysHidden,
                let alwaysHidden = appState.menuBarManager.section(withName: .alwaysHidden),
                alwaysHidden.controlItem.state == .hideItems
            {
                alwaysHidden.controlItem.updateModernLength(
                    isVisible: alwaysHidden.controlItem.isVisible,
                    state: alwaysHidden.controlItem.state
                )
            }
            appState.menuBarManager.expandNativeOverflowForSection(on: screenForIceBar)
        }
        let monitorName: Name = name == .alwaysHidden ? .alwaysHidden : .hidden
        appState.menuBarManager.section(withName: monitorName)?.startRehideChecks()
    }

    /// Hides the section.
    func hide() {
        if #available(macOS 26.0, *), appState?.itemManager.isPerformingAXInteraction == true {
            return
        }
        guard
            let appState,
            !isHidden
        else {
            return
        }
        iceBarPanel?.close()
        if !useIceBar && name == .alwaysHidden {
            controlItem.state = .hideItems
            stopRehideChecks()
            let hiddenSection = appState.menuBarManager.section(withName: .hidden)
            if hiddenSection?.isHidden == false {
                hiddenSection?.startRehideChecks()
            }
        } else {
            for section in appState.menuBarManager.sections {
                if section.controlItem.state != .hideItems {
                    section.controlItem.state = .hideItems
                }
                section.stopRehideChecks()
            }
            if #available(macOS 26.0, *) {
                if let alwaysHidden = appState.menuBarManager.section(withName: .alwaysHidden) {
                    alwaysHidden.controlItem.updateModernLength(
                        isVisible: alwaysHidden.controlItem.isVisible,
                        state: alwaysHidden.controlItem.state
                    )
                }
                appState.menuBarManager.collapseNativeOverflowIfNeeded()
            }
        }
        appState.allowShowOnHover()
    }

    /// Toggles the visibility of the section.
    func toggle() {
        if isHidden {
            show()
        } else {
            hide()
        }
    }

    func pauseRehideChecksForAXInteraction() -> Bool {
        let wasMonitoring = rehideMonitor != nil
        stopRehideChecks()
        return wasMonitoring
    }

    func resumeRehideChecksForAXInteraction() {
        if controlItem.state == .showItems {
            startRehideChecks()
        }
    }

    /// Releases the timed rehide monitor when the panel dismisses itself.
    func iceBarDidClose() {
        stopRehideChecks()
    }

    /// Starts running checks to determine when to rehide the section.
    private func startRehideChecks() {
        stopRehideChecks()

        guard
            let appState,
            appState.settingsManager.generalSettingsManager.autoRehide,
            case .timed = appState.settingsManager.generalSettingsManager.rehideStrategy
        else {
            return
        }

        rehideMonitor = UniversalEventMonitor(mask: .mouseMoved) { [weak self] event in
            guard
                let self,
                !EventManager.isNativeOverflowEvent(event),
                !appState.menuBarManager.isTogglingNativeOverflow,
                let screen = NSScreen.main
            else {
                return event
            }
            if shouldStartRehideTimer(on: screen) {
                if rehideTimer == nil {
                    rehideTimer = .scheduledTimer(
                        withTimeInterval: appState.settingsManager.generalSettingsManager.rehideInterval,
                        repeats: false
                    ) { [weak self] timer in
                        guard
                            let self,
                            let screen = NSScreen.main
                        else {
                            return
                        }
                        Task { @MainActor in
                            guard self.rehideTimer === timer else { return }
                            self.rehideTimer = nil
                            if self.shouldStartRehideTimer(on: screen) {
                                self.hide()
                            }
                        }
                    }
                }
            } else {
                rehideTimer?.invalidate()
                rehideTimer = nil
            }
            return event
        }

        rehideMonitor?.start()
    }

    private func shouldStartRehideTimer(on screen: NSScreen) -> Bool {
        let location = NSEvent.mouseLocation
        if let panel = iceBarPanel, panel.containsPointer(location) {
            return false
        }
        let cursorScreen = iceBarPanel?.screen ?? NSScreen.screenWithMouse ?? screen
        return location.y < cursorScreen.visibleFrame.maxY || !cursorScreen.frame.contains(location)
    }

    /// Stops running checks to determine when to rehide the section.
    private func stopRehideChecks() {
        rehideTimer?.invalidate()
        rehideMonitor?.stop()
        rehideTimer = nil
        rehideMonitor = nil
    }
}

// MARK: MenuBarSection: BindingExposable
extension MenuBarSection: BindingExposable { }

// MARK: - Logger
private extension Logger {
    static let menuBarSection = Logger(category: "MenuBarSection")
}
