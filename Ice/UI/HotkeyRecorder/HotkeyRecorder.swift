//
//  HotkeyRecorder.swift
//  Ice
//

import SwiftUI

struct HotkeyRecorder: View {
    @ObservedObject var model: HotkeyRecorderModel
    @ObservedObject var hotkey: Hotkey
    let bindings: [Hotkey]

    private var isRecording: Bool {
        model.recording === hotkey
    }

    var body: some View {
        IceLabeledContent(hotkey.action.recorderTitle) {
            HStack(spacing: 1) {
                Button {
                    model.startRecording(hotkey, among: bindings)
                } label: {
                    leadingLabel
                        .padding(.horizontal, 9)
                        .frame(minWidth: 107, minHeight: 24)
                }
                Button {
                    if isRecording {
                        model.stopRecording()
                    } else if hotkey.keyCombination != nil {
                        model.stopRecording()
                        hotkey.keyCombination = nil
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
            .frame(minWidth: 132)
            .fixedSize(horizontal: true, vertical: false)
            .background(Color.accentColor.opacity(isRecording ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.accentColor.opacity(isRecording ? 0.65 : 0))
                    .allowsHitTesting(false)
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
            Text("Type Hotkey")
        } else if let combination = hotkey.keyCombination {
            Text(verbatim: combination.modifiers.symbolicValue + combination.key.stringValue.capitalized)
        } else {
            Text("Record Hotkey")
        }
    }
}
