//
//  GeneralSettingsPane.swift
//  Ice
//

import LaunchAtLogin
import SwiftUI

struct GeneralSettingsPane: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var manager: GeneralSettingsManager
    @State private var launchAtLoginEnabled = false
    @State private var isImportingCustomIceIcon = false
    @State private var isLoadingCustomIceIcon = false
    @State private var isPresentingError = false
    @State private var presentedError: LocalizedErrorWrapper?
    @State private var isApplyingOffset = false
    @State private var tempItemSpacingOffset: CGFloat = 0 // Temporary state for the slider

    @State private var pendingOffset: CGFloat = 0
    @State private var confirmsSpacing = false
    @State private var promptsRestart = false
    @State private var language = storedLanguage

    private static var storedLanguage: String {
        guard
            let identifier = Bundle.main.bundleIdentifier,
            let languages = UserDefaults.standard.persistentDomain(forName: identifier)?["AppleLanguages"] as? [String]
        else {
            return ""
        }
        return languages.first ?? ""
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLoginEnabled },
            set: { newValue in
                let previousValue = launchAtLoginEnabled
                launchAtLoginEnabled = newValue
                Task.detached(priority: .userInitiated) {
                    LaunchAtLogin.isEnabled = newValue
                    let actualValue = LaunchAtLogin.isEnabled
                    await MainActor.run {
                        if launchAtLoginEnabled != actualValue {
                            launchAtLoginEnabled = actualValue
                        } else if actualValue != newValue {
                            launchAtLoginEnabled = previousValue
                        }
                    }
                }
            }
        )
    }

    private var offsetLabel: Text {
        switch tempItemSpacingOffset {
        case -16: Text("none")
        case 0: Text("default")
        case 16: Text("max")
        default: Text(verbatim: tempItemSpacingOffset.formatted())
        }
    }

    private var hasSpacingSliderValueChanged: Bool {
        tempItemSpacingOffset != manager.itemSpacingOffset
    }

    private var isActualOffsetDifferentFromDefault: Bool {
        manager.itemSpacingOffset != 0
    }

    var body: some View {
        IceForm {
            IceSection("Startup & Icon") {
                launchAtLogin
                iceIconOptions
            }
            IceSection("Floating Ice Bar") {
                iceBarOptions
            }
            IceSection("Trigger Behavior") {
                showOnClick
                showOnHover
                showOnScroll
            }
            IceSection("Auto Rehide") {
                autoRehideOptions
            }
            IceSection("Menu Bar Item Spacing") {
                spacingOptions
            }
            IceSection("Language") {
                IcePicker("App language", selection: $language) {
                    Text("System Default").tag("")
                    Text("Simplified Chinese").tag("zh-Hans")
                    Text("English").tag("en")
                }
                .annotation("Restart Ice to use the selected language.")
                .onChange(of: language) {
                    if language.isEmpty {
                        UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                    } else {
                        UserDefaults.standard.set([language], forKey: "AppleLanguages")
                    }
                    promptsRestart = true
                }
                .alert("Restart Ice to apply the language change.", isPresented: $promptsRestart) {
                    Button("Restart Later", role: .cancel) { }
                    Button("Restart Ice") { restartIce() }
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: manager.showIceIcon)
        .animation(.snappy(duration: 0.2), value: manager.iceIcon.name)
        .animation(.snappy(duration: 0.2), value: manager.useIceBar)
        .animation(.snappy(duration: 0.2), value: manager.autoRehide)
        .animation(.snappy(duration: 0.2), value: manager.rehideStrategy)
        .alert(isPresented: $isPresentingError, error: presentedError) {
            Button("OK") {
                presentedError = nil
                isPresentingError = false
            }
        }
        .task {
            await refreshLaunchAtLoginState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await refreshLaunchAtLoginState()
            }
        }
    }

    @ViewBuilder
    private var launchAtLogin: some View {
        Toggle("Launch at login", isOn: launchAtLoginBinding)
            .annotation("Start Ice when you log in to your Mac.")
    }

    private func refreshLaunchAtLoginState() async {
        let isEnabled = await Task.detached(priority: .utility) {
            LaunchAtLogin.isEnabled
        }.value
        guard !Task.isCancelled else {
            return
        }
        if launchAtLoginEnabled != isEnabled {
            launchAtLoginEnabled = isEnabled
        }
    }

    @ViewBuilder
    private var iceIconOptions: some View {
        Toggle("Show Ice icon", isOn: manager.bindings.showIceIcon)
            .annotation {
                if !manager.showIceIcon {
                    Text("You can still access Ice's settings by right-clicking an empty area in the menu bar")
                }
            }
        if manager.showIceIcon {
            IceIconPickerView(manager: manager) {
                isImportingCustomIceIcon = true
            }
            .disabled(isLoadingCustomIceIcon)
            .annotation("Click the preview to choose an icon pair for the collapsed and expanded states.")
            .fileImporter(
                isPresented: $isImportingCustomIceIcon,
                allowedContentTypes: [.image]
            ) { result in
                switch result {
                case .success(let url):
                    isLoadingCustomIceIcon = true
                    Task {
                        defer { isLoadingCustomIceIcon = false }
                        do {
                            let data = try await Task.detached(priority: .userInitiated) {
                                let accessed = url.startAccessingSecurityScopedResource()
                                defer {
                                    if accessed {
                                        url.stopAccessingSecurityScopedResource()
                                    }
                                }
                                return try Data(contentsOf: url)
                            }.value
                            manager.iceIcon = ControlItemImageSet(name: .custom, image: .data(data))
                        } catch {
                            presentedError = LocalizedErrorWrapper(error)
                            isPresentingError = true
                        }
                    }
                case .failure(let error):
                    presentedError = LocalizedErrorWrapper(error)
                    isPresentingError = true
                }
            }

            if case .custom = manager.iceIcon.name {
                Toggle("Apply system theme to icon", isOn: manager.bindings.customIceIconIsTemplate)
                    .annotation("Display the icon as a monochrome image matching the system appearance")
            }
        }
    }

    @ViewBuilder
    private var iceBarOptions: some View {
        useIceBar
        if manager.useIceBar {
            iceBarLocationPicker
        }
    }

    @ViewBuilder
    private var useIceBar: some View {
        Toggle("Use Ice Bar", isOn: manager.bindings.useIceBar)
            .annotation("Open hidden icons in a floating row below the menu bar.")
        if !manager.useIceBar, NSScreen.screens.contains(where: \.hasNotch) {
            Label("On a notched Mac, Ice Bar keeps crowded icons away from the app menus.", systemImage: "info.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var iceBarLocationPicker: some View {
        IcePicker("Location", selection: manager.bindings.iceBarLocation) {
            ForEach(IceBarLocation.allCases) { location in
                Text(location.localized).tag(location)
            }
        }
        .annotation {
            switch manager.iceBarLocation {
            case .dynamic:
                Text("The Ice Bar's location changes based on context")
            case .mousePointer:
                Text("The Ice Bar is centered below the mouse pointer")
            case .iceIcon:
                Text("The Ice Bar is centered below the Ice icon")
            case .leftAligned:
                Text("The Ice Bar stays at the left edge of the display")
            case .rightAligned:
                Text("The Ice Bar stays at the right edge of the display")
            }
        }
    }

    @ViewBuilder
    private var showOnClick: some View {
        Toggle("Show on click", isOn: manager.bindings.showOnClick)
            .annotation("Click inside an empty area of the menu bar to show hidden menu bar items")
    }

    @ViewBuilder
    private var showOnHover: some View {
        Toggle("Show on hover", isOn: manager.bindings.showOnHover)
            .annotation("Hover over an empty area of the menu bar to show hidden menu bar items")
    }

    @ViewBuilder
    private var showOnScroll: some View {
        Toggle("Show on scroll", isOn: manager.bindings.showOnScroll)
            .annotation("Scroll or swipe in the menu bar to toggle hidden menu bar items")
    }

    @ViewBuilder
    private var spacingOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Menu bar item spacing")
                    .fixedSize(horizontal: false, vertical: true)
                BetaBadge()
                    .fixedSize()

                Spacer(minLength: 8)

                if isApplyingOffset {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .frame(width: 24, height: 24)
                } else {
                    Button {
                        pendingOffset = 0
                        confirmsSpacing = true
                    } label: {
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("Reset to the default spacing")
                    .accessibilityLabel("Reset to the default spacing")
                    .disabled(isApplyingOffset || !isActualOffsetDifferentFromDefault)
                }

                Button("Apply") {
                    pendingOffset = tempItemSpacingOffset
                    confirmsSpacing = true
                }
                .fixedSize()
                .help("Apply the current spacing")
                .disabled(isApplyingOffset || !hasSpacingSliderValueChanged)
            }
            .frame(minHeight: 24)

            IceSlider(
                value: $tempItemSpacingOffset,
                in: -16...16,
                step: 2,
                nativeAccessibilityLabel: String(localized: "Menu bar item spacing")
            ) {
                offsetLabel
            }
            .frame(height: 24)
            .disabled(isApplyingOffset)
        }
        .annotation(
            "Reduce spacing to fit more icons. Applying a change restarts apps with menu bar icons.",
            spacing: 2
        )
        .annotation(spacing: 10, font: .callout.bold()) {
            IceGroupBox {
                Label {
                    Text("Note: You may need to log out and back in for this setting to apply properly.")
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                }
                .frame(maxWidth: .infinity)
            }
        }
        .alert("Apply menu bar item spacing?", isPresented: $confirmsSpacing) {
            Button("Cancel", role: .cancel) { }
            Button("Apply") { applyOffset() }
        } message: {
            Text("Ice will restart apps with menu bar items. Some apps may need to be reopened manually.")
        }
        .onAppear {
            tempItemSpacingOffset = manager.itemSpacingOffset
        }
    }

    @ViewBuilder
    private var rehideStrategyPicker: some View {
        IcePicker("Strategy", selection: manager.bindings.rehideStrategy) {
            ForEach(RehideStrategy.allCases) { strategy in
                Text(strategy.localized).tag(strategy)
            }
        }
        .annotation {
            switch manager.rehideStrategy {
            case .smart:
                Text("Close the hidden section when you click outside the menu bar or switch spaces.")
            case .timed:
                Text("Menu bar items are rehidden after a fixed amount of time")
            case .focusedApp:
                Text("Menu bar items are rehidden when the focused app changes")
            }
        }
    }

    @ViewBuilder
    private var autoRehideOptions: some View {
        Toggle("Automatically rehide", isOn: manager.bindings.autoRehide)
            .annotation("Put hidden icons away again after you finish using them.")
        if manager.autoRehide {
            rehideStrategyPicker
            if case .timed = manager.rehideStrategy {
                IceSlider(
                    value: manager.bindings.rehideInterval,
                    in: 0...30,
                    step: 1
                ) {
                    Text(verbatim: Duration.seconds(manager.rehideInterval).formatted(.units(allowed: [.seconds], width: .wide)))
                }
            }
        }
    }

    /// Apply menu bar spacing offset.
    private func applyOffset() {
        isApplyingOffset = true
        let targetOffset = pendingOffset
        tempItemSpacingOffset = targetOffset
        appState.spacingManager.offset = Int(targetOffset)
        Task {
            defer { isApplyingOffset = false }
            do {
                try await appState.spacingManager.applyOffset()
                manager.itemSpacingOffset = targetOffset
            } catch {
                tempItemSpacingOffset = manager.itemSpacingOffset
                appState.spacingManager.offset = Int(manager.itemSpacingOffset)
                presentedError = LocalizedErrorWrapper(error)
                isPresentingError = true
            }
        }
    }

    private func restartIce() {
        Task {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            do {
                _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
                NSApp.terminate(nil)
            } catch {
                presentedError = LocalizedErrorWrapper(error)
                isPresentingError = true
            }
        }
    }
}
