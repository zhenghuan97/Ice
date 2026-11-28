//
//  LayoutBarPaddingView.swift
//  Ice
//

import Cocoa
import Combine

/// A Cocoa view that manages the menu bar layout interface.
final class LayoutBarPaddingView: NSView {
    private let container: LayoutBarContainer

    private lazy var insertionMarker: CALayer = {
        let marker = CALayer()
        marker.backgroundColor = NSColor.controlAccentColor.cgColor
        marker.cornerRadius = 1.5
        marker.isHidden = true
        wantsLayer = true
        layer?.addSublayer(marker)
        return marker
    }()

    var onTargetChange: ((Bool) -> Void)?

    /// The section whose items are represented.
    var section: MenuBarSection {
        container.section
    }

    /// The amount of space between each arranged view.
    var spacing: CGFloat {
        get { container.spacing }
        set { container.spacing = newValue }
    }

    /// The layout view's arranged views.
    ///
    /// The views are laid out from left to right in the order that they
    /// appear in the array. The ``spacing`` property determines the amount
    /// of space between each view.
    var arrangedViews: [LayoutBarItemView] {
        get { container.arrangedViews }
        set { container.arrangedViews = newValue }
    }

    /// Creates a layout bar view with the given app state, section, and spacing.
    ///
    /// - Parameters:
    ///   - appState: The shared app state instance.
    ///   - section: The section whose items are represented.
    ///   - spacing: The amount of space between each arranged view.
    init(appState: AppState, section: MenuBarSection, spacing: CGFloat) {
        self.container = LayoutBarContainer(appState: appState, section: section, spacing: spacing)

        super.init(frame: .zero)
        addSubview(self.container)

        self.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            // center the container along the y axis
            container.centerYAnchor.constraint(equalTo: centerYAnchor),

            // give the container a few points of trailing space
            trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: 7.5),

            // allow variable spacing between leading anchors to let the view stretch
            // to fit whatever size is required; container should remain aligned toward
            // the trailing edge; this view is itself nested in a scroll view, so if it
            // has to expand to a larger size, it can be clipped
            leadingAnchor.constraint(lessThanOrEqualTo: container.leadingAnchor, constant: -7.5),
        ])

        registerForDraggedTypes([.layoutBarItem])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = container.updateArrangedViewsForDrag(with: sender, phase: .entered)
        onTargetChange?(operation == .move)
        updateInsertionMarker(for: sender)
        return operation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onTargetChange?(false)
        hideInsertionMarker()
        if let sender {
            container.updateArrangedViewsForDrag(with: sender, phase: .exited)
        }
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = container.updateArrangedViewsForDrag(with: sender, phase: .updated)
        updateInsertionMarker(for: sender)
        return operation
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onTargetChange?(false)
        hideInsertionMarker()
        container.updateArrangedViewsForDrag(with: sender, phase: .ended)
    }

    private func hideInsertionMarker() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        insertionMarker.isHidden = true
        CATransaction.commit()
    }

    private func updateInsertionMarker(for sender: NSDraggingInfo) {
        guard let x = container.insertionMarkerX(for: sender) else {
            hideInsertionMarker()
            return
        }
        let rawX = convert(CGPoint(x: x, y: 0), from: container).x
        let lowerBound: CGFloat = 4
        let upperBound = max(lowerBound, bounds.width - 4)
        let targetX = rawX.clamped(to: lowerBound...upperBound)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        insertionMarker.frame = CGRect(x: targetX - 1.5, y: bounds.midY - 15, width: 3, height: 30)
        insertionMarker.isHidden = false
        CATransaction.commit()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargetChange?(false)
        hideInsertionMarker()
        defer {
            DispatchQueue.main.async {
                self.container.canSetArrangedViews = true
            }
        }

        guard let draggingSource = sender.draggingSource as? LayoutBarItemView else {
            return false
        }

        if #available(macOS 26.0, *), !draggingSource.item.hasRealWindowID {
            container.moveAXItem(draggingSource, for: sender)
            return true
        }
        if let index = arrangedViews.firstIndex(of: draggingSource) {
            if arrangedViews.count == 1 {
                // dragging source is the only view in the layout bar, so we
                // need to find a target item
                draggingSource.move(to: section.name)
            } else if arrangedViews.indices.contains(index + 1) {
                // we have a view to the right of the dragging source
                let targetItem = arrangedViews[index + 1].item
                draggingSource.move(to: .leftOfItem(targetItem), in: section.name)
            } else if arrangedViews.indices.contains(index - 1) {
                // we have a view to the left of the dragging source
                let targetItem = arrangedViews[index - 1].item
                draggingSource.move(to: .rightOfItem(targetItem), in: section.name)
            }
        }

        return true
    }
}
