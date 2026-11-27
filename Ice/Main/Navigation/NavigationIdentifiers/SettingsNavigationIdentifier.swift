//
//  SettingsNavigationIdentifier.swift
//  Ice
//

import SwiftUI

/// An identifier used for navigation in the settings interface.
enum SettingsNavigationIdentifier: String, NavigationIdentifier {
    case general = "General"
    case menuBarLayout = "Menu Bar Layout"
    case menuBarAppearance = "Menu Bar Appearance"
    case hotkeys = "Hotkeys"
    case advanced = "Advanced"
    case about = "About"

    var localized: LocalizedStringKey {
        switch self {
        case .general: LocalizedStringKey("General")
        case .menuBarLayout: LocalizedStringKey("Menu Bar Layout")
        case .menuBarAppearance: LocalizedStringKey("Menu Bar Appearance")
        case .hotkeys: LocalizedStringKey("Hotkeys")
        case .advanced: LocalizedStringKey("Advanced")
        case .about: LocalizedStringKey("About")
        }
    }
}
