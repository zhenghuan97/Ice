//
//  CustomColorPicker.swift
//  Ice
//

import Combine
import SwiftUI

/// Coordinates exclusive ownership of the shared `NSColorPanel` across color wells
/// and gradient stops without instantiating the panel until a control is clicked.
@MainActor
final class SharedColorPanelCoordinator {
    static let shared = SharedColorPanelCoordinator()

    private var activeOwnerID: UUID?
    private var activeOnColorChange: ((NSColor) -> Void)?
    private var activeOnDeactivate: (() -> Void)?
    private weak var activeHostWindow: NSWindow?
    private let persistentHostWindows = NSHashTable<NSWindow>.weakObjects()
    private var panelCancellables = Set<AnyCancellable>()
    private var isObservingPanel = false
    private var isApplyingExternalColor = false

    private init() { }

    func isOwner(_ ownerID: UUID) -> Bool {
        activeOwnerID == ownerID
    }

    func registerPersistentHostWindow(_ window: NSWindow) {
        persistentHostWindows.add(window)
    }

    func unregisterPersistentHostWindow(_ window: NSWindow) {
        persistentHostWindows.remove(window)
        if activeHostWindow === window, NSColorPanel.sharedColorPanelExists {
            NSColorPanel.shared.hidesOnDeactivate = true
        }
    }

    func claim(
        ownerID: UUID,
        color: NSColor,
        supportsOpacity: Bool,
        mode: NSColorPanel.Mode,
        hostWindow: NSWindow?,
        onColorChange: @escaping (NSColor) -> Void,
        onDeactivate: @escaping () -> Void
    ) {
        if activeOwnerID != ownerID {
            let previousDeactivate = activeOnDeactivate
            activeOwnerID = nil
            activeOnColorChange = nil
            activeOnDeactivate = nil
            activeHostWindow = nil
            previousDeactivate?()
        }

        let panel = NSColorPanel.shared
        let wasVisible = panel.isVisible
        observePanelIfNeeded(panel)

        activeOwnerID = ownerID
        activeOnColorChange = onColorChange
        activeOnDeactivate = onDeactivate
        activeHostWindow = hostWindow

        let keepVisibleWhenInactive = hostWindow.map {
            persistentHostWindows.contains($0) || $0.styleMask.contains(.nonactivatingPanel)
        } ?? false
        panel.hidesOnDeactivate = !keepVisibleWhenInactive

        isApplyingExternalColor = true
        panel.showsAlpha = supportsOpacity
        if !wasVisible {
            panel.mode = mode
        }
        panel.color = color
        isApplyingExternalColor = false

        if let hostWindow {
            panel.level = hostWindow.level + 1
        }
        if panel.frame.origin == .zero {
            panel.center()
        }
        panel.orderFrontRegardless()
    }

    func updateColor(_ color: NSColor, for ownerID: UUID) {
        guard
            activeOwnerID == ownerID,
            NSColorPanel.sharedColorPanelExists
        else {
            return
        }
        let panel = NSColorPanel.shared
        guard !colorsApproximatelyEqual(panel.color, color) else {
            return
        }
        isApplyingExternalColor = true
        panel.color = color
        isApplyingExternalColor = false
    }

    func release(ownerID: UUID, closePanel: Bool) {
        guard activeOwnerID == ownerID else {
            return
        }
        let deactivate = activeOnDeactivate
        activeOwnerID = nil
        activeOnColorChange = nil
        activeOnDeactivate = nil
        activeHostWindow = nil
        deactivate?()

        if NSColorPanel.sharedColorPanelExists {
            let panel = NSColorPanel.shared
            panel.hidesOnDeactivate = true
            if closePanel && panel.isVisible {
                panel.close()
            }
        }
    }

    func closePanel(ownerID: UUID) {
        release(ownerID: ownerID, closePanel: true)
    }

    func closePanel(forWindow window: NSWindow?) {
        guard
            let window,
            activeOwnerID != nil,
            activeHostWindow === window
        else {
            return
        }
        closePanel()
    }

    func closePanel() {
        let deactivate = activeOnDeactivate
        activeOwnerID = nil
        activeOnColorChange = nil
        activeOnDeactivate = nil
        activeHostWindow = nil
        deactivate?()

        if NSColorPanel.sharedColorPanelExists {
            let panel = NSColorPanel.shared
            panel.hidesOnDeactivate = true
            if panel.isVisible {
                panel.close()
            }
        }
    }

    private func observePanelIfNeeded(_ panel: NSColorPanel) {
        guard !isObservingPanel else {
            return
        }
        isObservingPanel = true

        var c = Set<AnyCancellable>()

        NotificationCenter.default
            .publisher(for: NSColorPanel.colorDidChangeNotification, object: panel)
            .sink { [weak self, weak panel] _ in
                guard
                    let self,
                    let panel,
                    !isApplyingExternalColor,
                    activeOwnerID != nil
                else {
                    return
                }
                activeOnColorChange?(panel.color)
            }
            .store(in: &c)

        NotificationCenter.default
            .publisher(for: NSWindow.willCloseNotification, object: panel)
            .sink { [weak self] _ in
                self?.handlePanelClosed()
            }
            .store(in: &c)

        panel.publisher(for: \.isVisible)
            .removeDuplicates()
            .sink { [weak self] isVisible in
                if !isVisible {
                    self?.handlePanelClosed()
                }
            }
            .store(in: &c)

        panel.publisher(for: \.level)
            .sink { [weak self, weak panel] level in
                guard
                    let self,
                    let panel,
                    activeOwnerID != nil,
                    let hostWindow = activeHostWindow,
                    level != hostWindow.level + 1
                else {
                    return
                }
                panel.level = hostWindow.level + 1
            }
            .store(in: &c)

        panelCancellables = c
    }

