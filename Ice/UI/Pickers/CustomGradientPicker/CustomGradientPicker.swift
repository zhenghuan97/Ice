//
//  CustomGradientPicker.swift
//  Ice
//

import SwiftUI

struct CustomGradientPicker: View {
    private static let handleWidth: CGFloat = 8
    private static let barWidth: CGFloat = 200

    @Binding var gradient: CustomGradient
    @State private var selectedStopIndex: Int?
    @State private var zOrderIndices: [Int]
    @State private var windowBox = WeakWindowBox()
    @State private var globalFrame = CGRect.zero
    @State private var panelOwnerID = UUID()

    let supportsOpacity: Bool
    let allowsEmptySelections: Bool
    let mode: NSColorPanel.Mode

    /// Creates a new gradient picker.
    ///
    /// - Parameters:
    ///   - gradient: A binding to a gradient.
    ///   - supportsOpacity: A Boolean value indicating whether the
    ///     picker should support opacity.
    ///   - allowsEmptySelections: A Boolean value indicating whether
    ///     the picker should allow empty gradient selections.
    ///   - mode: The mode that the color panel should take on when
    ///     picking a color for the gradient.
    init(
        gradient: Binding<CustomGradient>,
        supportsOpacity: Bool,
        allowsEmptySelections: Bool,
        mode: NSColorPanel.Mode
    ) {
        self._gradient = gradient
        self._zOrderIndices = State(initialValue: Array(gradient.wrappedValue.stops.indices))
        self.supportsOpacity = supportsOpacity
        self.allowsEmptySelections = allowsEmptySelections
        self.mode = mode
    }

    private var hasValidSelection: Bool {
        guard let selectedStopIndex else {
            return false
        }
        return gradient.stops.indices.contains(selectedStopIndex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            stopBar
            HStack(spacing: 6) {
                toolButton("Add Color Stop", symbol: "plus") {
                    let locations = [CGFloat.zero] + gradient.sortedStops.map(\.location) + [1]
                    let gaps = zip(locations, locations.dropFirst())
                    if let gap = gaps.max(by: { $0.1 - $0.0 < $1.1 - $1.0 }) {
                        insertStop(at: (gap.0 + gap.1) / 2, select: true)
                    }
                }
                toolButton("Remove Color Stop", symbol: "minus", action: deleteSelectedStop)
                    .disabled(!hasValidSelection)
                toolButton("Distribute Color Stops", symbol: "distribute.horizontal.center", action: distributeStops)
                    .disabled(gradient.stops.count < 2)
            }
            .controlSize(.small)
            Text("Click the bar to add a stop · Double-click a stop to distribute · Press Delete to remove")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: Self.barWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onFrameChange(in: .global) { frame in
            if globalFrame != frame {
                globalFrame = frame
            }
        }
        .localEventMonitor(mask: .leftMouseDown) { event in
            guard
                hasValidSelection,
                let window = event.window,
                windowBox.window === window
            else {
                return event
            }
            let locationInWindow = event.locationInWindow
            guard window.contentLayoutRect.contains(locationInWindow) else {
                return event
            }
            let flippedLocation = CGPoint(x: locationInWindow.x, y: window.frame.height - locationInWindow.y)
            if !globalFrame.contains(flippedLocation) {
                let ownerID = panelOwnerID
                selectedStopIndex = nil
                // Defer release so another color picker clicked in the same event can claim ownership first.
                DispatchQueue.main.async {
                    SharedColorPanelCoordinator.shared.release(ownerID: ownerID, closePanel: true)
                }
            }
            return event
        }
        .localEventMonitor(mask: .keyDown) { event in
            guard
                hasValidSelection,
                SharedColorPanelCoordinator.shared.isOwner(panelOwnerID),
                let window = windowBox.window,
                event.window === window,
                window.isKeyWindow,
                window.attachedSheet == nil,
                !isFirstResponderOutsidePicker(in: window),
                event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
            else {
                return event
            }
            switch KeyCode(rawValue: Int(event.keyCode)) {
            case .delete, .forwardDelete:
                deleteSelectedStop()
                return nil
            case .escape:
                endSelection(closePanel: true)
                return nil
            default:
                return event
            }
        }
        .onDisappear {
            endSelection(closePanel: true)
            windowBox.window = nil
        }
    }

    private func isFirstResponderOutsidePicker(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else {
            return false
        }
        if responder is NSText {
            return true
        }
        if let control = responder as? NSControl {
            let rectInWindow = control.convert(control.bounds, to: nil)
            let flippedRect = CGRect(
                x: rectInWindow.minX,
                y: window.frame.height - rectInWindow.maxY,
                width: rectInWindow.width,
                height: rectInWindow.height
            )
            return !globalFrame.intersects(flippedRect)
        }
        return false
    }

    private func toolButton(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
        }
        .labelStyle(.iconOnly)
        .help(title)
    }

    private func handleStopTap(at index: Int) {
        if
            selectedStopIndex == index,
            SharedColorPanelCoordinator.shared.isOwner(panelOwnerID),
            NSColorPanel.sharedColorPanelExists,
            NSColorPanel.shared.isVisible
        {
            endSelection(closePanel: true)
            return
        }
        selectStop(at: index, openColorPanel: true)
    }

