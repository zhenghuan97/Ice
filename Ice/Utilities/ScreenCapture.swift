//
//  ScreenCapture.swift
//  Ice
//

import Cocoa
import os
import ScreenCaptureKit

/// A namespace for screen capture operations.
enum ScreenCapture {
    struct WindowCapture {
        let image: CGImage
        let windowFrame: CGRect
        let scale: CGFloat

        /// Crops a Quartz screen-space rectangle in the captured image's pixel space.
        func crop(to frame: CGRect) -> CGImage? {
            let intersection = frame.intersection(windowFrame)
            guard !intersection.isEmpty else {
                return nil
            }
            let minX = floor((intersection.minX - windowFrame.minX) * scale)
            let minY = floor((intersection.minY - windowFrame.minY) * scale)
            let maxX = ceil((intersection.maxX - windowFrame.minX) * scale)
            let maxY = ceil((intersection.maxY - windowFrame.minY) * scale)
            let pixels = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard !pixels.isEmpty else {
                return nil
            }
            return image.cropping(to: pixels)
        }
    }

    /// Returns a Boolean value that indicates whether the app has been granted screen capture permissions.
    static func checkPermissions() -> Bool {
        if #available(macOS 26.0, *) {
            if CGPreflightScreenCaptureAccess() {
                return true
            }
            // Preflight can still reflect the original grant while the app is running.
            // Unlike synthetic AX titles, other processes' Quartz window titles require permission.
            return WindowInfo.getOnScreenWindows(excludeDesktopWindows: true).contains {
                $0.ownerPID != ProcessInfo.processInfo.processIdentifier &&
                    $0.layer == CGWindowLevelForKey(.normalWindow) &&
                    !$0.isWindowServerWindow && $0.title?.isEmpty == false
            }
        }

