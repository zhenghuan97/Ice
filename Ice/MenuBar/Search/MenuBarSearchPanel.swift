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
        guard
            let self,
            event.window === self,
            KeyCode(rawValue: Int(event.keyCode)) == .escape
        else {
            return event
        }
        if let textView = firstResponder as? NSTextView, textView.hasMarkedText() {
            return event
        }
        close()
        return nil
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
        search.presentationCount += 1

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
        if search.isComposing {
            search.isComposing = false
        }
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
    @Published var isComposing = false
    @Published var presentationCount = 0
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

    private struct SearchEntry {
        let listItem: ListItem
        let displayName: String
        let englishDisplayName: String
        let primaryTerms: [String]
        let secondaryTerms: [String]
    }

    @EnvironmentObject var itemManager: MenuBarItemManager
    @ObservedObject var search: MenuBarSearchState
    @State private var displayedItems = [SectionedListItem<ItemID>]()
    @State private var selection: ItemID?
    @State private var focusRequest = 0

    private let fuse = Fuse(threshold: 0.38)

    let closePanel: () -> Void
    let menuBarColor: () -> CGColor?

    private var trimmedQuery: String {
        search.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                MenuBarSearchField(
                    text: $search.text,
                    isComposing: $search.isComposing,
                    focusRequest: focusRequest
                )
                .frame(height: 22)
                if !search.text.isEmpty {
                    Button(action: clearSearch) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                    .help("Clear search")
                }
            }
            .padding(15)

            Divider()

            SectionedList(selection: $selection, items: $displayedItems, spacing: 2) { id in
                if let item = menuBarItem(for: id) {
                    performAction(for: item, mouseButton: .right)
                }
            }
            .contentPadding(8)
            .scrollContentBackground(.hidden)
            .overlay {
                if !search.isComposing, !displayedItems.contains(where: { $0.isSelectable }) {
                    emptyStateView
                }
            }

            Divider()
                .offset(y: 1)
                .zIndex(1)

            HStack(spacing: 8) {
                SettingsButton {
                    closePanel()
                    itemManager.appState?.appDelegate?.openSettingsWindow()
                }

                Text("↑↓ Select · ↩ Click · ⌥↩ Right-click · Esc Close")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if
                    let selection,
                    let item = menuBarItem(for: selection)
                {
                    ShowItemButton(item: item) {
                        performAction(for: item)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.thinMaterial)
        }
        .onChange(of: search.text) {
            guard !search.isComposing || trimmedQuery.isEmpty else {
                return
            }
            updateDisplayedItems()
            selectFirstDisplayedItem()
        }
        .onChange(of: search.isComposing) {
            if !search.isComposing {
                updateDisplayedItems()
                selectFirstDisplayedItem()
            }
        }
        .onChange(of: search.presentationCount) {
            updateDisplayedItems()
            selectFirstDisplayedItem()
            focusRequest += 1
        }
        .onChange(of: itemManager.itemCache, initial: true) {
            updateDisplayedItems()
            if !displayedItems.contains(where: { $0.id == selection }) {
                selectFirstDisplayedItem()
            }
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if !trimmedQuery.isEmpty {
            ContentUnavailableView {
                Label("No matching menu bar items", systemImage: "magnifyingglass")
            } description: {
                Text("Try a different keyword or clear your search.")
            } actions: {
                Button("Clear search", action: clearSearch)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView("No menu bar items found", systemImage: "menubar.rectangle")
        }
    }

    private func clearSearch() {
        search.isComposing = false
        search.text = ""
        focusRequest += 1
    }

    private func selectFirstDisplayedItem() {
        selection = displayedItems.first { $0.isSelectable }?.id
    }

    private func updateDisplayedItems() {
        let query = trimmedQuery
        var allItems = [ListItem]()
        var entries = [SearchEntry]()

        for section in MenuBarSection.Name.allCases {
            if itemManager.appState?.menuBarManager.section(withName: section)?.isEnabled == false {
                continue
            }

            let sectionItems = itemManager.itemCache.managedItems(for: section)
            guard !sectionItems.isEmpty else { continue }

            if query.isEmpty {
                let headerItem = ListItem.header(id: .header(section)) {
                    Text(section.localizedDisplayString)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                }
                allItems.append(headerItem)
            }

            for item in sectionItems.reversed() {
                let listItem = ListItem.item(id: .item(item.info)) {
                    performAction(for: item)
                } content: {
                    MenuBarSearchItemView(item: item, section: section, menuBarColor: menuBarColor)
                }
                if query.isEmpty {
                    allItems.append(listItem)
                } else {
                    let terms = MenuBarSearchMatcher.searchTerms(for: item)
                    entries.append(
                        SearchEntry(
                            listItem: listItem,
                            displayName: item.displayName,
                            englishDisplayName: item.englishDisplayName,
                            primaryTerms: terms.primary,
                            secondaryTerms: terms.secondary
                        )
                    )
                }
            }
        }

        if query.isEmpty {
            displayedItems = allItems
            return
        }

        let tokens = MenuBarSearchMatcher.queryTokens(from: query)
        var tier0 = [Int]()
        var tier1 = [Int]()
        var tier2 = [Int]()

        for (index, entry) in entries.enumerated() {
            if let tier = MenuBarSearchMatcher.matchTier(
                tokens: tokens,
                primaryTerms: entry.primaryTerms,
                secondaryTerms: entry.secondaryTerms
            ) {
                switch tier {
                case 0: tier0.append(index)
                case 1: tier1.append(index)
                default: tier2.append(index)
                }
            }
        }

        var orderedIndices = tier0 + tier1 + tier2
        var matched = Set(orderedIndices)

        if query.count >= 2 {
            let localizedFuzzy = fuse.searchSync(query, in: entries.map(\.displayName))
            let englishFuzzy = fuse.searchSync(query, in: entries.map(\.englishDisplayName))
            let combinedFuzzy = (localizedFuzzy + englishFuzzy).sorted { $0.diffScore < $1.diffScore }
            for result in combinedFuzzy where matched.insert(result.index).inserted {
                orderedIndices.append(result.index)
            }
        }

        displayedItems = orderedIndices.map { entries[$0].listItem }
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

@MainActor
private enum MenuBarSearchMatcher {
    struct QueryToken {
        let folded: String
        let compact: String
    }

    private static var bundleNameCache = [URL: [String]]()

    private static let systemExtraAliases: [String: [String]] = [
        "Wi-Fi": ["Wi-Fi", "wifi", "无线局域网", "无线网络", "网络"],
        "Clock": ["Clock", "时钟", "时间", "日期"],
        "Battery": ["Battery", "电池", "电量", "电源"],
        "Bluetooth": ["Bluetooth", "蓝牙"],
        "Sound": ["Sound", "声音", "音量", "audio", "volume"],
        "Control Center": ["Control Center", "控制中心"],
        "Spotlight": ["Spotlight", "聚焦", "搜索"],
        "Focus": ["Focus", "专注模式", "勿扰"],
        "Display": ["Display", "显示器", "屏幕", "亮度", "brightness"],
        "AirDrop": ["AirDrop", "隔空投送"],
        "Input Menu": ["Input Menu", "输入法", "输入法菜单", "keyboard"],
        "Time Machine": ["Time Machine", "时间机器", "备份"],
        "Screen Mirroring": ["Screen Mirroring", "屏幕镜像", "隔空播放", "airplay"],
        "Stage Manager": ["Stage Manager", "台前调度"],
        "Fast User Switching": ["Fast User Switching", "快速用户切换", "用户"],
        "Now Playing": ["Now Playing", "播放中", "音乐"],
        "Accessibility Shortcuts": ["Accessibility Shortcuts", "辅助功能"],
        "Keyboard Brightness": ["Keyboard Brightness", "键盘亮度"],
        "Passwords": ["Passwords", "密码"],
    ]

    static func queryTokens(from query: String) -> [QueryToken] {
        query
            .split(whereSeparator: \.isWhitespace)
            .map { substring in
                let raw = String(substring)
                return QueryToken(folded: fold(raw), compact: compact(raw))
            }
            .filter { !$0.folded.isEmpty || !$0.compact.isEmpty }
    }

    static func searchTerms(for item: MenuBarItem) -> (primary: [String], secondary: [String]) {
        let app = item.owningApplication
        var primary = [
            item.displayName,
            item.englishDisplayName,
            app?.localizedName,
            app?.bundleURL?.deletingPathExtension().lastPathComponent,
        ].compactMap(normalizedCandidate)

        if let bundleURL = app?.bundleURL {
            primary.append(contentsOf: bundleNames(for: bundleURL))
        }

        var secondary = [
            item.title,
            item.ownerName,
            item.axIdentifier,
            item.info.title,
            item.info.namespace.rawValue,
        ].compactMap(normalizedCandidate)

        if let aliases = systemExtraAliases[item.englishDisplayName] {
            secondary.append(contentsOf: aliases)
        }

        return (unique(primary), unique(secondary))
    }

    static func matchTier(
        tokens: [QueryToken],
        primaryTerms: [String],
        secondaryTerms: [String]
    ) -> Int? {
        guard !tokens.isEmpty else {
            return nil
        }

        let primaryNormalized = primaryTerms.map { (folded: fold($0), compact: compact($0)) }
        let secondaryNormalized = secondaryTerms.map { (folded: fold($0), compact: compact($0)) }
        let allNormalized = primaryNormalized + secondaryNormalized

        guard tokens.allSatisfy({ token in
            allNormalized.contains { candidate in
                matches(token: token, candidate: candidate)
            }
        }) else {
            return nil
        }

        let allInPrimary = tokens.allSatisfy { token in
            primaryNormalized.contains { candidate in
                matches(token: token, candidate: candidate)
            }
        }
        guard allInPrimary else {
            return 2
        }

        let hasPrefixHit = tokens.allSatisfy { token in
            primaryNormalized.contains { candidate in
                (!token.folded.isEmpty && candidate.folded.hasPrefix(token.folded)) ||
                    (!token.compact.isEmpty && candidate.compact.hasPrefix(token.compact))
            }
        }
        return hasPrefixHit ? 0 : 1
    }

    private static func matches(
        token: QueryToken,
        candidate: (folded: String, compact: String)
    ) -> Bool {
        if !token.folded.isEmpty && candidate.folded.contains(token.folded) {
            return true
        }
        if !token.compact.isEmpty && candidate.compact.contains(token.compact) {
            return true
        }
        return false
    }

    private static func bundleNames(for url: URL) -> [String] {
        if let cached = bundleNameCache[url] {
            return cached
        }
        let info = Bundle(url: url)?.infoDictionary
        let names = [
            info?["CFBundleDisplayName"] as? String,
            info?["CFBundleName"] as? String,
        ].compactMap(normalizedCandidate)
        bundleNameCache[url] = names
        return names
    }

    private static func normalizedCandidate(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    private static func compact(_ text: String) -> String {
        let folded = fold(text)
        return String(folded.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar) &&
                !CharacterSet.punctuationCharacters.contains(scalar) &&
                !CharacterSet.symbols.contains(scalar)
        })
    }
}

private struct MenuBarSearchField: NSViewRepresentable {
    @Binding var text: String
    @Binding var isComposing: Bool
    let focusRequest: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isComposing: $isComposing)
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
        context.coordinator.attach(to: field)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.text = $text
        context.coordinator.isComposing = $isComposing
        context.coordinator.attach(to: field)
        let editor = field.currentEditor() as? NSTextView
        let fieldIsComposing = editor?.hasMarkedText() ?? false
        if text.isEmpty && !field.stringValue.isEmpty {
            editor?.unmarkText()
            field.stringValue = ""
        } else if !fieldIsComposing, field.stringValue != text {
            field.stringValue = text
        }
        if field.focusRequest != focusRequest {
            field.focusRequest = focusRequest
            field.focus()
        }
    }

    static func dismantleNSView(_ nsView: Field, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var isComposing: Binding<Bool>
        private weak var field: Field?
        private var selectionCancellable: AnyCancellable?

        init(text: Binding<String>, isComposing: Binding<Bool>) {
            self.text = text
            self.isComposing = isComposing
        }

        func attach(to field: Field) {
            guard self.field !== field else {
                return
            }
            self.field = field
            selectionCancellable = NotificationCenter.default
                .publisher(for: NSTextView.didChangeSelectionNotification)
                .sink { [weak self] notification in
                    guard
                        let self,
                        let field = self.field,
                        let textView = notification.object as? NSTextView,
                        textView === field.currentEditor()
                    else {
                        return
                    }
                    syncIMEState(from: field)
                }
        }

        func detach() {
            selectionCancellable?.cancel()
            selectionCancellable = nil
            field = nil
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField {
                syncIMEState(from: field)
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if isComposing.wrappedValue {
                isComposing.wrappedValue = false
            }
            if let field = notification.object as? NSTextField, text.wrappedValue != field.stringValue {
                text.wrappedValue = field.stringValue
            }
        }

        private func syncIMEState(from field: NSTextField) {
            let composing = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
            if isComposing.wrappedValue != composing {
                isComposing.wrappedValue = composing
            }
            if text.wrappedValue != field.stringValue {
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
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, window.isKeyWindow else {
                    return
                }
                if window.firstResponder !== self && window.firstResponder !== currentEditor() {
                    window.makeFirstResponder(self)
                }
            }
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
    @Environment(\.colorScheme) private var colorScheme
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
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                            .overlay {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(.primary.opacity(colorScheme == .dark ? 0.2 : 0.12), lineWidth: 0.5)
                            }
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
    @Environment(\.colorScheme) private var colorScheme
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
        HStack(spacing: 10) {
            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
            }
            Text(item.displayName)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(section.localizedDisplayString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.primary.opacity(colorScheme == .dark ? 0.1 : 0.06), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(.primary.opacity(colorScheme == .dark ? 0.16 : 0.1), lineWidth: 0.5)
                }
            imageViewWithBackground
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private var imageViewWithBackground: some View {
        if let image {
            let background = previewBackgroundColor
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            Image(nsImage: image)
                .padding(.horizontal, 5)
                .frame(minWidth: max(28, item.frame.width), minHeight: 24)
                .background(background, in: shape)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(.primary.opacity(colorScheme == .dark ? 0.26 : 0.15), lineWidth: 0.75)
                }
        }
    }

    private var previewBackgroundColor: Color {
        let sampledColor = menuBarColor()
        let metrics = imageCache.glyphColorMetrics(for: item.info)
        let luminance = metrics?.luminance ?? 1
        let saturation = metrics?.saturation ?? 0
        let isLightGlyph = metrics?.isLightGlyph ?? true

        if
            saturation < 0.22,
            let sampledColor,
            let menuBarBrightness = sampledColor.brightness,
            abs(luminance - menuBarBrightness) >= 0.45
        {
            return Color(cgColor: sampledColor)
        }
        return isLightGlyph
            ? Color(white: colorScheme == .dark ? 0.12 : 0.18)
            : Color(white: colorScheme == .dark ? 0.90 : 0.94)
    }
}
