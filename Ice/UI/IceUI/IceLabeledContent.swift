//
//  IceLabeledContent.swift
//  Ice
//

import SwiftUI

struct IceLabeledContent<Label: View, Content: View>: View {
    private let label: Label
    private let content: Content

    init(
        @ViewBuilder content: () -> Content,
        @ViewBuilder label: () -> Label
    ) {
        self.label = label()
        self.content = content()
    }

    init(
        _ titleKey: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) where Label == Text {
        self.init {
            content()
        } label: {
            Text(titleKey)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            content
                .layoutPriority(1)
        }
        .frame(minHeight: 24)
    }
}