        for item in MenuBarItem.getWindowItems(onScreenOnly: false, activeSpaceOnly: true) {
            // Don't check items owned by Ice.
            if item.owningApplication == .current {
                continue
            }
            return item.title != nil
        }
        // CGPreflightScreenCaptureAccess() only returns an initial value for whether the app
        // has permissions, but we can use it as a fallback.
        return CGPreflightScreenCaptureAccess()
    }

    /// Returns a Boolean value that indicates whether the app has been granted screen capture permissions.
    ///
    /// The first time this function is called, the permissions state is computed, cached, and returned.
    /// Subsequent calls either return the cached value, or recompute the permissions state before caching
    /// and returning it.
    static func cachedCheckPermissions(reset: Bool = false) -> Bool {
        let now = Date.now
        let cached = permissionCache.withLock { $0 }
        if let cached {
            if !reset {
                return cached.granted
            }
            if cached.granted && now.timeIntervalSince(cached.checkedAt) < 2 {
                return true
            }
        }

        let result = checkPermissions()
        permissionCache.withLock { $0 = PermissionCacheEntry(granted: result, checkedAt: now) }
        return result
    }

    private struct PermissionCacheEntry {
        let granted: Bool
        let checkedAt: Date
    }

    private static let permissionCache = OSAllocatedUnfairLock<PermissionCacheEntry?>(initialState: nil)

    /// Requests screen capture permissions.
    static func requestPermissions() {
        if #available(macOS 15.0, *) {
            // CGRequestScreenCaptureAccess() is broken on macOS 15. SCShareableContent requires
            // screen capture permissions, and triggers a request if the user doesn't have them.
            SCShareableContent.getWithCompletionHandler { _, _ in }
        } else {
            CGRequestScreenCaptureAccess()
        }
    }

    @available(macOS 26.0, *)
    static func captureMenuBarAgentImage(for displayID: CGDirectDisplayID) async -> WindowCapture? {
        let displayBounds = CGDisplayBounds(displayID)
        let scale = await backingScale(for: displayID)
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
            return nil
        }

        let menuBars = content.windows.filter {
            $0.windowLayer == kCGMainMenuWindowLevel &&
                $0.frame.minY == displayBounds.minY && displayBounds.contains($0.frame)
        }
        let agent = menuBars.filter { $0.owningApplication?.bundleIdentifier == "com.apple.MenuBarAgent" }
            .sorted { $0.isOnScreen && !$1.isOnScreen }
            .first
        let windowServerID = WindowInfo.getMenuBarWindow(for: displayID)?.windowID
        let windowServer = menuBars.first { $0.title == "Menubar" && $0.windowID == windowServerID }
        for window in [agent, windowServer].compactMap({ $0 }) {
            if
                let capture = await capture(window: window, frame: window.frame, scale: scale),
                let image = removeAlphaFloor(from: capture.image)
            {
                return WindowCapture(image: image, windowFrame: capture.windowFrame, scale: capture.scale)
            }
        }
        return nil
    }

    @available(macOS 26.0, *)
    static func captureWallpaperStrip(for displayID: CGDirectDisplayID) async -> WindowCapture? {
        guard checkPermissions() else {
            return nil
        }
        let displayBounds = CGDisplayBounds(displayID)
        let scale = await backingScale(for: displayID)
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
            return nil
        }

        let menuBarHeight = WindowInfo.getMenuBarWindow(for: displayID)?.frame.height ?? NSStatusBar.system.thickness
        let strip = CGRect(x: displayBounds.minX, y: displayBounds.minY, width: displayBounds.width, height: menuBarHeight)
        let wallpapers = content.windows.filter { window in
            let app = window.owningApplication
            return (app?.bundleIdentifier == "com.apple.dock" || app?.bundleIdentifier == "com.apple.WindowManager") &&
                window.title?.hasPrefix("Wallpaper") == true && window.frame.contains(strip)
        }
        for window in wallpapers.sorted(by: { $0.isOnScreen && !$1.isOnScreen }) {
            if let capture = await capture(window: window, frame: strip, scale: scale) {
                return capture
            }
        }
        return nil
    }

    /// MenuBarAgent can encode its clear background as premultiplied alpha 1/255.
    private static func removeAlphaFloor(from image: CGImage) -> CGImage? {
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard
            let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * MemoryLayout<UInt32>.stride,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ),
            let pixels = context.data?.assumingMemoryBound(to: UInt32.self)
        else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var hasForeground = false
        for index in 0..<(image.width * image.height) {
            if pixels[index] >> 24 <= 1 {
                pixels[index] = 0
            } else {
                hasForeground = true
            }
        }
        return hasForeground ? context.makeImage() : nil
    }

    @MainActor
    private static func backingScale(for displayID: CGDirectDisplayID) -> CGFloat {
        NSScreen.screens.first { $0.displayID == displayID }?.backingScaleFactor ?? 1
    }

    private static func capture(window: SCWindow, frame: CGRect, scale: CGFloat) async -> WindowCapture? {
        guard !frame.isEmpty else {
            return nil
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.width = Int((frame.width * scale).rounded())
        configuration.height = Int((frame.height * scale).rounded())
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let clear = CGColor(gray: 0, alpha: 0)
        defer { withExtendedLifetime(clear) {} }
        configuration.backgroundColor = clear
        if frame != window.frame {
            configuration.sourceRect = frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
        }

        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else {
            return nil
        }
        return WindowCapture(image: image, windowFrame: frame, scale: scale)
    }

    /// Captures a composite image of an array of windows.
    ///
    /// - Parameters:
    ///   - windowIDs: The identifiers of the windows to capture.
    ///   - screenBounds: The bounds to capture. Pass `nil` to capture the minimum rectangle that encloses the windows.
    ///   - option: Options that specify the image to be captured.
    static func captureWindows(_ windowIDs: [CGWindowID], screenBounds: CGRect? = nil, option: CGWindowImageOption = []) -> CGImage? {
        let pointer = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: windowIDs.count)
        for (index, windowID) in windowIDs.enumerated() {
            pointer[index] = UnsafeRawPointer(bitPattern: UInt(windowID))
        }
        defer { pointer.deallocate() }
        guard let windowArray = CFArrayCreate(kCFAllocatorDefault, pointer, windowIDs.count, nil) else {
            return nil
        }
        return .windowListImage(from: screenBounds ?? .null, windowArray: windowArray, imageOption: option)
    }

    /// Captures an image of a window.
    ///
    /// - Parameters:
    ///   - windowID: The identifier of the window to capture.
    ///   - screenBounds: The bounds to capture. Pass `nil` to capture the minimum rectangle that encloses the window.
    ///   - option: Options that specify the image to be captured.
    static func captureWindow(_ windowID: CGWindowID, screenBounds: CGRect? = nil, option: CGWindowImageOption = []) -> CGImage? {
        captureWindows([windowID], screenBounds: screenBounds, option: option)
    }
}

/// A protocol used to suppress deprecation warnings for the `CGWindowList` screen capture APIs.
///
/// ScreenCaptureKit doesn't support capturing composite images of offscreen menu bar items, but
/// this should be replaced once it does.
private protocol WindowListImage {
    init?(windowListFromArrayScreenBounds: CGRect, windowArray: CFArray, imageOption: CGWindowImageOption)
}

private extension WindowListImage {
    static func windowListImage(from screenBounds: CGRect, windowArray: CFArray, imageOption: CGWindowImageOption) -> Self? {
        Self(windowListFromArrayScreenBounds: screenBounds, windowArray: windowArray, imageOption: imageOption)
    }
}

extension CGImage: WindowListImage { }
