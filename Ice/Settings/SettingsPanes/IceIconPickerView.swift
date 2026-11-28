//
//  IceIconPickerView.swift
//  Ice
//

import SwiftUI

struct IceIconPickerView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var appState: AppState
    @ObservedObject var manager: GeneralSettingsManager
    var chooseImage: () -> Void

    @State private var isPresented = false
    @State private var hovered: ControlItemImageSet.Name?
    @FocusState private var focused: ControlItemImageSet.Name?

    private var choices: [ControlItemImageSet] {
        ControlItemImageSet.userSelectableIceIcons + [manager.lastCustomIceIcon].compactMap { $0 }
    }

    var body: some View {
        IceLabeledContent("Ice icon") {
            Button {
                isPresented.toggle()
            } label: {
                HStack {
                    preview(manager.iceIcon)
                    Text(manager.iceIcon.name.localizedName)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
            }
            .popover(isPresented: $isPresented) {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) {
                        ForEach(choices) { choice in
                            card(choice)
                        }
                    }
                    Divider()
                    Button("Choose image…") {
                        isPresented = false
                        chooseImage()
                    }
                }
                .padding(14)
                .frame(width: 340)
                .onAppear { focused = manager.iceIcon.name }
                .onDisappear { hovered = nil }
            }
        }
    }

    private func card(_ choice: ControlItemImageSet) -> some View {
        let selected = manager.iceIcon == choice
        let active = hovered == choice.name || focused == choice.name
        let shape = RoundedRectangle(cornerRadius: 7)
        return Button {
            manager.iceIcon = choice
            isPresented = false
        } label: {
            VStack(spacing: 6) {
                preview(choice)
                Text(choice.name.localizedName)
                    .font(.callout)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(
                shape.fill(
                    selected
                        ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.15)
                        : (active ? Color.accentColor.opacity(colorScheme == .dark ? 0.12 : 0.08) : Color.clear)
                )
            )
            .overlay {
                shape.strokeBorder(
                    selected || active ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.14),
                    lineWidth: selected ? 2 : 1
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focused($focused, equals: choice.name)
        .onHover { inside in
            if inside {
                hovered = choice.name
            } else if hovered == choice.name {
                hovered = nil
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func preview(_ choice: ControlItemImageSet) -> some View {
        HStack(spacing: 5) {
            icon(choice.hidden)
            Image(systemName: "arrow.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
            icon(choice.visible)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func icon(_ image: ControlItemImage) -> some View {
        if let nsImage = image.nsImage(for: appState) {
            Image(nsImage: nsImage)
                .renderingMode(nsImage.isTemplate ? .template : .original)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 16)
        }
    }
}
