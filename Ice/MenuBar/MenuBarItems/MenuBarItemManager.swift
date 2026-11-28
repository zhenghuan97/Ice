//
//  MenuBarItemManager.swift
//  Ice
//

import Cocoa
import Combine

/// Manager for menu bar items.
@MainActor
final class MenuBarItemManager: ObservableObject {
    /// Cache for menu bar items.
    struct ItemCache: Hashable {
        /// All cached menu bar items, keyed by section.
        private var items = [MenuBarSection.Name: [MenuBarItem]]()

        /// All cached menu bar items.
        var allItems: [MenuBarItem] {
            MenuBarSection.Name.allCases.reduce(into: []) { result, section in
                result.append(contentsOf: self[section])
            }
        }

        /// The cached menu bar items managed by Ice.
        var managedItems: [MenuBarItem] {
            MenuBarSection.Name.allCases.reduce(into: []) { result, section in
                result.append(contentsOf: managedItems(for: section))
            }
        }

        /// Clears the cache.
        mutating func clear() {
            items.removeAll()
        }

        /// Returns the cached menu bar items managed by Ice for the given section.
        func managedItems(for section: MenuBarSection.Name) -> [MenuBarItem] {
            self[section].filter { item in
                // Filter out items that can't be hidden.
                guard item.canBeHidden else {
                    return false
                }

                if !item.hasRealWindowID && item.ownerPID == ProcessInfo.processInfo.processIdentifier {
                    return false
                }

                if item.owningApplication == .current {
                    // Ice icon is the only item owned by Ice that should be included.
                    guard item.title == ControlItem.Identifier.iceIcon.rawValue else {
                        return false
                    }
                }

                return true
            }
        }

        /// Returns the name of the section for the given menu bar item.
        func section(for item: MenuBarItem) -> MenuBarSection.Name? {
            for (section, items) in self.items where items.contains(where: { $0.info == item.info }) {
                return section
            }
            return nil
        }

        /// Accesses the items in the given section.
        subscript(section: MenuBarSection.Name) -> [MenuBarItem] {
            get { items[section, default: []] }
            set { items[section] = newValue }
        }
    }

    /// Context for a temporarily shown menu bar item.
    private struct TempShownItemContext {
        /// The information associated with the item.
        let info: MenuBarItemInfo

        /// The destination to return the item to.
        let returnDestination: MoveDestination

        /// The window of the item's shown interface.
        let shownInterfaceWindow: WindowInfo?

        /// A Boolean value that indicates whether the menu bar item's interface is showing.
        var isShowingInterface: Bool {
            guard let currentWindow = shownInterfaceWindow.flatMap({ WindowInfo(windowID: $0.windowID) }) else {
                return false
            }
            return if
                currentWindow.layer != CGWindowLevelForKey(.popUpMenuWindow),
                let owningApplication = currentWindow.owningApplication
            {
                owningApplication.isActive && currentWindow.isOnScreen
            } else {
                currentWindow.isOnScreen
            }
        }
    }

    /// An error that prevents menu bar items from being cached.
    enum CacheError: Equatable {
        /// No menu bar items were detected in the active space.
        case noMenuBarItemsDetected

        /// The control item for the hidden section could not be found.
        case missingHiddenControlItem

        /// Enforcing the order of Ice's control items failed.
        case controlItemOrderFailed
    }

    /// The manager's menu bar item cache.
    struct LayoutMoveFeedback {
        let id = UUID()
        let message: String
        let isError: Bool
    }

    @Published private(set) var layoutMoveInProgress = false
    @Published private(set) var layoutMoveFeedback: LayoutMoveFeedback?
    private var activeLayoutMove: (windowID: CGWindowID, targetSection: MenuBarSection.Name)?

    func dismissLayoutMoveFeedback() {
        guard !layoutMoveInProgress else { return }
        layoutMoveFeedback = nil
    }

    func showFixedLayoutItemMessage() {
        guard !layoutMoveInProgress else { return }
        let message = String(localized: "Fixed system icons such as Control Center and the clock cannot be moved.")
        if layoutMoveFeedback?.message != message {
            layoutMoveFeedback = LayoutMoveFeedback(message: message, isError: true)
        }
    }

    func moveFromLayout(
        _ item: MenuBarItem,
        targetSection: MenuBarSection.Name? = nil,
        destination: @escaping () -> MoveDestination?
    ) {
        guard !layoutMoveInProgress, !isMovingItem else { return }
        guard item.isMovable else {
            showFixedLayoutItemMessage()
            return
        }

        layoutMoveInProgress = true
        activeLayoutMove = targetSection.map { (item.windowID, $0) }
        layoutMoveFeedback = LayoutMoveFeedback(message: String(localized: "Moving \(item.displayName)…"), isError: false)
        Task {
            defer {
                activeLayoutMove = nil
                layoutMoveInProgress = false
            }
            do {
                let unresponsive: Bool
                if #available(macOS 26.0, *), !item.hasRealWindowID {
                    unresponsive = AXMenuBarItemProvider.shared.isUnresponsive(item.ownerPID)
                } else {
                    let ownerPID = item.ownerPID
                    unresponsive = await Task.detached(priority: .userInitiated) {
                        Bridging.responsivity(for: ownerPID) == .unresponsive
                    }.value
                }
                if unresponsive {
                    let message = String(localized: "\(item.displayName) isn’t responding. Reopen the app and try again.")
                    layoutMoveFeedback = LayoutMoveFeedback(message: message, isError: true)
                    return
                }
                guard let target = destination() else {
                    layoutMoveFeedback = LayoutMoveFeedback(message: String(localized: "This section is unavailable. Refresh and try again."), isError: true)
                    return
                }
                try await slowMove(item: item, to: target)
                removeTempShownItemFromCache(with: item.info)
                await cacheItemsIfNeeded(force: true)
                await appState?.imageCache.updateCacheWithoutChecks(sections: MenuBarSection.Name.allCases)
                layoutMoveFeedback = LayoutMoveFeedback(message: String(localized: "Moved \(item.displayName)."), isError: false)
            } catch {
                Logger.itemManager.error("Layout move failed: \(error)")
                activeLayoutMove = nil
                await cacheItemsIfNeeded(force: true)
                await appState?.imageCache.updateCacheWithoutChecks(sections: MenuBarSection.Name.allCases)
                let eventError = error as? EventError
                let message = switch eventError?.code {
                case .notchSeparatesItems, .itemObscured, .placementRejected:
                    eventError?.localizedDescription ?? error.localizedDescription
                case .eventOperationTimeout, .frameCheckTimeout, .otherTimeout:
                    String(localized: "Moving \(item.displayName) took too long. Refresh and try again.")
                default:
                    String(localized: "Couldn’t move \(item.displayName). Refresh and try again.")
                }
                layoutMoveFeedback = LayoutMoveFeedback(message: message, isError: true)
            }
        }
    }

    @Published private(set) var itemCache = ItemCache()

    /// The most recent error encountered while caching menu bar items.
    @Published private(set) var lastCacheError: CacheError?

    /// The shared app state.
    private(set) weak var appState: AppState?

    /// Storage for internal observers.
    private var cancellables = Set<AnyCancellable>()

    /// Cached window identifiers for the most recent items.
    private var cachedItemWindowIDs = [CGWindowID]()
    @Published private(set) var isPerformingAXInteraction = false

    // Native overflow can change the shape geometry while section publication is suspended.
    @Published private(set) var axGeometryRevision = 0
    private var cachedAXItems: [MenuBarItem]?
    private var needsAXPublication = false
    private var lastVisibleAXPositions = [CGWindowID: CGFloat]()
    var hasInitialAXSnapshot: Bool { cachedAXItems != nil }
    private var isRefreshingAXItems = false
    private var needsAXRefresh = false
    private var needsForcedAXRefresh = false
    private var axRefreshWaiters = [CheckedContinuation<Void, Never>]()

    /// Context values for the current temporarily shown items.
    private var tempShownItemContexts = [TempShownItemContext]()

    /// A timer that determines when to rehide the temporarily shown items.
    private var tempShownItemsTimer: Timer?

    /// The last time a menu bar item was moved.
    private var lastItemMoveStartDate: Date?

    /// The last time the mouse was moved.
    private var lastMouseMoveStartDate: Date?

    /// Counter to determine if a menu bar item, or group of menu bar
    /// items is being moved.
    private var itemMoveCount = 0

    /// A Boolean value that indicates whether a mouse button is down.
    private var isMouseButtonDown: Bool {
        NSEvent.pressedMouseButtons != 0
    }

    /// A Boolean value that indicates whether a menu bar item, or
    /// group of menu bar items is being moved.
    var isMovingItem: Bool {
        itemMoveCount > 0
    }

    /// A Boolean value that indicates whether a menu bar item has
    /// recently moved.
    var itemHasRecentlyMoved: Bool {
        guard let lastItemMoveStartDate else {
            return false
        }
        return Date.now.timeIntervalSince(lastItemMoveStartDate) <= 1
    }

    /// A Boolean value that indicates whether the mouse has recently moved.
    var mouseHasRecentlyMoved: Bool {
        guard let lastMouseMoveStartDate else {
            return false
        }
        return Date.now.timeIntervalSince(lastMouseMoveStartDate) <= 1
    }

    /// Creates a manager with the given app state.
    init(appState: AppState) {
        self.appState = appState
    }

    /// Sets up the manager.
    func performSetup() {
        configureCancellables()
    }

    /// Configures the internal observers for the manager.
    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        Timer.publish(every: 5, on: .main, in: .default)
            .autoconnect()
            .merge(with: Just(.now))
            .sink { [weak self] _ in
                guard let self else {
                    return
                }
                Task {
                    await self.cacheItemsIfNeeded()
                }
            }
            .store(in: &c)

        NSWorkspace.shared.publisher(for: \.runningApplications)
            .delay(for: 0.25, scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else {
                    return
                }
                Task {
                    await self.cacheItemsIfNeeded()
                }
            }
            .store(in: &c)

        if #available(macOS 26.0, *), let appState {
            Publishers.Merge3(
                NSWorkspace.shared.publisher(for: \.menuBarOwningApplication)
                    .map { $0?.processIdentifier }
                    .removeDuplicates()
                    .mapToVoid(),
                NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification).mapToVoid(),
                NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).mapToVoid()
            )
            .debounce(for: 0.15, scheduler: DispatchQueue.main)
            .sink { [weak self] in
                Task {
                    await self?.cacheItemsIfNeeded()
                }
            }
            .store(in: &c)

            let controls = appState.menuBarManager.sections.map(\.controlItem)
            let changes = controls.flatMap { control in
                [
                    control.$state.mapToVoid().eraseToAnyPublisher(),
                    control.$windowFrame.removeDuplicates().mapToVoid().eraseToAnyPublisher(),
                    control.$isVisible.mapToVoid().eraseToAnyPublisher(),
                ]
            }
            Publishers.MergeMany(changes)
                .debounce(for: 0.15, scheduler: DispatchQueue.main)
                .sink { [weak self] in
                    guard let self else {
                        return
                    }
                    for control in controls where control.isSectionDivider {
                        control.updateModernLength(isVisible: control.isVisible, state: control.state)
                    }
                    Task {
                        await self.cacheItemsIfNeeded()
                    }
                }
                .store(in: &c)
        }

        UniversalEventMonitor.publisher(for: .mouseMoved)
            .sink { [weak self] _ in
                self?.lastMouseMoveStartDate = .now
            }
            .store(in: &c)

        cancellables = c
    }
}

