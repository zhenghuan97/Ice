//
//  HoverPillButtonStyle.swift
//  Ice
//

import SwiftUI

struct HoverPillButtonStyle: ButtonStyle {
    var onPressChange: (Bool) -> Void = { _ in }

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, onPressChange: onPressChange)
    }

    private struct Pill: View {
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let configuration: ButtonStyleConfiguration
        let onPressChange: (Bool) -> Void

        var body: some View {
            configuration.label
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.09 : 0), in: Capsule())
                .contentShape([.interaction, .focusEffect], Capsule())
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
                .onHover { hovering = $0 }
                .onChange(of: configuration.isPressed) { onPressChange(configuration.isPressed) }
        }
    }
}
