//
//  SectionedList.swift
//  Ice
//

import SwiftUI

// MARK: - SectionedList

/// A scrollable list of items broken up by section.
struct SectionedList<ItemID: Hashable>: View {
    private enum ScrollDirection {
        case up, down
    }

    @Binding var selection: ItemID?

    @Binding var items: [SectionedListItem<ItemID>]

    @State private var itemFrames = [ItemID: CGRect]()
    @State private var scrollIndicatorsFlashTrigger = 0
    @State private var hostWindowBox = WeakWindowBox()

    let alternateAction: ((ItemID) -> Void)?
    let spacing: CGFloat

    private(set) var contentPadding = EdgeInsets()

    private var firstSelectableItem: SectionedListItem<ItemID>? {
        items.first { $0.isSelectable }
    }

    private var lastSelectableItem: SectionedListItem<ItemID>? {
        items.last { $0.isSelectable }
    }

    private var nextSelectableItem: SectionedListItem<ItemID>? {
        guard let index = items.firstIndex(where: { $0.id == selection }) else {
            return firstSelectableItem
        }
        guard items.indices.contains(index + 1) else {
            return nil
        }
        return items[(index + 1)...].first { $0.isSelectable }
    }

    private var previousSelectableItem: SectionedListItem<ItemID>? {
        guard let index = items.firstIndex(where: { $0.id == selection }) else {
            return lastSelectableItem
        }
        guard items.indices.contains(index - 1) else {
            return nil
        }
        return items[...(index - 1)].last { $0.isSelectable }
    }

    /// Creates a sectioned list with the given selection, spacing, and items.
    init(
        selection: Binding<ItemID?>,
        items: Binding<[SectionedListItem<ItemID>]>,
        spacing: CGFloat = 0,
        alternateAction: ((ItemID) -> Void)? = nil
    ) {
        self.alternateAction = alternateAction
        self._selection = selection
        self._items = items
        self.spacing = spacing
    }

    var body: some View {
        if #available(macOS 15.0, *) {
            scrollView
                .contentMargins(.all, contentPadding, for: .scrollContent)
                .contentMargins(.all, -0.5, for: .scrollIndicators)
        } else {
            scrollView
                .contentMargins(.all, contentPadding, for: .scrollContent)
                .contentMargins(.all, -contentPadding, for: .scrollIndicators)
        }
    }

    @ViewBuilder
    private var scrollView: some View {
        ScrollViewReader { scrollView in
            GeometryReader { geometry in
                ScrollView {
                    scrollContent(scrollView: scrollView, geometry: geometry)
                }
            }
        }
        .readWindow(into: hostWindowBox)
        .scrollIndicatorsFlash(trigger: scrollIndicatorsFlashTrigger)
        .localEventMonitor(mask: .keyDown) { event in
            guard
                let hostWindow = hostWindowBox.window,
                event.window === hostWindow,
                hostWindow.isVisible,
                hostWindow.isKeyWindow
            else {
                return event
            }
            if let textView = hostWindow.firstResponder as? NSTextView, textView.hasMarkedText() {
                return event
            }

            switch KeyCode(rawValue: Int(event.keyCode)) {
            case .downArrow:
                DispatchQueue.main.async {
                    if let nextSelectableItem {
                        selection = nextSelectableItem.id
                    }
                }
                return nil
            case .upArrow:
                DispatchQueue.main.async {
                    if let previousSelectableItem {
                        selection = previousSelectableItem.id
                    }
                }
                return nil
            case .return, .keypadEnter:
                guard let selection else {
                    return event
                }
                let alternate = event.modifierFlags.contains(.option)
                DispatchQueue.main.async {
                    if alternate, let alternateAction {
                        alternateAction(selection)
                    } else {
                        items.first { $0.id == selection }?.action?()
                    }
                }
                return nil
            default:
                return event
            }
        }
        .task {
            scrollIndicatorsFlashTrigger += 1
        }
        .onDisappear {
            hostWindowBox.window = nil
        }
    }

    @ViewBuilder
    private func scrollContent(scrollView: ScrollViewProxy, geometry: GeometryProxy) -> some View {
        LazyVStack(spacing: spacing) {
            ForEach(items, id: \.id) { item in
                SectionedListItemView(
                    selection: $selection,
                    itemFrames: $itemFrames,
                    item: item
                )
                .id(item.id)
            }
        }
        .onChange(of: selection) {
            guard let selection else { return }
            if itemFrames[selection] == nil {
                scrollView.scrollTo(selection, anchor: .center)
            } else if let direction = scrollDirection(for: selection, geometry: geometry) {
                let anchor: UnitPoint = switch direction {
                case .up: .top
                case .down: .bottom
                }
                scrollView.scrollTo(selection, anchor: anchor)
            }
        }
    }

    private func scrollDirection(for selection: ItemID, geometry: GeometryProxy) -> ScrollDirection? {
        guard let selectionFrame = itemFrames[selection] else {
            return nil
        }
        let geometryFrame = geometry.frame(in: .global)
        if selectionFrame.minY < geometryFrame.minY + contentPadding.top {
            return .up
        }
        if selectionFrame.maxY > geometryFrame.maxY - contentPadding.bottom {
            return .down
        }
        return nil
    }
}

// MARK: SectionedList Content Padding
extension SectionedList {
    /// Sets the padding of the sectioned list's content.
    func contentPadding(_ insets: EdgeInsets) -> SectionedList {
        with(self) { copy in
            copy.contentPadding = insets
        }
    }

    /// Sets the padding of the sectioned list's content.
    func contentPadding(_ length: CGFloat) -> SectionedList {
        contentPadding(EdgeInsets(top: length, leading: length, bottom: length, trailing: length))
    }
}

// MARK: - SectionedListItem

/// An item in a sectioned list.
struct SectionedListItem<ID: Hashable> {
    let content: AnyView
    let id: ID
    let isSelectable: Bool
    let action: (() -> Void)?

    /// Returns a selectable item for a sectioned list.
    static func item(id: ID, isSelectable: Bool = true, action: (() -> Void)? = nil, @ViewBuilder content: () -> some View) -> SectionedListItem {
        SectionedListItem(content: AnyView(content()), id: id, isSelectable: isSelectable, action: action)
    }

    /// Returns a section header item for a sectioned list.
    static func header(id: ID, @ViewBuilder content: () -> some View) -> SectionedListItem {
        item(id: id, isSelectable: false, action: nil) {
            content()
        }
    }
}

// MARK: - SectionedListItemView

private struct SectionedListItemView<ItemID: Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: ItemID?
    @Binding var itemFrames: [ItemID: CGRect]
    @State private var isHovering = false

    let item: SectionedListItem<ItemID>

    private var isSelected: Bool {
        item.isSelectable && selection == item.id
    }

    var body: some View {
        ZStack {
            if isSelected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.32 : 0.16))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(colorScheme == .dark ? 0.58 : 0.36), lineWidth: 1)
                    }
            } else if item.isSelectable && isHovering {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.05))
            }
            item.content
        }
        .frame(minWidth: 22, minHeight: 22)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
        .onTapGesture {
            if item.isSelectable {
                selection = item.id
            }
        }
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                if item.isSelectable {
                    item.action?()
                }
            }
        )
        .onFrameChange(in: .global) { frame in
            itemFrames[item.id] = frame
        }
        .onDisappear {
            itemFrames.removeValue(forKey: item.id)
        }
    }
}
