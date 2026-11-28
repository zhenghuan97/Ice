//
//  MenuBarItem.swift
//  Ice
//

import Cocoa

// MARK: - MenuBarItem

/// A representation of an item in the menu bar.
struct MenuBarItem {
    /// The item's window.
    let window: WindowInfo?

    private let snapshot: AXMenuBarItemSnapshot?
    private let compatibilityID: CGWindowID

    var axElement: AXUIElement? { snapshot?.element }
    var axIdentifier: String? { snapshot?.identifier }
    var axFrame: CGRect? { snapshot?.frame }
    var isOverflowed: Bool { snapshot?.isOverflowed ?? false }
    var realWindowID: CGWindowID? { window?.windowID }
    var hasRealWindowID: Bool { realWindowID != nil }

    /// The menu bar item info associated with this item.
    let info: MenuBarItemInfo

    /// An identity for existing UI clients. Use `realWindowID` with window server APIs.
    var windowID: CGWindowID {
        compatibilityID
    }

    /// The frame of the item's window.
    var frame: CGRect {
        snapshot?.frame ?? window?.frame ?? .zero
    }

    /// The title of the item's window.
    var title: String? {
        snapshot?.title ?? window?.title
    }

    /// A Boolean value that indicates whether the item is on screen.
    var isOnScreen: Bool {
        snapshot.map { !$0.isOverflowed } ?? window?.isOnScreen ?? false
    }

    /// A Boolean value that indicates whether the item can be moved.
    var isMovable: Bool {
        let immovableItems = Set(MenuBarItemInfo.immovableItems)
        return !immovableItems.contains(info)
    }

    /// A Boolean value that indicates whether the item can be hidden.
    var canBeHidden: Bool {
        let nonHideableItems = Set(MenuBarItemInfo.nonHideableItems)
        return !nonHideableItems.contains(info)
    }

    /// The process identifier of the application that owns the item.
    var ownerPID: pid_t {
        snapshot?.pid ?? window?.ownerPID ?? 0
    }

    /// The name of the application that owns the item.
    ///
    /// This may have a value when ``owningApplication`` does not have
    /// a localized name.
    var ownerName: String? {
        window?.ownerName
    }

    /// The application that owns the item.
    var owningApplication: NSRunningApplication? {
        if let snapshot {
            return NSRunningApplication(processIdentifier: snapshot.pid)
        }
        return window?.owningApplication
    }

    /// A name associated with the item that is suited for display to
    /// the user.
    var displayName: String {
        systemItemName.map { String(localized: $0) } ?? applicationDisplayName
    }

    /// English aliases for system items allow searches in either language.
    var englishDisplayName: String {
        systemItemName?.key ?? applicationDisplayName
    }

    private var applicationDisplayName: String {
        if let snapshot, snapshot.bundleIdentifier == "com.apple.MenuBarAgent" {
            return firstDisplayName(snapshot.detail, snapshot.title)
        }
        let application = owningApplication
        let namespace = MenuBarItemInfo.Namespace(application?.bundleIdentifier)
        if namespace == .controlCenter || namespace == .systemUIServer {
            return firstDisplayName(title, snapshot?.detail, application?.localizedName, ownerName)
        }
        return firstDisplayName(application?.localizedName, ownerName, snapshot?.detail, title)
    }

    private func firstDisplayName(_ candidates: String?...) -> String {
        candidates.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? String(localized: "Unknown")
    }

