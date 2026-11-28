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
    private let valueLabel: ValueLabel
    private let valueLabelSelectability: ValueLabelSelectability

    init(
        value: Binding<Value>,
        in bounds: ClosedRange<Value> = 0...1,
        step: Value = 0,
        valueLabelSelectability: ValueLabelSelectability = .disabled,
        @ViewBuilder valueLabel: () -> ValueLabel
    ) {
        self.value = value
        self.bounds = bounds
        self.step = step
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
        .accessibilityRepresentation {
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
}