    private func selectStop(at index: Int, openColorPanel: Bool = true) {
        guard gradient.stops.indices.contains(index) else {
            return
        }
        selectedStopIndex = index
        bringToFront(index)
        guard openColorPanel else {
            return
        }
        let color = NSColor(cgColor: gradient.stops[index].color) ?? .black
        SharedColorPanelCoordinator.shared.claim(
            ownerID: panelOwnerID,
            color: color,
            supportsOpacity: supportsOpacity,
            mode: mode,
            hostWindow: windowBox.window,
            onColorChange: { newColor in
                guard
                    let activeIndex = selectedStopIndex,
                    gradient.stops.indices.contains(activeIndex)
                else {
                    return
                }
                let resolvedColor = supportsOpacity ? newColor : newColor.withAlphaComponent(1)
                let cgColor = resolvedColor.cgColor
                if gradient.stops[activeIndex].color != cgColor {
                    gradient.stops[activeIndex].color = cgColor
                }
            },
            onDeactivate: {
                if selectedStopIndex != nil {
                    selectedStopIndex = nil
                }
            }
        )
    }

    private func bringToFront(_ index: Int) {
        zOrderIndices.removeAll { $0 == index }
        zOrderIndices.append(index)
    }

    private func endSelection(closePanel: Bool) {
        selectedStopIndex = nil
        SharedColorPanelCoordinator.shared.release(ownerID: panelOwnerID, closePanel: closePanel)
    }

    private func deleteSelectedStop() {
        guard
            let selectedStopIndex,
            gradient.stops.indices.contains(selectedStopIndex)
        else {
            return
        }
        endSelection(closePanel: true)
        gradient.stops.remove(at: selectedStopIndex)
        zOrderIndices = Array(gradient.stops.indices)
    }

    private func distributeStops() {
        if hasValidSelection {
            endSelection(closePanel: true)
        }
        let stops = gradient.sortedStops
        gradient.stops = stops.enumerated().map { index, stop in
            var stop = stop
            stop.location = stops.count == 1 ? 0.5 : CGFloat(index) / CGFloat(stops.count - 1)
            return stop
        }
        zOrderIndices = Array(gradient.stops.indices)
    }

    private var stopBar: some View {
        gradientView
            .clipShape(borderShape)
            .overlay {
                borderView
            }
            .shadow(radius: 1)
            .frame(width: Self.barWidth, height: 18)
            .overlay {
                GeometryReader { geometry in
                    insertionReader(geometry: geometry)
                    handles(geometry: geometry)
                }
            }
            .foregroundStyle(Color(white: 0.9))
            .frame(height: 24)
            .onChange(of: gradient) { _, newValue in
                gradientChanged(to: newValue)
            }
            .readWindow(into: windowBox, preserveOnNil: true)
    }

    @ViewBuilder
    private var borderShape: some Shape {
        RoundedRectangle(cornerRadius: 4, style: .circular)
    }

    @ViewBuilder
    private var gradientView: some View {
        if gradient.stops.isEmpty {
            Rectangle()
                .fill(.white.gradient.opacity(0.1))
                .blendMode(.softLight)
        } else {
            gradient
        }
    }

    @ViewBuilder
    private var borderView: some View {
        borderShape
            .stroke()
            .overlay {
                centerTickMark
            }
            .foregroundStyle(.secondary.opacity(0.75))
            .blendMode(.softLight)
    }

    @ViewBuilder
    private var centerTickMark: some View {
        Rectangle()
            .frame(width: 1, height: 6)
    }

    @ViewBuilder
    private func insertionReader(geometry: GeometryProxy) -> some View {
        Color.clear
            .contentShape(borderShape)
            .onTapGesture(coordinateSpace: .local) { location in
                let frame = geometry.frame(in: .local)
                guard frame.contains(location) else {
                    return
                }
                let usableWidth = frame.width - Self.handleWidth
                guard usableWidth > 0 else {
                    return
                }
                let stopLocation = (location.x - (Self.handleWidth / 2)) / usableWidth
                insertStop(at: stopLocation, select: true)
            }
    }

    @ViewBuilder
    private func handles(geometry: GeometryProxy) -> some View {
        ForEach(gradient.stops.indices, id: \.self) { index in
            CustomGradientPickerHandle(
                gradient: $gradient,
                isSelected: selectedStopIndex == index,
                zIndex: Double(zOrderIndices.firstIndex(of: index) ?? index),
                index: index,
                width: Self.handleWidth,
                geometry: geometry,
                onSelect: { handleStopTap(at: index) },
                onDragStart: { bringToFront(index) },
                distributeStops: distributeStops
            )
        }
    }

