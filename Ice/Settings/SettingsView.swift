//
//  SettingsView.swift
//  Ice
//

import AXSwift
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var navigationState: AppNavigationState
    @Environment(\.sidebarRowSize) var sidebarRowSize
    @Environment(\.controlActiveState) private var controlActiveState
    @FocusState private var sidebarFocused: Bool

    @State private var hasAccessibility = true
    @State private var hasScreenRecording = true
    @StateObject private var permissionRefreshController = PermissionRefreshController()

    private static let pages: [SettingsNavigationIdentifier] = [.general, .menuBarLayout, .menuBarAppearance, .hotkeys, .advanced, .about]

    private var sidebarWidth: CGFloat {
        switch sidebarRowSize {
        case .small: 190
        case .medium: 210
        case .large: 230
        @unknown default: 210
        }
    }

    private var sidebarItemHeight: CGFloat {
        switch sidebarRowSize {
        case .small: 26
        case .medium: 32
        case .large: 34
        @unknown default: 32
        }
    }

    private var sidebarItemFontSize: CGFloat {
        switch sidebarRowSize {
        case .small: 13
        case .medium: 15
        case .large: 16
        @unknown default: 15
        }
    }

    private var sidebarIconSize: CGFloat {
        switch sidebarRowSize {
        case .small: 16
        case .medium: 18
        case .large: 20
        @unknown default: 18
        }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailView(for: navigationState.settingsNavigationIdentifier)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(nil, value: navigationState.settingsNavigationIdentifier)
        }
        .navigationTitle(navigationState.settingsNavigationIdentifier.localized)
        .task(id: navigationState.settingsNavigationIdentifier) {
            if #available(macOS 26.0, *), navigationState.settingsNavigationIdentifier == .menuBarLayout {
                await appState.imageCache.updateCache()
            }
        }
    }

    @ViewBuilder
    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                navigationSection("Menu Bar", identifiers: [.general, .menuBarLayout, .menuBarAppearance])
                navigationSection("System", identifiers: [.hotkeys, .advanced, .about])
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
        }
        .focusable()
        .focused($sidebarFocused)
        .focusEffectDisabled()
        .onMoveCommand(perform: moveSelection)
        .safeAreaInset(edge: .top, alignment: .leading) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
                Text("Ice")
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                Text(verbatim: "v\(Constants.versionString)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            .padding(.leading, 12)
        }
        .onAppear {
            refreshPermissions(force: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions(force: false)
        }
        .removeSidebarToggle()
        .navigationSplitViewColumnWidth(sidebarWidth)
    }

    private func refreshPermissions(force: Bool) {
        let shouldForce = force || !hasAccessibility || !hasScreenRecording
        permissionRefreshController.refresh(force: shouldForce) { accessibility, screenRecording in
            if hasAccessibility != accessibility {
                hasAccessibility = accessibility
            }
            if hasScreenRecording != screenRecording {
                hasScreenRecording = screenRecording
            }
        }
    }

    private func navigationSection(_ title: LocalizedStringKey, identifiers: [SettingsNavigationIdentifier]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 8)
            ForEach(identifiers, id: \.self) { identifier in
                let selected = navigationState.settingsNavigationIdentifier == identifier
                Button {
                    select(identifier)
                } label: {
                    sidebarItem(for: identifier, selected: selected)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected && controlActiveState != .inactive ? Color.white : .primary)
                .background {
                    if selected {
                        let background: NSColor = controlActiveState == .inactive ?
                            .unemphasizedSelectedContentBackgroundColor : .selectedContentBackgroundColor
                        RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: background))
                    }
                }
                .overlay {
                    // Commit pointer selection on mouse-down, before AppKit enters button tracking.
                    SidebarClickTarget { select(identifier) }
                        .accessibilityHidden(true)
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func select(_ identifier: SettingsNavigationIdentifier) {
        if !sidebarFocused {
            sidebarFocused = true
        }
        if navigationState.settingsNavigationIdentifier != identifier {
            navigationState.settingsNavigationIdentifier = identifier
        }
    }

    private struct SidebarClickTarget: NSViewRepresentable {
        let action: () -> Void

        func makeNSView(context: Context) -> ClickView {
            ClickView()
        }

        func updateNSView(_ nsView: ClickView, context: Context) {
            nsView.action = action
        }

        final class ClickView: NSView {
            var action: (() -> Void)?

            override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
                true
            }

            override func mouseDown(with event: NSEvent) {
                action?()
            }
        }
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        guard let index = Self.pages.firstIndex(of: navigationState.settingsNavigationIdentifier) else {
            return
        }
        let next: Int
        switch direction {
        case .up: next = index - 1
        case .down: next = index + 1
        default: return
        }
        if Self.pages.indices.contains(next) {
            navigationState.settingsNavigationIdentifier = Self.pages[next]
        }
    }

    @ViewBuilder
    private func detailView(for page: SettingsNavigationIdentifier) -> some View {
        switch page {
        case .general:
            GeneralSettingsPane(manager: appState.settingsManager.generalSettingsManager)
        case .menuBarLayout:
            MenuBarLayoutSettingsPane(
                menuBarManager: appState.menuBarManager,
                advancedSettingsManager: appState.settingsManager.advancedSettingsManager
            )
        case .menuBarAppearance:
            MenuBarAppearanceSettingsPane()
        case .hotkeys:
            HotkeysSettingsPane(
                hotkeySettingsManager: appState.settingsManager.hotkeySettingsManager,
                menuBarManager: appState.menuBarManager,
                advancedSettingsManager: appState.settingsManager.advancedSettingsManager
            )
        case .advanced:
            AdvancedSettingsPane(
                manager: appState.settingsManager.advancedSettingsManager,
                generalSettingsManager: appState.settingsManager.generalSettingsManager,
                permissionsManager: appState.permissionsManager
            )
        case .about:
            AboutSettingsPane(updatesManager: appState.updatesManager)
        }
    }

    @ViewBuilder
    private func sidebarItem(for identifier: SettingsNavigationIdentifier, selected: Bool) -> some View {
        let iconColor: Color = if selected && controlActiveState != .inactive {
            .white
        } else if controlActiveState == .inactive {
            .secondary
        } else {
            .accentColor
        }
        HStack(spacing: 8) {
            icon(for: identifier).view
                .foregroundStyle(iconColor)
                .frame(width: sidebarIconSize + 4, height: sidebarIconSize)
            Text(identifier.localized)
                .font(.system(size: sidebarItemFontSize))
                .lineLimit(1)
                .minimumScaleFactor(0.88)
            Spacer(minLength: 0)
            if identifier == .menuBarLayout, let hint = menuBarLayoutPermissionHint {
                statusDot(hint, highlighted: selected && controlActiveState != .inactive)
            } else if identifier == .menuBarAppearance && !hasScreenRecording {
                statusDot("Screen Recording permission is needed to edit the menu bar’s appearance.", highlighted: selected && controlActiveState != .inactive)
            }
        }
        .frame(height: sidebarItemHeight)
    }

    private var menuBarLayoutPermissionHint: LocalizedStringKey? {
        switch (hasAccessibility, hasScreenRecording) {
        case (false, false):
            "Accessibility and Screen Recording permissions are needed to arrange menu bar items."
        case (false, true):
            "Accessibility permission is needed to arrange menu bar items."
        case (true, false):
            "Screen Recording permission is needed to display menu bar items."
        case (true, true):
            nil
        }
    }

    private func statusDot(_ hint: LocalizedStringKey, highlighted: Bool) -> some View {
        Circle()
            .fill(highlighted ? Color.white.opacity(0.92) : Color.orange.opacity(0.92))
            .frame(width: 7, height: 7)
            .padding(3)
            .help(Text(hint))
            .accessibilityLabel(Text(hint))
    }

    private func icon(for identifier: SettingsNavigationIdentifier) -> IconResource {
        switch identifier {
        case .general: .systemSymbol("gearshape")
        case .menuBarLayout: .systemSymbol("rectangle.topthird.inset.filled")
        case .menuBarAppearance: .systemSymbol("swatchpalette")
        case .hotkeys: .systemSymbol("keyboard")
        case .advanced: .systemSymbol("gearshape.2")
        case .about: .assetCatalog(.iceCubeStroke)
        }
    }
}

@MainActor
private final class PermissionRefreshController: ObservableObject {
    private var task: Task<Void, Never>?
    private var lastRefreshDate = Date.distantPast

    deinit {
        task?.cancel()
    }

    func refresh(force: Bool, onUpdate: @escaping (Bool, Bool) -> Void) {
        let now = Date.now
        guard force || now.timeIntervalSince(lastRefreshDate) >= 2 else {
            return
        }
        lastRefreshDate = now
        task?.cancel()
        task = Task {
            let status = await Task.detached(priority: .utility) {
                (checkIsProcessTrusted(), ScreenCapture.cachedCheckPermissions(reset: true))
            }.value
            guard !Task.isCancelled else {
                return
            }
            onUpdate(status.0, status.1)
        }
    }
}
