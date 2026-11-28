//
//  MenuBarLayoutSettingsPane.swift
//  Ice
//

import SwiftUI

struct MenuBarLayoutSettingsPane: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var menuBarManager: MenuBarManager
    @ObservedObject var advancedSettingsManager: AdvancedSettingsManager

    @State private var hasScreenRecordingPermission = true
    @State private var permissionRefresh = UUID()

    var body: some View {
        Group {
            if !hasScreenRecordingPermission {
                missingScreenRecordingPermission
            } else if menuBarManager.isMenuBarHiddenBySystemUserDefaults {
                cannotArrange
            } else {
                LayoutContent(
                    manager: appState.itemManager,
                    menuBarManager: menuBarManager,
                    advancedSettingsManager: advancedSettingsManager
                )
            }
        }
        .task(id: permissionRefresh) {
            let granted = await Task.detached(priority: .utility) {
                ScreenCapture.cachedCheckPermissions(reset: true)
            }.value
            if !Task.isCancelled {
                hasScreenRecordingPermission = granted
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissionRefresh = UUID()
        }
    }

    @ViewBuilder
    private var cannotArrange: some View {
        Text("Ice cannot arrange menu bar items in automatically hidden menu bars")
            .font(.title3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    @ViewBuilder
    private var missingScreenRecordingPermission: some View {
        IceGroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label("Menu bar layout requires screen recording permissions", systemImage: "rectangle.dashed.badge.record")
                    .font(.headline)
                Text("Ice uses Screen Recording to display the icons you arrange here.")
                    .foregroundStyle(.secondary)
                Button("Grant Screen Recording Permission") {
                    appState.permissionsManager.screenRecordingPermission.performRequest()
                }
                .buttonStyle(.borderedProminent)
                Button("Go to Advanced Settings") {
                    appState.navigationState.settingsNavigationIdentifier = .advanced
                }
                .buttonStyle(.link)
            }
        }
        .padding()
    }

    private struct LayoutContent: View {
        @Environment(\.colorScheme) private var colorScheme
        @EnvironmentObject var appState: AppState
        @ObservedObject var manager: MenuBarItemManager
        @ObservedObject var menuBarManager: MenuBarManager
        @ObservedObject var advancedSettingsManager: AdvancedSettingsManager

        @State private var isRefreshing = false
        @State private var hasAttemptedRefresh = false

        private var showsDiagnosticCard: Bool {
            manager.itemCache.managedItems.isEmpty && manager.lastCacheError != nil
        }

        var body: some View {
            IceForm(alignment: .leading, spacing: 20) {
                header
                if let error = manager.lastCacheError, showsDiagnosticCard {
                    diagnosticCard(for: error)
                } else {
                    layoutBars
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let feedback = manager.layoutMoveFeedback {
                    moveFeedback(feedback)
                        .task(id: feedback.id) {
                            guard !manager.layoutMoveInProgress else { return }
                            do {
                                try await Task.sleep(for: .seconds(5))
                                withAnimation(.easeOut(duration: 0.15)) {
                                    manager.dismissLayoutMoveFeedback()
                                }
                            } catch {
                                // A newer operation replaced this message.
                            }
                        }
                        .padding([.horizontal, .bottom], 12)
                        .transition(.opacity)
                }
            }
            .onDisappear {
                manager.dismissLayoutMoveFeedback()
            }
        }

        private func moveFeedback(_ feedback: MenuBarItemManager.LayoutMoveFeedback) -> some View {
            HStack(spacing: 8) {
                if manager.layoutMoveInProgress {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: feedback.isError ? "exclamationmark.circle" : "checkmark.circle")
                        .foregroundStyle(feedback.isError ? Color.orange : Color.green)
                }
                Text(verbatim: feedback.message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !manager.layoutMoveInProgress {
                    Button("Dismiss", systemImage: "xmark") {
                        withAnimation(.easeOut(duration: 0.15)) {
                            manager.dismissLayoutMoveFeedback()
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                    .help("Dismiss")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        feedback.isError
                            ? Color.orange.opacity(colorScheme == .dark ? 0.45 : 0.3)
                            : Color.primary.opacity(colorScheme == .dark ? 0.2 : 0.12),
                        lineWidth: feedback.isError ? 1 : 0.5
                    )
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 6, y: 2)
        }

        @ViewBuilder
        private var header: some View {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Drag to arrange your menu bar items")
                        .font(.title2)
                    Text("Drag icons to reorder them or right-click to move them to another section. A lock marks a fixed system item.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(action: refresh) {
                    HStack {
                        if isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(isRefreshing ? "Refreshing…" : "Refresh")
                    }
                }
                .fixedSize()
                .disabled(isRefreshing || manager.layoutMoveInProgress)
            }
        }

        private var layoutBars: some View {
            ForEach(MenuBarSection.Name.allCases, id: \.self) { name in
                if name == .alwaysHidden && !advancedSettingsManager.enableAlwaysHiddenSection {
                    IceGroupBox {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(name.localizedDisplayString).font(.headline)
                                Text("Keep rarely used items hidden when you show the hidden section.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Button("Enable always-hidden section") {
                                advancedSettingsManager.enableAlwaysHiddenSection = true
                            }
                            .fixedSize()
                        }
                    }
                } else if let section = menuBarManager.section(withName: name), section.isEnabled {
                    SectionCard(section: section, manager: manager, menuBarManager: menuBarManager)
                        .environmentObject(appState.imageCache)
                }
            }
        }

        @ViewBuilder
        private func diagnosticCard(for error: MenuBarItemManager.CacheError) -> some View {
            IceGroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Label {
                        Text("Unable to read menu bar items")
                            .font(.headline)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    Text(diagnosticMessage(for: error))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if hasAttemptedRefresh {
                        Text("Still unable to read menu bar items after refreshing.")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    Button(action: refresh) {
                        HStack(spacing: 6) {
                            if isRefreshing {
                                ProgressView().controlSize(.small)
                            }
                            Text("Check Again")
                        }
                    }
                    .disabled(isRefreshing || manager.layoutMoveInProgress)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        private func diagnosticMessage(for error: MenuBarItemManager.CacheError) -> LocalizedStringKey {
            switch error {
            case .noMenuBarItemsDetected:
                "Ice couldn’t read the current menu bar items. This is usually caused by menu bar window changes in this version of macOS."
            case .missingHiddenControlItem:
                "Ice couldn’t find its hidden section control item in the menu bar. This may be caused by menu bar window changes in this version of macOS."
            case .controlItemOrderFailed:
                "Ice couldn’t verify the order of its menu bar control items."
            }
        }

        private func refresh() {
            guard !isRefreshing, !manager.layoutMoveInProgress else {
                return
            }
            isRefreshing = true
            Task {
                defer { isRefreshing = false }
                await manager.cacheItemsIfNeeded(force: true)
                await appState.imageCache.updateCacheWithoutChecks(sections: MenuBarSection.Name.allCases)
                hasAttemptedRefresh = manager.lastCacheError != nil
            }
        }
    }

    private struct SectionCard: View {
        @Environment(\.colorScheme) private var colorScheme
        let section: MenuBarSection
        @ObservedObject var manager: MenuBarItemManager
        @ObservedObject var menuBarManager: MenuBarManager

        private var detail: LocalizedStringKey {
            switch section.name {
            case .visible: "These icons stay at the top of your screen."
            case .hidden: "These icons stay tucked away until you open the hidden section."
            case .alwaysHidden: "For icons you rarely use. Option-click the Ice icon to reveal them when enabled."
            }
        }

        var body: some View {
            let count = manager.itemCache.managedItems(for: section.name).count
            IceGroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(section.name.localizedDisplayString).font(.headline)
                        Text(verbatim: count.formatted())
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.primary.opacity(colorScheme == .dark ? 0.1 : 0.06), in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(.primary.opacity(colorScheme == .dark ? 0.16 : 0.1), lineWidth: 0.5)
                            }
                    }
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LayoutBar(section: section, isEmpty: count == 0)
                        .environmentObject(menuBarManager)
                        .environmentObject(manager)
                }
            }
        }
    }
}
