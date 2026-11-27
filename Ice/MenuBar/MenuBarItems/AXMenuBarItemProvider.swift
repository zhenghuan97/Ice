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
        let notchedRightEdge: CGFloat?
    }

    private struct Scan {
        var items = [AXMenuBarItemSnapshot]()
        var overflowButtons = [CGRect]()
        var hasMenuBar = false
    }

    /// Only this queue accesses the application cache and assigns compatibility IDs.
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

    private let latest = OSAllocatedUnfairLock(initialState: (items: [MenuBarItem](), overflowButtons: [CGRect]()))

    var items: [MenuBarItem] {
        latest.withLock { $0.items }
    }

    var overflowButtonFrames: [CGRect] {
        latest.withLock { $0.overflowButtons }
    }

    @MainActor
    func refresh(force: Bool, controls: [AXMenuBarItemSnapshot]) async -> [MenuBarItem] {
        let candidates = NSWorkspace.shared.runningApplications.compactMap { app -> Application? in
            let bundleIdentifier = app.bundleIdentifier
            guard
                app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                app.activationPolicy != .prohibited || bundleIdentifier.map(Self.systemHosts.contains) == true
            else {
                return nil
            }
            return Application(pid: app.processIdentifier, bundleIdentifier: bundleIdentifier, launchDate: app.launchDate)
        }
        let displays = NSScreen.screens.map { screen in
            Display(bounds: CGDisplayBounds(screen.displayID), notchedRightEdge: screen.auxiliaryTopRightArea?.minX)
        }

        return await withCheckedContinuation { continuation in
            queue.async {
                let snapshot = self.scan(candidates: candidates, controls: controls, displays: displays, force: force)
                self.latest.withLock { $0 = snapshot }
                continuation.resume(returning: snapshot.items)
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
    ) -> (items: [MenuBarItem], overflowButtons: [CGRect]) {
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
        var overflowButtons = [CGRect]()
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
        let spacers = controls.map(\.frame).filter { $0.width >= 100 }
        for index in snapshots.indices {
            let frame = snapshots[index].frame
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let display = displays.first { $0.bounds.contains(center) }
            let overflow = overflowButtons.contains { button in
                display?.bounds.intersects(button) == true &&
                    frame.minY < button.maxY && frame.maxY > button.minY && frame.midX < button.midX
            }
            snapshots[index].isOverflowed = frame.isEmpty || display == nil || overflow ||
                display?.notchedRightEdge.map { frame.midX < $0 } == true ||
                spacers.contains { $0.contains(center) }
        }

        struct Key: Hashable {
            let pid: pid_t
            let identifier: String?
        }
        var occurrences = [Key: Int]()
        var snapshotsByIdentity = [Identity: AXMenuBarItemSnapshot]()
        for snapshot in snapshots + controls {
            let key = Key(pid: snapshot.pid, identifier: snapshot.identifier)
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            snapshotsByIdentity[Identity(pid: key.pid, identifier: key.identifier, occurrence: occurrence)] = snapshot
        }

        // MenuBarAgent can temporarily remove collapsed menu extras from its AX tree.
        let runningPIDs = Set(current.map(\.pid))
        for (identity, var snapshot) in lastSnapshots where snapshotsByIdentity[identity] == nil && runningPIDs.contains(identity.pid) {
            let frame = snapshot.frame
            guard spacers.contains(where: { spacer in
                frame.minY < spacer.maxY && frame.maxY > spacer.minY && frame.midX < spacer.maxX
            }) else {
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
            if lhs.frame.maxX == rhs.frame.maxX {
                return lhs.windowID < rhs.windowID
            }
            return lhs.frame.maxX < rhs.frame.maxX
        }
        return (items, overflowButtons)
    }

    private static func scan(_ application: Application) -> Scan {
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
            case kAXMenuBarItemRole:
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
                    result.overflowButtons.append(frame)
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
