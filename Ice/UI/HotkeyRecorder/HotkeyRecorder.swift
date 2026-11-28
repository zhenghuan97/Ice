//
//  HotkeyRecorder.swift
//  Ice
//

import SwiftUI

struct HotkeyRecorder: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: HotkeyRecorderModel
    @ObservedObject var hotkey: Hotkey
    let bindings: [Hotkey]

    private var isRecording: Bool {
        model.recording === hotkey
    }

    private var activeFeedback: HotkeyRecorderModel.Feedback? {
        guard let feedback = model.feedback, feedback.target === hotkey else {
            return nil
        }
        return feedback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            IceLabeledContent(hotkey.action.recorderTitle) {
                HStack(spacing: 1) {
                    Button {
                        model.startRecording(hotkey, among: bindings)
                    } label: {
                        leadingLabel
                            .padding(.horizontal, 10)
                            .frame(minWidth: isRecording ? 168 : 112, minHeight: 24)
                    }
                    Button {
                        if isRecording {
                            model.stopRecording(clearFeedback: true)
                        } else if hotkey.keyCombination != nil {
                            model.clearHotkey(hotkey)
                        } else {
                            model.startRecording(hotkey, among: bindings)
                        }
                    } label: {
                        Image(systemName: isRecording ? "escape" : (hotkey.keyCombination == nil ? "record.circle" : "xmark.circle.fill"))
                            .frame(width: 24, height: 24)
                    }
                    .accessibilityLabel(actionButtonAccessibilityLabel)
                    .help(actionButtonAccessibilityLabel)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .background(
                    Color.accentColor.opacity(isRecording ? (colorScheme == .dark ? 0.2 : 0.14) : 0),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(isRecording ? (colorScheme == .dark ? 0.95 : 0.9) : 0), lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }

            if let activeFeedback {
                feedbackView(for: activeFeedback)
            }
        }
    }

    private var actionButtonAccessibilityLabel: LocalizedStringKey {
        if isRecording {
            "Cancel recording"
        } else if hotkey.keyCombination == nil {
            "Record hotkey"
        } else {
            "Clear hotkey"
        }
    }

    @ViewBuilder
    private var leadingLabel: some View {
        if isRecording {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                Text("Press shortcut… (Esc to cancel)")
                    .foregroundStyle(Color.accentColor)
                    .fontWeight(.medium)
            }
        } else if let combination = hotkey.keyCombination {
            Text(verbatim: formattedShortcut(combination))
        } else {
            Text("Record Hotkey")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func feedbackView(for feedback: HotkeyRecorderModel.Feedback) -> some View {
        switch feedback {
        case .invalidCombination(_, let reason):
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.orange)
                Text(invalidReasonMessage(for: reason))
                    .font(.caption)
                    .foregroundStyle(colorScheme == .dark ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.1),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.orange.opacity(colorScheme == .dark ? 0.42 : 0.28), lineWidth: 1)
            }

        case .reservedBySystem(_, let combination):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Shortcut “\(formattedShortcut(combination))” is reserved by macOS. Please choose another combination.")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Dismiss") {
                    model.dismissFeedback()
                }
                .fixedSize()
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.1),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.orange.opacity(colorScheme == .dark ? 0.44 : 0.32), lineWidth: 1)
            }

        case .conflict(let conflict):
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shortcut “\(formattedShortcut(conflict.combination))” is already assigned to “\(Text(conflict.source.action.recorderTitle))”.")
                        .font(.caption.weight(.medium))
                    Text("Replacing it will clear the existing shortcut.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Button("Cancel", role: .cancel) {
                        model.dismissFeedback()
                    }
                    Button("Replace for New Action") {
                        model.replace(conflict)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .fixedSize()
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.12),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.orange.opacity(colorScheme == .dark ? 0.45 : 0.35), lineWidth: 1)
            }
        }
    }

    private func invalidReasonMessage(for reason: HotkeyRecorderModel.InvalidReason) -> LocalizedStringKey {
        switch reason {
        case .missingModifier:
            "Include at least one modifier key (⌘, ⌥, ⌃, or ⇧)."
        case .shiftOnly:
            "Shift alone cannot be used; combine it with ⌘, ⌥, or ⌃."
        }
    }

    private func formattedShortcut(_ combination: KeyCombination) -> String {
        combination.modifiers.symbolicValue + combination.key.stringValue.capitalized
    }
}
