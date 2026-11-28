//
//  ReadWindow.swift
//  Ice
//

import Combine
import SwiftUI

/// A lightweight reference box that holds a weak reference to an `NSWindow`,
/// preventing retain cycles when stored in SwiftUI `@State`.
@MainActor
final class WeakWindowBox {
    weak var window: NSWindow?

    init(_ window: NSWindow? = nil) {
        self.window = window
    }
}

private struct WindowReader: NSViewRepresentable {
    final class Coordinator: ObservableObject {
        private var cancellable: AnyCancellable?

        func configure(for view: NSView, onWindowChange: @MainActor @escaping (NSWindow?) -> Void) {
            cancellable = view.publisher(for: \.window).sink { window in
                Task { @MainActor [weak window] in
                    onWindowChange(window)
                }
            }
        }

        func invalidate() {
            cancellable?.cancel()
            cancellable = nil
        }
    }

    let onWindowChange: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.configure(for: view) { window in
            onWindowChange(window)
        }
        return view
    }

    func makeCoordinator() -> Coordinator {
        return Coordinator()
    }

    func updateNSView(_: NSView, context: Context) { }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.invalidate()
    }
}

extension View {
    /// Reads the window of this view, performing the given closure when
    /// the window changes.
    ///
    /// - Parameter onChange: A closure to perform when the window changes.
    func readWindow(onChange: @MainActor @escaping (_ window: NSWindow?) -> Void) -> some View {
        background {
            WindowReader(onWindowChange: onChange)
        }
    }

    /// Reads the window of this view, storing it weakly in the given box.
    ///
    /// - Parameters:
    ///   - box: A weak window container to update when the view's window changes.
    ///   - preserveOnNil: When `true`, detaching from a window keeps the previous
    ///     weak reference until the caller clears it explicitly (e.g. in `onDisappear`).
    func readWindow(into box: WeakWindowBox, preserveOnNil: Bool = false) -> some View {
        readWindow { window in
            if window != nil || !preserveOnNil {
                box.window = window
            }
        }
    }
}
