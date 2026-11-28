//
//  LayoutBarItemView.swift
//  Ice
//

import Cocoa
import Combine

// MARK: - LayoutBarItemView

/// A view that displays an image in a menu bar layout view.
final class LayoutBarItemView: NSView {
    private weak var appState: AppState?

    private var cancellables = Set<AnyCancellable>()

    /// The item that the view represents.
    let item: MenuBarItem

    /// Temporary information that the item view retains when it is moved outside
    /// of a layout view.
    ///
    /// When the item view is dragged outside of a layout view, this property is set
    /// to hold the layout view's container view, as well as the index of the item
    /// view in relation to the container's other items. Upon being inserted into a
    /// new layout view, these values are removed. If the item is dropped outside of
    /// a layout view, these values are used to reinsert the item view in its original
    /// layout view.
    var oldContainerInfo: (container: LayoutBarContainer, index: Int)?

    /// A Boolean value that indicates whether the item view is currently inside a container.
    var hasContainer = false

    /// Keep the badge out of the captured menu item's content.
    private var lockBadgeWidth: CGFloat {
        !item.hasRealWindowID && !item.isMovable ? 10 : 0
    }

    /// The image displayed inside the view.
    private var image: NSImage? {
        didSet {
            if let image, !item.hasRealWindowID {
                let size = CGSize(width: max(24, image.size.width) + lockBadgeWidth, height: max(22, image.size.height))
                if frame.size != size {
                    setFrameSize(size)
                    (superview as? LayoutBarContainer)?.itemImageSizeDidChange()
                }
            } else if
                let image,
                let screen = appState?.imageCache.screen
            {
                let size = CGSize(
                    width: image.size.width / screen.backingScaleFactor,
                    height: image.size.height / screen.backingScaleFactor
                )
                setFrameSize(size)
            } else {
                setFrameSize(.zero)
            }
            needsDisplay = true
        }
    }

    /// A Boolean value that indicates whether the item view is a dragging placeholder.
    ///
    /// If this value is `true`, the item view does not draw its image.
    var isDraggingPlaceholder = false {
        didSet {
            needsDisplay = true
        }
    }

    /// A Boolean value that indicates whether the view is enabled.
    var isEnabled = true {
        didSet {
            needsDisplay = true
        }
    }

    /// Creates a view that displays the given menu bar item.
    init(appState: AppState, item: MenuBarItem) {
        self.item = item
        self.appState = appState

        // set the frame to the full item frame size; the image will be centered when displayed
        super.init(frame: CGRect(origin: .zero, size: item.frame.size))
        if !item.hasRealWindowID {
            setFrameSize(CGSize(width: 24 + lockBadgeWidth, height: 22))
            setAccessibilityElement(true)
            setAccessibilityLabel(item.displayName)
        }
        unregisterDraggedTypes()

        self.toolTip = item.isMovable ? item.displayName : String(localized: "macOS prohibits \"\(item.displayName)\" from being moved.")
        self.isEnabled = item.isMovable

        configureCancellables()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        if let appState {
            appState.imageCache.$images
                .sink { [weak self] images in
                    guard
                        let self,
                        let cgImage = images[item.info]
                    else {
                        return
                    }
                    let scale = item.hasRealWindowID ? 1 : appState.imageCache.imageScale(for: item) ?? 1
                    image = NSImage(cgImage: cgImage, size: CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale))
                }
                .store(in: &c)
        }

