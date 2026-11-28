//
//  AXMenuBarItemProvider.swift
//  Ice
//

import Cocoa
import os

/// A menu extra reported by its Accessibility host.
struct AXMenuBarItemSnapshot {
    var element: AXUIElement?
    let pid: pid_t
    let bundleIdentifier: String?
    let identifier: String?
    let title: String?
    let detail: String?
    let frame: CGRect
    var isOverflowed: Bool
}

final class AXMenuBarItemProvider: @unchecked Sendable {
    static let shared = AXMenuBarItemProvider()

    private static let menuBarAgent = "com.apple.MenuBarAgent"
    private static let systemHosts: Set<String> = [
        menuBarAgent,
        "com.apple.TextInputMenuAgent",
        "com.apple.campo",
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
    ]

    private struct Application: Hashable {
        let pid: pid_t
        let bundleIdentifier: String?
        let launchDate: Date?
    }

    private struct Display {
        let bounds: CGRect
        let notch: CGRect?
    }

    struct OverflowButton {
        let frame: CGRect
        let isExpanded: Bool?
    }

    private static let overflowLabels: (show: Set<String>, hide: Set<String>) = {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/MenuBarAgent.app/Contents/Resources/MenuBarCore.loctable")
        guard
            let data = try? Data(contentsOf: url),
            let table = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: [String: Any]]
        else {
            return ([], [])
        }
        return (
            Set(table.values.compactMap { $0["menuBar.showOverflowItemsAccessibilityLabel"] as? String }),
            Set(table.values.compactMap { $0["menuBar.hideOverflowItemsAccessibilityLabel"] as? String })
        )
    }()

    private struct Scan {
        var items = [AXMenuBarItemSnapshot]()
        var overflowButtons = [OverflowButton]()
        var hasMenuBar = false
    }

    /// Only this queue accesses the application cache and assigns compatibility IDs.
    private let queryQueue = DispatchQueue(label: "Ice.AXMenuBarQueries", qos: .userInitiated)
    private let queue = DispatchQueue(label: "Ice.AXMenuBarItemProvider", qos: .userInitiated)
    private var applications = Set<Application>()
    private var menuBarHosts = Set<Application>()
    // A running app can install a menu extra without relaunching.
    private var lastDiscovery = Date.distantPast
    private var identities = [Identity: CGWindowID]()
    private var lastSnapshots = [Identity: AXMenuBarItemSnapshot]()
    private var nextID = CGWindowID.max

    private struct Identity: Hashable {
        let pid: pid_t
        let identifier: String?
        let occurrence: Int
    }

    private let latest = OSAllocatedUnfairLock(initialState: (items: [MenuBarItem](), overflowButtons: [OverflowButton](), imageFrames: [CGWindowID: CGRect](), unresponsivePIDs: Set<pid_t>()))

    var items: [MenuBarItem] {
        latest.withLock { $0.items }
    }

    var overflowButtonFrames: [CGRect] {
        latest.withLock { $0.overflowButtons.map(\.frame) }
    }

    var hasExpandedOverflow: Bool {
        latest.withLock { $0.overflowButtons.contains { $0.isExpanded == true } }
    }

    func isUnresponsive(_ pid: pid_t) -> Bool {
        latest.withLock { $0.unresponsivePIDs.contains(pid) }
    }

    func overflowButton(on displayID: CGDirectDisplayID) -> OverflowButton? {
        let bounds = CGDisplayBounds(displayID)
        return latest.withLock { snapshot in
            snapshot.overflowButtons.first { $0.isExpanded != nil && bounds.contains($0.frame) }
        }
    }

    func overflowButtonsSnapshot() async -> [OverflowButton] {
        await withCheckedContinuation { continuation in
            queryQueue.async {
                let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Self.menuBarAgent).first
                let buttons = agent.map { app in
                    let application = Application(pid: app.processIdentifier, bundleIdentifier: Self.menuBarAgent, launchDate: app.launchDate)
                    return Self.scan(application, onlyOverflow: true).overflowButtons
                }
                continuation.resume(returning: buttons ?? [])
            }
        }
    }

    func expandedOverflowFrames() async -> [CGRect] {
        await overflowButtonsSnapshot().filter { $0.isExpanded == true }.map(\.frame)
    }

    func applicationMenuFrame(for owner: pid_t, on display: CGRect) async -> CGRect? {
        await withCheckedContinuation { continuation in
            queryQueue.async {
                let application = AXUIElementCreateApplication(owner)
                AXUIElementSetMessagingTimeout(application, 0.1)
                let ownerMenu = Self.attribute(application, kAXMenuBarAttribute)
                if let frame = Self.applicationMenuFrame(from: ownerMenu, on: display) {
                    continuation.resume(returning: frame)
                    return
                }

                // The owner may report its menu on another display. Hit-test inside
                // the Apple menu instead of the display's rounded corner.
                let system = AXUIElementCreateSystemWide()
                AXUIElementSetMessagingTimeout(system, 0.1)
                var hit: AXUIElement?
                guard
                    AXUIElementCopyElementAtPosition(system, Float(display.minX + 20), Float(display.minY + 16), &hit) == .success,
                    let hit
                else {
                    continuation.resume(returning: nil)
                    return
                }
                let role = Self.attribute(hit, kAXRoleAttribute) as? String
                let menuBar = role == kAXMenuBarRole ? hit : Self.attribute(hit, kAXParentAttribute)
                continuation.resume(returning: Self.applicationMenuFrame(from: menuBar, on: display))
            }
        }
    }

    private static func applicationMenuFrame(from root: CFTypeRef?, on display: CGRect) -> CGRect? {
        guard let root, CFGetTypeID(root) == AXUIElementGetTypeID() else { return nil }
        let menuBar = unsafeDowncast(root, to: AXUIElement.self)
        guard
            attribute(menuBar, kAXRoleAttribute) as? String == kAXMenuBarRole,
            let children = attribute(menuBar, kAXChildrenAttribute) as? [AXUIElement]
        else {
            return nil
        }
        // Disabled menu titles still occupy menu bar space.
        let frame = children.compactMap { Self.frame(of: $0) }.reduce(.null, CGRectUnion)
        let isOnDisplay = !frame.isEmpty &&
            abs(frame.minY - display.minY) <= 2 &&
            frame.minX >= display.minX && frame.maxX <= display.maxX
        return isOnDisplay ? frame : nil
    }

    /// Frames safe for complete icon crops, computed together with the AX snapshot.
    func imageCaptureFrames() -> [CGWindowID: CGRect] {
        latest.withLock { $0.imageFrames }
    }

    @MainActor
    func refresh(force: Bool, controls: [AXMenuBarItemSnapshot]) async -> [MenuBarItem] {
        let displays = NSScreen.screens.map { screen in
            let bounds = CGDisplayBounds(screen.displayID)
            let notch = screen.frameOfNotch.map {
                CGRect(x: $0.minX, y: bounds.minY, width: $0.width, height: $0.height)
            }
            return Display(bounds: bounds, notch: notch)
        }

        return await withCheckedContinuation { continuation in
            queue.async {
                let candidates = NSWorkspace.shared.runningApplications.compactMap { app -> Application? in
                    let bundleIdentifier = app.bundleIdentifier
                    guard
                        !controls.isEmpty || app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                        app.activationPolicy != .prohibited || bundleIdentifier.map(Self.systemHosts.contains) == true
                    else {
                        return nil
                    }
                    return Application(pid: app.processIdentifier, bundleIdentifier: bundleIdentifier, launchDate: app.launchDate)
                }
                let snapshot = self.scan(candidates: candidates, controls: controls, displays: displays, force: force)
                let imageFrames = Self.imageCaptureFrames(in: snapshot.items, buttons: snapshot.overflowButtons, displays: displays)
                let pids = Set(snapshot.items.map(\.ownerPID))
                let unresponsive = pids.filter { Bridging.responsivity(for: $0) == .unresponsive }
                self.latest.withLock { $0 = (snapshot.items, snapshot.overflowButtons, imageFrames, unresponsive) }
                continuation.resume(returning: snapshot.items)
            }
        }
    }

    func canHit(_ item: MenuBarItem) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let system = AXUIElementCreateSystemWide()
                AXUIElementSetMessagingTimeout(system, 0.1)
                let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
                var hit: AXUIElement?
                guard
                    AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
                    let hit
                else {
                    continuation.resume(returning: false)
                    return
                }
                if let element = item.axElement, CFEqual(hit, element) {
                    continuation.resume(returning: true)
                    return
                }
                var pid: pid_t = 0
                AXUIElementGetPid(hit, &pid)
                let role = Self.attribute(hit, kAXRoleAttribute) as? String
                let frame = Self.frame(of: hit)
                continuation.resume(returning: pid == item.ownerPID && role == kAXMenuBarItemRole &&
                    frame.map { abs($0.midX - point.x) <= 2 && abs($0.midY - point.y) <= 2 } == true)
            }
        }
    }

    func press(_ item: MenuBarItem) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let element = item.axElement else {
                    continuation.resume(returning: false)
                    return
                }
                var actions: CFArray?
                let result = AXUIElementCopyActionNames(element, &actions)
                let names = actions as? [String] ?? []
                let pressed = result == .success && names.contains(kAXPressAction) &&
                    AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
                continuation.resume(returning: pressed)
            }
        }
    }

    private func scan(
        candidates: [Application],
        controls: [AXMenuBarItemSnapshot],
        displays: [Display],
        force: Bool
    ) -> (items: [MenuBarItem], overflowButtons: [OverflowButton]) {
        let current = Set(candidates)
        let discover = force || current != applications || Date.now.timeIntervalSince(lastDiscovery) >= 60
        let targets = discover ? candidates : candidates.filter(menuBarHosts.contains)
        if discover {
            applications = current
            lastDiscovery = .now
            menuBarHosts.formIntersection(current)
            let activePIDs = Set(current.map(\.pid)).union([ProcessInfo.processInfo.processIdentifier])
            identities = identities.filter { activePIDs.contains($0.key.pid) }
        }

        let results = OSAllocatedUnfairLock(initialState: [Int: Scan]())
        DispatchQueue.concurrentPerform(iterations: targets.count) { index in
            let result = Self.scan(targets[index])
            results.withLock { $0[index] = result }
        }
        let scans = results.withLock { $0 }
        var snapshots = [AXMenuBarItemSnapshot]()
        var overflowButtons = [OverflowButton]()
        for (index, app) in targets.enumerated() {
            guard let result = scans[index] else {
                continue
            }
            if result.hasMenuBar {
                menuBarHosts.insert(app)
            }
            snapshots.append(contentsOf: result.items)
            overflowButtons.append(contentsOf: result.overflowButtons)
        }
        let controlPID = controls.first?.pid
        var actualControls = snapshots.filter { $0.pid == controlPID }
        snapshots.removeAll { $0.pid == controlPID }
        let resolvedControls = controls.map { control in
            guard let index = actualControls.indices.min(by: {
                abs(actualControls[$0].frame.midX - control.frame.midX) < abs(actualControls[$1].frame.midX - control.frame.midX)
            }), abs(actualControls[index].frame.midX - control.frame.midX) <= 12 else {
                return control
            }
            let actual = actualControls.remove(at: index)
            return AXMenuBarItemSnapshot(
                element: actual.element,
                pid: control.pid,
                bundleIdentifier: control.bundleIdentifier,
                identifier: control.identifier,
                title: control.title,
                detail: actual.detail,
                frame: actual.frame,
                isOverflowed: false
            )
        }

        let spacers = resolvedControls.map(\.frame).filter { $0.width >= 100 }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.05)
        for index in snapshots.indices {
            let frame = snapshots[index].frame
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let display = displays.first { $0.bounds.contains(center) }
            let overflow = overflowButtons.contains { overflowButton in
                let button = overflowButton.frame
                return display?.bounds.intersects(button) == true &&
                    frame.minY < button.maxY && frame.maxY > button.minY && frame.midX < button.midX
            }
            let isObscured = overflow || display?.notch.map { center.x < $0.minX } == true ||
                spacers.contains { $0.contains(center) }
            snapshots[index].isOverflowed = frame.isEmpty || display == nil || display?.notch?.contains(center) == true ||
                (isObscured && !Self.isHitTestable(snapshots[index], using: systemWide))
        }

        struct Key: Hashable {
            let pid: pid_t
            let identifier: String?
        }
        var occurrences = [Key: Int]()
        var snapshotsByIdentity = [Identity: AXMenuBarItemSnapshot]()
        for snapshot in snapshots + resolvedControls {
            let key = Key(pid: snapshot.pid, identifier: snapshot.identifier)
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            snapshotsByIdentity[Identity(pid: key.pid, identifier: key.identifier, occurrence: occurrence)] = snapshot
        }

        // MenuBarAgent can temporarily remove collapsed menu extras from its AX tree.
        let runningPIDs = Set(current.map(\.pid))
        for (identity, var snapshot) in lastSnapshots where snapshotsByIdentity[identity] == nil && runningPIDs.contains(identity.pid) {
            let frame = snapshot.frame
            let covered = spacers.contains { spacer in
                frame.minY < spacer.maxY && frame.maxY > spacer.minY && frame.midX < spacer.maxX
            }
            let nativeOverflow = overflowButtons.contains { overflowButton in
                let button = overflowButton.frame
                return frame.minY < button.maxY && frame.maxY > button.minY && frame.midX < button.maxX
            }
            guard snapshot.pid != controlPID, covered || nativeOverflow else {
                continue
            }
            snapshot.element = nil
            snapshot.isOverflowed = true
            snapshotsByIdentity[identity] = snapshot
        }
        lastSnapshots = snapshotsByIdentity

        let items = snapshotsByIdentity.map { identity, snapshot in
            if let id = identities[identity] {
                return MenuBarItem(snapshot: snapshot, compatibilityID: id, occurrence: identity.occurrence)
            }
            let id = nextID
            nextID -= 1
            identities[identity] = id
            return MenuBarItem(snapshot: snapshot, compatibilityID: id, occurrence: identity.occurrence)
        }
        .sorted { lhs, rhs in
            if lhs.frame.minX == rhs.frame.minX {
                return lhs.windowID < rhs.windowID
            }
            return lhs.frame.minX < rhs.frame.minX
        }
        return (items, overflowButtons)
    }

    private static func imageCaptureFrames(in items: [MenuBarItem], buttons: [OverflowButton], displays: [Display]) -> [CGWindowID: CGRect] {
        let excluded = buttons.map { $0.frame.insetBy(dx: -3, dy: -2) }
        let visible = items.filter { !$0.isOverflowed && !$0.frame.isEmpty }
        var frames = [CGWindowID: CGRect]()
        for item in visible {
            let frame = item.frame
            guard
                frame.width >= 12,
                let display = displays.first(where: { $0.bounds.contains(frame) }),
                display.notch.map({
                    frame.minX >= $0.maxX + 2 || (frame.maxX <= $0.minX - 2 && buttons.contains {
                        $0.isExpanded == true && display.bounds.contains($0.frame)
                    })
                }) ?? true,
                !excluded.contains(where: { $0.intersects(frame) })
            else {
                continue
            }
            if !visible.contains(where: {
                $0.windowID != item.windowID && $0.frame.minX >= frame.minX && $0.frame.intersects(frame)
            }) {
                frames[item.windowID] = frame
            }
        }
        return frames
    }

    private static func isHitTestable(_ snapshot: AXMenuBarItemSnapshot, using systemWide: AXUIElement) -> Bool {
        var hit: AXUIElement?
        guard
            let element = snapshot.element,
            AXUIElementCopyElementAtPosition(systemWide, Float(snapshot.frame.midX), Float(snapshot.frame.midY), &hit) == .success,
            let hit
        else {
            return false
        }
        return CFEqual(element, hit)
    }

    private static func scan(_ application: Application, onlyOverflow: Bool = false) -> Scan {
        let app = AXUIElementCreateApplication(application.pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let rawRoot = attribute(app, kAXExtrasMenuBarAttribute), CFGetTypeID(rawRoot) == AXUIElementGetTypeID() else {
            return Scan()
        }

        let root = unsafeDowncast(rawRoot, to: AXUIElement.self)
        var result = Scan(hasMenuBar: true)
        func visit(_ element: AXUIElement, depth: Int) {
            let role = attribute(element, kAXRoleAttribute) as? String
            switch role {
            case kAXMenuBarItemRole where !onlyOverflow:
                result.items.append(
                    AXMenuBarItemSnapshot(
                        element: element,
                        pid: application.pid,
                        bundleIdentifier: application.bundleIdentifier,
                        identifier: attribute(element, kAXIdentifierAttribute) as? String,
                        title: attribute(element, kAXTitleAttribute) as? String,
                        detail: attribute(element, kAXDescriptionAttribute) as? String,
                        frame: frame(of: element) ?? .zero,
                        isOverflowed: false
                    )
                )
            case kAXButtonRole where application.bundleIdentifier == menuBarAgent:
                if let frame = frame(of: element), !frame.isEmpty {
                    let label = attribute(element, kAXDescriptionAttribute) as? String ?? ""
                    let isExpanded: Bool?
                    if overflowLabels.hide.contains(label) {
                        isExpanded = true
                    } else if overflowLabels.show.contains(label) {
                        isExpanded = false
                    } else {
                        isExpanded = nil
                    }
                    result.overflowButtons.append(OverflowButton(frame: frame, isExpanded: isExpanded))
                }
            case kAXGroupRole, kAXMenuBarRole:
                guard depth < 8, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else {
                    return
                }
                for child in children {
                    visit(child, depth: depth + 1)
                }
            default:
                break
            }
        }
        for child in attribute(root, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            visit(child, depth: 0)
        }
        return result
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    private static func value<T>(_ element: AXUIElement, _ name: String, type: AXValueType, into value: inout T) -> Bool {
        guard let raw = attribute(element, name), CFGetTypeID(raw) == AXValueGetTypeID() else {
            return false
        }
        return withUnsafeMutableBytes(of: &value) { bytes in
            guard let address = bytes.baseAddress else {
                return false
            }
            return AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), type, address)
        }
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        var frame = CGRect.zero
        if value(element, "AXFrame", type: .cgRect, into: &frame) {
            return frame
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard
            value(element, kAXPositionAttribute, type: .cgPoint, into: &origin),
            value(element, kAXSizeAttribute, type: .cgSize, into: &size)
        else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }
}