// MARK: - Cache Items

extension MenuBarItemManager {
    /// Logs a warning that the given menu bar item was not added to the cache.
    private func logNotCachedWarning(for item: MenuBarItem) {
        Logger.itemManager.warning("\(item.logString) was not cached")
    }

    /// Logs a reason for skipping the cache.
    private func logSkippingCache(reason: String) {
        Logger.itemManager.debug("Skipping menu bar item cache as \(reason)")
    }

    /// Caches the given menu bar items, without checking whether the control
    /// items are in the correct order.
    private func uncheckedCacheItems(
        hiddenControlItem: MenuBarItem,
        alwaysHiddenControlItem: MenuBarItem?,
        otherItems: [MenuBarItem]
    ) {
        Logger.itemManager.debug("Caching menu bar items")

        let predicates = Predicates.sectionPredicates(
            hiddenControlItem: hiddenControlItem,
            alwaysHiddenControlItem: alwaysHiddenControlItem
        )

        var cache = ItemCache()
        var tempShownItems = [(MenuBarItem, MoveDestination)]()

        for item in otherItems {
            if let context = tempShownItemContexts.first(where: { $0.info == item.info }) {
                // Keep track of temporarily shown items and their return destinations separately.
                // We want to cache them as if they were in their original locations. Once all other
                // items are cached, use the return destinations to insert the items into the cache
                // at the correct position.
                tempShownItems.append((item, context.returnDestination))
            } else if predicates.isInVisibleSection(item) {
                cache[.visible].append(item)
            } else if predicates.isInHiddenSection(item) {
                cache[.hidden].append(item)
            } else if predicates.isInAlwaysHiddenSection(item) {
                cache[.alwaysHidden].append(item)
            } else {
                logNotCachedWarning(for: item)
            }
        }

        for (item, destination) in tempShownItems {
            switch destination {
            case .leftOfItem(let targetItem):
                switch targetItem.info {
                case .hiddenControlItem:
                    cache[.hidden].append(item)
                case .alwaysHiddenControlItem:
                    cache[.alwaysHidden].append(item)
                default:
                    if
                        let section = cache.section(for: targetItem),
                        let index = cache[section].firstIndex(matching: targetItem.info)
                    {
                        let clampedIndex = index.clamped(to: cache[section].startIndex...cache[section].endIndex)
                        cache[section].insert(item, at: clampedIndex)
                    }
                }
            case .rightOfItem(let targetItem):
                switch targetItem.info {
                case .hiddenControlItem:
                    cache[.visible].insert(item, at: 0)
                case .alwaysHiddenControlItem:
                    cache[.hidden].insert(item, at: 0)
                default:
                    if
                        let section = cache.section(for: targetItem),
                        let index = cache[section].firstIndex(matching: targetItem.info)
                    {
                        let clampedIndex = (index - 1).clamped(to: cache[section].startIndex...cache[section].endIndex)
                        cache[section].insert(item, at: clampedIndex)
                    }
                }
            }
        }

        itemCache = cache
    }

    /// Caches the current menu bar items if needed, ensuring that the control
    /// items are in the correct order.
    func cacheItemsIfNeeded(force: Bool = false) async {
        if #available(macOS 26.0, *), AXIsProcessTrusted() {
            await cacheAXItems(force: force)
            return
        }

        do {
            try await waitForItemsToStopMoving(timeout: .seconds(1))
        } catch is TaskTimeoutError {
            logSkippingCache(reason: "an item is currently being moved")
            return
        } catch {
            guard !itemHasRecentlyMoved else {
                logSkippingCache(reason: "an item was recently moved")
                return
            }
        }

        let itemWindowIDs = Bridging.getWindowList(option: [.menuBarItems, .activeSpace])
        if itemWindowIDs.isEmpty && AXIsProcessTrusted() {
            await cacheAXItems(force: force)
            return
        }
        if !force && cachedItemWindowIDs == itemWindowIDs {
            logSkippingCache(reason: "item windows have not changed")
            return
        }

        var items = MenuBarItem.getWindowItems(onScreenOnly: false, activeSpaceOnly: true)
        let hadDetectedItems = !items.isEmpty
        if
            !hadDetectedItems,
            AXIsProcessTrusted(),
            !itemWindowIDs.contains(where: { WindowInfo(windowID: $0)?.isMenuBarItem == true })
        {
            await cacheAXItems(force: force)
            return
        }
        cachedItemWindowIDs = itemWindowIDs

        let hiddenControlItem = items.firstIndex(matching: .hiddenControlItem).map { items.remove(at: $0) }
        let alwaysHiddenControlItem = items.firstIndex(matching: .alwaysHiddenControlItem).map { items.remove(at: $0) }

        guard let hiddenControlItem else {
            Logger.itemManager.warning("Missing control item for hidden section")
            Logger.itemManager.debug("Clearing menu bar item cache")
            itemCache.clear()
            lastCacheError = hadDetectedItems ? .missingHiddenControlItem : .noMenuBarItemsDetected
            return
        }