    private var systemItemName: LocalizedStringResource? {
        if let snapshot {
            switch snapshot.bundleIdentifier {
            case "com.apple.MenuBarAgent", "com.apple.controlcenter":
                switch snapshot.identifier {
                case "com.apple.menuextra.accessibility": return LocalizedStringResource("Accessibility Shortcuts")
                case "com.apple.menuextra.airdrop": return LocalizedStringResource("AirDrop")
                case "com.apple.menuextra.battery": return LocalizedStringResource("Battery")
                case "com.apple.menuextra.bluetooth": return LocalizedStringResource("Bluetooth")
                case "com.apple.menuextra.clock": return LocalizedStringResource("Clock")
                case "com.apple.menuextra.controlcenter": return LocalizedStringResource("Control Center")
                case "com.apple.menuextra.display": return LocalizedStringResource("Display")
                case "com.apple.menuextra.focus": return LocalizedStringResource("Focus")
                case "com.apple.menuextra.keyboardbrightness": return LocalizedStringResource("Keyboard Brightness")
                case "com.apple.menuextra.now-playing": return LocalizedStringResource("Now Playing")
                case "com.apple.menuextra.screenmirroring": return LocalizedStringResource("Screen Mirroring")
                case "com.apple.menuextra.siri": return LocalizedStringResource("Siri")
                case "com.apple.menuextra.sound": return LocalizedStringResource("Sound")
                case "com.apple.menuextra.spotlight": return LocalizedStringResource("Spotlight")
                case "com.apple.menuextra.stagemanager": return LocalizedStringResource("Stage Manager")
                case "com.apple.menuextra.timemachine": return LocalizedStringResource("Time Machine")
                case "com.apple.menuextra.userswitcher": return LocalizedStringResource("Fast User Switching")
                case "com.apple.menuextra.vpn": return LocalizedStringResource("VPN")
                case "com.apple.menuextra.wifi": return LocalizedStringResource("Wi-Fi")
                default: break
                }
            case "com.apple.TextInputMenuAgent": return LocalizedStringResource("Input Menu")
            case "com.apple.campo" where snapshot.title == "Spotlight": return LocalizedStringResource("Spotlight")
            default: break
            }
        }
        guard let title, let owningApplication else { return nil }
        switch MenuBarItemInfo.Namespace(owningApplication.bundleIdentifier) {
        case .controlCenter:
            switch title {
            case "AccessibilityShortcuts": return LocalizedStringResource("Accessibility Shortcuts")
            case "BentoBox": return LocalizedStringResource("Control Center")
            case "FocusModes": return LocalizedStringResource("Focus")
            case "KeyboardBrightness": return LocalizedStringResource("Keyboard Brightness")
            case "MusicRecognition": return LocalizedStringResource("Music Recognition")
            case "NowPlaying": return LocalizedStringResource("Now Playing")
            case "ScreenMirroring": return LocalizedStringResource("Screen Mirroring")
            case "StageManager": return LocalizedStringResource("Stage Manager")
            case "UserSwitcher": return LocalizedStringResource("Fast User Switching")
            case "WiFi": return LocalizedStringResource("Wi-Fi")
            default: return nil
            }
        case .systemUIServer:
            switch title {
            case "TimeMachine.TMMenuExtraHost", "TimeMachineMenuExtra.TMMenuExtraHost": return LocalizedStringResource("Time Machine")
            default: return nil
            }
        case MenuBarItemInfo.Namespace("com.apple.Passwords.MenuBarExtra"): return LocalizedStringResource("Passwords")
        default: return nil
        }
    }

    /// A Boolean value that indicates whether the item is currently
    /// in the menu bar.
    var isCurrentlyInMenuBar: Bool {
        if !hasRealWindowID {
            return AXMenuBarItemProvider.shared.items.contains { $0.windowID == windowID }
        }
        let list = Set(Bridging.getWindowList(option: .menuBarItems))
        return list.contains(windowID)
    }

    /// A string to use for logging purposes.
    var logString: String {
        String(describing: info)
    }

    /// Creates a menu bar item from the given window.
    ///
    /// This initializer does not perform any checks on the window to ensure that
    /// it is a valid menu bar item window. Only call this initializer if you are
    /// certain that the window is valid.
    private init(uncheckedItemWindow itemWindow: WindowInfo) {
        self.window = itemWindow
        self.snapshot = nil
        self.compatibilityID = itemWindow.windowID
        self.info = MenuBarItemInfo(uncheckedItemWindow: itemWindow)
    }

    init(snapshot: AXMenuBarItemSnapshot, compatibilityID: CGWindowID, occurrence: Int) {
        self.window = nil
        self.snapshot = snapshot
        self.compatibilityID = compatibilityID
        switch snapshot.identifier {
        case "com.apple.menuextra.clock": self.info = .clock
        case "com.apple.menuextra.controlcenter": self.info = .controlCenter
        default:
            let namespace = MenuBarItemInfo.Namespace(snapshot.bundleIdentifier ?? "pid-\(snapshot.pid)")
            let title = snapshot.identifier ?? "AXMenuExtra"
            let uniqueTitle = occurrence == 0 ? title : "\(title)-\(occurrence)"
            self.info = MenuBarItemInfo(namespace: namespace, title: uniqueTitle)
        }
    }

    /// Creates a menu bar item.
    ///
    /// The parameters passed into this initializer are verified during the menu
    /// bar item's creation. If `itemWindow` does not represent a menu bar item,
    /// the initializer will fail.
    ///
    /// - Parameter itemWindow: A window that contains information about the item.
    init?(itemWindow: WindowInfo) {
        guard itemWindow.isMenuBarItem else {
            return nil
        }
        self.init(uncheckedItemWindow: itemWindow)
    }

