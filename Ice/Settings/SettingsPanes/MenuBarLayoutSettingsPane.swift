//
//  MenuBarLayoutSettingsPane.swift
//  Ice
//

import SwiftUI

struct MenuBarLayoutSettingsPane: View {
    @EnvironmentObject var appState: AppState

    @State private var isRefreshing = false

    @State private var hasScreenRecordingPermission = ScreenCapture.cachedCheckPermissions()

    var body: some View {
        if !hasScreenRecordingPermission {
            missingScreenRecordingPermission
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    hasScreenRecordingPermission = ScreenCapture.cachedCheckPermissions(reset: true)
                }
        } else if appState.menuBarManager.isMenuBarHiddenBySystemUserDefaults {
            cannotArrange
        } else {
            IceForm(alignment: .leading, spacing: 20) {
                header
                layoutBars
            }
        }
    }

    @ViewBuilder
    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Drag to arrange your menu bar items")
                    .font(.title2)
                Text("Drag items between sections or right-click an item to move it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                isRefreshing = true
                Task {
                    defer { isRefreshing = false }
                    await appState.itemManager.cacheItemsIfNeeded()
                    await appState.imageCache.updateCacheWithoutChecks(sections: MenuBarSection.Name.allCases)
                    try? await Task.sleep(for: .milliseconds(350))
                }
            } label: {
                HStack {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text("Refresh")
                }
            }
            .disabled(isRefreshing)
        }
    }

    private var layoutBars: some View {
        ForEach(MenuBarSection.Name.allCases, id: \.self) { name in
            if name == .alwaysHidden && !appState.settingsManager.advancedSettingsManager.enableAlwaysHiddenSection {
                IceGroupBox {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name.localizedDisplayString).font(.headline)
                            Text("Keep rarely used items hidden when you show the hidden section.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Enable always-hidden section") {
                            appState.settingsManager.advancedSettingsManager.enableAlwaysHiddenSection = true
                        }
                    }
                }
            } else if let section = appState.menuBarManager.section(withName: name), section.isEnabled {
                SectionCard(section: section, manager: appState.itemManager)
                    .environmentObject(appState.imageCache)
            }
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

    private struct SectionCard: View {
        let section: MenuBarSection
        @ObservedObject var manager: MenuBarItemManager

        private var detail: LocalizedStringKey {
            switch section.name {
            case .visible: "These items stay visible in the menu bar."
            case .hidden: "These items appear when you show the hidden section."
            case .alwaysHidden: "These items appear when you show the always-hidden section."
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
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    LayoutBar(section: section, isEmpty: count == 0)
                }
            }
        }
    }
}
