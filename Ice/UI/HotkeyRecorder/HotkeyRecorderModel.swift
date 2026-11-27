//
//  HotkeyRecorderModel.swift
//  Ice
//

import SwiftUI

@MainActor
final class HotkeyRecorderModel: ObservableObject {
    struct Conflict {
        let source: Hotkey
        let target: Hotkey
        let combination: KeyCombination
    }

    @Published private(set) var recording: Hotkey?
    @Published var conflict: Conflict?
    @Published var isPresentingReservedByMacOSError = false

    private var bindings = [Hotkey]()
    private var suspended = [Hotkey]()

    private lazy var monitor = LocalEventMonitor(mask: .keyDown) { [weak self] event in
        guard let self, let recording else {
            return event
        }
        handleKeyDown(event, for: recording)
        return nil
    }

    func startRecording(_ hotkey: Hotkey, among bindings: [Hotkey]) {
        stopRecording()
        self.bindings = bindings
        // Registered global hotkeys consume the key-down before the local monitor sees it.
        suspended = bindings.filter(\.isEnabled)
        suspended.forEach { $0.disable() }
        recording = hotkey
        monitor.start()
    }

    func stopRecording() {
        guard recording != nil else {
            return
        }
        monitor.stop()
        suspended.forEach { $0.enable() }
        suspended.removeAll()
        bindings.removeAll()
        recording = nil
    }

    func replace(_ conflict: Conflict) {
        if conflict.source.keyCombination == conflict.combination {
            conflict.source.keyCombination = nil
        }
        conflict.target.keyCombination = conflict.combination
        self.conflict = nil
    }

    private func handleKeyDown(_ event: NSEvent, for hotkey: Hotkey) {
        let combination = KeyCombination(event: event)
        guard !combination.modifiers.isEmpty else {
            if combination.key == .escape {
                stopRecording()
            } else {
                NSSound.beep()
            }
            return
        }
        guard combination.modifiers != .shift else {
            NSSound.beep()
            return
        }
        if combination.isReservedBySystem {
            stopRecording()
            isPresentingReservedByMacOSError = true
        } else if let source = bindings.first(where: { $0 !== hotkey && $0.keyCombination == combination }) {
            stopRecording()
            conflict = Conflict(source: source, target: hotkey, combination: combination)
        } else {
            stopRecording()
            hotkey.keyCombination = combination
        }
    }
}
