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
    @State private var hostWindowBox = WeakWindowBox()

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
        .readWindow(into: hostWindowBox)
        .onDisappear {
            recorder.stopRecording(clearFeedback: true)
            hostWindowBox.window = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            guard
                let window = notification.object as? NSWindow,
                hostWindowBox.window == nil || window === hostWindowBox.window
            else {
                return
            }
            recorder.stopRecording(clearFeedback: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            guard
                let window = notification.object as? NSWindow,
                hostWindowBox.window == nil || window === hostWindowBox.window
            else {
                return
            }
            recorder.stopRecording(clearFeedback: true)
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
