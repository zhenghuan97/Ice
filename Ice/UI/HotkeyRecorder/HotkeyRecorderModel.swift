//
//  HotkeyRecorderModel.swift
//  Ice
//

import Combine
import SwiftUI

@MainActor
final class HotkeyRecorderModel: ObservableObject {
    enum InvalidReason: Equatable {
        case missingModifier
        case shiftOnly
    }

    struct Conflict: Equatable {
        let source: Hotkey
        let target: Hotkey
        let combination: KeyCombination

        static func == (lhs: Conflict, rhs: Conflict) -> Bool {
            lhs.source === rhs.source &&
                lhs.target === rhs.target &&
                lhs.combination == rhs.combination
        }
    }

    enum Feedback: Equatable {
        case invalidCombination(target: Hotkey, reason: InvalidReason)
        case reservedBySystem(target: Hotkey, combination: KeyCombination)
        case conflict(Conflict)

        var target: Hotkey {
            switch self {
            case .invalidCombination(let target, _):
                target
            case .reservedBySystem(let target, _):
                target
            case .conflict(let conflict):
                conflict.target
            }
        }
    }

    @Published private(set) var recording: Hotkey?
    @Published var feedback: Feedback?

    private var bindings = [Hotkey]()
    private var suspended = [Hotkey]()
    private var monitor: LocalEventMonitor?
    private var resignActiveCancellable: AnyCancellable?
    private var timeoutTask: Task<Void, Never>?
    private var feedbackDismissTask: Task<Void, Never>?

    deinit {
        monitor?.stop()
        resignActiveCancellable?.cancel()
        timeoutTask?.cancel()
        feedbackDismissTask?.cancel()
        let hotkeysToRestore = suspended
        if !hotkeysToRestore.isEmpty {
            hotkeysToRestore.forEach { $0.enable() }
        }
    }

    func startRecording(_ hotkey: Hotkey, among bindings: [Hotkey]) {
        stopRecording(clearFeedback: true)
        self.bindings = bindings
        // Registered global hotkeys consume the key-down before the local monitor sees it.
        suspended = bindings.filter(\.isEnabled)
        suspended.forEach { $0.disable() }
        recording = hotkey

        let localMonitor = LocalEventMonitor(mask: .keyDown) { [weak self] event in
            guard
                let self,
                let recording,
                event.window?.isKeyWindow == true
            else {
                return event
            }
            if event.isARepeat {
                return nil
            }
            handleKeyDown(event, for: recording)
            return nil
        }
        monitor = localMonitor
        localMonitor.start()

        resignActiveCancellable = NotificationCenter.default
            .publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in
                self?.stopRecording(clearFeedback: false)
            }

        scheduleTimeout()
    }

    func stopRecording(clearFeedback: Bool = false) {
        if clearFeedback {
            dismissFeedback()
        }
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

    func clearHotkey(_ hotkey: Hotkey) {
        stopRecording(clearFeedback: false)
        if let feedback {
            let involvesHotkey: Bool = switch feedback {
            case .invalidCombination(let target, _), .reservedBySystem(let target, _):
                target === hotkey
            case .conflict(let conflict):
                conflict.target === hotkey || conflict.source === hotkey
            }
            if involvesHotkey {
                dismissFeedback()
            }
        }
        hotkey.keyCombination = nil
    }

    func replace(_ conflict: Conflict) {
        stopRecording(clearFeedback: false)
        if conflict.source.keyCombination == conflict.combination {
            conflict.source.keyCombination = nil
        }
        conflict.target.keyCombination = conflict.combination
        dismissFeedback()
    }

    func dismissFeedback() {
        feedbackDismissTask?.cancel()
        feedbackDismissTask = nil
        feedback = nil
    }

    private func scheduleTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else {
                return
            }
            self?.stopRecording(clearFeedback: true)
        }
    }

    private func setTemporaryFeedback(_ newFeedback: Feedback) {
        feedbackDismissTask?.cancel()
        feedback = newFeedback
        feedbackDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.feedback == newFeedback else {
                return
            }
            self.feedback = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent, for hotkey: Hotkey) {
        let combination = KeyCombination(event: event)
        guard !combination.modifiers.isEmpty else {
            if combination.key == .escape {
                stopRecording(clearFeedback: true)
            } else {
                NSSound.beep()
                setTemporaryFeedback(.invalidCombination(target: hotkey, reason: .missingModifier))
                scheduleTimeout()
            }
            return
        }
        guard combination.modifiers != .shift else {
            NSSound.beep()
            setTemporaryFeedback(.invalidCombination(target: hotkey, reason: .shiftOnly))
            scheduleTimeout()
            return
        }
        if combination.isReservedBySystem {
            NSSound.beep()
            stopRecording(clearFeedback: false)
            feedbackDismissTask?.cancel()
            feedbackDismissTask = nil
            feedback = .reservedBySystem(target: hotkey, combination: combination)
        } else if let source = bindings.first(where: { $0 !== hotkey && $0.keyCombination == combination }) {
            stopRecording(clearFeedback: false)
            feedbackDismissTask?.cancel()
            feedbackDismissTask = nil
            feedback = .conflict(Conflict(source: source, target: hotkey, combination: combination))
        } else {
            stopRecording(clearFeedback: true)
            hotkey.keyCombination = combination
        }
    }
}
