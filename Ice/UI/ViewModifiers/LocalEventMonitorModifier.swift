//
//  LocalEventMonitorModifier.swift
//  Ice
//

import SwiftUI

private final class LocalEventMonitorModifierState: ObservableObject {
    private var monitor: LocalEventMonitor?
    private var action: (NSEvent) -> NSEvent?

    init(mask: NSEvent.EventTypeMask, action: @escaping (NSEvent) -> NSEvent?) {
        self.action = action
        self.monitor = LocalEventMonitor(mask: mask) { [weak self] event in
            self?.action(event) ?? event
        }
    }

    deinit {
        monitor?.stop()
    }

    func update(action: @escaping (NSEvent) -> NSEvent?) {
        self.action = action
    }

    func start() {
        monitor?.start()
    }

    func stop() {
        monitor?.stop()
    }
}

private struct LocalEventMonitorModifier: ViewModifier {
    @StateObject private var state: LocalEventMonitorModifierState
    private let action: (NSEvent) -> NSEvent?

    init(mask: NSEvent.EventTypeMask, action: @escaping (NSEvent) -> NSEvent?) {
        self.action = action
        self._state = StateObject(wrappedValue: LocalEventMonitorModifierState(mask: mask, action: action))
    }

    func body(content: Content) -> some View {
        state.update(action: action)
        return content
            .onAppear {
                state.start()
            }
            .onDisappear {
                state.stop()
            }
    }
}

extension View {
    /// Returns a view that performs the given action when events
    /// specified by the given mask are received.
    ///
    /// - Parameters:
    ///   - mask: An event type mask specifying which events to monitor.
    ///   - action: An action to perform when the event monitor receives
    ///     an event corresponding to the event types in `mask`.
    func localEventMonitor(
        mask: NSEvent.EventTypeMask,
        action: @escaping (NSEvent) -> NSEvent?
    ) -> some View {
        modifier(LocalEventMonitorModifier(mask: mask, action: action))
    }
}
