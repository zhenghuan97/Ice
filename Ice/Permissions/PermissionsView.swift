//
//  PermissionsView.swift
//  Ice
//

import SwiftUI

struct PermissionsView: View {
    @EnvironmentObject var permissionsManager: PermissionsManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow

    private var continueButtonText: LocalizedStringKey {
        permissionsManager.permissionsState == .hasRequiredPermissions ? "Continue in Limited Mode" : "Continue"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    headerView
                    ForEach(permissionsManager.allPermissions) { permission in
                        PermissionCard(permission: permission) {
                            request(permission)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack { footerButtons }
                VStack { footerButtons }
            }
            .controlSize(.large)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minWidth: 380, minHeight: 360)
    }

    private var headerView: some View {
        VStack(spacing: 7) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            Text("Welcome to Ice")
                .font(.largeTitle.bold())
            Text("Ice needs permission to manage the menu bar.")
                .foregroundStyle(.secondary)
            Label("Absolutely no personal information is collected or stored.", systemImage: "checkmark.shield.fill")
                .font(.callout)
                .foregroundStyle(.green)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(.green.opacity(colorScheme == .dark ? 0.16 : 0.09), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(.green.opacity(colorScheme == .dark ? 0.35 : 0.22), lineWidth: 0.5)
                }
        }
        .multilineTextAlignment(.center)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var footerButtons: some View {
        Button("Quit") { NSApp.terminate(nil) }
        Button {
            guard let appState = permissionsManager.appState else {
                return
            }
            appState.performSetup()
            appState.permissionsWindow?.close()
            appState.appDelegate?.openSettingsWindow()
        } label: {
            Text(continueButtonText)
        }
        .buttonStyle(.borderedProminent)
        .disabled(permissionsManager.permissionsState == .missingPermissions)
    }

    private func request(_ permission: Permission) {
        guard let appState = permissionsManager.appState else {
            return
        }
        permission.performRequest()
        Task {
            await permission.waitForPermission()
            appState.activate(withPolicy: .regular)
            openWindow(id: Constants.permissionsWindowID)
        }
    }
}

private struct PermissionCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var permission: Permission
    let request: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var requirement: LocalizedStringKey {
        permission.isRequired ? "Required" : "Optional"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(permission.title)
                    .font(.title3.bold())
                Spacer()
                Text(requirement)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.primary.opacity(colorScheme == .dark ? 0.1 : 0.06), in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(.primary.opacity(colorScheme == .dark ? 0.16 : 0.1), lineWidth: 0.5)
                    }
            }
            ForEach(permission.details, id: \.self) { detail in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(verbatim: "•")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(detail)
                }
            }
            if !permission.isRequired {
                Text("Ice can work in a limited mode without this permission.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if permission.hasPermission {
                Label("Permission Granted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
            } else {
                Button("Grant Permission", action: request)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    permission.hasPermission
                        ? Color.green.opacity(colorScheme == .dark ? 0.55 : 0.45)
                        : Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12)
                )
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: permission.hasPermission)
    }
}
