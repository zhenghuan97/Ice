//
//  MenuBarAppearancePreviewCanvas.swift
//  Ice
//

import SwiftUI

struct MenuBarAppearancePreviewCanvas: View {
    @Environment(\.colorScheme) private var colorScheme
    let configuration: MenuBarAppearanceConfigurationV2
    let partial: MenuBarAppearancePartialConfiguration
    let inset: CGFloat
    @Binding var darkWallpaper: Bool
    var isThumbnail = false
    @State private var notch = false
    @State private var leadingWidth: CGFloat = 120
    @State private var trailingWidth: CGFloat = 96

    var body: some View {
        VStack(spacing: 0) {
            if !isThumbnail {
                HStack(spacing: 8) {
                    Text("Menu Bar Preview")
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Picker(selection: $darkWallpaper) {
                        Label("Light Wallpaper", systemImage: "sun.max").tag(false)
                        Label("Dark Wallpaper", systemImage: "moon.fill").tag(true)
                    } label: {
                        Text("Wallpaper")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .fixedSize()
                    previewToggle("Simulate Notch", symbol: "laptopcomputer", isOn: $notch)
                        .fixedSize()
                }
                .padding(10)
            }
            Group {
                if isThumbnail {
                    thumbnail
                } else {
                    ZStack(alignment: .top) {
                        wallpaper
                        menuBar.frame(height: notch ? 36 : 26)
                    }
                }
            }
            .accessibilityHidden(true)
            .frame(height: isThumbnail ? 42 : 70)
            if !isThumbnail {
                Text("Changes appear here immediately and apply to the menu bar at the top of your screen.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(colorScheme == .dark ? 0.18 : 0.12), lineWidth: 0.75)
        }
    }

    private func previewToggle(_ title: LocalizedStringKey, symbol: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label(title, systemImage: symbol)
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .help(title)
    }

    private var wallpaper: some View {
        let isDark = darkWallpaper
        return ZStack {
            LinearGradient(
                colors: isDark ? [Color.indigo, Color.black] : [Color.mint, Color.cyan.opacity(0.5)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Canvas(rendersAsynchronously: true) { context, size in
                for layer in 0..<3 {
                    let w = size.width
                    let h = size.height
                    let y = h * (0.42 + CGFloat(layer) * 0.21)
                    var ridge = Path()
                    ridge.move(to: CGPoint(x: 0, y: y))
                    ridge.addCurve(
                        to: CGPoint(x: w, y: y - h * 0.2),
                        control1: CGPoint(x: w * 0.32, y: y + h * 0.85),
                        control2: CGPoint(x: w * 0.6, y: y - h * 0.7)
                    )
                    ridge.addLine(to: CGPoint(x: w, y: h))
                    ridge.addLine(to: CGPoint(x: 0, y: h))
                    ridge.closeSubpath()
                    context.fill(ridge, with: .color((isDark ? Color.indigo : Color.teal).opacity(0.35)))
                }
            }
        }
    }

    private var thumbnail: some View {
        let isDark = darkWallpaper
        let configuration = configuration
        let partial = partial
        let inset = inset
        return Canvas(rendersAsynchronously: true) { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let bar = CGRect(x: 0, y: 0, width: size.width, height: 21)
            let path = Self.barPath(
                in: bar,
                configuration: configuration,
                inset: inset,
                notch: false,
                leadingWidth: 16,
                trailingWidth: 28
            )
            let background = isDark ? [Color.indigo, .black] : [Color.mint, .cyan.opacity(0.5)]
            context.fill(Path(bounds), with: .linearGradient(Gradient(colors: background), startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            var barContext = context
            barContext.clip(to: path)
            barContext.fill(path, with: .color(isDark ? .black.opacity(0.38) : .white.opacity(0.42)))
            switch partial.tintKind {
            case .none:
                break
            case .solid:
                barContext.fill(path, with: .color(Color(cgColor: partial.tintColor).opacity(0.2)))
            case .gradient:
                let stops = partial.tintGradient.sortedStops.map {
                    Gradient.Stop(color: Color(cgColor: $0.color).opacity(0.2), location: $0.location)
                }
                barContext.fill(path, with: .linearGradient(Gradient(stops: stops), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
            }
            if partial.hasBorder {
                let color = Color(cgColor: partial.borderColor)
                if configuration.shapeKind == .none {
                    let line = CGRect(x: 0, y: bar.maxY - partial.borderWidth, width: bar.width, height: partial.borderWidth)
                    barContext.fill(Path(line), with: .color(color))
                } else {
                    barContext.stroke(path, with: .color(color), lineWidth: partial.borderWidth * 2)
                }
            }
            let color = isDark ? Color.white : .black
            for (symbol, x) in [("apple.logo", 15.0), ("wifi", size.width - 30), ("battery.75percent", size.width - 15)] {
                var icon = context.resolve(Image(systemName: symbol))
                icon.shading = .color(color)
                let frame = CGRect(x: x - 5, y: bar.midY - 4, width: 10, height: 8)
                context.draw(icon, in: frame)
            }
        }
    }

    private var menuBar: some View {
        ZStack(alignment: .top) {
            GeometryReader { geometry in
                let path = barPath(in: CGRect(origin: .zero, size: geometry.size))
                path.fill(darkWallpaper ? Color.black.opacity(0.38) : Color.white.opacity(0.42))
                    .shadow(color: partial.hasShadow ? .black.opacity(0.5) : .clear, radius: 5, y: 2)
                Group {
                    switch partial.tintKind {
                    case .none: Color.clear
                    case .solid: Color(cgColor: partial.tintColor).opacity(0.2)
                    case .gradient: partial.tintGradient.withAlphaComponent(0.2)
                    }
                }
                .clipShape(path)
                if partial.hasBorder {
                    let color = Color(cgColor: partial.borderColor)
                    if configuration.shapeKind == .none {
                        Rectangle().fill(color)
                            .frame(height: partial.borderWidth)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    } else {
                        path.stroke(color, lineWidth: partial.borderWidth * 2).clipShape(path)
                    }
                }
            }
            HStack {
                if configuration.shapeKind == .split {
                    leadingItems.onFrameChange { frame in
                        if abs(leadingWidth - frame.width) > 0.5 {
                            leadingWidth = frame.width
                        }
                    }
                    Spacer()
                    trailingItems.onFrameChange { frame in
                        if abs(trailingWidth - frame.width) > 0.5 {
                            trailingWidth = frame.width
                        }
                    }
                } else {
                    leadingItems
                    Spacer()
                    trailingItems
                }
            }
            .font(.caption)
            .lineLimit(1)
            .foregroundStyle(darkWallpaper ? Color.white : Color.black)
            .padding(.horizontal, 13)
            .frame(maxHeight: .infinity)
            if notch {
                UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6)
                    .fill(.black)
                    .frame(width: 56, height: 18)
            }
        }
    }

    private var leadingItems: some View {
        HStack(spacing: 8) {
            Image(systemName: "apple.logo")
            Text("Finder").bold()
            Text("File")
        }
    }

    private var trailingItems: some View {
        HStack(spacing: 7) {
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            Text(verbatim: "9:41").monospacedDigit()
        }
    }

    private func barPath(in rect: CGRect) -> Path {
        Self.barPath(
            in: rect,
            configuration: configuration,
            inset: inset,
            notch: notch,
            leadingWidth: isThumbnail ? 16 : leadingWidth,
            trailingWidth: isThumbnail ? 28 : trailingWidth
        )
    }

    private static func barPath(
        in rect: CGRect,
        configuration: MenuBarAppearanceConfigurationV2,
        inset: CGFloat,
        notch: Bool,
        leadingWidth: CGFloat,
        trailingWidth: CGFloat
    ) -> Path {
        let margin = notch ? (configuration.isInset ? inset : 0) : 1
        func segment(_ bounds: CGRect, info: MenuBarFullShapeInfo) -> Path {
            let leading = info.leadingEndCap == .round
            let trailing = info.trailingEndCap == .round
            var bounds = bounds.insetBy(dx: 0, dy: margin)
            if leading && (!notch || bounds.minX == rect.minX) {
                bounds.origin.x += margin
                bounds.size.width -= margin
            }
            if trailing && (!notch || bounds.maxX == rect.maxX) {
                bounds.size.width -= margin
            }
            let radius = bounds.height / 2
            return UnevenRoundedRectangle(
                topLeadingRadius: leading ? radius : 0,
                bottomLeadingRadius: leading ? radius : 0,
                bottomTrailingRadius: trailing ? radius : 0,
                topTrailingRadius: trailing ? radius : 0,
                style: .circular
            ).path(in: bounds)
        }
        switch configuration.shapeKind {
        case .none:
            return Path(rect)
        case .full:
            return segment(rect, info: configuration.fullShapeInfo)
        case .split:
            let split = configuration.splitShapeInfo
            let left = rect.divided(atDistance: leadingWidth + 26, from: .minXEdge).slice
            let right = rect.divided(atDistance: trailingWidth + 26, from: .maxXEdge).slice
            if left.intersects(right) {
                return segment(rect, info: MenuBarFullShapeInfo(leadingEndCap: split.leading.leadingEndCap, trailingEndCap: split.trailing.trailingEndCap))
            }
            var path = segment(left, info: split.leading)
            path.addPath(segment(right, info: split.trailing))
            return path
        }
    }
}
