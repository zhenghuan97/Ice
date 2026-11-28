//
//  MenuBarSearchPanel.swift
//  Ice
//

import Combine
import Ifrit
import SwiftUI

/// A panel that contains the menu bar search interface.
final class MenuBarSearchPanel: NSPanel {
    private static let contentSize = CGSize(width: 600, height: 400)

    /// The default screen to show the panel on.
    static var defaultScreen: NSScreen? {
        NSScreen.screenWithMouse ?? NSScreen.main
    }

    /// The shared app state.
    private weak var appState: AppState?

    /// Storage for internal observers.
    private var cancellables = Set<AnyCancellable>()

    private let search = MenuBarSearchState()

    /// Identifier for the active presentation to avoid stale refresh races.
    private var presentationID = UUID()

    /// Background task refreshing cached items and thumbnails while shown.
    private var refreshTask: Task<Void, Never>?

    /// Monitor for mouse down events.
    private lazy var mouseDownMonitor = UniversalEventMonitor(
        mask: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    ) { [weak self, weak appState] event in
        guard
            let self,
            let appState,
            event.window !== self
        else {
            return event
        }
        if !appState.itemManager.isMovingItem {
            close()
        }
        return event
    }

    /// Monitor for key down events.
    private lazy var keyDownMonitor = LocalEventMonitor(
        mask: [.keyDown]
    ) { [weak self] event in
        if event.window === self, KeyCode(rawValue: Int(event.keyCode)) == .escape {
            self?.close()
            return nil
        }
        return event
    }

    /// Overridden to always be `true`.
    override var canBecomeKey: Bool { true }

    /// Creates a menu bar search panel with the given app state.
    init(appState: AppState) {
        super.init(
            contentRect: .zero,
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.appState = appState
        self.title = String(localized: "Search Menu Bar Items")
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.backgroundColor = .windowBackgroundColor
        self.isMovableByWindowBackground = false
        self.animationBehavior = .none
        self.isFloatingPanel = true
        self.isReleasedWhenClosed = false
        self.level = .floating
        self.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .moveToActiveSpace]
        configureCancellables()
    }

    /// Configures the internal observers for the panel.
    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        NSApp.publisher(for: \.effectiveAppearance)
            .sink { [weak self] effectiveAppearance in
                self?.appearance = effectiveAppearance
            }
            .store(in: &c)

        // Close the panel when the active space changes, or when the screen parameters change.
        Publishers.Merge(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification),
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
        )
        .sink { [weak self] _ in
            self?.close()
        }
        .store(in: &c)

        cancellables = c
    }

    /// Prepares the reusable interface outside the menu action.
    func prepareContent() {
        guard !(contentView is MenuBarSearchHostingView), let appState else { return }
        let hostingView = MenuBarSearchHostingView(appState: appState, panel: self, search: search)
        hostingView.sizingOptions = []
        setContentSize(Self.contentSize)
        contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        if let initialFirstResponder {
            _ = fieldEditor(true, for: initialFirstResponder)
        }
    }

    /// Shows the search panel on the given screen.
    func show(on screen: NSScreen) {
        guard let appState else {
            return
        }

        // Important that we set the navigation state before updating the cache.
        appState.navigationState.isSearchPresented = true
        let request = UUID()
        presentationID = request
        refreshTask?.cancel()
        refreshTask = nil

        prepareContent()

        // Calculate the top left position.
        let topLeft = CGPoint(
            x: screen.frame.midX - frame.width / 2,
            y: screen.frame.midY + (frame.height / 2) + (screen.frame.height / 8)
        )

        setFrameTopLeftPoint(topLeft)
        makeKeyAndOrderFront(nil)
        if let initialFirstResponder {
            makeFirstResponder(initialFirstResponder)
        }

        mouseDownMonitor.start()
        keyDownMonitor.start()

        refreshTask = Task { [weak self, weak appState] in
            guard let self, let appState else {
                return
            }
            await appState.itemManager.cacheItemsIfNeeded()
            guard !Task.isCancelled, presentationID == request, isVisible else {
                return
            }
            if ScreenCapture.cachedCheckPermissions() {
                await appState.imageCache.updateCache()
            }
        }
    }

    /// Toggles the panel's visibility.
    func toggle() {
        if isVisible {
            close()
        } else if let screen = MenuBarSearchPanel.defaultScreen {
            show(on: screen)
        }
    }

    /// Dismisses the search panel.
    override func close() {
        presentationID = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        super.close()
        if !search.text.isEmpty {
            search.text = ""
        }
        mouseDownMonitor.stop()
        keyDownMonitor.stop()
        appState?.navigationState.isSearchPresented = false
    }
}

