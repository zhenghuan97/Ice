//
//  HotkeysSettingsPane.swift
//  Ice
//

import SwiftUI

struct HotkeysSettingsPane: View {
    @ObservedObject var hotkeySettingsManager: HotkeySettingsManager
    @ObservedObject var menuBarManager: MenuBarManager
    @ObservedObject var advancedSettingsManager: AdvancedSettingsManager

    @StateObject private var recorder = HotkeyRecorderModel()

    var body: some View {
        IceForm {
            Text("Click a shortcut field, then press the keys you want to use.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            IceSection("Menu Bar Sections") {
                hotkeyRecorder(forSection: .hidden)
                hotkeyRecorder(forSection: .alwaysHidden)
            }
            IceSection("Menu Bar Items") {
                hotkeyRecorder(forAction: .searchMenuBarItems)
            }
            IceSection("Other") {
                hotkeyRecorder(forAction: .enableIceBar)
                hotkeyRecorder(forAction: .showSectionDividers)
                hotkeyRecorder(forAction: .toggleApplicationMenus)
            }
        }
        .onDisappear { recorder.stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            recorder.stopRecording()
        }
        .alert("Hotkey is reserved by macOS", isPresented: $recorder.isPresentingReservedByMacOSError) {
            Button("OK") { }
        }
        .alert(
            "Replace existing hotkey?",
            isPresented: Binding(
                get: { recorder.conflict != nil },
                set: { if !$0 { recorder.conflict = nil } }
            ),
            presenting: recorder.conflict
        ) { conflict in
            Button("Replace") { recorder.replace(conflict) }
            Button("Cancel", role: .cancel) { }
        } message: { conflict in
            Text("This hotkey is assigned to “\(Text(conflict.source.action.recorderTitle))”. Replacing it will clear that action’s hotkey.")
        }
    }

    @ViewBuilder
    private func hotkeyRecorder(forAction action: HotkeyAction) -> some View {
        if let hotkey = hotkeySettingsManager.hotkey(withAction: action) {
            HotkeyRecorder(model: recorder, hotkey: hotkey, bindings: hotkeySettingsManager.hotkeys)
        }
    }

    @ViewBuilder
    private func hotkeyRecorder(forSection name: MenuBarSection.Name) -> some View {
        let isEnabled = switch name {
        case .alwaysHidden:
            advancedSettingsManager.enableAlwaysHiddenSection && menuBarManager.section(withName: name)?.isEnabled == true
        case .visible, .hidden:
            menuBarManager.section(withName: name)?.isEnabled == true
        }
        if isEnabled {
            if case .hidden = name {
                hotkeyRecorder(forAction: .toggleHiddenSection)
            } else if case .alwaysHidden = name {
                hotkeyRecorder(forAction: .toggleAlwaysHiddenSection)
            }
        }
    }
}

extension HotkeyAction {
    var recorderTitle: LocalizedStringKey {
        switch self {
        case .toggleHiddenSection:
            "Toggle the hidden section"
        case .toggleAlwaysHiddenSection:
            "Toggle the always-hidden section"
        case .searchMenuBarItems:
            "Search menu bar items"
        case .enableIceBar:
            "Enable the Ice Bar"
        case .showSectionDividers:
            "Show section dividers"
        case .toggleApplicationMenus:
            "Toggle application menus"
        }
    }
}
