//
//  MenuBarAppearancePreset.swift
//  Ice
//

import SwiftUI

enum MenuBarAppearancePreset: CaseIterable {
    case standard
    case splitPill
    case minimalBorder
    case frostedTint

    var title: LocalizedStringKey {
        switch self {
        case .standard: "Default"
        case .splitPill: "Split Pill"
        case .minimalBorder: "Minimal Border"
        case .frostedTint: "Frosted Tint"
        }
    }

    var summary: LocalizedStringKey {
        switch self {
        case .standard: "Native style"
        case .splitPill: "Two separate capsules"
        case .minimalBorder: "A thin outline"
        case .frostedTint: "Soft translucent color"
        }
    }

    var previewConfiguration: MenuBarAppearanceConfigurationV2 {
        var configuration = MenuBarAppearanceConfigurationV2.defaultConfiguration
        apply(to: &configuration, partialKey: \.staticConfiguration)
        return configuration
    }

    func matches(
        _ configuration: MenuBarAppearanceConfigurationV2,
        partialKey: WritableKeyPath<MenuBarAppearanceConfigurationV2, MenuBarAppearancePartialConfiguration>
    ) -> Bool {
        var expected = configuration
        apply(to: &expected, partialKey: partialKey)
        return expected == configuration
    }

    func apply(
        to configuration: inout MenuBarAppearanceConfigurationV2,
        partialKey: WritableKeyPath<MenuBarAppearanceConfigurationV2, MenuBarAppearancePartialConfiguration>
    ) {
        var partial = MenuBarAppearancePartialConfiguration.defaultConfiguration
        configuration.fullShapeInfo = .default
        configuration.splitShapeInfo = .default
        configuration.isInset = true
        switch self {
        case .standard:
            configuration.shapeKind = .none
        case .splitPill:
            configuration.shapeKind = .split
            partial.hasShadow = true
        case .minimalBorder:
            configuration.shapeKind = .none
            partial.hasBorder = true
            partial.borderColor = CGColor(gray: 0.5, alpha: 0.65)
        case .frostedTint:
            configuration.shapeKind = .full
            partial.tintKind = .gradient
            partial.tintGradient = CustomGradient(unsortedStops: [
                ColorStop(color: CGColor(srgbRed: 0.62, green: 0.84, blue: 0.94, alpha: 1), location: 0),
                ColorStop(color: CGColor(srgbRed: 0.72, green: 0.65, blue: 0.88, alpha: 1), location: 1),
            ])
        }
        configuration[keyPath: partialKey] = partial
    }
}
