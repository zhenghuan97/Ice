//
//  HotkeyRecorderModel.swift
//  Ice
//

import Combine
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
    private var monitor: LocalEventMonitor?
    private var resignActiveCancellable: AnyCancellable?
    private var timeoutTask: Task<Void, Never>?

    deinit {
        monitor?.stop()
        resignActiveCancellable?.cancel()
        timeoutTask?.cancel()
        let hotkeysToRestore = suspended
        if !hotkeysToRestore.isEmpty {
            hotkeysToRestore.forEach { $0.enable() }
        }
    }

    func startRecording(_ hotkey: Hotkey, among bindings: [Hotkey]) {
        stopRecording()
        self.bindings = bindings
        // Registered global hotkeys consume the key-down before the local monitor sees it.
        suspended = bindings.filter(\.isEnabled)
        suspended.forEach { $0.disable() }
        recording = hotkey

        let localMonitor = LocalEventMonitor(mask: .keyDown) { [weak self] event in
            guard let self, let recording else {
                return event
            }
            handleKeyDown(event, for: recording)
            return nil
        }
        monitor = localMonitor
        localMonitor.start()

        resignActiveCancellable = NotificationCenter.default
            .publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in
                self?.stopRecording()
            }

        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else {
                return
            }
            self?.stopRecording()
        }
    }

    func stopRecording() {
        guard recording != nil else {
            return
        }
        monitor?.stop()
        monitor = nil
        resignActiveCancellable?.cancel()
        resignActiveCancellable = nil
        timeoutTask?.cancel()
        timeoutTask = nil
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