        do {
            if let alwaysHiddenControlItem {
                try await enforceControlItemOrder(
                    hiddenControlItem: hiddenControlItem,
                    alwaysHiddenControlItem: alwaysHiddenControlItem
                )
            }
            uncheckedCacheItems(
                hiddenControlItem: hiddenControlItem,
                alwaysHiddenControlItem: alwaysHiddenControlItem,
                otherItems: items
            )
            lastCacheError = nil
        } catch {
            Logger.itemManager.error("Error enforcing control item order: \(error)")
            Logger.itemManager.debug("Clearing menu bar item cache")
            itemCache.clear()
            lastCacheError = .controlItemOrderFailed
        }
    }
    private func cacheAXItems(force: Bool) async {
        guard let appState else {
            return
        }
        needsAXRefresh = true
        needsForcedAXRefresh = needsForcedAXRefresh || force
        guard !isRefreshingAXItems else {
            await withCheckedContinuation { axRefreshWaiters.append($0) }
            return
        }
        isRefreshingAXItems = true
        defer {
            isRefreshingAXItems = false
            for waiter in axRefreshWaiters {
                waiter.resume()
            }
            axRefreshWaiters.removeAll()
        }

        repeat {
            let force = needsForcedAXRefresh
            needsAXRefresh = false
            needsForcedAXRefresh = false
            let controls = appState.menuBarManager.sections.map(\.controlItem)
            let previousButtons = AXMenuBarItemProvider.shared.overflowButtonFrames
            let items = await AXMenuBarItemProvider.shared.refresh(
                force: force,
                controls: controls.compactMap(\.accessibilitySnapshot)
            )
            if
                #available(macOS 26.0, *), !isPerformingAXInteraction,
                !appState.menuBarManager.isViewingNativeOverflow,
                AXMenuBarItemProvider.shared.hasExpandedOverflow
            {
                appState.menuBarManager.observeNativeOverflow()
            }
            if cachedAXItems != items || previousButtons != AXMenuBarItemProvider.shared.overflowButtonFrames {
                axGeometryRevision += 1
            }
            let isInitialScan = !hasInitialAXSnapshot
            if force || cachedAXItems != items || needsAXPublication {
                cachedAXItems = items
                needsAXPublication = isPerformingAXInteraction || appState.menuBarManager.isViewingNativeOverflow ||
                    AXMenuBarItemProvider.shared.hasExpandedOverflow
                if !needsAXPublication {
                    applyAXItems(items)
                }
            }
            if isInitialScan, #available(macOS 26.0, *) {
                for control in controls where control.isSectionDivider {
                    control.updateModernLength(isVisible: control.isVisible, state: control.state)
                }
            }
        } while needsAXRefresh
    }

    private func applyAXItems(_ items: [MenuBarItem]) {
        let hidden = items.first { $0.info == .hiddenControlItem }
        let alwaysHidden = items.first { $0.info == .alwaysHiddenControlItem }
        let visible = items.first { $0.info == .iceIcon }
        let previous = itemCache
        let ids = Set(items.map(\.windowID))
        lastVisibleAXPositions = lastVisibleAXPositions.filter { ids.contains($0.key) }
        for item in items where !item.isOverflowed && item.axElement != nil {
            lastVisibleAXPositions[item.windowID] = item.frame.minX
        }
        var cache = ItemCache()
        var retained = [MenuBarSection.Name: [MenuBarItem]]()
        for item in items where item.info != .hiddenControlItem && item.info != .alwaysHiddenControlItem {
            let section: MenuBarSection.Name
            if item.info == .iceIcon {
                section = .visible
            } else if item.axElement == nil, let previousSection = previous.section(for: item) {
                retained[previousSection, default: []].append(item)
                continue
            } else if let hidden {
                // The spacer expands to the left; its trailing edge continues to delimit the visible section.
                if item.frame.midX >= hidden.frame.maxX {
                    section = .visible
                } else if
                    let move = activeLayoutMove,
                    move.windowID == item.windowID,
                    move.targetSection != .visible
                {
                    section = move.targetSection
                } else if
                    activeLayoutMove != nil,
                    let previousSection = previous.section(for: item),
                    previousSection != .visible
                {
                    // Moving a single item must never reclassify unrelated hidden/always-hidden items.
                    section = previousSection
                } else if
                    let alwaysHidden,
                    item.isOverflowed || alwaysHidden.isOverflowed || alwaysHidden.frame.width <= 4 || hidden.frame.width >= 30,
                    let previousSection = previous.section(for: item),
                    previousSection != .visible
                {
                    section = previousSection
                } else if
                    let alwaysHidden,
                    !item.isOverflowed,
                    !alwaysHidden.isOverflowed,
                    alwaysHidden.frame.width > 4,
                    alwaysHidden.frame.maxX < hidden.frame.maxX,
                    item.frame.midX < alwaysHidden.frame.maxX
                {
                    section = .alwaysHidden
                } else {
                    section = .hidden
                }
            } else if let visible, item.frame.midX < visible.frame.minX {
                section = .hidden
            } else {
                section = item.isOverflowed ? .hidden : .visible
            }
            cache[section].append(item)
        }

        // Preserve relative order of collapsed/overflowed items across expand/collapse cycles,
        // while keeping currently visible items ordered authoritatively by their live X position.
        for section in MenuBarSection.Name.allCases {
            let prior = previous[section]
            let priorIndex = Dictionary(
                prior.enumerated().map { ($0.element.windowID, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            let current = cache[section]

            var orderedVisible = current.filter { !$0.isOverflowed && $0.axElement != nil }.sorted { lhs, rhs in
                if lhs.frame.minX != rhs.frame.minX {
                    return lhs.frame.minX < rhs.frame.minX
                }
                let lhsPrior = priorIndex[lhs.windowID] ?? Int.max
                let rhsPrior = priorIndex[rhs.windowID] ?? Int.max
                return lhsPrior == rhsPrior ? lhs.windowID < rhs.windowID : lhsPrior < rhsPrior
            }

            let overflowed = current.filter { $0.isOverflowed || $0.axElement == nil }
            let stableOverflowed = Dictionary(
                (overflowed + retained[section, default: []]).map { ($0.windowID, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            // Reinsert items that already had a known slot in this section relative to visible neighbors.
            for (index, priorItem) in prior.enumerated() {
                guard let item = stableOverflowed[priorItem.windowID] else {
                    continue
                }
                let next = prior.dropFirst(index + 1).first { candidate in
                    orderedVisible.contains { $0.windowID == candidate.windowID }
                }
                let insertion = next.flatMap { candidate in
                    orderedVisible.firstIndex { $0.windowID == candidate.windowID }
                }
                orderedVisible.insert(item, at: insertion ?? orderedVisible.count)
            }

            // Append any brand-new overflowed items not seen in the prior snapshot deterministically.
            let insertedIDs = Set(orderedVisible.map(\.windowID))
            let newOverflowed = overflowed
                .filter { !insertedIDs.contains($0.windowID) }
                .sorted { lhs, rhs in
                    let x1 = lastVisibleAXPositions[lhs.windowID] ?? lhs.frame.minX
                    let x2 = lastVisibleAXPositions[rhs.windowID] ?? rhs.frame.minX
                    return x1 == x2 ? lhs.windowID < rhs.windowID : x1 < x2
                }
            orderedVisible.append(contentsOf: newOverflowed)
            cache[section] = orderedVisible
        }
        itemCache = cache
        lastCacheError = cache.allItems.isEmpty ? .noMenuBarItemsDetected : nil
    }
}

// MARK: - Menu Bar Item Events -

extension MenuBarItemManager {
    /// An error that can occur during menu bar item event operations.
    struct EventError: Error, CustomStringConvertible, LocalizedError {
        /// Error codes within the domain of menu bar item event errors.
        enum ErrorCode: Int, CustomStringConvertible {
            /// An operation could not be completed.
            case couldNotComplete

            /// The creation of a menu bar item event failed.
            case eventCreationFailure

            /// The shared app state is invalid or could not be found.
            case invalidAppState

            /// An event source could not be created or is otherwise invalid.
            case invalidEventSource

            /// The location of the mouse cursor is invalid or could not be found.
            case invalidCursorLocation

            /// A menu bar item is invalid.
            case invalidItem

            /// A menu bar item cannot be moved.
            case notMovable

            /// A menu bar item event operation timed out.
            case eventOperationTimeout

            /// A menu bar item frame check timed out.
            case frameCheckTimeout

            /// An operation timed out.
            case otherTimeout
            case notchSeparatesItems
            case itemObscured
            case placementRejected

            /// Description of the code for debugging purposes.
            var description: String {
                switch self {
                case .couldNotComplete: "couldNotComplete"
                case .eventCreationFailure: "eventCreationFailure"
                case .invalidAppState: "invalidAppState"
                case .invalidEventSource: "invalidEventSource"
                case .invalidCursorLocation: "invalidCursorLocation"
                case .invalidItem: "invalidItem"
                case .notMovable: "notMovable"
                case .eventOperationTimeout: "eventOperationTimeout"
                case .frameCheckTimeout: "frameCheckTimeout"
                case .otherTimeout: "otherTimeout"
                case .notchSeparatesItems: "notchSeparatesItems"
                case .itemObscured: "itemObscured"
                case .placementRejected: "placementRejected"
                }
            }

            /// A string to use for logging purposes.
            var logString: String {
                "\(self) (rawValue: \(rawValue))"
            }
        }

        /// The error code of this error.
        let code: ErrorCode

        /// The error's menu bar item.
        let item: MenuBarItem

        /// The message associated with this error.
        var message: String {
            switch code {
            case .couldNotComplete:
                String(localized: "Could not complete event operation for \"\(item.displayName)\"")
            case .eventCreationFailure:
                String(localized: "Failed to create event for \"\(item.displayName)\"")
            case .invalidAppState:
                String(localized: "Invalid app state for \"\(item.displayName)\"")
            case .invalidEventSource:
                String(localized: "Invalid event source for \"\(item.displayName)\"")
            case .invalidCursorLocation:
                String(localized: "Invalid cursor location for \"\(item.displayName)\"")
            case .invalidItem:
                String(localized: "\"\(item.displayName)\" is invalid")
            case .notMovable:
                String(localized: "\"\(item.displayName)\" is not movable")
            case .eventOperationTimeout:
                String(localized: "Event operation timed out for \"\(item.displayName)\"")
            case .frameCheckTimeout:
                String(localized: "Frame check timed out for \"\(item.displayName)\"")
            case .otherTimeout:
                String(localized: "Operation timed out for \"\(item.displayName)\"")
            case .notchSeparatesItems:
                String(localized: "To move \"\(item.displayName)\", place both items on the same side of the notch.")
            case .itemObscured:
                String(localized: "macOS is hiding \"\(item.displayName)\" or its destination. Make room in the menu bar and try again.")
            case .placementRejected:
                String(localized: "macOS did not accept the new position for \"\(item.displayName)\".")
            }
        }

        /// Description of the error for debugging purposes.
        var description: String {
            var parameters = [String]()
            parameters.append("code: \(code.logString)")
            parameters.append("item: \(item.logString)")
            return "\(Self.self)(\(parameters.joined(separator: ", ")))"
        }

        /// Description of the error for display purposes.
        var errorDescription: String? {
            message
        }

        /// Suggestion for recovery from the error.
        var recoverySuggestion: String? {
            String(localized: "Please try again. If the error persists, please file a bug report.")
        }
    }
}

// MARK: - Async Waiters

extension MenuBarItemManager {
    /// Waits asynchronously for the given operation to complete.
    /// 
    /// - Parameters:
    ///   - timeout: Amount of time to wait before throwing an error.
    ///   - operation: The operation to perform.
    private func waitWithTask(timeout: Duration?, operation: @escaping @Sendable () async throws -> Void) async throws {
        let task = if let timeout {
            Task(timeout: timeout, operation: operation)
        } else {
            Task(operation: operation)
        }
        try await task.value
    }

    /// Waits asynchronously for all menu bar items to stop moving.
    ///
    /// - Parameter timeout: Amount of time to wait before throwing an error.
    func waitForItemsToStopMoving(timeout: Duration? = nil) async throws {
        try await waitWithTask(timeout: timeout) { [weak self] in
            guard let self else {
                return
            }
            while await isMovingItem {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    /// Waits asynchronously for the mouse to stop moving.
    ///
    /// - Parameters:
    ///   - threshold: A threshold to use to determine whether the mouse has stopped moving.
    ///   - timeout: Amount of time to wait before throwing an error.
    func waitForMouseToStopMoving(threshold: TimeInterval = 0.1, timeout: Duration? = nil) async throws {
        try await waitWithTask(timeout: timeout) { [weak self] in
            guard let self else {
                return
            }
            while true {
                try Task.checkCancellation()
                guard let date = await lastMouseMoveStartDate else {
                    break
                }
                if Date.now.timeIntervalSince(date) > threshold {
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    /// Waits asynchronously until no modifier keys are pressed.
    ///
    /// - Parameter timeout: Amount of time to wait before throwing an error.
    func waitForNoModifiersPressed(timeout: Duration? = nil) async throws {
        try await waitWithTask(timeout: timeout) {
            while !NSEvent.modifierFlags.isEmpty {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }
}

// MARK: - Move Items

extension MenuBarItemManager {
    /// A destination that a menu bar item can be moved to.
    enum MoveDestination {
        /// The menu bar item will be moved to the left of the given menu bar item.
        case leftOfItem(MenuBarItem)

        /// The menu bar item will be moved to the right of the given menu bar item.
        case rightOfItem(MenuBarItem)

        /// A string to use for logging purposes.
        var logString: String {
            switch self {
            case .leftOfItem(let item): "left of \(item.logString)"
            case .rightOfItem(let item): "right of \(item.logString)"
            }
        }
    }

    /// Returns the current frame for the given item.
    ///
    /// - Parameter item: The item to return the current frame for.
    private func getCurrentFrame(for item: MenuBarItem) -> CGRect? {
        guard item.hasRealWindowID, let frame = Bridging.getWindowFrame(for: item.windowID) else {
            Logger.itemManager.error("Couldn't get current frame for \(item.logString)")
            return nil
        }
        return frame
    }

    /// Returns the end point for moving an item to the given destination.
    ///
    /// - Parameter destination: The destination to return the end point for.
    private func getEndPoint(for destination: MoveDestination) throws -> CGPoint {
        switch destination {
        case .leftOfItem(let targetItem):
            guard let currentFrame = getCurrentFrame(for: targetItem) else {
                throw EventError(code: .invalidItem, item: targetItem)
            }
            return CGPoint(x: currentFrame.minX, y: currentFrame.midY)
        case .rightOfItem(let targetItem):
            guard let currentFrame = getCurrentFrame(for: targetItem) else {
                throw EventError(code: .invalidItem, item: targetItem)
            }
            return CGPoint(x: currentFrame.maxX, y: currentFrame.midY)
        }
    }

    /// Returns the fallback point for returning the given item to its original
    /// position if a move fails.
    ///
    /// - Parameter item: The item to return the fallback point for.
    private func getFallbackPoint(for item: MenuBarItem) throws -> CGPoint {
        guard let currentFrame = getCurrentFrame(for: item) else {
            throw EventError(code: .invalidItem, item: item)
        }
        return CGPoint(x: currentFrame.midX, y: currentFrame.midY)
    }

    /// Returns the target item for the given destination.
    ///
    /// - Parameter destination: The destination to get the target item from.
    private func getTargetItem(for destination: MoveDestination) -> MenuBarItem {
        switch destination {
        case .leftOfItem(let targetItem), .rightOfItem(let targetItem): targetItem
        }
    }

    /// Returns a Boolean value that indicates whether the given item is in the
    /// correct position for the given destination.
    ///
    /// - Parameters:
    ///   - item: The item to check the position of.
    ///   - destination: The destination to compare the item's position against.
    private func itemHasCorrectPosition(item: MenuBarItem, for destination: MoveDestination) throws -> Bool {
        guard let currentFrame = getCurrentFrame(for: item) else {
            throw EventError(code: .invalidItem, item: item)
        }
        switch destination {
        case .leftOfItem(let targetItem):
            guard let currentTargetFrame = getCurrentFrame(for: targetItem) else {
                throw EventError(code: .invalidItem, item: targetItem)
            }
            return currentFrame.maxX == currentTargetFrame.minX
        case .rightOfItem(let targetItem):
            guard let currentTargetFrame = getCurrentFrame(for: targetItem) else {
                throw EventError(code: .invalidItem, item: targetItem)
            }
            return currentFrame.minX == currentTargetFrame.maxX
        }
    }

    /// Returns a Boolean value that indicates whether the given events have the
    /// same values for each integer value field.
    ///
    /// - Parameters:
    ///   - events: The events to compare.
    ///   - integerFields: An array of integer value fields to compare on each event.
    private nonisolated func eventsMatch(_ events: [CGEvent], by integerFields: [CGEventField]) -> Bool {
        var fieldValues = Set<[Int64]>()
        for event in events {
            let values = integerFields.map(event.getIntegerValueField)
            fieldValues.insert(values)
            if fieldValues.count != 1 {
                return false
            }
        }
        return true
    }

    /// Posts an event to the given event tap location.
    ///
    /// - Parameters:
    ///   - event: The event to post.
    ///   - location: The event tap location to post the event to.
    private nonisolated func postEvent(_ event: CGEvent, to location: EventTap.Location) {
        Logger.itemManager.debug("Posting \(event.type.logString) to \(location.logString)")
        switch location {
        case .hidEventTap:
            event.post(tap: .cghidEventTap)
        case .sessionEventTap:
            event.post(tap: .cgSessionEventTap)
        case .annotatedSessionEventTap:
            event.post(tap: .cgAnnotatedSessionEventTap)
        case .pid(let pid):
            event.postToPid(pid)
        }
    }

    /// Posts an event to the given event tap location and waits until it is
    /// received before returning.
    ///
    /// - Parameters:
    ///   - event: The event to post.
    ///   - location: The event tap location to post the event to.
    ///   - item: The menu bar item that the event affects.
    private func postEventAndWaitToReceive(
        _ event: CGEvent,
        to location: EventTap.Location,
        item: MenuBarItem
    ) async throws {
        return try await withCheckedThrowingContinuation { continuation in
            let eventTap = EventTap(
                options: .listenOnly,
                location: location,
                place: .tailAppendEventTap,
                types: [event.type]
            ) { [weak self] proxy, type, rEvent in
                guard let self else {
                    proxy.disable()
                    return nil
                }

                // Reenable the tap if disabled by the system.
                if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
                    proxy.enable()
                    return nil
                }

                // Verify that the received event was the sent event.
                guard eventsMatch([rEvent, event], by: CGEventField.menuBarItemEventFields) else {
                    return nil
                }

                // Ensure the tap is enabled, preventing multiple calls to resume().
                guard proxy.isEnabled else {
                    Logger.itemManager.debug("Event tap \"\(proxy.label)\" is disabled (item: \(item.logString))")
                    return nil
                }

                Logger.itemManager.debug("Received \(type.logString) at \(location.logString) (item: \(item.logString))")

                // Disable the tap and resume the continuation.
                proxy.disable()
                continuation.resume()

                return nil
            }

            eventTap.enable(timeout: .milliseconds(50)) {
                Logger.itemManager.error("Event tap \"\(eventTap.label)\" timed out (item: \(item.logString))")
                eventTap.disable()
                continuation.resume(throwing: EventError(code: .eventOperationTimeout, item: item))
            }

            // Post the event to the location.
            postEvent(event, to: location)
        }
    }

    /// Does a lot of weird magic to make a menu bar item receive an event.
    ///
    /// - Parameters:
    ///   - event: The event to send.
    ///   - firstLocation: The first location to send the event to.
    ///   - secondLocation: The second location to send the event to.
    ///   - item: The menu bar item that the event affects.
    private func scrombleEvent(
        _ event: CGEvent,
        from firstLocation: EventTap.Location,
        to secondLocation: EventTap.Location,
        item: MenuBarItem
    ) async throws {
        // Create a null event and assign it unique user data.
        guard let nullEvent = CGEvent(source: nil) else {
            throw EventError(code: .eventCreationFailure, item: item)
        }
        let nullUserData = Int64(truncatingIfNeeded: Int(bitPattern: ObjectIdentifier(nullEvent)))
        nullEvent.setIntegerValueField(.eventSourceUserData, value: nullUserData)

        return try await withCheckedThrowingContinuation { continuation in
            // Create an event tap for the null event at the first location.
            // This tap throws away all events it receives.
            let eventTap1 = EventTap(
                label: "EventTap 1",
                options: .defaultTap,
                location: firstLocation,
                place: .tailAppendEventTap,
                types: [nullEvent.type]
            ) { [weak self] proxy, type, rEvent in
                guard let self else {
                    proxy.disable()
                    return nil
                }

                // Reenable the tap if disabled by the system.
                if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
                    proxy.enable()
                    return nil
                }

                // Verify that this is the null event.
                guard rEvent.getIntegerValueField(.eventSourceUserData) == nullUserData else {
                    return nil
                }

                // Disable the tap and post the real event to the second location.
                proxy.disable()
                postEvent(event, to: secondLocation)

                return nil
            }

            // Create an event tap for the real event at the second location.
            // This tap can listen for events, but cannot alter or discard them.
            let eventTap2 = EventTap(
                label: "EventTap 2",
                options: .listenOnly,
                location: secondLocation,
                place: .tailAppendEventTap,
                types: [event.type]
            ) { [weak self] proxy, type, rEvent in
                guard let self else {
                    proxy.disable()
                    return nil
                }

                // Reenable the tap if disabled by the system.
                if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
                    proxy.enable()
                    return nil
                }

                // Verify that the received event was the sent event.
                guard eventsMatch([rEvent, event], by: CGEventField.menuBarItemEventFields) else {
                    return nil
                }

                // Ensure the tap is enabled, preventing multiple calls to resume().
                guard proxy.isEnabled else {
                    Logger.itemManager.debug("Event tap \"\(proxy.label)\" is disabled (item: \(item.logString))")
                    return nil
                }

                // Disable the tap, post the event to the first location, and resume
                // the continuation.
                proxy.disable()
                postEvent(event, to: firstLocation)
                continuation.resume()

                return nil
            }

            // Enable both taps, with a timeout on the second tap.
            eventTap1.enable()
            eventTap2.enable(timeout: .milliseconds(50)) {
                Logger.itemManager.error("Event tap \"\(eventTap2.label)\" timed out (item: \(item.logString))")
                eventTap1.disable()
                eventTap2.disable()
                continuation.resume(throwing: EventError(code: .eventOperationTimeout, item: item))
            }

            // Post the null event to the first location.
            postEvent(nullEvent, to: firstLocation)
        }
    }

    /// Does a lot of weird magic to make a menu bar item receive an event, then
    /// waits for the frame of the given menu bar item to change before returning.
    ///
    /// - Parameters:
    ///   - event: The event to send.
    ///   - firstLocation: The first location to send the event to.
    ///   - secondLocation: The second location to send the event to.
    ///   - item: The item whose frame should be observed.
    private func scrombleEvent(
        _ event: CGEvent,
        from firstLocation: EventTap.Location,
        to secondLocation: EventTap.Location,
        waitingForFrameChangeOf item: MenuBarItem
    ) async throws {
        guard let currentFrame = getCurrentFrame(for: item) else {
            try await scrombleEvent(event, from: firstLocation, to: secondLocation, item: item)
            Logger.itemManager.warning("Couldn't get menu bar item frame for \(item.logString), so using fixed delay")
            // This will be slow, but subsequent events will have a better chance of succeeding.
            try await Task.sleep(for: .milliseconds(50))
            return
        }
        try await scrombleEvent(event, from: firstLocation, to: secondLocation, item: item)
        try await waitForFrameChange(of: item, initialFrame: currentFrame, timeout: .milliseconds(50))
    }

    /// Waits for a menu bar item's frame to change from an initial frame.
    ///
    /// - Parameters:
    ///   - item: The item whose frame should be observed.
    ///   - initialFrame: An initial frame to compare the item's frame against.
    ///   - timeout: The amount of time to wait before throwing a timeout error.
    private func waitForFrameChange(of item: MenuBarItem, initialFrame: CGRect, timeout: Duration) async throws {
        struct FrameCheckCancellationError: Error { }

        let frameCheckTask = Task(timeout: timeout) {
            while true {
                try Task.checkCancellation()
                guard let currentFrame = await self.getCurrentFrame(for: item) else {
                    throw FrameCheckCancellationError()
                }
                if currentFrame != initialFrame {
                    Logger.itemManager.debug("Menu bar item frame for \(item.logString) has changed to \(NSStringFromRect(currentFrame))")
                    return
                }
            }
        }
        do {
            try await frameCheckTask.value
        } catch is FrameCheckCancellationError {
            Logger.itemManager.warning("Menu bar item frame check for \(item.logString) was cancelled, so using fixed delay")
            // This will be slow, but subsequent events will have a better chance of succeeding.
            try await Task.sleep(for: .milliseconds(50))
        } catch is TaskTimeoutError {
            throw EventError(code: .frameCheckTimeout, item: item)
        }
    }

    /// Permits all events for an event source during the given suppression states,
    /// suppressing local events for the given interval.
    private func permitAllEvents(
        for stateID: CGEventSourceStateID,
        during states: [CGEventSuppressionState],
        suppressionInterval: TimeInterval,
        item: MenuBarItem
    ) throws {
        guard let source = CGEventSource(stateID: stateID) else {
            throw EventError(code: .invalidEventSource, item: item)
        }
        for state in states {
            source.setLocalEventsFilterDuringSuppressionState(.permitAllEvents, state: state)
        }
        source.localEventsSuppressionInterval = suppressionInterval
    }

    /// Tries to wake up the given item if it is not responding to events.
    private func wakeUpItem(_ item: MenuBarItem) async throws {
        Logger.itemManager.debug("Attempting to wake up \(item.logString)")

        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw EventError(code: .invalidEventSource, item: item)
        }
        guard let currentFrame = getCurrentFrame(for: item) else {
            throw EventError(code: .invalidItem, item: item)
        }

        guard
            let mouseDownEvent = CGEvent.menuBarItemEvent(
                type: .move(.leftMouseDown),
                location: CGPoint(x: currentFrame.midX, y: currentFrame.midY),
                item: item,
                pid: item.ownerPID,
                source: source
            ),
            let mouseUpEvent = CGEvent.menuBarItemEvent(
                type: .move(.leftMouseUp),
                location: CGPoint(x: currentFrame.midX, y: currentFrame.midY),
                item: item,
                pid: item.ownerPID,
                source: source
            )
        else {
            throw EventError(code: .eventCreationFailure, item: item)
        }

        try await scrombleEvent(
            mouseDownEvent,
            from: .pid(item.ownerPID),
            to: .sessionEventTap,
            item: item
        )
        try await scrombleEvent(
            mouseUpEvent,
            from: .pid(item.ownerPID),
            to: .sessionEventTap,
            item: item
        )
    }

    /// Moves a menu bar item to the given destination, without restoring the mouse
    /// pointer to its initial location.
    ///
    /// - Parameters:
    ///   - item: A menu bar item to move.
    ///   - destination: A destination to move the menu bar item.
    private func moveItemWithoutRestoringMouseLocation(_ item: MenuBarItem, to destination: MoveDestination) async throws {
        itemMoveCount += 1
        defer {
            itemMoveCount -= 1
        }

        guard item.isMovable else {
            throw EventError(code: .notMovable, item: item)
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw EventError(code: .invalidEventSource, item: item)
        }

        let startPoint = CGPoint(x: 20_000, y: 20_000)
        let endPoint = try getEndPoint(for: destination)
        let fallbackPoint = try getFallbackPoint(for: item)
        let targetItem = getTargetItem(for: destination)

        guard
            let mouseDownEvent = CGEvent.menuBarItemEvent(
                type: .move(.leftMouseDown),
                location: startPoint,
                item: item,
                pid: item.ownerPID,
                source: source
            ),
            let mouseUpEvent = CGEvent.menuBarItemEvent(
                type: .move(.leftMouseUp),
                location: endPoint,
                item: targetItem,
                pid: item.ownerPID,
                source: source
            ),
            let fallbackEvent = CGEvent.menuBarItemEvent(
                type: .move(.leftMouseUp),
                location: fallbackPoint,
                item: item,
                pid: item.ownerPID,
                source: source
            )
        else {
            throw EventError(code: .eventCreationFailure, item: item)
        }

        try permitAllEvents(
            for: .combinedSessionState,
            during: [
                .eventSuppressionStateRemoteMouseDrag,
                .eventSuppressionStateSuppressionInterval,
            ],
            suppressionInterval: 0,
            item: item
        )

        lastItemMoveStartDate = .now

        do {
            try await scrombleEvent(
                mouseDownEvent,
                from: .pid(item.ownerPID),
                to: .sessionEventTap,
                waitingForFrameChangeOf: item
            )
            try await scrombleEvent(
                mouseUpEvent,
                from: .pid(item.ownerPID),
                to: .sessionEventTap,
                waitingForFrameChangeOf: item
            )
        } catch {
            do {
                Logger.itemManager.debug("Posting fallback event for moving \(item.logString)")
                // Catch this, as we still want to throw the existing error if the fallback fails.
                try await postEventAndWaitToReceive(
                    fallbackEvent,
                    to: .sessionEventTap,
                    item: item
                )
            } catch {
                Logger.itemManager.error("Failed to post fallback event for moving \(item.logString)")
            }
            throw error
        }
    }

    /// Moves a menu bar item to the given destination.
    ///
    /// - Parameters:
    ///   - item: A menu bar item to move.
    ///   - destination: A destination to move the menu bar item.
    func move(item: MenuBarItem, to destination: MoveDestination) async throws {
        if #available(macOS 26.0, *), !item.hasRealWindowID {
            try await moveAXItem(item, to: destination)
            return
        }
        guard item.hasRealWindowID else {
            throw EventError(code: .invalidItem, item: item)
        }
        if try itemHasCorrectPosition(item: item, for: destination) {
            Logger.itemManager.debug("\(item.logString) is already in the correct position")
            return
        }

        do {
            // Order of these waiters matters, as the modifiers could be released
            // while the mouse is still moving.
            try await waitForNoModifiersPressed()
            try await waitForMouseToStopMoving()
        } catch {
            throw EventError(code: .couldNotComplete, item: item)
        }

        Logger.itemManager.info("Moving \(item.logString) to \(destination.logString)")

        guard let appState else {
            throw EventError(code: .invalidAppState, item: item)
        }
        guard let cursorLocation = MouseCursor.locationCoreGraphics else {
            throw EventError(code: .invalidCursorLocation, item: item)
        }
        guard let initialFrame = getCurrentFrame(for: item) else {
            throw EventError(code: .invalidItem, item: item)
        }

        appState.eventManager.stopAll()
        defer {
            appState.eventManager.startAll()
        }

        MouseCursor.hide()

        defer {
            MouseCursor.warp(to: cursorLocation)
            MouseCursor.show()
        }

        // Item movement can occasionally fail. Retry up to a total of 5 attempts,
        // throwing the last attempt's error if it fails.
        for n in 1...5 {
            do {
                try await moveItemWithoutRestoringMouseLocation(item, to: destination)
                guard let newFrame = getCurrentFrame(for: item) else {
                    throw EventError(code: .invalidItem, item: item)
                }
                if newFrame != initialFrame {
                    Logger.itemManager.info("Successfully moved \(item.logString)")
                    break
                } else {
                    throw EventError(code: .couldNotComplete, item: item)
                }
            } catch where n < 5 {
                Logger.itemManager.warning("Attempt \(n) to move \(item.logString) failed (error: \(error))")
                try await wakeUpItem(item)
                Logger.itemManager.info("Retrying move of \(item.logString)")
                continue
            }
        }
    }

    /// Moves a menu bar item to the given destination and waits until the move
    /// completes before returning.
    /// 
    /// - Parameters:
    ///   - item: A menu bar item to move.
    ///   - destination: A destination to move the menu bar item.
    ///   - timeout: Amount of time to wait before throwing an error.
    func slowMove(item: MenuBarItem, to destination: MoveDestination, timeout: Duration = .seconds(1)) async throws {
        itemMoveCount += 1
        defer {
            itemMoveCount -= 1
        }
        try await move(item: item, to: destination)
        if #available(macOS 26.0, *), !item.hasRealWindowID {
            return
        }
        let waitTask = Task(timeout: timeout) {
            while true {
                try Task.checkCancellation()
                if try await self.itemHasCorrectPosition(item: item, for: destination) {
                    return
                }
            }
        }
        do {
            try await waitTask.value
        } catch is TaskTimeoutError {
            throw EventError(code: .otherTimeout, item: item)
        }
    }
}

// MARK: - Accessibility Item Interactions

@available(macOS 26.0, *)
extension MenuBarItemManager {
    private func withAXInteraction(
        for item: MenuBarItem,
        operation: (AppState) async throws -> Void
    ) async throws {
        guard let appState else {
            throw EventError(code: .invalidAppState, item: item)
        }
        guard !isPerformingAXInteraction, AXIsProcessTrusted() else {
            throw EventError(code: .couldNotComplete, item: item)
        }

        isPerformingAXInteraction = true
        appState.eventManager.stopAll()
        let sections = appState.menuBarManager.sections.map { section in
            (section, section.controlItem.state, section.controlItem.isVisible, section.pauseRehideChecksForAXInteraction())
        }
        let displayIDs = NSScreen.screens.map(\.displayID)
        let provider = AXMenuBarItemProvider.shared
        let initiallyExpanded = await provider.expandedOverflowFrames()
        let displaysToRestore = displayIDs.map(CGDisplayBounds).filter { bounds in
            !initiallyExpanded.contains(where: bounds.contains)
        }
        defer {
            for (section, _, _, wasMonitoring) in sections where wasMonitoring {
                section.resumeRehideChecksForAXInteraction()
            }
            appState.eventManager.startAll()
            isPerformingAXInteraction = false
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                await self?.cacheAXItems(force: false)
            }
        }

        let result: Result<Void, any Error>
        do {
            try await operation(appState)
            result = .success(())
        } catch {
            result = .failure(error)
        }
        for (section, state, isVisible, _) in sections {
            let control = section.controlItem
            if control.state != state {
                control.state = state
            }
            if control.isVisible != isVisible {
                control.isVisible = isVisible
            }
        }
        // The spacer can reflow the native overflow button after the drop.
        try? await Task.sleep(for: .milliseconds(180))
        for delay in [0, 140] {
            if delay > 0 {
                try? await Task.sleep(for: .milliseconds(delay))
            }
            for frame in await provider.expandedOverflowFrames() where displaysToRestore.contains(where: { $0.contains(frame) }) {
                closeAXOverflow(at: frame)
            }
        }
        await cacheAXItems(force: false)
        try result.get()
    }

    private func expandAXSections(in appState: AppState, includeAlwaysHidden: Bool) {
        for section in appState.menuBarManager.sections {
            let control = section.controlItem
            if control.state == .hideItems && (section.name != .alwaysHidden || includeAlwaysHidden) {
                control.state = .showItems
            }
        }
    }

    private func currentAXItem(matching item: MenuBarItem) -> MenuBarItem? {
        AXMenuBarItemProvider.shared.items.first { $0.windowID == item.windowID && $0.ownerPID == item.ownerPID }
    }

    private func axDisplay(for item: MenuBarItem) -> NSScreen? {
        guard let frame = item.axFrame, !frame.isEmpty else {
            return nil
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { CGDisplayBounds($0.displayID).contains(center) }
    }

    private func visibleAXItems(_ requested: [MenuBarItem], in appState: AppState, overflowDisplay: inout CGDirectDisplayID?) async throws -> [MenuBarItem] {
        guard let item = requested.first else {
            return []
        }
        await cacheAXItems(force: false)
        let sections = requested.map { itemCache.section(for: $0) }
        let needsExpansion = requested.contains {
            currentAXItem(matching: $0)?.isOverflowed != false ||
                $0.info == .hiddenControlItem || $0.info == .alwaysHiddenControlItem
        } || sections.contains(.hidden) || sections.contains(.alwaysHidden)
        if needsExpansion {
            expandAXSections(in: appState, includeAlwaysHidden: true)
            for section in appState.menuBarManager.sections where section.controlItem.isSectionDivider && section.isEnabled {
                section.controlItem.isVisible = true
            }
            try await Task.sleep(for: .milliseconds(200))
        }

        var previousFrames = [CGRect]()
        for attempt in 0..<8 {
            await cacheAXItems(force: attempt == 4)
            var visible = [MenuBarItem]()
            for original in requested {
                guard
                    let current = currentAXItem(matching: original),
                    !current.isOverflowed,
                    axDisplay(for: current) != nil,
                    await AXMenuBarItemProvider.shared.canHit(current)
                else {
                    continue
                }
                visible.append(current)
            }
            let frames = visible.map(\.frame)
            if visible.count == requested.count && (!needsExpansion || zip(frames, previousFrames).filter({
                abs($0.midX - $1.midX) <= 2 && abs($0.midY - $1.midY) <= 2
            }).count == requested.count) {
                return visible
            }
            previousFrames = frames
            if attempt >= 2, overflowDisplay == nil, visible.count != requested.count {
                let display = currentAXItem(matching: item).flatMap(axDisplay(for:)) ?? NSScreen.main
                if let display, let button = AXMenuBarItemProvider.shared.overflowButton(on: display.displayID), button.isExpanded == false {
                    overflowDisplay = display.displayID
                    try await postAXClick(at: CGPoint(x: button.frame.midX, y: button.frame.midY), button: .left, item: item)
                    previousFrames = []
                    try await Task.sleep(for: .milliseconds(220))
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        Logger.itemManager.warning("AX targets did not settle for \(item.logString)")
        throw EventError(code: .itemObscured, item: item)
    }

    private func closeAXOverflow(at frame: CGRect) {
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            return
        }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard
            let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
            let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        else {
            return
        }
        let cursor = MouseCursor.locationCoreGraphics
        MouseCursor.warp(to: point)
        defer {
            if let cursor {
                MouseCursor.warp(to: cursor)
            }
        }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            postAXMouseEvent(event)
        }
    }

    private func clickAXItem(_ item: MenuBarItem, with button: CGMouseButton) async throws {
        try await withAXInteraction(for: item) { appState in
            let originalStates = appState.menuBarManager.sections.map { $0.controlItem.state }
            var overflowDisplay: CGDirectDisplayID?
            guard let current = try await visibleAXItems([item], in: appState, overflowDisplay: &overflowDisplay).first else {
                throw EventError(code: .invalidItem, item: item)
            }

            let baseline = await Task.detached(priority: .userInitiated) {
                Set(WindowInfo.getOnScreenWindows().map(\.windowID))
            }.value
            let pressed = if button == .left {
                await AXMenuBarItemProvider.shared.press(current)
            } else {
                false
            }
            // An application can return an AX error after it has already opened its menu.
            let openedInterface = if !pressed && button == .left {
                await hasNewAXInterface(for: current, excluding: baseline)
            } else {
                false
            }
            if !pressed && !openedInterface {
                await cacheAXItems(force: false)
                guard
                    let latest = currentAXItem(matching: current),
                    !latest.isOverflowed,
                    axDisplay(for: latest) != nil,
                    let frame = latest.axFrame
                else {
                    throw EventError(code: .invalidItem, item: current)
                }
                try await postAXClick(at: CGPoint(x: frame.midX, y: frame.midY), button: button, item: latest)
            }

            await appState.imageCache.updateCacheWithoutChecks(sections: MenuBarSection.Name.allCases, on: axDisplay(for: current))
            if overflowDisplay != nil || originalStates != appState.menuBarManager.sections.map({ $0.controlItem.state }) {
                try await waitForAXInterface(for: current, excluding: baseline)
            }
        }
    }

    private func hasNewAXInterface(for item: MenuBarItem, excluding baseline: Set<CGWindowID>) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            WindowInfo.getOnScreenWindows().contains { window in
                guard !baseline.contains(window.windowID) else {
                    return false
                }
                if window.layer == CGWindowLevelForKey(.popUpMenuWindow) {
                    return true
                }
                if window.layer < CGWindowLevelForKey(.floatingWindow) {
                    return false
                }
                return window.ownerPID == item.ownerPID ||
                    (item.owningApplication?.bundleIdentifier == "com.apple.MenuBarAgent" &&
                    window.owningApplication?.bundleIdentifier == "com.apple.controlcenter")
            }
        }.value
    }

    private func waitForAXInterface(for item: MenuBarItem, excluding baseline: Set<CGWindowID>) async throws {
        try await Task.sleep(for: .milliseconds(200))
        // Keep the revealed item available while the popup tracks the click.
        for _ in 0..<150 {
            guard await hasNewAXInterface(for: item, excluding: baseline) else {
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    private func postAXClick(at point: CGPoint, button: CGMouseButton, item: MenuBarItem) async throws {
        guard let cursor = MouseCursor.locationCoreGraphics else {
            throw EventError(code: .invalidCursorLocation, item: item)
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw EventError(code: .invalidEventSource, item: item)
        }
        let types: (down: CGEventType, up: CGEventType) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        default: (.otherMouseDown, .otherMouseUp)
        }
        guard
            let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: button),
            let down = CGEvent(mouseEventSource: source, mouseType: types.down, mouseCursorPosition: point, mouseButton: button),
            let up = CGEvent(mouseEventSource: source, mouseType: types.up, mouseCursorPosition: point, mouseButton: button)
        else {
            throw EventError(code: .eventCreationFailure, item: item)
        }

        MouseCursor.warp(to: point)
        defer { MouseCursor.warp(to: cursor) }
        moved.flags = []
        down.flags = []
        up.flags = []
        postAXMouseEvent(moved)
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        postAXMouseEvent(down)
        do {
            try await Task.sleep(for: .milliseconds(30))
        } catch {
            postAXMouseEvent(up)
            throw error
        }
        postAXMouseEvent(up)
        try await Task.sleep(for: .milliseconds(30))
    }

    private func moveAXItem(_ item: MenuBarItem, to destination: MoveDestination) async throws {
        guard item.isMovable else {
            throw EventError(code: .notMovable, item: item)
        }
        let target = getTargetItem(for: destination)
        guard target.windowID != item.windowID else {
            return
        }

        try await withAXInteraction(for: item) { appState in
            itemMoveCount += 1
            lastItemMoveStartDate = .now
            defer { itemMoveCount -= 1 }
            var overflowDisplay: CGDirectDisplayID?
            let items = try await visibleAXItems([item, target], in: appState, overflowDisplay: &overflowDisplay)
            guard
                let source = items.first,
                let anchor = items.last,
                let display = axDisplay(for: source),
                axDisplay(for: anchor)?.displayID == display.displayID,
                abs(source.frame.midY - anchor.frame.midY) < max(source.frame.height, anchor.frame.height)
            else {
                throw EventError(code: .invalidItem, item: item)
            }

            let placeOnLeft: Bool
            switch destination {
            case .leftOfItem: placeOnLeft = true
            case .rightOfItem: placeOnLeft = false
            }
            let sameDisplay = CGDisplayBounds(display.displayID)
            if !hasAXPlacement(source, relativeTo: anchor, placeOnLeft: placeOnLeft) {
                guard await AXMenuBarItemProvider.shared.canHit(source), await AXMenuBarItemProvider.shared.canHit(anchor) else {
                    Logger.itemManager.warning("AX hit test did not match \(source.logString) or \(anchor.logString)")
                    throw EventError(code: .itemObscured, item: item)
                }
                let start = CGPoint(x: source.frame.midX, y: source.frame.midY)
                let x = placeOnLeft ? anchor.frame.minX - 4 : anchor.frame.maxX + 4
                var minX = sameDisplay.minX
                var maxX = sameDisplay.maxX
                if let notch = display.frameOfNotch {
                    if anchor.frame.midX < notch.minX {
                        maxX = notch.minX
                    } else {
                        minX = notch.maxX
                    }
                }
                guard maxX - minX > 2 else {
                    throw EventError(code: .itemObscured, item: item)
                }
                let end = CGPoint(x: x.clamped(to: (minX + 1)...(maxX - 1)), y: anchor.frame.midY)
                Logger.itemManager.info("AX dragging \(item.logString) from \(start) to \(end), \(destination.logString)")
                try await postAXDrag(from: start, to: end, item: item)
                var confirmations = 0
                try await Task.sleep(for: .milliseconds(200))
                for _ in 0..<5 {
                    try await Task.sleep(for: .milliseconds(100))
                    await cacheAXItems(force: false)
                    if
                        let moved = currentAXItem(matching: item),
                        let anchor = currentAXItem(matching: target),
                        hasAXPlacement(moved, relativeTo: anchor, placeOnLeft: placeOnLeft)
                    {
                        confirmations += 1
                        if confirmations == 2 {
                            break
                        }
                    } else {
                        confirmations = 0
                    }
                }
                guard confirmations == 2 else {
                    Logger.itemManager.warning("AX placement not confirmed for \(item.logString) at \(destination.logString)")
                    throw EventError(code: .placementRejected, item: item)
                }
            }
            applyAXItems(AXMenuBarItemProvider.shared.items)
            await appState.imageCache.updateCacheWithoutChecks(sections: MenuBarSection.Name.allCases, on: display)
        }
    }

    private func hasAXPlacement(_ item: MenuBarItem, relativeTo anchor: MenuBarItem, placeOnLeft: Bool) -> Bool {
        let left = placeOnLeft ? item : anchor
        let right = placeOnLeft ? anchor : item
        guard
            !left.isOverflowed,
            !right.isOverflowed,
            left.frame.midX < right.frame.midX,
            left.frame.minY < right.frame.maxY,
            left.frame.maxY > right.frame.minY
        else {
            return false
        }
        return !AXMenuBarItemProvider.shared.items.contains { candidate in
            !candidate.isOverflowed && candidate.info != .iceIcon &&
                candidate.frame.midX > left.frame.midX && candidate.frame.midX < right.frame.midX &&
                candidate.frame.minY < left.frame.maxY && candidate.frame.maxY > left.frame.minY
        }
    }

    private func postAXDrag(from start: CGPoint, to end: CGPoint, item: MenuBarItem) async throws {
        guard let cursor = MouseCursor.locationCoreGraphics else {
            throw EventError(code: .invalidCursorLocation, item: item)
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw EventError(code: .invalidEventSource, item: item)
        }

        let distance = hypot(end.x - start.x, end.y - start.y)
        let stepCount = min(24, max(4, Int(ceil(distance / 36))))
        let points = (1...stepCount).map { index in
            let progress = CGFloat(index) / CGFloat(stepCount)
            return CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)
        }
        let dragged = points.compactMap { point in
            CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left)
        }
        guard
            dragged.count == points.count,
            let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left),
            let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left),
            let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)
        else {
            throw EventError(code: .eventCreationFailure, item: item)
        }

        MouseCursor.hide()
        MouseCursor.warp(to: start)
        defer {
            MouseCursor.warp(to: cursor)
            MouseCursor.show()
        }

        postAXMouseEvent(moved)
        down.flags = .maskCommand
        up.flags = .maskCommand
        postAXMouseEvent(down)
        defer { postAXMouseEvent(up) }

        try await Task.sleep(for: .milliseconds(50))
        for event in dragged {
            // MenuBarAgent also tracks the actual cursor position during the drag.
            MouseCursor.warp(to: event.location)
            event.flags = .maskCommand
            postAXMouseEvent(event)
            try await Task.sleep(for: .milliseconds(35))
        }
        try await Task.sleep(for: .milliseconds(50))
    }

    private func postAXMouseEvent(_ event: CGEvent) {
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        event.post(tap: .cghidEventTap)
    }
}

// MARK: - Click Items

extension MenuBarItemManager {
    /// Clicks the given menu bar item with the given mouse button.
    func click(item: MenuBarItem, with mouseButton: CGMouseButton) async throws {
        if #available(macOS 26.0, *), !item.hasRealWindowID {
            try await clickAXItem(item, with: mouseButton)
            return
        }
        guard item.hasRealWindowID else {
            throw EventError(code: .invalidItem, item: item)
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw EventError(code: .invalidEventSource, item: item)
        }
        guard let cursorLocation = MouseCursor.locationCoreGraphics else {
            throw EventError(code: .invalidCursorLocation, item: item)
        }
        guard let currentFrame = getCurrentFrame(for: item) else {
            throw EventError(code: .invalidItem, item: item)
        }

        let buttonStates = mouseButton.buttonStates
        let clickPoint = CGPoint(x: currentFrame.midX, y: currentFrame.midY)

        guard
            let mouseDownEvent = CGEvent.menuBarItemEvent(
                type: .click(buttonStates.down),
                location: clickPoint,
                item: item,
                pid: item.ownerPID,
                source: source
            ),
            let mouseUpEvent = CGEvent.menuBarItemEvent(
                type: .click(buttonStates.up),
                location: clickPoint,
                item: item,
                pid: item.ownerPID,
                source: source
            ),
            let fallbackEvent = CGEvent.menuBarItemEvent(
                type: .click(buttonStates.up),
                location: clickPoint,
                item: item,
                pid: item.ownerPID,
                source: source
            )
        else {
            throw EventError(code: .eventCreationFailure, item: item)
        }

        try permitAllEvents(
            for: .combinedSessionState,
            during: [
                .eventSuppressionStateRemoteMouseDrag,
                .eventSuppressionStateSuppressionInterval,
            ],
            suppressionInterval: 0,
            item: item
        )

        MouseCursor.hide()

        defer {
            MouseCursor.warp(to: cursorLocation)
            MouseCursor.show()
        }

        do {
            Logger.itemManager.info("Clicking \(item.logString) with \(mouseButton.logString)")
            try await postEventAndWaitToReceive(
                mouseDownEvent,
                to: .sessionEventTap,
                item: item
            )
            try await postEventAndWaitToReceive(
                mouseUpEvent,
                to: .sessionEventTap,
                item: item
            )
        } catch {
            do {
                Logger.itemManager.debug("Posting fallback event for clicking \(item.logString)")
                // Catch this, as we still want to throw the existing error if the fallback fails.
                try await postEventAndWaitToReceive(
                    fallbackEvent,
                    to: .sessionEventTap,
                    item: item
                )
            } catch {
                Logger.itemManager.error("Failed to post fallback event for clicking \(item.logString)")
            }
            throw error
        }
    }
}

// MARK: - Temporarily Show Items

extension MenuBarItemManager {
    /// Gets the destination to return the given item to after it is temporarily shown.
    private func getReturnDestination(for item: MenuBarItem, in items: [MenuBarItem]) -> MoveDestination? {
        let info = item.info
        if let index = items.firstIndex(where: { $0.info == info }) {
            if items.indices.contains(index + 1) {
                return .leftOfItem(items[index + 1])
            } else if items.indices.contains(index - 1) {
                return .rightOfItem(items[index - 1])
            }
        }
        return nil
    }

    /// Schedules a timer for the given interval, attempting to rehide the current
    /// temporarily shown items when the timer fires.
    private func runTempShownItemTimer(for interval: TimeInterval) {
        Logger.itemManager.debug("Running rehide timer for temporarily shown items with interval: \(interval)")
        tempShownItemsTimer?.invalidate()
        tempShownItemsTimer = .scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            Logger.itemManager.debug("Rehide timer fired")
            Task {
                await self.rehideTempShownItems()
            }
        }
    }

    /// Temporarily shows the given item.
    ///
    /// The item is cached alongside a destination that it will be automatically returned
    /// to. If `true` is passed to the `clickWhenFinished` parameter, the item is clicked
    /// once movement is finished.
    ///
    /// - Parameters:
    ///   - item: An item to show.
    ///   - clickWhenFinished: A Boolean value that indicates whether the item should be
    ///     clicked once movement is finished.
    ///   - mouseButton: The mouse button of the click.
    func tempShowItem(_ item: MenuBarItem, clickWhenFinished: Bool, mouseButton: CGMouseButton) {
        if #available(macOS 26.0, *), !item.hasRealWindowID, clickWhenFinished {
            Task {
                do {
                    try await click(item: item, with: mouseButton)
                } catch {
                    Logger.itemManager.error("Error clicking \(item.logString): \(error)")
                }
            }
            return
        }
        guard item.hasRealWindowID else {
            return
        }
        if
            let latest = MenuBarItem(windowID: item.windowID),
            latest.isOnScreen
        {
            if clickWhenFinished {
                Task {
                    do {
                        try await click(item: latest, with: mouseButton)
                    } catch {
                        Logger.itemManager.error("ERROR: \(error)")
                    }
                }
            }
            return
        }

        guard
            let appState,
            let screen = NSScreen.main,
            let applicationMenuFrame = appState.menuBarManager.getApplicationMenuFrame(for: screen.displayID)
        else {
            Logger.itemManager.warning("No application menu frame, so not showing \(item.logString)")
            return
        }

        Logger.itemManager.info("Temporarily showing \(item.logString)")

        var items = MenuBarItem.getMenuBarItems(onScreenOnly: false, activeSpaceOnly: true)

        guard let destination = getReturnDestination(for: item, in: items) else {
            Logger.itemManager.warning("No return destination for \(item.logString)")
            return
        }

        // Remove all items up to the hidden control item.
        items.trimPrefix { $0.info != .hiddenControlItem }
        // Remove the hidden control item.
        items.removeFirst()
        // Remove all offscreen items.
        items.trimPrefix { !$0.isOnScreen }

        let maxX = if let rightArea = screen.auxiliaryTopRightArea {
            max(rightArea.minX + 20, applicationMenuFrame.maxX)
        } else {
            applicationMenuFrame.maxX
        }

        // Remove items until we have enough room to show this item.
        items.trimPrefix { $0.frame.minX - item.frame.width <= maxX }

        guard let targetItem = items.first else {
            let alert = NSAlert()
            alert.messageText = String(localized: "Not enough room to show \"\(item.displayName)\"")
            alert.runModal()
            return
        }

        let initialWindows = WindowInfo.getOnScreenWindows()

        Task {
            if clickWhenFinished {
                do {
                    try await slowMove(item: item, to: .leftOfItem(targetItem))
                    try await click(item: item, with: mouseButton)
                } catch {
                    Logger.itemManager.error("ERROR: \(error)")
                }
            } else {
                do {
                    try await move(item: item, to: .leftOfItem(targetItem))
                } catch {
                    Logger.itemManager.error("ERROR: \(error)")
                }
            }

            try? await Task.sleep(for: .milliseconds(100))

            let currentWindows = WindowInfo.getOnScreenWindows()

            let shownInterfaceWindow = currentWindows.first { currentWindow in
                currentWindow.ownerPID == item.ownerPID &&
                !initialWindows.contains { initialWindow in
                    currentWindow.windowID == initialWindow.windowID
                }
            }

            let context = TempShownItemContext(
                info: item.info,
                returnDestination: destination,
                shownInterfaceWindow: shownInterfaceWindow
            )
            tempShownItemContexts.append(context)
            runTempShownItemTimer(for: appState.settingsManager.advancedSettingsManager.tempShowInterval)
        }
    }

    /// Rehides all temporarily shown items.
    ///
    /// If an item is currently showing its interface, this method waits for the
    /// interface to close before hiding the items.
    func rehideTempShownItems() async {
        itemMoveCount += 1
        defer {
            itemMoveCount -= 1
        }

        guard !tempShownItemContexts.isEmpty else {
            return
        }

        guard !isMouseButtonDown else {
            Logger.itemManager.debug("Mouse button is down, so waiting to rehide")
            runTempShownItemTimer(for: 3)
            return
        }
        guard !tempShownItemContexts.contains(where: { $0.isShowingInterface }) else {
            Logger.itemManager.debug("Menu bar item interface is shown, so waiting to rehide")
            runTempShownItemTimer(for: 3)
            return
        }

        Logger.itemManager.info("Rehiding temporarily shown items")

        var failedContexts = [TempShownItemContext]()

        let items = MenuBarItem.getMenuBarItems(onScreenOnly: false, activeSpaceOnly: true)

        MouseCursor.hide()

        defer {
            MouseCursor.show()
        }

        while let context = tempShownItemContexts.popLast() {
            guard let item = items.first(where: { $0.info == context.info }) else {
                continue
            }
            do {
                try await move(item: item, to: context.returnDestination)
            } catch {
                Logger.itemManager.error("Failed to rehide \(item.logString) (error: \(error))")
                failedContexts.append(context)
            }
        }

        if failedContexts.isEmpty {
            tempShownItemsTimer?.invalidate()
            tempShownItemsTimer = nil
        } else {
            tempShownItemContexts = failedContexts
            Logger.itemManager.warning("Some items failed to rehide")
            runTempShownItemTimer(for: 3)
        }
    }

    /// Removes a temporarily shown item from the cache.
    ///
    /// This ensures that the item will _not_ be returned to its previous location.
    func removeTempShownItemFromCache(with info: MenuBarItemInfo) {
        tempShownItemContexts.removeAll { $0.info == info }
    }
}

