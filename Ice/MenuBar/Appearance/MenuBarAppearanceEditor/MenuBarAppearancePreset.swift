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

    private static let cachedPreviewConfigurations: [Self: MenuBarAppearanceConfigurationV2] = {
        var cache = [Self: MenuBarAppearanceConfigurationV2]()
        for preset in allCases {
            var configuration = MenuBarAppearanceConfigurationV2.defaultConfiguration
            preset.apply(to: &configuration, partialKey: \.staticConfiguration)
            cache[preset] = configuration
        }
        return cache
    }()

    var previewConfiguration: MenuBarAppearanceConfigurationV2 {
        Self.cachedPreviewConfigurations[self] ?? .defaultConfiguration
    }

    func matches(
        _ configuration: MenuBarAppearanceConfigurationV2,
        partialKey: WritableKeyPath<MenuBarAppearanceConfigurationV2, MenuBarAppearancePartialConfiguration>
    ) -> Bool {
        var expected = configuration
        apply(to: &expected, partialKey: partialKey)
        let actualPartial = configuration[keyPath: partialKey]
        let expectedPartial = expected[keyPath: partialKey]
        guard
            configuration.shapeKind == expected.shapeKind,
            actualPartial.tintKind == expectedPartial.tintKind,
            actualPartial.hasShadow == expectedPartial.hasShadow,
            actualPartial.hasBorder == expectedPartial.hasBorder
        else {
            return false
        }

        if actualPartial.hasBorder {
            guard
                abs(actualPartial.borderWidth - expectedPartial.borderWidth) <= 0.01,
                colorsMatch(actualPartial.borderColor, expectedPartial.borderColor)
            else {
                return false
            }
        }

        switch actualPartial.tintKind {
        case .none: break
        case .solid:
            guard colorsMatch(actualPartial.tintColor, expectedPartial.tintColor) else {
                return false
            }
        case .gradient:
            let actualStops = actualPartial.tintGradient.sortedStops
            let expectedStops = expectedPartial.tintGradient.sortedStops
            guard actualStops.count == expectedStops.count, zip(actualStops, expectedStops).allSatisfy({
                abs($0.location - $1.location) <= 0.01 && colorsMatch($0.color, $1.color)
            }) else {
                return false
            }
        }

        switch configuration.shapeKind {
        case .none: return true
        case .full: return configuration.fullShapeInfo == expected.fullShapeInfo && configuration.isInset == expected.isInset
        case .split: return configuration.splitShapeInfo == expected.splitShapeInfo && configuration.isInset == expected.isInset
        }
    }

    private func colorsMatch(_ first: CGColor, _ second: CGColor) -> Bool {
        guard
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let a = first.converted(to: colorSpace, intent: .defaultIntent, options: nil)?.components,
            let b = second.converted(to: colorSpace, intent: .defaultIntent, options: nil)?.components,
            a.count == b.count
        else {
            return first == second
        }
        return zip(a, b).allSatisfy { abs($0 - $1) <= 0.01 }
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
