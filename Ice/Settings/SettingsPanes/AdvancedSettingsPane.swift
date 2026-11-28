//
//  AdvancedSettingsPane.swift
//  Ice
//

import SwiftUI

struct AdvancedSettingsPane: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var manager: AdvancedSettingsManager
    @ObservedObject var generalSettingsManager: GeneralSettingsManager
    @ObservedObject var permissionsManager: PermissionsManager

    private func formattedToSeconds(_ interval: TimeInterval) -> String {
        Duration.seconds(interval).formatted(.units(allowed: [.seconds], width: .wide, fractionalPart: .show(length: interval == interval.rounded() ? 0 : 1)))
    }

    var body: some View {
        IceForm {
            IceSection("Extra Section") {
                enableAlwaysHiddenSection
                canToggleAlwaysHiddenSection
            }
            IceSection("Display and Interaction") {
                hideApplicationMenus
                showSectionDividers
                showAllSectionsOnUserDrag
                showContextMenuOnRightClick
                showOnHoverDelaySlider
                tempShowIntervalSlider
            }
            IceSection("System Permissions") {
                allPermissions
            }
        }
    }

    @ViewBuilder
    private var hideApplicationMenus: some View {
        Toggle("Hide application menus when showing menu bar items", isOn: manager.bindings.hideApplicationMenus)
            .annotation("Make more room in the menu bar by hiding the left application menus if needed")
    }

    @ViewBuilder
    private var showSectionDividers: some View {
        Toggle("Show section dividers", isOn: manager.bindings.showSectionDividers)
            .annotation {
                if let nsImage = ControlItemImage.builtin(.chevronLarge).nsImage(for: appState) {
                    Text("Insert divider items (\(Image(nsImage: nsImage))) between sections")
                } else {
                    Text("Insert divider items between sections")
                }
            }
    }

    @ViewBuilder
    private var enableAlwaysHiddenSection: some View {
        Toggle("Enable always-hidden section", isOn: manager.bindings.enableAlwaysHiddenSection)
            .annotation("Add a separate section for icons you rarely use.")
    }

    @ViewBuilder
    private var canToggleAlwaysHiddenSection: some View {
        if manager.enableAlwaysHiddenSection {
            Toggle("Always-hidden section can be shown", isOn: manager.bindings.canToggleAlwaysHiddenSection)
                .annotation {
                    if generalSettingsManager.showOnClick {
                        Text("Option + click one of Ice's menu bar items, or inside an empty area of the menu bar to show the section")
                    } else {
                        Text("Option + click one of Ice's menu bar items to show the section")
                    }
                }
        }
    }

    @ViewBuilder
    private var showOnHoverDelaySlider: some View {
        IceLabeledContent {
            IceSlider(
                value: manager.bindings.showOnHoverDelay,
                in: 0...1,
                step: 0.1
            ) {
                Text(verbatim: formattedToSeconds(manager.showOnHoverDelay))
            }
            .frame(width: 190, height: 24)
        } label: {
            Text("Show on hover delay")
        }
        .annotation("The amount of time to wait before showing on hover")
    }

    @ViewBuilder
    private var tempShowIntervalSlider: some View {
        IceLabeledContent {
            IceSlider(
                value: manager.bindings.tempShowInterval,
                in: 0...30,
                step: 1
            ) {
                Text(verbatim: formattedToSeconds(manager.tempShowInterval))
            }
            .frame(width: 190, height: 24)
        } label: {
            Text("Temporarily shown item delay")
        }
        .annotation("The amount of time to wait before hiding temporarily shown menu bar items")
    }

    @ViewBuilder
    private var showAllSectionsOnUserDrag: some View {
        Toggle("Show all sections when Command + dragging menu bar items", isOn: manager.bindings.showAllSectionsOnUserDrag)
            .annotation("Reveal the sections while you reorder icons directly in the menu bar.")
    }

    @ViewBuilder
    private var showContextMenuOnRightClick: some View {
        Toggle("Show context menu on right click", isOn: manager.bindings.showContextMenuOnRightClick)
            .annotation("Right-click an empty part of the menu bar to open Ice’s menu.")
    }

    @ViewBuilder
    private var allPermissions: some View {
        ForEach(permissionsManager.allPermissions) { permission in
            PermissionStatusRow(permission: permission)
        }
    }
}

private struct PermissionStatusRow: View {
    @ObservedObject var permission: Permission

    var body: some View {
        IceLabeledContent {
            if permission.hasPermission {
                Label {
                    Text("Permission Granted")
                } icon: {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.green)
                }
            } else {
                Button("Grant Permission") {
                    permission.performRequest()
                }
            }
        } label: {
            Text(permission.title)
        }
        .frame(height: 22)
    }
}

#Preview {
    let appState = AppState()
    return AdvancedSettingsPane(
        manager: appState.settingsManager.advancedSettingsManager,
        generalSettingsManager: appState.settingsManager.generalSettingsManager,
        permissionsManager: appState.permissionsManager
    )
    .fixedSize()
    .environmentObject(appState)
}