// MARK: - Arrange Items

extension MenuBarItemManager {
    /// Enforces the order of the given control items, ensuring that the always-hidden
    /// control item stays to the left of the hidden control item.
    ///
    /// - Parameters:
    ///   - hiddenControlItem: A menu bar item that represents the control item for the
    ///     hidden section.
    ///   - alwaysHiddenControlItem: A menu bar item that represents the control item
    ///     for the always-hidden section.
    func enforceControlItemOrder(hiddenControlItem: MenuBarItem, alwaysHiddenControlItem: MenuBarItem) async throws {
        guard !isMouseButtonDown else {
            Logger.itemManager.debug("Mouse button is down, so will not enforce control item order")
            return
        }
        guard !mouseHasRecentlyMoved else {
            Logger.itemManager.debug("Mouse has recently moved, so will not enforce control item order")
            return
        }
        if hiddenControlItem.frame.maxX <= alwaysHiddenControlItem.frame.minX {
            Logger.itemManager.info("Arranging menu bar items")
            try await slowMove(item: alwaysHiddenControlItem, to: .leftOfItem(hiddenControlItem))
        }
    }
}

// MARK: - Menu Bar Item Event Helper Types

/// Button states for menu bar item events.
private enum MenuBarItemEventButtonState {
    case leftMouseDown
    case leftMouseUp
    case rightMouseDown
    case rightMouseUp
    case otherMouseDown
    case otherMouseUp
}

