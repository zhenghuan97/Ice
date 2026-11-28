//
//  BetaBadge.swift
//  Ice
//

import SwiftUI

/// A view that displays a badge indicating a beta feature.
struct BetaBadge: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text("BETA")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(.secondary)
            .background(.primary.opacity(colorScheme == .dark ? 0.1 : 0.06), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(.primary.opacity(colorScheme == .dark ? 0.16 : 0.1), lineWidth: 0.5)
            }
    }
}
