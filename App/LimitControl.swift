import SwiftUI

// What A and B do while the controller rolls the limit's value.
let limitWheelHints = [PadHint(buttons: [.a], label: "Set"), PadHint(buttons: [.b], label: "Cancel")]

// The download speed limit's two controls, in Settings and in Downloads: the switch, and beside it the value in the
// unit speeds show in, which a finger types on iOS's keyboard and the controller rolls digit by digit. Turning the
// switch on goes straight to the value, and the limit only changes once a value is set: leaving the value unset leaves
// the switch off.
struct LimitControl: View {
    @ObservedObject var service: SteamService
    let layout: SettingsLayout
    // Where the controller is on the controls, when it is on them, and the wheels while it rolls the value.
    let focus: LimitStop?
    let wheels: LimitWheels?
    // The keyboard is up for the value, or went down: the screen brings the controls above it.
    var typingChanged: (Bool) -> Void = { _ in }
    @State private var typing = false
    @State private var text = ""
    // The unit the value is being typed in.
    @State private var typingUnit = SpeedUnit.megabytes
    // The field held the keyboard once: only then does losing it set the value.
    @State private var held = false
    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    private var shownOn: Bool { service.limitOn || typing || wheels != nil }

    // The controller left on the value when it went away is on the switch.
    private var stop: LimitStop? { focus == .value && !shownOn ? .toggle : focus }

    var body: some View {
        let s = layout
        HStack(spacing: s(16)) {
            Button(action: toggle) {
                SettingsSwitch(on: shownOn, layout: s)
                    .padding(s(7))
                    .background { if stop == .toggle && wheels == nil { ControlRing(layout: s) } }
                    .contentShape(MinimumHit())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Limit download speed")
            if shownOn {
                value(s)
                    .transition(calm ? .opacity : .scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
            }
        }
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.8), value: shownOn)
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.8), value: typing)
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.8),
                   value: wheels == nil)
        .onChange(of: fieldFocused) { focused in
            if focused {
                held = true
            } else if typing && held {
                commit()
            }
        }
        .onChange(of: typing) { typingChanged($0) }
        .onDisappear {
            if typing { commit() }
        }
    }

    @ViewBuilder
    private func value(_ s: SettingsLayout) -> some View {
        if let wheels {
            LimitWheelsView(wheels: wheels, layout: s, calm: calm)
                .padding(.horizontal, s(18))
                .background(Capsule().fill(Color.white.opacity(0.095)))
                .padding(s(7))
                .background(ControlRing(layout: s))
                .transition(.opacity)
        } else if typing {
            HStack(spacing: s(12)) {
                TextField("", text: $text,
                          prompt: Text(typingUnit.tenths ? "0.0" : "0").foregroundColor(Color(hex: 0x6f7889)))
                    .keyboardType(typingUnit.tenths ? .decimalPad : .numberPad)
                    .focused($fieldFocused)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: s(120))
                    .onChange(of: text) { typed in
                        let kept = limitFieldText(typed, unit: typingUnit)
                        if kept != typed { text = kept }
                    }
                Text(typingUnit.title)
                    .foregroundStyle(Color(hex: 0xacb5c2))
                ValueButton(symbol: "checkmark", enabled: limitSteps(field: text, unit: typingUnit) != nil,
                            layout: s, action: commit)
                    .accessibilityLabel("Set")
                ValueButton(symbol: "xmark", enabled: true, layout: s, action: cancel)
                    .accessibilityLabel("Cancel")
            }
            .font(.system(size: s(30), weight: .semibold))
            .foregroundStyle(.white)
            .padding(.leading, s(26))
            .padding(.trailing, s(10))
            .frame(height: s(63))
            .background(Capsule().fill(Color.white.opacity(0.095)))
            .overlay(Capsule().strokeBorder(Color(hex: 0x279dff), lineWidth: s.line(3)))
            .padding(s(7))
            .transition(.opacity)
        } else {
            Button(action: edit) {
                ValuePill(layout: s, leading: 26, trailing: 26, spacing: 0) {
                    Text(limitTitle(service.limitValue, unit: service.speedUnit))
                        .monospacedDigit()
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
                .padding(s(7))
                .background { if stop == .value { ControlRing(layout: s) } }
                .contentShape(MinimumHit())
            }
            .buttonStyle(PressStyle())
            .animation(.easeInOut(duration: 0.2), value: limitTitle(service.limitValue, unit: service.speedUnit))
            .accessibilityLabel("Speed limit")
            .accessibilityValue(limitTitle(service.limitValue, unit: service.speedUnit))
            .transition(.opacity)
        }
    }

    // The switch by touch: off it goes, leaving any value being typed, or on it goes straight to the value, from the
    // last one set.
    private func toggle() {
        if typing {
            cancel()
            guard service.limitOn else { return }
        }
        if service.limitOn {
            Feedback.play(.toggle(on: false))
            service.turnDownloadLimitOff()
        } else {
            Feedback.play(.toggle(on: true))
            edit()
        }
    }

    private func edit() {
        typingUnit = service.speedUnit
        text = limitFieldStart(service.limitValue, unit: typingUnit)
        held = false
        typing = true
        // The field has to be on screen before it can take the keyboard.
        DispatchQueue.main.async { fieldFocused = true }
    }

    // Done, or leaving the field: a value sets the limit, and turns it on; nothing, or zero, leaves it as it was.
    private func commit() {
        typing = false
        fieldFocused = false
        guard let steps = limitSteps(field: text, unit: typingUnit) else { return }
        Feedback.play(.confirm)
        service.setDownloadLimit(bytes: limitBytes(steps: steps, unit: typingUnit, keeping: service.limitValue))
    }

    private func cancel() {
        typing = false
        fieldFocused = false
    }
}