/// Event types for menu bar item events.
private enum MenuBarItemEventType {
    /// The event type for moving a menu bar item.
    case move(MenuBarItemEventButtonState)

    /// The event type for clicking a menu bar item.
    case click(MenuBarItemEventButtonState)

    /// The button state of this event type.
    var buttonState: MenuBarItemEventButtonState {
        switch self {
        case .move(let state), .click(let state): state
        }
    }

    /// This event type's equivalent CGEventType.
    var cgEventType: CGEventType {
        switch buttonState {
        case .leftMouseDown: .leftMouseDown
        case .leftMouseUp: .leftMouseUp
        case .rightMouseDown: .rightMouseDown
        case .rightMouseUp: .rightMouseUp
        case .otherMouseDown: .otherMouseDown
        case .otherMouseUp: .otherMouseUp
        }
    }

    /// The event flags for this event type.
    var cgEventFlags: CGEventFlags {
        switch self {
        case .move(.leftMouseDown): .maskCommand
        case .move, .click: []
        }
    }

    /// The mouse button for this event type.
    var mouseButton: CGMouseButton {
        switch buttonState {
        case .leftMouseDown, .leftMouseUp: .left
        case .rightMouseDown, .rightMouseUp: .right
        case .otherMouseDown, .otherMouseUp: .center
        }
    }
}

