//
//  MenuBarAppearanceManager.swift
//  Ice
//

import Cocoa
import Combine

/// A manager for the appearance of the menu bar.
@MainActor
final class MenuBarAppearanceManager: ObservableObject {
    /// The current menu bar appearance configuration.
    @Published var configuration: MenuBarAppearanceConfigurationV2 = .defaultConfiguration

    /// The currently previewed partial configuration.
    @Published var previewConfiguration: MenuBarAppearancePartialConfiguration?

    /// The shared app state.
    private weak var appState: AppState?

    /// Encoder for UserDefaults values.
    private let encoder = JSONEncoder()

    /// Decoder for UserDefaults values.
    private let decoder = JSONDecoder()

    /// Storage for internal observers.
    private var cancellables = Set<AnyCancellable>()

    /// Background task for encoding and persisting configuration changes.
    private var persistenceTask: Task<Void, Never>?

    /// Whether the current configuration has unpersisted changes.
    private var hasPendingPersistence = false

    /// The currently managed menu bar overlay panels.
    private(set) var overlayPanels = Set<MenuBarOverlayPanel>()

    /// The amount to inset the menu bar if called for by the configuration.
    let menuBarInsetAmount: CGFloat = 5

    /// Creates a manager with the given app state.
    init(appState: AppState) {
        self.appState = appState
    }

    /// Performs initial setup of the manager.
    func performSetup() {
        loadInitialState()
        configureCancellables()
    }

    /// Loads the initial values for the configuration.
    private func loadInitialState() {
        do {
            if let data = Defaults.data(forKey: .menuBarAppearanceConfigurationV2) {
                configuration = try decoder.decode(MenuBarAppearanceConfigurationV2.self, from: data)
            }
        } catch {
            Logger.appearanceManager.error("Error decoding configuration: \(error)")
        }
    }

    /// Configures the internal observers for the manager.
    private func configureCancellables() {
        var c = Set<AnyCancellable>()

        NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: 0.1, scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else {
                    return
                }
                closeOverlayPanels()
                configureOverlayPanels(with: configuration, preview: previewConfiguration)
            }
            .store(in: &c)

        $configuration
            .dropFirst()
            .sink { [weak self] _ in
                self?.hasPendingPersistence = true
            }
            .store(in: &c)