// The ring around the control the controller is on.
private struct ControlRing: View {
    let layout: SettingsLayout

    var body: some View {
        let s = layout
        Capsule()
            .strokeBorder(LinearGradient(colors: [Color(hex: 0x4ff0f8), Color(hex: 0x2f8cf0)], startPoint: .leading,
                                         endPoint: .trailing), lineWidth: s(4))
            .background(Capsule().fill(Color(hex: 0x2f8cf0, opacity: 0.16)))
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

// Done or Cancel beside the field: iOS's number keyboard has no return key.
private struct ValueButton: View {
    let symbol: String
    let enabled: Bool
    let layout: SettingsLayout
    let action: () -> Void

    var body: some View {
        let s = layout
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: s(24), weight: .bold))
                .frame(width: s(48), height: s(48))
                .background(Circle().fill(Color.white.opacity(enabled ? 0.16 : 0.06)))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(HalfGapHit(gap: s(12)))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
    }
}

// Done and Cancel stand closer than a finger: each takes a finger's height of touches and half the gap beside it, so
// neither reaches over the other.
private struct HalfGapHit: Shape {
    let gap: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -gap / 2, dy: -CGFloat(hitPad(Double(rect.height)))))
    }
}

// The value as the controller rolls it: three digits, a point and a tenth in MB/s, four digits in Mbps, leading zeros
// dimmed, the digit it is on lit with its arrows. A digit rolls up into place as it goes up, and down as it goes down.
private struct LimitWheelsView: View {
    let wheels: LimitWheels
    let layout: SettingsLayout
    let calm: Bool

    var body: some View {
        let s = layout
        HStack(spacing: s(2)) {
            ForEach(0..<4, id: \.self) { index in
                if index == 3 && wheels.unit.tenths {
                    Text(".")
                        .font(.system(size: s(34), weight: .bold))
                }
                wheel(index, s)
            }
            Text(wheels.unit.title)
                .font(.system(size: s(26), weight: .semibold))
                .foregroundStyle(Color(hex: 0xacb5c2))
                .padding(.leading, s(10))
        }
        .foregroundStyle(.white)
        .animation(calm ? .easeOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.85),
                   value: wheels)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Speed limit")
        .accessibilityValue(limitTitle(limitBytes(steps: wheels.steps, unit: wheels.unit), unit: wheels.unit))
    }

    private func wheel(_ index: Int, _ s: SettingsLayout) -> some View {
        let lit = index == wheels.focus
        return VStack(spacing: s(2)) {
            Image(systemName: "chevron.up")
                .font(.system(size: s(16), weight: .bold))
                .opacity(lit ? 0.9 : 0)
            ZStack {
                Text("\(wheels.digits[index])")
                    .font(.system(size: s(34), weight: .bold).monospacedDigit())
                    .id(wheels.digits[index])
                    .transition(roll)
            }
            .frame(width: s(30), height: s(44))
            .clipped()
            .opacity(wheels.dimmed(index) ? 0.32 : 1)
            Image(systemName: "chevron.down")
                .font(.system(size: s(16), weight: .bold))
                .opacity(lit ? 0.9 : 0)
        }
        .padding(.horizontal, s(5))
        .background(RoundedRectangle(cornerRadius: s(10), style: .continuous)
            .fill(Color.white.opacity(lit ? 0.14 : 0)))
    }

    private var roll: AnyTransition {
        guard !calm else { return .opacity }
        let rising = wheels.turn >= 0
        return .asymmetric(insertion: .move(edge: rising ? .bottom : .top).combined(with: .opacity),
                           removal: .move(edge: rising ? .top : .bottom).combined(with: .opacity))
    }
}