// MARK: - CGEventField Helpers

private extension CGEventField {
    /// Key to access a field that contains the event's window identifier.
    static let windowID = CGEventField(rawValue: 0x33)! // swiftlint:disable:this force_unwrapping

    /// An array of integer event fields that can be used to compare menu bar item events.
    static let menuBarItemEventFields: [CGEventField] = [
        .eventSourceUserData,
        .mouseEventWindowUnderMousePointer,
        .mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
        .windowID,
    ]
}

// MARK: - CGEventFilterMask Helpers

private extension CGEventFilterMask {
    /// Specifies that all events should be permitted during event suppression states.
    static let permitAllEvents: CGEventFilterMask = [
        .permitLocalMouseEvents,
        .permitLocalKeyboardEvents,
        .permitSystemDefinedEvents,
    ]
}

// MARK: - CGEventType Helpers

private extension CGEventType {
    /// A string to use for logging purposes.
    var logString: String {
        switch self {
        case .null: "null event"
        case .leftMouseDown: "leftMouseDown event"
        case .leftMouseUp: "leftMouseUp event"
        case .rightMouseDown: "rightMouseDown event"
        case .rightMouseUp: "rightMouseUp event"
        case .mouseMoved: "mouseMoved event"
        case .leftMouseDragged: "leftMouseDragged event"
        case .rightMouseDragged: "rightMouseDragged event"
        case .keyDown: "keyDown event"
        case .keyUp: "keyUp event"
        case .flagsChanged: "flagsChanged event"
        case .scrollWheel: "scrollWheel event"
        case .tabletPointer: "tabletPointer event"
        case .tabletProximity: "tabletProximity event"
        case .otherMouseDown: "otherMouseDown event"
        case .otherMouseUp: "otherMouseUp event"
        case .otherMouseDragged: "otherMouseDragged event"
        case .tapDisabledByTimeout: "tapDisabledByTimeout event"
        case .tapDisabledByUserInput: "tapDisabledByUserInput event"
        @unknown default: "unknown event"
        }
    }
}