    private func handlePanelClosed() {
        guard activeOwnerID != nil else {
            return
        }
        let deactivate = activeOnDeactivate
        activeOwnerID = nil
        activeOnColorChange = nil
        activeOnDeactivate = nil
        activeHostWindow = nil
        if NSColorPanel.sharedColorPanelExists {
            NSColorPanel.shared.hidesOnDeactivate = true
        }
        deactivate?()
    }

    private func colorsApproximatelyEqual(_ lhs: NSColor, _ rhs: NSColor) -> Bool {
        guard
            let a = lhs.usingColorSpace(.sRGB),
            let b = rhs.usingColorSpace(.sRGB)
        else {
            return lhs == rhs
        }
        return abs(a.redComponent - b.redComponent) <= 0.001 &&
            abs(a.greenComponent - b.greenComponent) <= 0.001 &&
            abs(a.blueComponent - b.blueComponent) <= 0.001 &&
            abs(a.alphaComponent - b.alphaComponent) <= 0.001
    }
}

struct CustomColorPicker: NSViewRepresentable {
    @MainActor
    final class Coordinator {
        var selection: Binding<CGColor>
        let supportsOpacity: Bool
        let mode: NSColorPanel.Mode
        let ownerID = UUID()
        weak var colorWell: FirstMouseColorWell?

        init(
            selection: Binding<CGColor>,
            supportsOpacity: Bool,
            mode: NSColorPanel.Mode
        ) {
            self.selection = selection
            self.supportsOpacity = supportsOpacity
            self.mode = mode
        }

        func handleClick() {
            guard let colorWell else {
                return
            }
            let coordinator = SharedColorPanelCoordinator.shared
            if coordinator.isOwner(ownerID) && NSColorPanel.sharedColorPanelExists && NSColorPanel.shared.isVisible {
                coordinator.release(ownerID: ownerID, closePanel: true)
                return
            }

            let initialColor = NSColor(cgColor: selection.wrappedValue) ?? colorWell.color
            colorWell.isPanelOwner = true
            coordinator.claim(
                ownerID: ownerID,
                color: initialColor,
                supportsOpacity: supportsOpacity,
                mode: mode,
                hostWindow: colorWell.window,
                onColorChange: { [weak self] newColor in
                    guard let self else {
                        return
                    }
                    let resolvedColor = supportsOpacity ? newColor : newColor.withAlphaComponent(1)
                    let cgColor = resolvedColor.cgColor
                    if self.colorWell?.color != resolvedColor {
                        self.colorWell?.color = resolvedColor
                    }
                    if self.selection.wrappedValue != cgColor {
                        self.selection.wrappedValue = cgColor
                    }
                },
                onDeactivate: { [weak self] in
                    self?.colorWell?.isPanelOwner = false
                }
            )
        }

        func syncSelection(_ cgColor: CGColor) {
            guard let color = NSColor(cgColor: cgColor) else {
                return
            }
            if let colorWell, colorWell.color != color {
                colorWell.color = color
            }
            if SharedColorPanelCoordinator.shared.isOwner(ownerID) {
                SharedColorPanelCoordinator.shared.updateColor(color, for: ownerID)
            }
        }

        func dismantle() {
            colorWell?.isPanelOwner = false
            SharedColorPanelCoordinator.shared.release(ownerID: ownerID, closePanel: true)
        }
    }

    @Binding var selection: CGColor

    let supportsOpacity: Bool
    let mode: NSColorPanel.Mode

    func makeNSView(context: Context) -> FirstMouseColorWell {
        let nsView = FirstMouseColorWell()
        nsView.supportsAlpha = supportsOpacity
        if let color = NSColor(cgColor: selection) {
            nsView.color = color
        }
        context.coordinator.colorWell = nsView
        nsView.onClick = { [weak coordinator = context.coordinator] in
            coordinator?.handleClick()
        }
        return nsView
    }

    func updateNSView(_ nsView: FirstMouseColorWell, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.colorWell = nsView
        if nsView.supportsAlpha != supportsOpacity {
            nsView.supportsAlpha = supportsOpacity
        }
        context.coordinator.syncSelection(selection)
    }

    static func dismantleNSView(_ nsView: FirstMouseColorWell, coordinator: Coordinator) {
        nsView.onClick = nil
        if nsView.isActive {
            nsView.deactivate()
        }
        coordinator.dismantle()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            selection: $selection,
            supportsOpacity: supportsOpacity,
            mode: mode
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: FirstMouseColorWell,
        context: Context
    ) -> CGSize? {
        switch nsView.controlSize {
        case .large:
            CGSize(width: 55, height: 30)
        case .regular:
            CGSize(width: 44, height: 24)
        case .small:
            CGSize(width: 33, height: 18)
        case .mini:
            CGSize(width: 29, height: 16)
        #if compiler(>=6.2)
        case .extraLarge:
            nsView.intrinsicContentSize
        #endif
        @unknown default:
            nsView.intrinsicContentSize
        }
    }
}

final class FirstMouseColorWell: NSColorWell {
    var onClick: (() -> Void)?

    var isPanelOwner = false {
        didSet {
            if oldValue != isPanelOwner {
                needsDisplay = true
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func performClick(_ sender: Any?) {
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isPanelOwner {
            let insetRect = bounds.insetBy(dx: 1, dy: 1)
            let ring = NSBezierPath(roundedRect: insetRect, xRadius: 5, yRadius: 5)
            ring.lineWidth = 2
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        }
    }
}