    /// Inserts a new stop with the appropriate color at the given location
    /// in the gradient.
    private func insertStop(at location: CGFloat, select: Bool) {
        var location = location.clamped(to: 0...1)
        if (0.48...0.52).contains(location) {
            location = 0.5
        }
        let newStop: ColorStop = if
            !gradient.stops.isEmpty,
            let color = gradient.color(at: location)
        {
            ColorStop(color: color, location: location)
        } else {
            ColorStop(color: .black, location: location)
        }
        gradient.stops.append(newStop)
        let insertedIndex = gradient.stops.count - 1
        zOrderIndices.append(insertedIndex)
        if select {
            selectStop(at: insertedIndex, openColorPanel: true)
        }
    }

    private func gradientChanged(to gradient: CustomGradient) {
        if let selectedStopIndex, !gradient.stops.indices.contains(selectedStopIndex) {
            endSelection(closePanel: true)
        }
        if zOrderIndices.count != gradient.stops.count {
            zOrderIndices = Array(gradient.stops.indices)
        }
        if allowsEmptySelections {
            return
        }
        if gradient.stops.isEmpty {
            self.gradient = .defaultMenuBarTint
        } else if gradient.stops.count == 1 {
            var gradient = gradient
            if gradient.stops[0].location >= 0.5 {
                gradient.stops[0].location = 1
                let stop = ColorStop(color: .white, location: 0)
                gradient.stops.append(stop)
            } else {
                gradient.stops[0].location = 0
                let stop = ColorStop(color: .black, location: 1)
                gradient.stops.append(stop)
            }
            self.gradient = gradient
        }
    }
}

private struct CustomGradientPickerHandle: View {
    @Binding var gradient: CustomGradient

    let isSelected: Bool
    let zIndex: Double
    let index: Int
    let width: CGFloat
    let geometry: GeometryProxy
    let onSelect: () -> Void
    let onDragStart: () -> Void
    let distributeStops: () -> Void
    let height: CGFloat = 22

    private var stop: ColorStop? {
        get {
            guard gradient.stops.indices.contains(index) else {
                return nil
            }
            return gradient.stops[index]
        }
        nonmutating set {
            guard gradient.stops.indices.contains(index) else {
                return
            }
            if let newValue {
                gradient.stops[index] = newValue
            } else {
                gradient.stops.remove(at: index)
            }
        }
    }

    var body: some View {
        if let stop {
            handleView(cgColor: stop.color)
                .overlay {
                    borderView
                }
                .frame(width: width, height: height)
                .overlay {
                    selectionIndicator
                }
                .scaleEffect(isSelected ? 1.12 : 1)
                .offset(
                    x: (geometry.size.width - width) * stop.location,
                    y: (geometry.size.height - height) / 2
                )
                .shadow(color: .black.opacity(isSelected ? 0.35 : 0.2), radius: isSelected ? 2 : 1)
                .contentShape(Rectangle().inset(by: -3))
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            onDragStart()
                            update(
                                with: value.location.x,
                                shouldSnap: abs(value.velocity.width) <= 75
                            )
                        }
                        .onEnded { value in
                            update(
                                with: value.location.x,
                                shouldSnap: true
                            )
                        }
                )
                .onTapGesture(count: 2, perform: distributeStops)
                .onTapGesture(perform: onSelect)
                .zIndex(isSelected ? zIndex + 100 : zIndex)
        }
    }

    @ViewBuilder
    private func handleView(cgColor: CGColor) -> some View {
        Capsule()
            .inset(by: -1)
            .fill(Color(cgColor: cgColor))
    }

    @ViewBuilder
    private var borderView: some View {
        Capsule()
            .inset(by: -1)
            .stroke(.black.opacity(0.35), lineWidth: 0.75)
    }

    @ViewBuilder
    private var selectionIndicator: some View {
        if isSelected {
            ZStack {
                Capsule()
                    .inset(by: -1.5)
                    .stroke(.white, lineWidth: 2)
                Capsule()
                    .inset(by: -2.5)
                    .stroke(Color.accentColor, lineWidth: 1.5)
            }
        }
    }

    private func update(with location: CGFloat, shouldSnap: Bool) {
        guard var stop else {
            return
        }
        let usableWidth = geometry.size.width - width
        guard usableWidth > 0 else {
            return
        }
        let newLocation = (location - (width / 2)) / usableWidth
        if
            shouldSnap,
            (0.48...0.52).contains(newLocation)
        {
            stop.location = 0.5
        } else {
            stop.location = min(1, max(0, newLocation))
        }
        self.stop = stop
    }
}

#if DEBUG
private struct CustomGradientPickerPreview: View {
    @State private var gradient = CustomGradient(unsortedStops: [
        ColorStop(color: NSColor.systemRed.cgColor, location: 0),
        ColorStop(color: NSColor.systemBlue.cgColor, location: 1 / 3),
        ColorStop(color: NSColor.systemIndigo.cgColor, location: 2 / 3),
        ColorStop(color: NSColor.systemPurple.cgColor, location: 1),
    ])

    var body: some View {
        CustomGradientPicker(
            gradient: $gradient,
            supportsOpacity: false,
            allowsEmptySelections: false,
            mode: .crayon
        )
    }
}

#Preview {
    CustomGradientPickerPreview()
        .padding()
}
#endif