// MARK: - CGMouseButton Helpers

private extension CGMouseButton {
    /// A string to use for logging purposes.
    var logString: String {
        switch self {
        case .left: "left mouse button"
        case .right: "right mouse button"
        case .center: "center mouse button"
        @unknown default: "unknown mouse button"
        }
    }

    /// The equivalent down and up button states for menu bar item click events.
    var buttonStates: (down: MenuBarItemEventButtonState, up: MenuBarItemEventButtonState) {
        switch self {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        default: (.otherMouseDown, .otherMouseUp)
        }
    }
}

// MARK: - CGEvent Constructor

private extension CGEvent {
    /// Returns an event that can be sent to the given menu bar item.
    ///
    /// - Parameters:
    ///   - type: The type of the event.
    ///   - location: The location of the event. Does not need to be within the bounds of the item.
    ///   - item: The target item of the event.
    ///   - pid: The target process identifier of the event. Does not need to be the item's `ownerPID`.
    ///   - source: The source of the event.
    class func menuBarItemEvent(type: MenuBarItemEventType, location: CGPoint, item: MenuBarItem, pid: pid_t, source: CGEventSource) -> CGEvent? {
        let mouseType = type.cgEventType
        let mouseButton = type.mouseButton

        guard let event = CGEvent(mouseEventSource: source, mouseType: mouseType, mouseCursorPosition: location, mouseButton: mouseButton) else {
            return nil
        }

        event.flags = type.cgEventFlags

        let targetPID = Int64(pid)
        let userData = Int64(truncatingIfNeeded: Int(bitPattern: ObjectIdentifier(event)))
        let windowID = Int64(item.windowID)

        event.setIntegerValueField(.eventTargetUnixProcessID, value: targetPID)
        event.setIntegerValueField(.eventSourceUserData, value: userData)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: windowID)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: windowID)
        event.setIntegerValueField(.windowID, value: windowID)

        if case .click = type {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }

        return event
    }
}

// MARK: - Logger

private extension Logger {
    /// The logger to use for the menu bar item manager.
    static let itemManager = Logger(category: "MenuBarItemManager")
}