        cancellables = c
    }

    /// Provides an alert to display when the item view is disabled.
    func provideAlertForDisabledItem() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(localized: "Menu bar item is not movable.")
        alert.informativeText = String(localized: "macOS prohibits \"\(item.displayName)\" from being moved.")
        return alert
    }

    /// Provides an alert to display when a menu bar item is unresponsive.
    func provideAlertForUnresponsiveItem() -> NSAlert {
        let alert = provideAlertForDisabledItem()
        alert.informativeText = String(localized: "\(item.displayName) is unresponsive. Until it is restarted, it cannot be moved. Movement of other menu bar items may also be affected until this is resolved.")
        return alert
    }

    private var isUnresponsive: Bool {
        if #available(macOS 26.0, *), !item.hasRealWindowID {
            return AXMenuBarItemProvider.shared.isUnresponsive(item.ownerPID)
        }
        return Bridging.responsivity(for: item.ownerPID) == .unresponsive
    }

    override func draw(_ dirtyRect: NSRect) {
        if !isDraggingPlaceholder {
            let imageBounds = if item.hasRealWindowID {
                bounds
            } else {
                CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width - lockBadgeWidth, height: bounds.height).insetBy(
                    dx: (bounds.width - lockBadgeWidth - (image?.size.width ?? 0)) / 2,
                    dy: (bounds.height - (image?.size.height ?? 0)) / 2
                )
            }
            image?.draw(
                in: imageBounds,
                from: .zero,
                operation: .sourceOver,
                fraction: isEnabled ? 1.0 : 0.67
            )
            if !item.isMovable {
                let side: CGFloat = item.hasRealWindowID ? 12 : 9
                let badge = CGRect(x: bounds.maxX - side, y: bounds.maxY - side, width: side, height: side)
                NSColor.windowBackgroundColor.setFill()
                NSBezierPath(ovalIn: badge).fill()
                NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?
                    .draw(in: badge.insetBy(dx: 2, dy: 2))
            }
            if isUnresponsive {
                let warningImage = NSImage.warning
                let width: CGFloat = 15
                let scale = width / warningImage.size.width
                let size = CGSize(
                    width: width,
                    height: warningImage.size.height * scale
                )
                warningImage.draw(
                    in: CGRect(
                        x: bounds.maxX - size.width,
                        y: bounds.minY,
                        width: size.width,
                        height: size.height
                    )
                )
            }
        }
    }

    private var supportsItemMoving: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return item.hasRealWindowID
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard supportsItemMoving, item.isMovable, let appState, let container = superview as? LayoutBarContainer else {
            return nil
        }
        let menu = NSMenu()
        for name in MenuBarSection.Name.allCases where name != container.section.name {
            guard appState.menuBarManager.section(withName: name)?.isEnabled == true else {
                continue
            }
            let title = switch name {
            case .visible: String(localized: "Move to Visible Section")
            case .hidden: String(localized: "Move to Hidden Section")
            case .alwaysHidden: String(localized: "Move to Always-Hidden Section")
            }
            let entry = menu.addItem(withTitle: title, action: #selector(selectSection(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = name
        }
        return menu
    }

    @objc private func selectSection(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? MenuBarSection.Name else {
            return
        }
        if isUnresponsive {
            provideAlertForUnresponsiveItem().runModal()
            return
        }
        move(to: name)
    }

    func move(to section: MenuBarSection.Name) {
        guard let appState, appState.menuBarManager.section(withName: section)?.isEnabled == true else {
            return
        }
        let items = MenuBarItem.getMenuBarItems(onScreenOnly: false, activeSpaceOnly: true)
        let boundary: MenuBarItemInfo = section == .alwaysHidden ? .alwaysHiddenControlItem : .hiddenControlItem
        if let anchor = items.first(where: { $0.info == boundary }) {
            move(to: section == .visible ? .rightOfItem(anchor) : .leftOfItem(anchor))
        }
    }

    func move(to destination: MenuBarItemManager.MoveDestination) {
        guard let appState else {
            return
        }
        Task {
            try await Task.sleep(for: .milliseconds(25))
            do {
                try await appState.itemManager.slowMove(item: item, to: destination)
                appState.itemManager.removeTempShownItemFromCache(with: item.info)
            } catch {
                Logger.layoutBar.error("Error moving menu bar item: \(error)")
                let alert = NSAlert(error: error)
                if #available(macOS 26.0, *), !item.hasRealWindowID {
                    if let settingsWindow = appState.settingsWindow, settingsWindow.attachedSheet == nil {
                        alert.beginSheetModal(for: settingsWindow, completionHandler: nil)
                    }
                } else {
                    alert.runModal()
                }
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        guard supportsItemMoving else {
            return
        }

        guard isEnabled else {
            let alert = provideAlertForDisabledItem()
            alert.runModal()
            return
        }

        guard !isUnresponsive else {
            let alert = provideAlertForUnresponsiveItem()
            alert.runModal()
            return
        }

        let pasteboardItem = NSPasteboardItem()
        // contents of the pasteboard item don't matter here, as all needed information
        // is available directly from the dragging session; what matters is that the type
        // is set to `layoutBarItem`, as that is what the layout bar registers for
        pasteboardItem.setData(Data(), forType: .layoutBarItem)

        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        draggingItem.setDraggingFrame(bounds, contents: image)

        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }
}

// MARK: LayoutBarItemView: NSDraggingSource
extension LayoutBarItemView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .move
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        if #available(macOS 26.0, *), !item.hasRealWindowID {
            session.animatesToStartingPositionsOnCancelOrFail = false
            return
        }
        // make sure the container doesn't update its arranged views and that items
        // aren't arranged during a dragging session
        if let container = superview as? LayoutBarContainer {
            oldContainerInfo = container.arrangedViews.firstIndex(of: self).map { (container, $0) }
            container.canSetArrangedViews = false
        }

        // prevent the dragging image from animating back to its original location
        session.animatesToStartingPositionsOnCancelOrFail = false

        // async to prevent the view from disappearing before the dragging image appears
        DispatchQueue.main.async {
            self.isDraggingPlaceholder = true
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if #available(macOS 26.0, *), !item.hasRealWindowID {
            return
        }
        defer {
            // always remove container info at the end of a session
            oldContainerInfo?.container.canSetArrangedViews = true
            oldContainerInfo = nil
        }

        // since the session's `animatesToStartingPositionsOnCancelOrFail` property was
        // set to false when the session began (above), there is no delay between the user
        // releasing the dragging item and this method being called; thus, `isDraggingPlaceholder`
        // only needs to be updated here; if we ever decide we want animation, it may also
        // need to be updated inside `performDragOperation(_:)` on `LayoutBarPaddingView`
        isDraggingPlaceholder = false

        // if the drop occurs outside of a container, reinsert the view into its original
        // container at its original index
        if operation.isEmpty, let container = superview as? LayoutBarContainer {
            container.arrangedViews.removeAll { $0 === self }
        }
        if !hasContainer {
            guard let (container, index) = oldContainerInfo else {
                return
            }
            container.shouldAnimateNextLayoutPass = false
            container.arrangedViews.insert(self, at: min(index, container.arrangedViews.count))
        }
    }
}

extension LayoutBarItemView: NSAccessibilityLayoutItem { }

// MARK: Layout Bar Item Pasteboard Type
extension NSPasteboard.PasteboardType {
    static let layoutBarItem = Self("\(Constants.bundleIdentifier).layout-bar-item")
}

// MARK: - Logger
private extension Logger {
    static let layoutBar = Logger(category: "LayoutBar")
}