private final class MenuBarSearchState: ObservableObject {
    @Published var text = ""
}

private final class MenuBarSearchHostingView: NSHostingView<AnyView> {
    override var safeAreaInsets: NSEdgeInsets {
        NSEdgeInsets()
    }

    init(
        appState: AppState,
        panel: MenuBarSearchPanel,
        search: MenuBarSearchState
    ) {
        super.init(
            rootView: MenuBarSearchContentView(
                search: search,
                closePanel: { [weak panel] in panel?.close() },
                menuBarColor: { [weak appState] in appState?.menuBarManager.averageColorInfo?.color }
            )
            .environmentObject(appState.itemManager)
            .environmentObject(appState.imageCache)
            .erasedToAnyView()
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @available(*, unavailable)
    required init(rootView: AnyView) {
        fatalError("init(rootView:) has not been implemented")
    }
}

private struct MenuBarSearchContentView: View {
    private typealias ListItem = SectionedListItem<ItemID>

    private enum ItemID: Hashable {
        case header(MenuBarSection.Name)
        case item(MenuBarItemInfo)
    }

    @EnvironmentObject var itemManager: MenuBarItemManager
    @ObservedObject var search: MenuBarSearchState
    @State private var displayedItems = [SectionedListItem<ItemID>]()
    @State private var selection: ItemID?
    @State private var focusRequest = 0

    private let fuse = Fuse(threshold: 0.5)

    let closePanel: () -> Void
    let menuBarColor: () -> CGColor?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                MenuBarSearchField(text: $search.text, focusRequest: focusRequest)
                    .frame(height: 22)
                if !search.text.isEmpty {
                    Button {
                        search.text = ""
                        focusRequest += 1
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(15)

            Divider()

            SectionedList(selection: $selection, items: $displayedItems) { id in
                if let item = menuBarItem(for: id) {
                    performAction(for: item, mouseButton: .right)
                }
            }
            .contentPadding(8)
            .scrollContentBackground(.hidden)
            .overlay {
                if !displayedItems.contains(where: { $0.isSelectable }) {
                    ContentUnavailableView("No matching items", systemImage: "magnifyingglass")
                }
            }

            Divider()
                .offset(y: 1)
                .zIndex(1)

            HStack {
                SettingsButton {
                    closePanel()
                    itemManager.appState?.appDelegate?.openSettingsWindow()
                }

                Text("↑↓ Select · ⌥↩ Right-click")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()

                if
                    let selection,
                    let item = menuBarItem(for: selection)
                {
                    ShowItemButton(item: item) {
                        performAction(for: item)
                    }
                }
            }
            .padding(5)
            .background(.thinMaterial)
        }
        .onChange(of: search.text) {
            updateDisplayedItems()
            selectFirstDisplayedItem()
        }
        .onChange(of: itemManager.itemCache, initial: true) {
            updateDisplayedItems()
            if !displayedItems.contains(where: { $0.id == selection }) {
                selectFirstDisplayedItem()
            }
        }
    }

    private func selectFirstDisplayedItem() {
        selection = displayedItems.first { $0.isSelectable }?.id
    }

    private func updateDisplayedItems() {
        let searchItems: [(listItem: ListItem, title: String, aliases: [String])] = MenuBarSection.Name.allCases.reduce(into: []) { items, section in
            if itemManager.appState?.menuBarManager.section(withName: section)?.isEnabled == false {
                return
            }

            let sectionItems = itemManager.itemCache.managedItems(for: section)
            guard !sectionItems.isEmpty else { return }

            let headerItem = ListItem.header(id: .header(section)) {
                Text(section.localizedDisplayString)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
            }
            items.append((headerItem, section.displayString, []))

            for item in sectionItems.reversed() {
                let listItem = ListItem.item(id: .item(item.info)) {
                    performAction(for: item)
                } content: {
                    MenuBarSearchItemView(item: item, section: section, menuBarColor: menuBarColor)
                }
                var aliases = [String]()
                if !search.text.isEmpty {
                    let app = item.owningApplication
                    aliases = [
                        item.englishDisplayName, item.title, item.ownerName,
                        app?.localizedName, app?.bundleURL?.deletingPathExtension().lastPathComponent,
                    ].compactMap { $0 }
                }
                items.append((listItem, item.displayName, aliases))
            }
        }

        if search.text.isEmpty {
            displayedItems = searchItems.map { $0.listItem }
        } else {
            let selectableItems = searchItems.compactMap { searchItem in
                if searchItem.listItem.isSelectable {
                    return searchItem
                }
                return nil
            }
            let results = fuse.searchSync(search.text, in: selectableItems.map { $0.title })
            let direct = selectableItems.indices.filter { index in
                let item = selectableItems[index]
                return ([item.title] + item.aliases).contains { $0.localizedCaseInsensitiveContains(search.text) }
            }
            let matched = Set(direct)
            displayedItems = (direct + results.map(\.index).filter { !matched.contains($0) }).map { selectableItems[$0].listItem }
        }
    }

    private func menuBarItem(for selection: ItemID) -> MenuBarItem? {
        switch selection {
        case .item(let info):
            itemManager.itemCache.managedItems.first { $0.info == info }
        case .header:
            nil
        }
    }

    private func performAction(for item: MenuBarItem, mouseButton: CGMouseButton = .left) {
        closePanel()
        Task {
            try await Task.sleep(for: .milliseconds(25))
            itemManager.tempShowItem(item, clickWhenFinished: true, mouseButton: mouseButton)
        }
    }
}

private struct MenuBarSearchField: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.placeholderString = String(localized: "Search menu bar items…")
        field.setAccessibilityLabel(field.placeholderString)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text {
            field.stringValue = text
        }
        if field.focusRequest != focusRequest {
            field.focusRequest = focusRequest
            field.focus()
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField {
                text.wrappedValue = field.stringValue
            }
        }
    }