    /// Creates a menu bar item with the given window identifier.
    ///
    /// The parameters passed into this initializer are verified during the menu
    /// bar item's creation. If `windowID` does not represent a menu bar item,
    /// the initializer will fail.
    ///
    /// - Parameter windowID: An identifier for a window that contains information
    ///   about the item.
    init?(windowID: CGWindowID) {
        guard let window = WindowInfo(windowID: windowID) else {
            return nil
        }
        self.init(itemWindow: window)
    }
}

// MARK: MenuBarItem Getters
extension MenuBarItem {
    /// Returns an array of the current menu bar items in the menu bar on the given display.
    ///
    /// - Parameters:
    ///   - display: The display to retrieve the menu bar items on. Pass `nil` to return the
    ///     menu bar items across all displays.
    ///   - onScreenOnly: A Boolean value that indicates whether only the menu bar items that
    ///     are on screen should be returned.
    ///   - activeSpaceOnly: A Boolean value that indicates whether only the menu bar items
    ///     that are on the active space should be returned.
    static func getMenuBarItems(on display: CGDirectDisplayID? = nil, onScreenOnly: Bool, activeSpaceOnly: Bool) -> [MenuBarItem] {
        let axItems = AXMenuBarItemProvider.shared.items
        if !axItems.isEmpty {
            return axItems.filter { item in
                (!onScreenOnly || item.isOnScreen) && (display.map { CGDisplayBounds($0).intersects(item.frame) } ?? true)
            }
        }
        return getWindowItems(on: display, onScreenOnly: onScreenOnly, activeSpaceOnly: activeSpaceOnly)
    }

    static func getWindowItems(on display: CGDirectDisplayID? = nil, onScreenOnly: Bool, activeSpaceOnly: Bool) -> [MenuBarItem] {
        var option: Bridging.WindowListOption = [.menuBarItems]

        var titlePredicate: (MenuBarItem) -> Bool = { _ in true }
        var boundsPredicate: (CGWindowID) -> Bool = { _ in true }

        if onScreenOnly {
            option.insert(.onScreen)
        }
        if activeSpaceOnly {
            option.insert(.activeSpace)
            titlePredicate = { $0.title != "" }
        }
        if let display {
            let displayBounds = CGDisplayBounds(display)
            boundsPredicate = { windowID in
                guard let windowFrame = Bridging.getWindowFrame(for: windowID) else {
                    return false
                }
                return displayBounds.intersects(windowFrame)
            }
        }

        return Bridging.getWindowList(option: option).lazy
            .filter(boundsPredicate)
            .compactMap { windowID in
                MenuBarItem(windowID: windowID)
            }
            .filter(titlePredicate)
            .sortedByOrderInMenuBar()
    }
}

// MARK: MenuBarItem: Equatable
extension MenuBarItem: Equatable {
    static func == (lhs: MenuBarItem, rhs: MenuBarItem) -> Bool {
        if lhs.hasRealWindowID && rhs.hasRealWindowID {
            return lhs.window == rhs.window
        }
        return !lhs.hasRealWindowID && !rhs.hasRealWindowID && lhs.windowID == rhs.windowID &&
            lhs.frame == rhs.frame && lhs.isOverflowed == rhs.isOverflowed && lhs.title == rhs.title &&
            lhs.snapshot?.detail == rhs.snapshot?.detail && (lhs.axElement != nil) == (rhs.axElement != nil)
    }
}

// MARK: MenuBarItem: Hashable
extension MenuBarItem: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(window)
        if !hasRealWindowID {
            hasher.combine(windowID)
        }
    }
}

// MARK: MenuBarItemInfo Unchecked Item Window Initializer
private extension MenuBarItemInfo {
    /// Creates a simplified item from the given window.
    ///
    /// This initializer does not perform any checks on the window to ensure that
    /// it is a valid menu bar item window. Only call this initializer if you are
    /// certain that the window is valid.
    init(uncheckedItemWindow itemWindow: WindowInfo) {
        if let bundleIdentifier = itemWindow.owningApplication?.bundleIdentifier {
            self.namespace = Namespace(bundleIdentifier)
        } else {
            self.namespace = .null
        }
        if let title = itemWindow.title {
            self.title = title
        } else {
            self.title = ""
        }
    }
}
