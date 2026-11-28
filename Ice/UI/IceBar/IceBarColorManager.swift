//
//  IceBarColorManager.swift
//  Ice
//

import Cocoa
import Combine

final class IceBarColorManager: ObservableObject {
    @Published private(set) var colorInfo: MenuBarAverageColorInfo?

    private weak var iceBarPanel: IceBarPanel?

    private var windowImage: CGImage?
    private var wallpaperDisplayID: CGDirectDisplayID?
    private var wallpaperRequest: Task<Void, Never>?

    private var cancellables = Set<AnyCancellable>()

    init(iceBarPanel: IceBarPanel) {
        self.iceBarPanel = iceBarPanel
        configureCancellables()
    }

    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        if let iceBarPanel {
            iceBarPanel.publisher(for: \.screen)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] screen in
                    guard
                        let self,
                        let screen,
                        supportsColorSampling(on: screen)
                    else {
                        return
                    }
                    refreshWindowImage(for: screen)
                }
                .store(in: &c)

            Publishers.CombineLatest(
                iceBarPanel.publisher(for: \.frame),
                iceBarPanel.publisher(for: \.isVisible)
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] frame, isVisible in
                guard
                    let self,
                    let screen = iceBarPanel.screen,
                    isVisible,
                    supportsColorSampling(on: screen)
                else {
                    return
                }
                updateColorInfo(with: frame, screen: screen)
            }
            .store(in: &c)

            Publishers.Merge4(
                NSWorkspace.shared.notificationCenter
                    .publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
                    .mapToVoid(),
                NotificationCenter.default
                    .publisher(for: NSApplication.didChangeScreenParametersNotification)
                    .mapToVoid(),
                DistributedNotificationCenter.default()
                    .publisher(for: DistributedNotificationCenter.interfaceThemeChangedNotification)
                    .mapToVoid(),
                Timer.publish(every: 5, on: .main, in: .default)
                    .autoconnect()
                    .mapToVoid()
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak iceBarPanel] in
                guard
                    let self,
                    let iceBarPanel,
                    iceBarPanel.isVisible,
                    let screen = iceBarPanel.screen,
                    supportsColorSampling(on: screen)
                else {
                    return
                }
                refreshWindowImage(for: screen)
                updateColorInfo(with: iceBarPanel.frame, screen: screen)
            }
            .store(in: &c)
        }

        cancellables = c
    }

    private func supportsColorSampling(on screen: NSScreen) -> Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return screen == .main
    }

    private func refreshWindowImage(for screen: NSScreen) {
        if #available(macOS 26.0, *) {
            guard iceBarPanel?.isVisible == true else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else {
                    return
                }
                await updateWallpaperImage(for: screen)
                if let panel = iceBarPanel, panel.isVisible, panel.screen?.displayID == screen.displayID {
                    updateColorInfo(with: panel.frame, screen: screen)
                }
            }
        } else {
            updateWindowImage(for: screen)
        }
    }

    @available(macOS 26.0, *)
    @MainActor
    private func updateWallpaperImage(for screen: NSScreen) async {
        let displayID = screen.displayID
        if wallpaperDisplayID == displayID, let wallpaperRequest {
            await wallpaperRequest.value
            return
        }
        wallpaperRequest?.cancel()
        if wallpaperDisplayID != displayID {
            windowImage = nil
            wallpaperDisplayID = displayID
        }
        let task = Task { [weak self] in
            let capture = await ScreenCapture.captureWallpaperStrip(for: displayID)
            if !Task.isCancelled {
                self?.windowImage = capture?.image
                self?.wallpaperRequest = nil
            }
        }
        wallpaperRequest = task
        await task.value
    }

    private func updateWindowImage(for screen: NSScreen) {
        let displayID = screen.displayID
        if
            let window = WindowInfo.getMenuBarWindow(for: displayID),
            let image = ScreenCapture.captureWindow(window.windowID, option: .nominalResolution)
        {
            windowImage = image
        } else {
            windowImage = nil
        }
    }

    private func updateColorInfo(with frame: CGRect, screen: NSScreen) {
        guard
            let windowImage,
            wallpaperDisplayID == nil || wallpaperDisplayID == screen.displayID
        else {
            colorInfo = nil
            return
        }

        let imageBounds = CGRect(x: 0, y: 0, width: windowImage.width, height: windowImage.height)
        let insetScreenFrame = screen.frame.insetBy(dx: frame.width / 2, dy: 0)
        let percentage = ((frame.midX - insetScreenFrame.minX) / insetScreenFrame.width).clamped(to: 0...1)
        let cropRect: CGRect
        if #available(macOS 26.0, *) {
            let scale = imageBounds.width / screen.frame.width
            let x = (frame.midX - screen.frame.minX) * scale
            cropRect = CGRect(x: x - 50 * scale, y: 0, width: 100 * scale, height: max(1, scale))
                .integral.intersection(imageBounds)
        } else {
            cropRect = CGRect(x: imageBounds.width * percentage, y: 0, width: 0, height: 1)
                .insetBy(dx: -50, dy: 0)
                .intersection(imageBounds)
        }

        guard
            let croppedImage = windowImage.cropping(to: cropRect),
            let averageColor = croppedImage.averageColor()
        else {
            colorInfo = nil
            return
        }

        let source: MenuBarAverageColorInfo.Source
        if #available(macOS 26.0, *) {
            source = .desktopWallpaper
        } else {
            source = .menuBarWindow
        }
        colorInfo = MenuBarAverageColorInfo(color: averageColor, source: source)
    }

    @MainActor
    func seedColorInfoIfNeeded(_ info: MenuBarAverageColorInfo?) {
        if colorInfo == nil, let info {
            colorInfo = info
        }
    }

    @MainActor
    func updateAllProperties(with frame: CGRect, screen: NSScreen) async {
        if #available(macOS 26.0, *) {
            await updateWallpaperImage(for: screen)
        } else {
            updateWindowImage(for: screen)
        }
        updateColorInfo(with: frame, screen: screen)
    }
}
