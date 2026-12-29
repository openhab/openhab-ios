// Copyright (c) 2010-2026 Contributors to the openHAB project
//
// See the NOTICE file(s) distributed with this work for additional
// information.
//
// This program and the accompanying materials are made available under the
// terms of the Eclipse Public License 2.0 which is available at
// http://www.eclipse.org/legal/epl-2.0
//
// SPDX-License-Identifier: EPL-2.0

import Observation
import SFSafeSymbols
import SwiftUI

/// What Main UI's voice dialog is doing. The bar keeps a button's content once it has drawn it,
/// so the voice button reads this instead of its action, and redraws on its own.
@MainActor @Observable
final class MainUIVoice {
    /// From the voice button in the latest `navbar.state`.
    var info: OHBridgeVoice? {
        // so the next listen doesn't start from the last one's level
        didSet {
            if info?.followsLevel != true {
                level = 0
            }
        }
    }

    /// The sound level, from 0 to 1.
    var level: Double = 0

    /// The voice button's colour on a vertical bar.
    var barTint: Color? {
        guard let info, info.isActive || info.wakeWord else { return nil }
        return info.iconColor
    }
}

/// Tints the voice button for a vertical bar, which draws its items in the button's tint and ignores
/// the label's colours. Reads the model itself, as the bar does not rebuild its items when the voice
/// dialog changes.
struct VoiceTinted<Content: View>: View {
    let model: MainUIVoice
    let enabled: Bool
    @ViewBuilder let content: Content

    var body: some View {
        content.tint(enabled ? model.barTint : nil)
    }
}

/// Main UI's voice button, drawn like Main UI draws it: the symbol shows the state, a ring shows
/// while the dialog runs, and the ring grows and glows with the sound while it listens or speaks.
/// While it thinks the ring turns.
struct OHBridgeVoiceLabel: View {
    let model: MainUIVoice
    /// What VoiceOver reads, and the title on a vertical bar.
    let title: String
    /// A vertical bar wants a symbol and a title, without the ring.
    var vertical = false
    var size: CGFloat = 24

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var voice: OHBridgeVoice {
        model.info ?? OHBridgeVoice(state: "idle", wakeWord: false)
    }

    var body: some View {
        Group {
            if vertical {
                verticalLabel
            } else {
                button
            }
        }
        .accessibilityValue(voice.stateDescription)
    }

    /// A vertical bar has no room for the ring, so the symbol pulses while the dialog runs. Its colour
    /// comes from `VoiceTinted`.
    private var verticalLabel: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemSymbol: voice.symbol)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: voice.isActive && !reduceMotion)
        }
    }

    private var button: some View {
        Image(systemSymbol: voice.symbol)
            .font(.system(size: size * 0.85))
            .foregroundStyle(voice.isActive || voice.wakeWord ? AnyShapeStyle(voice.iconColor) : AnyShapeStyle(.primary))
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, value: reduceMotion ? "" : voice.state)
            .frame(width: size, height: size)
            .background {
                if voice.isActive {
                    ring
                }
            }
    }

    private var ring: some View {
        let sound = voice.followsLevel && !reduceMotion ? model.level : 0
        return TimelineView(.animation(paused: voice.state != "thinking" || reduceMotion)) { context in
            Circle()
                .strokeBorder(voice.ringColor, style: StrokeStyle(lineWidth: 2, dash: voice.state == "thinking" ? [size * 0.5, size * 0.25] : []))
                .rotationEffect(voice.state == "thinking" && !reduceMotion ? turn(at: context.date) : .zero)
        }
        .frame(width: size + 8, height: size + 8)
        .scaleEffect(1 + 0.25 * sound)
        .shadow(color: voice.ringColor, radius: 3 + 7 * sound)
        .animation(.linear(duration: 0.07), value: sound)
        .transition(.scale(scale: 0.5).combined(with: .opacity))
    }

    /// One turn a second.
    private func turn(at date: Date) -> Angle {
        .degrees(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360)
    }
}

extension OHBridgeVoice {
    /// Main UI's voice colours. A toolbar draws `.tint` in its plain foreground colour, so these are fixed.
    private static let blue = Color(red: 0x1F / 255, green: 0x6B / 255, blue: 0xFF / 255)
    private static let cyan = Color(red: 0, green: 0xD5 / 255, blue: 0xFF / 255)

    /// The same icons as Main UI's voice button.
    var symbol: SFSymbol {
        switch state {
        case "offline": .microphoneSlashFill
        case "triggered", "listening": .microphoneCircleFill
        case "speaking": .speakerWave2Fill
        default: .microphoneCircle
        }
    }

    var iconColor: Color {
        state == "speaking" ? Self.cyan : Self.blue
    }

    var ringColor: Color {
        state == "speaking" || state == "thinking" ? Self.cyan : Self.blue
    }

    /// The dialog is running, and the ring around the button shows.
    var isActive: Bool {
        ["triggered", "listening", "thinking", "speaking"].contains(state)
    }

    /// What VoiceOver reads for the state.
    var stateDescription: String {
        switch state {
        case "offline": String(localized: "Offline")
        case "triggered", "listening": String(localized: "Listening")
        case "thinking": String(localized: "Thinking")
        case "speaking": String(localized: "Speaking")
        default: String(localized: "Ready")
        }
    }
}

#if DEBUG

#Preview("Voice button") {
    HStack(spacing: 24) {
        ForEach(["offline", "idle", "triggered", "listening", "thinking", "speaking"], id: \.self) { state in
            OHBridgeVoiceLabel(model: previewVoice(state), title: state)
        }
    }
    .padding()
}

@MainActor
private func previewVoice(_ state: String) -> MainUIVoice {
    let model = MainUIVoice()
    model.info = OHBridgeVoice(state: state, wakeWord: state == "idle")
    model.level = 0.6
    return model
}

#endif
