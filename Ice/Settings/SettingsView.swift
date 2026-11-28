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

    @State private var hasAccessibility = true
    @State private var hasScreenRecording = true
    @State private var permissionCheck: Task<Void, Never>?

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

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            ZStack {
                ForEach(Self.pages, id: \.self) { page in
                    let selected = page == navigationState.settingsNavigationIdentifier
                    detailView(for: page)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(selected ? 1 : 0)
                        .allowsHitTesting(selected)
                        .accessibilityHidden(!selected)
                        .zIndex(selected ? 1 : 0)
                }
            }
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
        List(selection: $navigationState.settingsNavigationIdentifier) {
            navigationSection("Menu Bar", identifiers: [.general, .menuBarLayout, .menuBarAppearance])
            navigationSection("System", identifiers: [.hotkeys, .advanced, .about])
        }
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
        .onAppear(perform: refreshPermissions)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
        .removeSidebarToggle()
        .navigationSplitViewColumnWidth(sidebarWidth)
    }

    private func refreshPermissions() {
        permissionCheck?.cancel()
        permissionCheck = Task {
            let status = await Task.detached(priority: .utility) {
                (checkIsProcessTrusted(), ScreenCapture.cachedCheckPermissions(reset: true))
            }.value
            guard !Task.isCancelled else {
                return
            }
            (hasAccessibility, hasScreenRecording) = status
        }
    }

    private func navigationSection(_ title: LocalizedStringKey, identifiers: [SettingsNavigationIdentifier]) -> some View {
        Section {
            ForEach(identifiers, id: \.self) { identifier in
                sidebarItem(for: identifier)
                    .tag(identifier)
            }
        } header: {
            Text(title)
        }
        .collapsible(false)
    }

    @ViewBuilder
    private func detailView(for page: SettingsNavigationIdentifier) -> some View {
        switch page {
        case .general:
            GeneralSettingsPane()
        case .menuBarLayout:
            MenuBarLayoutSettingsPane()
        case .menuBarAppearance:
            MenuBarAppearanceSettingsPane()
        case .hotkeys:
            HotkeysSettingsPane()
        case .advanced:
            AdvancedSettingsPane()
        case .about:
            AboutSettingsPane()
        }
    }

    @ViewBuilder
    private func sidebarItem(for identifier: SettingsNavigationIdentifier) -> some View {
        Label {
            HStack {
                Text(identifier.localized)
                    .font(.system(size: sidebarItemFontSize))
                    .padding(.leading, 2)
                Spacer(minLength: 0)
                if identifier == .menuBarLayout, let hint = menuBarLayoutPermissionHint {
                    statusDot(hint)
                } else if identifier == .menuBarAppearance && !hasScreenRecording {
                    statusDot("Screen Recording permission is needed to edit the menu bar’s appearance.")
                }
            }
        } icon: {
            icon(for: identifier).view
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

    private func statusDot(_ hint: LocalizedStringKey) -> some View {
        Circle()
            .fill(.orange.opacity(0.8))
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
