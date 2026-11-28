//
//  IceSlider.swift
//  Ice
//

import CompactSlider
import SwiftUI

struct IceSlider<Value: BinaryFloatingPoint, ValueLabel: View, ValueLabelSelectability: TextSelectability>: View where Value.Stride: BinaryFloatingPoint {
    private let value: Binding<Value>
    private let bounds: ClosedRange<Value>
    private let step: Value
    private let nativeAccessibilityLabel: String?
    private let valueLabel: ValueLabel
    private let valueLabelSelectability: ValueLabelSelectability

    init(
        value: Binding<Value>,
        in bounds: ClosedRange<Value> = 0...1,
        step: Value = 0,
        nativeAccessibilityLabel: String? = nil,
        valueLabelSelectability: ValueLabelSelectability = .disabled,
        @ViewBuilder valueLabel: () -> ValueLabel
    ) {
        self.value = value
        self.bounds = bounds
        self.step = step
        self.nativeAccessibilityLabel = nativeAccessibilityLabel
        self.valueLabel = valueLabel()
        self.valueLabelSelectability = valueLabelSelectability
    }

    init(
        _ valueLabelKey: LocalizedStringKey,
        valueLabelSelectability: ValueLabelSelectability = .disabled,
        value: Binding<Value>,
        in bounds: ClosedRange<Value> = 0...1,
        step: Value = 0
    ) where ValueLabel == Text {
        self.init(
            value: value,
            in: bounds,
            step: step,
            valueLabelSelectability: valueLabelSelectability
        ) {
            Text(valueLabelKey)
        }
    }

    var body: some View {
        if let nativeAccessibilityLabel {
            compactSlider
                .accessibilityHidden(true)
                .overlay {
                    NativeSliderAccessibility(
                        value: Binding(
                            get: { Double(value.wrappedValue) },
                            set: { value.wrappedValue = Value($0) }
                        ),
                        bounds: Double(bounds.lowerBound)...Double(bounds.upperBound),
                        step: Double(step),
                        label: nativeAccessibilityLabel
                    )
                }
        } else {
            compactSlider.accessibilityRepresentation { accessibilitySlider }
        }
    }

    private var compactSlider: some View {
        CompactSlider(
            value: value,
            in: bounds,
            step: step,
            handleVisibility: .hovering(width: 1)
        ) {
            valueLabel
                .monospacedDigit()
                .textSelection(valueLabelSelectability)
        }
        .compactSliderDisabledHapticFeedback(true)
    }

    private var accessibilitySlider: some View {
        Slider(value: value, in: bounds) {
            valueLabel
        } minimumValueLabel: {
            Text(Double(bounds.lowerBound), format: .number)
        } maximumValueLabel: {
            Text(Double(bounds.upperBound), format: .number)
        }
        .accessibilityValue(Text(Double(value.wrappedValue), format: .number))
        .accessibilityAdjustableAction { direction in
            let increment = step > 0 ? step : (bounds.upperBound - bounds.lowerBound) / 100
            switch direction {
            case .increment:
                value.wrappedValue = min(bounds.upperBound, value.wrappedValue + increment)
            case .decrement:
                value.wrappedValue = max(bounds.lowerBound, value.wrappedValue - increment)
            @unknown default:
                break
            }
        }
    }
}

/// Supplies AppKit accessibility for the signed spacing range, while CompactSlider draws and tracks input.
private struct NativeSliderAccessibility: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled

    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double
    let label: String

    func makeNSView(context: Context) -> Slider {
        Slider()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Slider, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateNSView(_ slider: Slider, context: Context) {
        slider.range = bounds
        slider.currentValue = value
        slider.isEnabled = isEnabled
        slider.setAccessibilityLabel(label)
        slider.step = step
        slider.setValue = { value = $0 }
    }

    final class Slider: NSView {
        var range = 0.0...1.0
        var currentValue = 0.0 {
            didSet {
                if currentValue != oldValue {
                    NSAccessibility.post(element: self, notification: .valueChanged)
                }
            }
        }
        var isEnabled = true
        var step: Double = 0
        var setValue: ((Double) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func accessibilityFrame() -> NSRect {
            window?.convertToScreen(convert(bounds, to: nil)) ?? .zero
        }

        override func isAccessibilityElement() -> Bool { true }

        override func accessibilityRole() -> NSAccessibility.Role? { .slider }

        override func isAccessibilityEnabled() -> Bool { isEnabled }

        override func accessibilityMinValue() -> Any? { NSNumber(value: range.lowerBound) }

        override func accessibilityMaxValue() -> Any? { NSNumber(value: range.upperBound) }

        override func accessibilityValue() -> Any? { NSNumber(value: currentValue) }

        override func accessibilityHitTest(_ point: NSPoint) -> Any? {
            accessibilityFrame().contains(point) ? self : nil
        }

        override func setAccessibilityValue(_ accessibilityValue: Any?) {
            guard isEnabled, let number = accessibilityValue as? NSNumber else { return }
            let requested = number.doubleValue
            guard requested.isFinite else { return }
            let snapped = step > 0 ? range.lowerBound + ((requested - range.lowerBound) / step).rounded() * step : requested
            let updated = snapped.clamped(to: range)
            currentValue = updated
            setValue?(updated)
        }

        override func accessibilityPerformIncrement() -> Bool {
            adjust(direction: 1)
        }

        override func accessibilityPerformDecrement() -> Bool {
            adjust(direction: -1)
        }

        private func adjust(direction: Double) -> Bool {
            guard isEnabled else { return false }
            let increment = step > 0 ? step : (range.upperBound - range.lowerBound) / 100
            setAccessibilityValue(NSNumber(value: currentValue + direction * increment))
            return true
        }
    }
}