        $configuration
            .dropFirst()
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] configuration in
                self?.persistConfigurationAsync(configuration)
            }
            .store(in: &c)

        NotificationCenter.default
            .publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                self?.flushConfiguration()
            }
            .store(in: &c)

        Publishers.CombineLatest($configuration, $previewConfiguration)
            .sink { [weak self] configuration, previewConfiguration in
                self?.syncOverlayPanels(with: configuration, preview: previewConfiguration)
            }
            .store(in: &c)

        Publishers.Merge(
            DistributedNotificationCenter.default()
                .publisher(for: DistributedNotificationCenter.interfaceThemeChangedNotification)
                .mapToVoid(),
            NSApp.publisher(for: \.effectiveAppearance)
                .dropFirst()
                .mapToVoid()
        )
        .debounce(for: 0.05, scheduler: DispatchQueue.main)
        .sink { [weak self] in
            guard let self, configuration.isDynamic else {
                return
            }
            syncOverlayPanels(with: configuration, preview: previewConfiguration)
            for panel in overlayPanels {
                panel.contentView?.needsDisplay = true
            }
        }
        .store(in: &c)

        cancellables = c
    }

    private func syncOverlayPanels(
        with configuration: MenuBarAppearanceConfigurationV2,
        preview: MenuBarAppearancePartialConfiguration?
    ) {
        if needsOverlayPanels(for: configuration, preview: preview) {
            if overlayPanels.isEmpty {
                configureOverlayPanels(with: configuration, preview: preview)
            }
        } else if !overlayPanels.isEmpty {
            closeOverlayPanels()
        }
    }

    /// Encodes and persists the given configuration off the main thread.
    private func persistConfigurationAsync(_ configuration: MenuBarAppearanceConfigurationV2) {
        persistenceTask?.cancel()
        persistenceTask = Task { [weak self] in
            let dataResult: Result<Data, Error> = await Task.detached(priority: .utility) {
                let encoder = JSONEncoder()
                return Result { try encoder.encode(configuration) }
            }.value
            guard let self, !Task.isCancelled else {
                return
            }
            switch dataResult {
            case .success(let data):
                Defaults.set(data, forKey: .menuBarAppearanceConfigurationV2)
                if self.configuration == configuration {
                    hasPendingPersistence = false
                }
            case .failure(let error):
                Logger.appearanceManager.error("Error encoding configuration: \(error)")
            }
        }
    }

    /// Synchronously flushes any pending appearance configuration changes to disk.
    func flushConfiguration() {
        guard hasPendingPersistence else {
            return
        }
        persistenceTask?.cancel()
        persistenceTask = nil
        do {
            let data = try encoder.encode(configuration)
            Defaults.set(data, forKey: .menuBarAppearanceConfigurationV2)
            hasPendingPersistence = false
        } catch {
            Logger.appearanceManager.error("Error encoding configuration: \(error)")
        }
    }

    /// Returns a Boolean value that indicates whether a set of overlay panels
    /// is needed for the given configuration.
    private func needsOverlayPanels(
        for configuration: MenuBarAppearanceConfigurationV2,
        preview: MenuBarAppearancePartialConfiguration? = nil
    ) -> Bool {
        let active = preview ?? configuration.current
        if active.hasVisualStyle {
            return true
        }
        guard configuration.shapeKind != .none else {
            return false
        }
        if configuration.isDynamic {
            let otherHasVisualStyle = if preview != nil {
                configuration.lightModeConfiguration.hasVisualStyle ||
                    configuration.darkModeConfiguration.hasVisualStyle
            } else {
                switch SystemAppearance.current {
                case .light: configuration.darkModeConfiguration.hasVisualStyle
                case .dark: configuration.lightModeConfiguration.hasVisualStyle
                }
            }
            if otherHasVisualStyle {
                return false
            }
        }
        return true
    }

    /// Closes and removes all currently active overlay panels.
    private func closeOverlayPanels() {
        guard !overlayPanels.isEmpty else { return }
        let panels = overlayPanels
        overlayPanels.removeAll()
        for panel in panels {
            panel.orderOut(nil)
        }
        DispatchQueue.main.async {
            autoreleasepool {
                for panel in panels {
                    panel.close()
                }
            }
        }
    }

    /// Configures the manager's overlay panels, if required by the given configuration.
    private func configureOverlayPanels(
        with configuration: MenuBarAppearanceConfigurationV2,
        preview: MenuBarAppearancePartialConfiguration? = nil
    ) {
        guard
            let appState,
            needsOverlayPanels(for: configuration, preview: preview)
        else {
            closeOverlayPanels()
            return
        }

        var overlayPanels = Set<MenuBarOverlayPanel>()
        for screen in NSScreen.screens {
            let panel = autoreleasepool { MenuBarOverlayPanel(appState: appState, owningScreen: screen) }
            overlayPanels.insert(panel)
            panel.needsShow = true
        }

        self.overlayPanels = overlayPanels
    }

    /// Sets the value of ``MenuBarOverlayPanel/isDraggingMenuBarItem`` for each
    /// of the manager's overlay panels.
    func setIsDraggingMenuBarItem(_ isDragging: Bool) {
        for panel in overlayPanels {
            panel.isDraggingMenuBarItem = isDragging
        }
    }
}

// MARK: MenuBarAppearanceManager: BindingExposable
extension MenuBarAppearanceManager: BindingExposable { }

// MARK: - Logger
private extension Logger {
    /// The logger to use for the menu bar appearance manager.
    static let appearanceManager = Logger(category: "MenuBarAppearanceManager")
}
