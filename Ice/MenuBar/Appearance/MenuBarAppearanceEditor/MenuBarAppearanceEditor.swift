//
//  MenuBarAppearanceEditor.swift
//  Ice
//

import SwiftUI

struct MenuBarAppearanceEditor: View {
    enum Location {
        case settings
        case popover(closePopover: () -> Void)
    }

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var appearanceManager: MenuBarAppearanceManager
    @EnvironmentObject var menuBarManager: MenuBarManager

    @State private var confirmsReset = false

    @State private var appearance = SystemAppearance.current
    @State private var darkWallpaper = SystemAppearance.current == .dark
    @State private var previewsSystemBar = false

    private var partialKey: WritableKeyPath<MenuBarAppearanceConfigurationV2, MenuBarAppearancePartialConfiguration> {
        guard appearanceManager.configuration.isDynamic else {
            return \.staticConfiguration
        }
        return appearance == .light ? \.lightModeConfiguration : \.darkModeConfiguration
    }

    private var partial: Binding<MenuBarAppearancePartialConfiguration> {
        appearanceManager.bindings.configuration[dynamicMember: partialKey]
    }

    let location: Location

    private var mainFormPadding: EdgeInsets {
        with(EdgeInsets(all: 20)) { insets in
            switch location {
            case .settings: break
            case .popover: insets.top = 0
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            stackHeader
            stackBody
        }
    }

    @ViewBuilder
    private var stackHeader: some View {
        if case .popover(let closePopover) = location {
            ZStack {
                Text("Menu Bar Appearance")
                    .font(.title2)
                    .frame(maxWidth: .infinity, alignment: .center)
                Button("Done", action: closePopover)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private var stackBody: some View {
        if menuBarManager.isMenuBarHiddenBySystemUserDefaults {
            cannotEdit
        } else {
            mainForm
        }
    }

    @ViewBuilder
    private var mainForm: some View {
        IceForm(padding: mainFormPadding) {
            MenuBarAppearancePreviewCanvas(
                configuration: appearanceManager.configuration,
                partial: partial.wrappedValue,
                inset: appearanceManager.menuBarInsetAmount,
                darkWallpaper: $darkWallpaper
            )
            IceSection {
                isDynamicToggle
                if appearanceManager.configuration.isDynamic {
                    Picker("Appearance", selection: $appearance) {
                        Text(SystemAppearance.light.titleKey).tag(SystemAppearance.light)
                        Text(SystemAppearance.dark.titleKey).tag(SystemAppearance.dark)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    Toggle("Preview on System Menu Bar", isOn: $previewsSystemBar)
                        .toggleStyle(.button)
                }
            }
            IceSection("Presets") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    presetButtons
                }
            }
            UnlabeledPartialEditor(configuration: partial)
                .id(partialKey)
            IceSection("Menu Bar Shape") {
                shapePicker
                isInset
            }
            if case .settings = location {
                IceGroupBox {
                    AnnotationView(
                        alignment: .center,
                        font: .callout.bold()
                    ) {
                        Label {
                            Text("Tip: you can also edit these settings by right-clicking in an empty area of the menu bar")
                        } icon: {
                            Image(systemName: "lightbulb")
                        }
                    }
                }
            }
            if
                !menuBarManager.isMenuBarHiddenBySystemUserDefaults,
                appearanceManager.configuration != .defaultConfiguration
            {
                Button("Reset") {
                    confirmsReset = true
                }
                .alert("Reset menu bar appearance?", isPresented: $confirmsReset) {
                    Button("Cancel", role: .cancel) { }
                    Button("Reset", role: .destructive) {
                        appearanceManager.configuration = .defaultConfiguration
                    }
                } message: {
                    Text("This resets both light and dark appearance settings.")
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .onChange(of: partialKey) {
            darkWallpaper = appearance == .dark
            if !appearanceManager.configuration.isDynamic {
                previewsSystemBar = false
            }
        }
        .onChange(of: previewsSystemBar) {
            appearanceManager.previewConfiguration = previewsSystemBar ? partial.wrappedValue : nil
        }
        .onChange(of: partial.wrappedValue) {
            if previewsSystemBar {
                appearanceManager.previewConfiguration = partial.wrappedValue
            }
        }
        .onDisappear {
            if previewsSystemBar {
                previewsSystemBar = false
                appearanceManager.previewConfiguration = nil
            }
            if NSColorPanel.sharedColorPanelExists && NSColorPanel.shared.isVisible {
                NSColorPanel.shared.close()
            }
            appearanceManager.flushConfiguration()
        }
    }

    private var presetButtons: some View {
        ForEach(MenuBarAppearancePreset.allCases, id: \.self) { preset in
            let selected = preset.matches(appearanceManager.configuration, partialKey: partialKey)
            let sample = preset.previewConfiguration
            Button {
                var configuration = appearanceManager.configuration
                preset.apply(to: &configuration, partialKey: partialKey)
                appearanceManager.configuration = configuration
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    MenuBarAppearancePreviewCanvas(
                        configuration: sample,
                        partial: sample.staticConfiguration,
                        inset: 0,
                        darkWallpaper: .constant(darkWallpaper),
                        isThumbnail: true
                    )
                    Text(preset.title)
                        .font(.subheadline.weight(.semibold))
                    Text(preset.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(7)
                .background(Color.accentColor.opacity(selected ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.22), lineWidth: selected ? 2 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 15, height: 15)
                            .background(Color.accentColor, in: Circle())
                            .padding(4)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    @ViewBuilder
    private var isDynamicToggle: some View {
        Toggle("Use dynamic appearance", isOn: appearanceManager.bindings.configuration.isDynamic)
            .annotation("Apply different settings based on the current system appearance")
    }

    @ViewBuilder
    private var cannotEdit: some View {
        Text("Ice cannot edit the appearance of automatically hidden menu bars")
            .font(.title3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    @ViewBuilder
    private var shapePicker: some View {
        MenuBarShapePicker()
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var isInset: some View {
        if appearanceManager.configuration.shapeKind != .none {
            Toggle(
                "Use inset shape on screens with notch",
                isOn: appearanceManager.bindings.configuration.isInset
            )
        }
    }
}

private struct UnlabeledPartialEditor: View {
    @Binding var configuration: MenuBarAppearancePartialConfiguration

    var body: some View {
        IceSection {
            tintPicker
            shadowToggle
            borderToggle
            borderColor
            borderWidth
        }
    }

    @ViewBuilder
    private var tintPicker: some View {
        IceLabeledContent("Tint") {
            HStack {
                Picker("Tint", selection: $configuration.tintKind) {
                    ForEach(MenuBarTintKind.allCases) { tintKind in
                        Text(tintKind.localized).tag(tintKind)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .labelsHidden()

                switch configuration.tintKind {
                case .none:
                    EmptyView()
                case .solid:
                    CustomColorPicker(
                        selection: $configuration.tintColor,
                        supportsOpacity: false,
                        mode: .crayon
                    )
                case .gradient:
                    CustomGradientPicker(
                        gradient: $configuration.tintGradient,
                        supportsOpacity: false,
                        allowsEmptySelections: false,
                        mode: .crayon
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .annotation("Lay a solid color or gradient over the menu bar.")
    }

    @ViewBuilder
    private var shadowToggle: some View {
        Toggle("Shadow", isOn: $configuration.hasShadow)
            .annotation("Add a soft shadow along the bottom edge.")
    }

    @ViewBuilder
    private var borderToggle: some View {
        Toggle("Border", isOn: $configuration.hasBorder)
            .annotation("Trace the menu bar with a thin line.")
    }

    @ViewBuilder
    private var borderColor: some View {
        if configuration.hasBorder {
            IceLabeledContent("Border Color") {
                CustomColorPicker(
                    selection: $configuration.borderColor,
                    supportsOpacity: true,
                    mode: .crayon
                )
            }
        }
    }

    @ViewBuilder
    private var borderWidth: some View {
        if configuration.hasBorder {
            IcePicker(
                "Border Width",
                selection: $configuration.borderWidth
            ) {
                Text(verbatim: "1").tag(1.0)
                Text(verbatim: "2").tag(2.0)
                Text(verbatim: "3").tag(3.0)
            }
        }
    }
}