    final class Field: NSTextField {
        var focusRequest = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                window.initialFirstResponder = self
                if window.isKeyWindow {
                    focus()
                }
            }
        }

        func focus() {
            window?.makeFirstResponder(self)
        }
    }
}

private struct SettingsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(.iceCubeStroke)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
                .foregroundStyle(.secondary)
                .padding(2)
        }
        .buttonStyle(HoverPillButtonStyle())
        .accessibilityLabel("Open Ice Settings")
    }
}

private struct ShowItemButton: View {
    let item: MenuBarItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(item.isOnScreen ? "Click item" : "Show item")
                    .padding(.horizontal, 5)

                Image(systemName: "return")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 11, height: 11)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background {
                        RoundedRectangle(cornerRadius: 3, style: .circular)
                            .fill(.regularMaterial)
                            .brightness(0.25)
                            .opacity(0.5)
                    }
            }
        }
        .buttonStyle(HoverPillButtonStyle())
    }
}

private let controlCenterIcon: NSImage? = {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else {
        return nil
    }
    return app.icon
}()

private struct MenuBarSearchItemView: View {
    @EnvironmentObject var imageCache: MenuBarItemImageCache

    let item: MenuBarItem

    let section: MenuBarSection.Name
    let menuBarColor: () -> CGColor?

    private var image: NSImage? {
        guard
            let image = imageCache.images[item.info]?.trimmingTransparentPixels(around: [.minXEdge, .maxXEdge]),
            let scale = imageCache.imageScale(for: item)
        else {
            return nil
        }
        let size = CGSize(
            width: CGFloat(image.width) / scale,
            height: CGFloat(image.height) / scale
        )
        return NSImage(cgImage: image, size: size)
    }

    private var appIcon: NSImage? {
        if item.info.namespace == .systemUIServer {
            controlCenterIcon
        } else {
            item.owningApplication?.icon
        }
    }

    var body: some View {
        HStack {
            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
            }
            Text(item.displayName)
            Spacer()
            Text(section.localizedDisplayString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
            imageViewWithBackground
        }
        .padding(8)
    }

    @ViewBuilder
    private var imageViewWithBackground: some View {
        if let image {
            let sampledColor = menuBarColor()
            // Preserve thin strokes and wide clock text when sampling the glyph.
            let average = imageCache.images[item.info]?.averageColor(alphaThreshold: 0.18, sampleLimit: 128)
            let brightness = average.flatMap { color in
                color.brightness.map { $0 / max(0.01, color.alpha) }
            }.flatMap { $0.isFinite ? $0 : nil }
            let isLight = (brightness ?? 1) > 0.58
            let matchesMenuBar = sampledColor?.brightness.map { isLight ? $0 < 0.46 : $0 > 0.62 } ?? false
            let background = matchesMenuBar ? sampledColor.map(Color.init(cgColor:)) : nil
            let shape = RoundedRectangle(cornerRadius: 5)
            Image(nsImage: image)
                .frame(minWidth: item.frame.width, minHeight: 24)
                .background(background ?? (isLight ? Color(white: 0.22) : Color(white: 0.92)), in: shape)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.15)) }
        }
    }
}
