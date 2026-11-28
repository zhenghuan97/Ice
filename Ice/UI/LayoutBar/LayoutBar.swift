//
//  LayoutBar.swift
//  Ice
//

import SwiftUI

struct LayoutBar: View {
    private struct Representable: NSViewRepresentable {
        let appState: AppState
        let section: MenuBarSection
        let spacing: CGFloat

        @Binding var isTargeted: Bool

        func makeNSView(context: Context) -> LayoutBarScrollView {
            let view = LayoutBarScrollView(appState: appState, section: section, spacing: spacing)
            view.paddingView.onTargetChange = { isTargeted = $0 }
            return view
        }

        func updateNSView(_ nsView: LayoutBarScrollView, context: Context) {
            if nsView.spacing != spacing {
                nsView.spacing = spacing
            }
        }
    }

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var imageCache: MenuBarItemImageCache
    @EnvironmentObject var menuBarManager: MenuBarManager
    @EnvironmentObject var itemManager: MenuBarItemManager

    @State private var isTargeted = false

    let section: MenuBarSection
    let isEmpty: Bool
    let spacing: CGFloat

    private var backgroundShape: some InsettableShape {
        RoundedRectangle(cornerRadius: 9, style: .circular)
    }

    init(section: MenuBarSection, isEmpty: Bool, spacing: CGFloat = 0) {
        self.isEmpty = isEmpty
        self.section = section
        self.spacing = spacing
    }

    var body: some View {
        conditionalBody
            .frame(height: 50)
            .frame(maxWidth: .infinity)
            .layoutBarStyle(appState: appState, averageColorInfo: menuBarManager.averageColorInfo)
            .clipShape(backgroundShape)
            .overlay {
                ZStack {
                    let accent = Color(nsColor: .controlAccentColor)
                    backgroundShape.fill(accent.opacity(isTargeted ? 0.16 : 0))
                    backgroundShape.strokeBorder(
                        isTargeted ? accent : Color.secondary.opacity(0.45),
                        style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: isEmpty && !isTargeted ? [4, 4] : [])
                    )
                    if isEmpty && !isTargeted && itemManager.lastCacheError == nil {
                        Text("Drag icons here, or right-click an icon to move it to this section.")
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.horizontal, 10)
                    }
                }
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.15), value: isTargeted)
            }
    }

    private var sectionHasAccessibilityItems: Bool {
        itemManager.itemCache[section.name].contains { !$0.hasRealWindowID }
    }

    @ViewBuilder
    private var conditionalBody: some View {
        if !isEmpty && !sectionHasAccessibilityItems && imageCache.cacheFailed(for: section.name) {
            Text("Unable to display menu bar items")
                .foregroundStyle(menuBarManager.averageColorInfo?.color.brightness ?? 0 > 0.67 ? .black : .white)
        } else {
            Representable(appState: appState, section: section, spacing: spacing, isTargeted: $isTargeted)
        }
    }
}
