//
//  RemoveSidebarToggle.swift
//  Ice
//

import SwiftUI

extension View {
    /// Removes the sidebar toggle button from the toolbar.
    @ViewBuilder
    func removeSidebarToggle() -> some View {
        if #available(macOS 26.0, *) {
            toolbar(removing: .sidebarToggle)
        } else {
            toolbar(removing: .sidebarToggle)
                .toolbar {
                    Color.clear
                }
        }
    }
}
