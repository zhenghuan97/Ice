//
//  MenuBarItemImageCache.swift
//  Ice
//

import Cocoa
import Combine

/// Cache for menu bar item images.
final class MenuBarItemImageCache: ObservableObject {
    /// Cached glyph luminance and saturation metrics for search row previews.
    struct GlyphColorMetrics {
        let luminance: CGFloat
        let saturation: CGFloat

        var isLightGlyph: Bool {
            luminance > 0.56
        }
    }

    /// The cached item images.
    @Published private(set) var images = [MenuBarItemInfo: CGImage]()

    /// Pixel scales for AX images, including historical captures from a different display.
    @MainActor private var axImageScales = [MenuBarItemInfo: CGFloat]()
    @MainActor private var realAXImages = Set<MenuBarItemInfo>()
    @MainActor private var axFallbackPrefersDark: Bool?
    @MainActor private var axUpdate: Task<Void, Never>?
    @MainActor private var glyphColorMetricsCache = [MenuBarItemInfo: (imageID: ObjectIdentifier, metrics: GlyphColorMetrics)]()

    @MainActor
    func imageScale(for item: MenuBarItem) -> CGFloat? {
        if !item.hasRealWindowID, let scale = axImageScales[item.info] {
            return scale
        }
        return screen?.backingScaleFactor
    }

    /// Returns cached glyph luminance and saturation metrics for the item's cached image,
    /// computing and storing them once per `CGImage` instance.
    @MainActor
    func glyphColorMetrics(for info: MenuBarItemInfo) -> GlyphColorMetrics? {
        guard let cgImage = images[info] else {
            return nil
        }
        let imageID = ObjectIdentifier(cgImage)
        if let cached = glyphColorMetricsCache[info], cached.imageID == imageID {
            return cached.metrics
        }
        // Preserve thin strokes and wide clock text when sampling the glyph.
        let average = cgImage.averageColor(alphaThreshold: 0.18, sampleLimit: 128)
        let components = average?.converted(to: CGColorSpaceCreateDeviceRGB(), intent: .defaultIntent, options: nil)?.components
        let alpha = max(0.01, average?.alpha ?? 1)
        let red = min(1, max(0, (components?[0] ?? 1) / alpha))
        let green = min(1, max(0, (components?[1] ?? 1) / alpha))
        let blue = min(1, max(0, (components?[2] ?? 1) / alpha))
        let luminance = (0.299 * red) + (0.587 * green) + (0.114 * blue)
        let saturation = max(red, max(green, blue)) - min(red, min(green, blue))
        let metrics = GlyphColorMetrics(luminance: luminance, saturation: saturation)
        glyphColorMetricsCache[info] = (imageID: imageID, metrics: metrics)
        return metrics
    }

    @MainActor
    private func pruneGlyphColorMetricsCache() {
        glyphColorMetricsCache = glyphColorMetricsCache.filter { key, entry in
            guard let currentImage = images[key] else {
                return false
            }
            return ObjectIdentifier(currentImage) == entry.imageID
        }
    }

    /// The screen of the cached item images.
    private(set) var screen: NSScreen?

    /// The height of the menu bar of the cached item images.
    private(set) var menuBarHeight: CGFloat?

    /// The shared app state.
    private weak var appState: AppState?

    /// Storage for internal observers.
    private var cancellables = Set<AnyCancellable>()

    /// Creates a cache with the given app state.
    init(appState: AppState) {
        self.appState = appState
    }

    /// Sets up the cache.
    @MainActor
    func performSetup() {
        configureCancellables()
    }

    /// Configures the internal observers for the cache.
    @MainActor
    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        if let appState {
            Publishers.Merge3(
                // Update every 3 seconds at minimum.
                Timer.publish(every: 3, on: .main, in: .default).autoconnect().mapToVoid(),

                // Update when the active space or screen parameters change.
                Publishers.Merge(
                    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification),
                    NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                )
                .mapToVoid(),

                // Update when the average menu bar color or cached items change.
                Publishers.Merge(
                    appState.menuBarManager.$averageColorInfo.removeDuplicates().mapToVoid(),
                    appState.itemManager.$itemCache.removeDuplicates().mapToVoid()
                )
            )
            .throttle(for: 0.5, scheduler: DispatchQueue.main, latest: false)
            .sink { [weak self] in
                guard let self else {
                    return
                }
                Task.detached {
                    if #available(macOS 26.0, *) {
                        await self.updateCache()
                    } else if ScreenCapture.cachedCheckPermissions() {
                        await self.updateCache()
                    }
                }
            }
            .store(in: &c)
            if #available(macOS 26.0, *) {
                appState.itemManager.$itemCache
                    .dropFirst()
                    .removeDuplicates()
                    .debounce(for: 0.25, scheduler: DispatchQueue.main)
                    .sink { [weak self] cache in
                        guard
                            let self,
                            cache.allItems.contains(where: {
                                !$0.hasRealWindowID && !$0.isOverflowed && !self.realAXImages.contains($0.info)
                            })
                        else {
                            return
                        }
                        Task {
                            await self.updateCache()
                        }
                    }
                    .store(in: &c)
            }
        }

        cancellables = c
    }

    /// Logs a reason for skipping the cache.
    private func logSkippingCache(reason: String) {
        Logger.imageCache.debug("Skipping menu bar item image cache as \(reason)")
    }

    /// Returns a Boolean value that indicates whether caching menu bar items failed for
    /// the given section.
    @MainActor
    func cacheFailed(for section: MenuBarSection.Name) -> Bool {
        guard ScreenCapture.cachedCheckPermissions() else {
            return true
        }
        let items = appState?.itemManager.itemCache[section] ?? []
        guard !items.isEmpty else {
            return false
        }
        let keys = Set(images.keys)
        for item in items where keys.contains(item.info) {
            return false
        }
        return true
    }

    /// Captures the images of the current menu bar items and returns a dictionary containing
    /// the images, keyed by the current menu bar item infos.
    private func createImages(for section: MenuBarSection.Name, screen: NSScreen) async -> [MenuBarItemInfo: CGImage] {
        guard let appState else {
            return [:]
        }

        let items = await appState.itemManager.itemCache[section]

        var images = [MenuBarItemInfo: CGImage]()
        let backingScaleFactor = screen.backingScaleFactor
        let displayBounds = CGDisplayBounds(screen.displayID)
        let option: CGWindowImageOption = [.boundsIgnoreFraming, .bestResolution]
        let defaultItemThickness = NSStatusBar.system.thickness * backingScaleFactor

        var itemInfos = [CGWindowID: MenuBarItemInfo]()
        var itemFrames = [CGWindowID: CGRect]()
        var windowIDs = [CGWindowID]()
        var frame = CGRect.null

        for item in items where item.hasRealWindowID {
            let windowID = item.windowID
            guard
                // Use the most up-to-date window frame.
                let itemFrame = Bridging.getWindowFrame(for: windowID),
                itemFrame.minY == displayBounds.minY
            else {
                continue
            }
            itemInfos[windowID] = item.info
            itemFrames[windowID] = itemFrame
            windowIDs.append(windowID)
            frame = frame.union(itemFrame)
        }

        guard !windowIDs.isEmpty else {
            return [:]
        }

        if
            let compositeImage = ScreenCapture.captureWindows(windowIDs, option: option),
            CGFloat(compositeImage.width) == frame.width * backingScaleFactor
        {
            for windowID in windowIDs {
                guard
                    let itemInfo = itemInfos[windowID],
                    let itemFrame = itemFrames[windowID]
                else {
                    continue
                }

                let frame = CGRect(
                    x: (itemFrame.origin.x - frame.origin.x) * backingScaleFactor,
                    y: (itemFrame.origin.y - frame.origin.y) * backingScaleFactor,
                    width: itemFrame.width * backingScaleFactor,
                    height: itemFrame.height * backingScaleFactor
                )

                guard let itemImage = compositeImage.cropping(to: frame) else {
                    continue
                }

                images[itemInfo] = itemImage
            }
        } else {
            Logger.imageCache.warning("Composite image capture failed. Attempting to capturing items individually.")

            for windowID in windowIDs {
                guard
                    let itemInfo = itemInfos[windowID],
                    let itemFrame = itemFrames[windowID]
                else {
                    continue
                }

                let frame = CGRect(
                    x: 0,
                    y: ((itemFrame.height * backingScaleFactor) / 2) - (defaultItemThickness / 2),
                    width: itemFrame.width * backingScaleFactor,
                    height: defaultItemThickness
                )

                guard
                    let itemImage = ScreenCapture.captureWindow(windowID, option: option),
                    let croppedImage = itemImage.cropping(to: frame)
                else {
                    continue
                }

                images[itemInfo] = croppedImage
            }
        }

        return images
    }

    @available(macOS 26.0, *)
    @MainActor
    private func updateAXImages(on requestedScreen: NSScreen? = nil, appState: AppState) async {
        let panelScreen = appState.navigationState.isIceBarPresented ? appState.menuBarManager.iceBarPanel.screen : nil
        guard let screen = requestedScreen ?? panelScreen ?? NSScreen.main else {
            return
        }
        let displayID = screen.displayID
        while let axUpdate {
            await axUpdate.value
            if self.screen?.displayID == displayID {
                return
            }
        }

        let task = Task {
            defer { axUpdate = nil }
            let provider = AXMenuBarItemProvider.shared
            await appState.itemManager.cacheItemsIfNeeded()
            let capturedFrames = provider.imageCaptureFrames()
            let capturedOverflowButtons = provider.overflowButtonFrames
            let scale = screen.backingScaleFactor
            let capture = await Task.detached(priority: .utility) {
                guard ScreenCapture.cachedCheckPermissions() else {
                    return nil as ScreenCapture.WindowCapture?
                }
                return await ScreenCapture.captureMenuBarAgentImage(for: displayID)
            }.value

            if capture != nil {
                await appState.itemManager.cacheItemsIfNeeded()
            }
            let currentItems = appState.itemManager.itemCache.allItems.filter { !$0.hasRealWindowID }
            let liveFrames = Dictionary(uniqueKeysWithValues: provider.items.map { ($0.windowID, $0.frame) })
            let currentFrames = provider.imageCaptureFrames()
            let overflowStayedInPlace = capturedOverflowButtons == provider.overflowButtonFrames
            let activeKeys = Set(currentItems.map(\.info))
            var updated = images.filter { activeKeys.contains($0.key) }
            axImageScales = axImageScales.filter { activeKeys.contains($0.key) }
            realAXImages.formIntersection(activeKeys)

            let existingImages = updated
            let existingScales = axImageScales
            let historical = realAXImages
            let colorInfo = appState.navigationState.isIceBarPresented
                ? (appState.menuBarManager.iceBarPanel.currentColorInfo ?? appState.menuBarManager.averageColorInfo)
                : appState.menuBarManager.averageColorInfo
            let prefersDarkSymbol = (colorInfo?.color.brightness ?? 0) > 0.67
            let fallbackThemeChanged = axFallbackPrefersDark != prefersDarkSymbol
            let results = await Task.detached(priority: .utility) {
                var results = [MenuBarItemInfo: (image: CGImage, scale: CGFloat, isReal: Bool)]()
                for item in currentItems {
                    if
                        overflowStayedInPlace, let capture, let frame = liveFrames[item.windowID],
                        frame == capturedFrames[item.windowID],
                        frame == currentFrames[item.windowID],
                        let image = Self.completeMenuBarImage(in: capture, at: frame)
                    {
                        results[item.info] = (image, capture.scale, true)
                    } else if
                        !historical.contains(item.info),
                        existingImages[item.info] == nil || existingScales[item.info] != scale || fallbackThemeChanged,
                        let image = Self.applicationIcon(for: item, scale: scale, prefersDarkSymbol: prefersDarkSymbol)
                    {
                        results[item.info] = (image, scale, false)
                    }
                }
                return results
            }.value
            for (key, result) in results {
                updated[key] = result.image
                axImageScales[key] = result.scale
                if result.isReal {
                    realAXImages.insert(key)
                }
            }
            axFallbackPrefersDark = prefersDarkSymbol

            self.screen = screen
            menuBarHeight = capture?.windowFrame.height ?? (screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : nil) ?? NSStatusBar.system.thickness
            images = updated
            pruneGlyphColorMetricsCache()
        }
        axUpdate = task
        await task.value
    }

    private static func completeMenuBarImage(in capture: ScreenCapture.WindowCapture, at frame: CGRect) -> CGImage? {
        let pixel = 1 / capture.scale
        guard
            capture.windowFrame.insetBy(dx: -pixel, dy: -pixel).contains(frame),
            let image = capture.crop(to: frame),
            let ink = image.trimmingTransparentPixels(maxAlpha: 0.18),
            CGFloat(ink.width) * pixel >= max(5, frame.width / 4),
            CGFloat(ink.height) * pixel >= 5
        else {
            return nil
        }
        return image
    }

    private static func applicationIcon(for item: MenuBarItem, scale: CGFloat, prefersDarkSymbol: Bool) -> CGImage? {
        let bundle = item.owningApplication?.bundleIdentifier
        let symbol: String? = switch item.axIdentifier ?? bundle {
        case "com.apple.menuextra.now-playing": "play.circle.fill"
        case "com.apple.menuextra.wifi": "wifi"
        case "com.apple.menuextra.battery": "battery.100"
        case "com.apple.menuextra.controlcenter": "switch.2"
        case "com.apple.menuextra.clock": "clock"
        default:
            switch bundle {
            case "com.apple.TextInputMenuAgent": "globe"
            case "com.apple.campo": "magnifyingglass"
            case "com.apple.MenuBarAgent", "com.apple.controlcenter", "com.apple.systemuiserver": "menubar.rectangle"
            default: nil
            }
        }
        let symbolTint: NSColor = prefersDarkSymbol ? .black : .white
        let symbolConfig = NSImage.SymbolConfiguration(paletteColors: [symbolTint])
        let isSymbolIcon: Bool
        let icon: NSImage?
        if let symbol {
            isSymbolIcon = true
            icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
        } else if let appIcon = item.owningApplication?.icon {
            isSymbolIcon = false
            icon = appIcon
        } else {
            isSymbolIcon = true
            icon = NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
        }
        let side = Int((20 * scale).rounded())
        guard
            let icon,
            icon.size.width > 0,
            icon.size.height > 0,
            let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return nil
        }

        let targetSide = isSymbolIcon ? CGFloat(side) * 0.85 : CGFloat(side)
        let ratio = targetSide / max(icon.size.width, icon.size.height)
        let width = icon.size.width * ratio
        let height = icon.size.height * ratio
        let rect = CGRect(x: (CGFloat(side) - width) / 2, y: (CGFloat(side) - height) / 2, width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        icon.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// Updates the cache for the given sections, without checking whether caching is necessary.
    func updateCacheWithoutChecks(sections: [MenuBarSection.Name], on requestedScreen: NSScreen? = nil) async {
        guard
            let appState,
            let screen = NSScreen.main
        else {
            return
        }

        if #available(macOS 26.0, *) {
            let hasAXItems = await appState.itemManager.itemCache.allItems.contains { !$0.hasRealWindowID }
            if hasAXItems {
                await updateAXImages(on: requestedScreen, appState: appState)
                return
            }
        }

        var newImages = [MenuBarItemInfo: CGImage]()

        for section in sections {
            guard await !appState.itemManager.itemCache[section].isEmpty else {
                continue
            }
            let sectionImages = await createImages(for: section, screen: screen)
            guard !sectionImages.isEmpty else {
                Logger.imageCache.warning("Update image cache failed for \(section.logString)")
                continue
            }
            newImages.merge(sectionImages) { (_, new) in new }
        }

        await MainActor.run { [newImages] in
            images.merge(newImages) { (_, new) in new }
            pruneGlyphColorMetricsCache()
        }

        self.screen = screen
        self.menuBarHeight = screen.getMenuBarHeight()
    }

    /// Updates the cache for the given sections, if necessary.
    func updateCache(sections: [MenuBarSection.Name], on requestedScreen: NSScreen? = nil) async {
        guard let appState else {
            return
        }

        let isIceBarPresented = await appState.navigationState.isIceBarPresented
        let isSearchPresented = await appState.navigationState.isSearchPresented

        if !isIceBarPresented && !isSearchPresented {
            guard await appState.navigationState.isAppFrontmost else {
                logSkippingCache(reason: "Ice Bar not visible, app not frontmost")
                return
            }
            guard await appState.navigationState.isSettingsPresented else {
                logSkippingCache(reason: "Ice Bar not visible, Settings not visible")
                return
            }
            guard case .menuBarLayout = await appState.navigationState.settingsNavigationIdentifier else {
                logSkippingCache(reason: "Ice Bar not visible, Settings visible but not on Menu Bar Layout")
                return
            }
        }

        guard await !appState.itemManager.isMovingItem else {
            logSkippingCache(reason: "an item is currently being moved")
            return
        }

        guard await !appState.itemManager.itemHasRecentlyMoved else {
            logSkippingCache(reason: "an item was recently moved")
            return
        }

        await updateCacheWithoutChecks(sections: sections, on: requestedScreen)
    }

    /// Updates the cache for all sections, if necessary.
    func updateCache(on requestedScreen: NSScreen? = nil) async {
        guard let appState else {
            return
        }

        let isIceBarPresented = await appState.navigationState.isIceBarPresented
        let isSearchPresented = await appState.navigationState.isSearchPresented
        let isSettingsPresented = await appState.navigationState.isSettingsPresented

        var sectionsNeedingDisplay = [MenuBarSection.Name]()
        if isSettingsPresented || isSearchPresented {
            sectionsNeedingDisplay = MenuBarSection.Name.allCases
        } else if
            isIceBarPresented,
            let section = await appState.menuBarManager.iceBarPanel.currentSection
        {
            sectionsNeedingDisplay.append(section)
        }

        await updateCache(sections: sectionsNeedingDisplay, on: requestedScreen)
    }
}

// MARK: - Logger

private extension Logger {
    static let imageCache = Logger(category: "MenuBarItemImageCache")
}
