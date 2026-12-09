import SwiftUI
import UIKit

// A setting's value and what changes it. Left and right step it, A toggles it, steps it or opens it.
enum SettingValue {
    case toggle(Bool, (Bool) -> Void)
    case choice([String], Int, [Bool], (Int) -> Void)
    case level(Double, (Double) -> Void)
    case action(String?, () -> Void)
    case info(String)
}

struct SettingItem: Identifiable {
    let id: String
    let symbol: String
    let title: String
    var note: String?
    let value: SettingValue

    // Left turns a toggle off and right on; a choice moves past the ones that can't be taken; a level by a tenth.
    @discardableResult
    func step(by step: Int) -> Bool {
        switch value {
        case .toggle(let on, let set):
            guard on != (step > 0) else { return false }
            set(step > 0)
            return true
        case .choice(_, let index, let enabled, let set):
            let next = stepChoice(index, by: step, enabled: enabled)
            guard next != index else { return false }
            set(next)
            return true
        case .level(let level, let set):
            let next = stepLevel(level, by: step)
            guard next != level else { return false }
            set(next)
            return true
        case .action, .info:
            return false
        }
    }

    // A: a choice goes round to its first after its last.
    func activate() {
        switch value {
        case .toggle(let on, let set):
            set(!on)
        case .choice(_, let index, let enabled, let set):
            let next = stepChoice(index, by: 1, enabled: enabled)
            set(next != index ? next : enabled.firstIndex(of: true) ?? index)
        case .action(_, let run):
            run()
        case .level, .info:
            break
        }
    }

    // How changing it feels and sounds. An item is a snapshot, so a toggle's cue is where it goes from the value
    // the item was made with.
    var cue: Feedback.Cue {
        switch value {
        case .toggle(let on, _): return .toggle(on: !on)
        case .action: return .select
        case .choice, .level, .info: return .move
        }
    }
}

// The engine's settings as the session menu has them (MetalSessionController), the brightness, the startup, the
// interface's sounds and haptics, and the games' rumble.
@MainActor
final class EngineSettings: ObservableObject {
    static let startupKey = "startupAnimation"
    nonisolated static let rumbleKey = "gameRumble"

    nonisolated static var rumbleOn: Bool { UserDefaults.standard.object(forKey: rumbleKey) as? Bool ?? true }
    private let session = MetalSessionController.shared
    @Published private var revision = 0
    @Published private(set) var brightness = 0.5

    init() {
        session.settingsChanged = { [weak self] in self?.revision += 1 }
    }

    var startupShown: Bool {
        get { UserDefaults.standard.object(forKey: Self.startupKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.startupKey)
            revision += 1
        }
    }

    var interfaceSounds: Bool {
        get { Feedback.soundsOn }
        set {
            Feedback.soundsOn = newValue
            revision += 1
        }
    }

    var haptics: Bool {
        get { Feedback.hapticsOn }
        set {
            Feedback.hapticsOn = newValue
            revision += 1
        }
    }

    var rumble: Bool {
        get { Self.rumbleOn }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.rumbleKey)
            pinguin_gamepad_set_rumble(newValue)
            revision += 1
        }
    }

    private var display: UIScreen? {
        UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first?.screen
    }

    func readBrightness() {
        guard let display else { return }
        brightness = Double(display.brightness)
    }

    private func setBrightness(_ level: Double) {
        display?.brightness = CGFloat(level)
        brightness = level
    }

    func quickItems(inGame: Bool, keyboard: @escaping () -> Void) -> [SettingItem] {
        var items = [hud, frameLimit, scaling, fullScreen] + quickGeneration + [rumbleItem]
        items.append(SettingItem(id: "brightness", symbol: "sun.max.fill", title: "Brightness",
                                 value: .level(brightness) { [weak self] in self?.setBrightness($0) }))
        if inGame {
            items.append(SettingItem(id: "keyboard", symbol: "keyboard", title: "Keyboard",
                                     note: "Types into the game", value: .action(nil, keyboard)))
        }
        return items
    }

    // Settings' Games section: what each game starts with.
    var gameItems: [SettingItem] { generation + [frameLimit, scaling, fullScreen, hud, rumbleItem] }

    // Quick settings turns frame generation on and off; on, its preset and multiplier come under it.
    private var quickGeneration: [SettingItem] {
        let session = self.session
        let off = MetalSessionController.generationOff
        let mode = session.generationMode
        let now = session.generating || session.gameOnScreen
        let note = "Interpolate frames between game frames"
        let toggle = SettingItem(id: "generation", symbol: "square.stack.3d.up.fill", title: "Frame generation",
                                 note: now ? note : "\(note). From the next game started",
                                 value: .toggle(mode != off) {
                                     session.generationMode = $0 ? PinguinFrameGenerationPreset() : off
                                 })
        guard mode != off else { return [toggle] }
        let names = Array(MetalSessionController.generationNames.prefix(off))
        let preset = SettingItem(id: "preset", symbol: "wand.and.stars", title: "Preset",
                                 note: "How the frames between are made",
                                 value: .choice(names, min(max(mode, 0), names.count - 1), names.map { _ in true }) {
                                     session.generationMode = $0
                                 })
        return [toggle, preset, multiplier]
    }

    // The multiplier only counts while frames are made.
    private var generation: [SettingItem] {
        session.generationMode == MetalSessionController.generationOff ? [frameGeneration] : [frameGeneration, multiplier]
    }

    private var rumbleItem: SettingItem {
        SettingItem(id: "rumble", symbol: "gamecontroller.fill", title: "Rumble",
                    note: "A game's vibration, on the controller, or on the phone without one",
                    value: .toggle(rumble) { [weak self] in self?.rumble = $0 })
    }

    private var hud: SettingItem {
        let session = self.session
        return SettingItem(id: "hud", symbol: "speedometer", title: "Performance HUD",
                           note: "Frame rate and memory over the game",
                           value: .toggle(session.hudShown) { session.hudShown = $0 })
    }

    private var fullScreen: SettingItem {
        let session = self.session
        return SettingItem(id: "fullscreen", symbol: "aspectratio", title: "Full screen",
                           note: session.gameOnScreen ? "At once. A game that stays cut needs its resolution set in its options, or a restart"
                               : "The whole display, rounded corners included. Off, the game is narrower, clear of the corners",
                           value: .toggle(session.fullScreen) { session.fullScreen = $0 })
    }

    private var frameLimit: SettingItem {
        let session = self.session
        let fastest = session.fastestRate
        let limits = frameLimits(fastest: fastest)
        let index = frameLimitIndex(session.frameLimit, in: limits, fastest: fastest)
        return SettingItem(id: "limit", symbol: "gauge.with.dots.needle.67percent", title: "Frame limit",
                           note: "Frames shown a second, at once",
                           value: .choice(limits.map { $0 == 0 ? "\(fastest) (max)" : "\($0)" }, index,
                                          limits.map { _ in true }) { session.frameLimit = limits[$0] })
    }

    private var scaling: SettingItem {
        let session = self.session
        let names = MetalSessionController.upscalerNames, notes = MetalSessionController.upscalerNotes
        let index = min(max(session.upscaler, 0), names.count - 1)
        return SettingItem(id: "scale", symbol: "arrow.up.left.and.arrow.down.right", title: "Scaling",
                           note: notes.indices.contains(index) ? notes[index] : nil,
                           value: .choice(names, index, names.map { _ in true }) { session.upscaler = $0 })
    }

    private var frameGeneration: SettingItem {
        let session = self.session
        let names = MetalSessionController.generationNames
        let off = MetalSessionController.generationOff
        let modes = [off] + (0..<off)
        let index = modes.firstIndex(of: session.generationMode) ?? 0
        return SettingItem(id: "generation", symbol: "square.stack.3d.up.fill", title: "Frame generation",
                           note: session.generating || session.gameOnScreen ? "Makes frames between the game's. At once"
                                                    : "Makes frames between the game's. From the next game started",
                           value: .choice(modes.map { names[$0] }, index, modes.map { _ in true }) {
                               session.generationMode = modes[$0]
                           })
    }

    private var multiplier: SettingItem {
        let session = self.session
        let choices = [2, 3, 4, 0]
        let current = session.multiplier
        let names = choices.map { $0 == 0 ? (current == 0 ? "Auto (x\(session.autoFactor))" : "Auto") : "x\($0)" }
        return SettingItem(id: "multiplier", symbol: "multiply", title: "Multiplier",
                           note: session.generating || session.gameOnScreen ? "Frames shown for each of the game's. At once"
                                                    : "Frames shown for each of the game's. From the next game started",
                           value: .choice(names, choices.firstIndex(of: current) ?? 0,
                                          choices.map { session.multiplierFits($0) }) { session.multiplier = choices[$0] })
    }
}

extension AnyTransition {
    // A row that a setting brings in, like the multiplier under frame generation, slides out from the row above it.
    static let settingRow = AnyTransition.opacity.combined(with: .move(edge: .top))
}

// One setting: its title, what it is now, and what changing it does.
struct SettingRow: View {
    let item: SettingItem
    let focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Image(systemName: item.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .frame(width: 22)
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                control
            }
            if let note = item.note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(2)
                    .padding(.leading, 34)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 50)
        .background {
            if focused {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Palette.accent.opacity(0.24))
                    .overlay(alignment: .leading) {
                        Capsule().fill(Palette.accent).frame(width: 3, height: 22).padding(.leading, 3)
                    }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if case .action = item.value {
                Feedback.play(.select)
                item.activate()
            }
        }
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    @ViewBuilder
    private var control: some View {
        switch item.value {
        case .toggle(let on, let set):
            Toggle(item.title, isOn: Binding(get: { on }, set: { value in
                set(value)
                Feedback.play(.toggle(on: value))
            }))
            .labelsHidden()
            .tint(Palette.accent)
        case .choice(let names, let index, let enabled, _):
            HStack(spacing: 6) {
                arrow("chevron.left", enabled: stepChoice(index, by: -1, enabled: enabled) != index, by: -1)
                Text(names.indices.contains(index) ? names[index] : "")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.primary)
                    .lineLimit(1)
                    .frame(minWidth: 92)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Feedback.play(.move)
                        item.activate()
                    }
                arrow("chevron.right", enabled: stepChoice(index, by: 1, enabled: enabled) != index, by: 1)
            }
        case .level(let level, let set):
            HStack(spacing: 8) {
                Image(systemName: "sun.min").foregroundStyle(Palette.secondary)
                Slider(value: Binding(get: { level }, set: set), in: 0...1)
                    .tint(Palette.accent)
                    .frame(width: 140)
                Image(systemName: "sun.max").foregroundStyle(Palette.secondary)
            }
            .font(.system(size: 13))
        case .action(let text, _):
            HStack(spacing: 6) {
                if let text {
                    Text(text)
                        .font(.system(size: 14).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.secondary)
            }
        case .info(let text):
            Text(text)
                .font(.system(size: 14).monospacedDigit())
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
        }
    }

    private func arrow(_ symbol: String, enabled: Bool, by step: Int) -> some View {
        Button {
            Feedback.play(.move)
            item.step(by: step)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(enabled ? Palette.primary : Palette.secondary.opacity(0.35))
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(enabled ? 0.1 : 0.04), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

// Where each quick setting's row is, for the one plate behind them all.
private struct QuickRowFrames: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

// Holding PS: the settings a player changes while playing, from the right.
struct QuickAccessPanel: View {
    @ObservedObject var state: HomeState
    @ObservedObject var settings: EngineSettings
    @ObservedObject var pad: PadInput
    let inGame: Bool
    let layout: MenuLayout
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        let items = settings.quickItems(inGame: inGame) { state.actions?.showKeyboard() }
        let focus = pad.connected && items.indices.contains(state.quickFocus) ? items[state.quickFocus].id : nil
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: u(7)) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            QuickRow(item: item, focused: focus == item.id, layout: u)
                                .anchorPreference(key: QuickRowFrames.self, value: .bounds) { [item.id: $0] }
                                .modifier(Entrance(shown: shown, offset: CGSize(width: u(80), height: 0),
                                                   delay: 0.05 + 0.03 * Double(min(index, 5)), calm: calm))
                                .id(item.id)
                                .transition(calm ? .opacity : .settingRow)
                        }
                    }
                    .backgroundPreferenceValue(QuickRowFrames.self) { frames in
                        plate(at: focus.flatMap { frames[$0] }, id: focus)
                    }
                    .animation(.easeInOut(duration: 0.25), value: items.map(\.id))
                    .padding(.bottom, u(60) + u.insets.bottom)
                }
                .onAppear { show(state.quickFocus, of: items, with: proxy, animated: false) }
                .onChange(of: state.quickFocus) { focus in show(focus, of: items, with: proxy, animated: true) }
            }
        }
        .frame(width: u(QuickRow.width))
        .padding(.leading, u(40))
        .padding(.trailing, u.trailingMargin)
        .frame(maxHeight: .infinity, alignment: .top)
        // Nearly opaque: what is behind, the home's art or the game, made the notes hard to read.
        .background(Color(hex: 0x0b0f18, opacity: 0.95))
        .overlay(alignment: .leading) {
            Color(hex: 0xbed7d7, opacity: 0.14).frame(width: u.line(3))
        }
        .onAppear {
            settings.readBrightness()
            shown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            settings.readBrightness()
        }
    }

    // The plate glides to the aimed row, taking its height; with Reduce Motion it fades from one to the next.
    private func plate(at anchor: Anchor<CGRect>?, id: String?) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if let anchor {
                    let frame = geometry[anchor]
                    FocusPlate(colors: FocusPlate.panel, inset: 10, layout: layout)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .id(calm ? id : nil)
                        .transition(.opacity)
                }
            }
            .animation(calm ? .easeOut(duration: 0.18) : .spring(response: 0.3, dampingFraction: 0.84), value: id)
            // Not before the row it lights has come in.
            .opacity(shown ? 1 : 0)
            .animation(.easeOut(duration: 0.25).delay(0.14), value: shown)
        }
    }

    // As far as the rows start.
    private var header: some View {
        let u = layout
        return ZStack(alignment: .topLeading) {
            Color.clear
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: u(65), weight: .bold))
                .foregroundStyle(Color(hex: 0x4b6a9e))
                .frame(width: u(167), height: u(80))
                .offset(y: u(63))
            Text("Quick settings")
                .font(.system(size: u(65), weight: .bold))
                .foregroundStyle(.white)
                .fixedSize()
                .frame(height: u(80))
                .offset(x: u(160), y: u(61))
            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.hour().minute())
            }
            .font(.system(size: u(47), weight: .medium).monospacedDigit())
            .foregroundStyle(Color(hex: 0x9fa4af))
            .frame(width: u(QuickRow.width - 46), height: u(80), alignment: .trailing)
            .offset(y: u(61))
        }
        .frame(width: u(QuickRow.width), height: u(182.5))
        .modifier(Entrance(shown: shown, offset: CGSize(width: u(80), height: 0), delay: 0.02, calm: calm))
    }

    private func show(_ focus: Int, of items: [SettingItem], with proxy: ScrollViewProxy, animated: Bool) {
        guard pad.connected, items.indices.contains(focus) else { return }
        withAnimation(animated ? .easeOut(duration: 0.2) : nil) { proxy.scrollTo(items[focus].id, anchor: .center) }
    }
}

// A setting in quick settings: its icon, title and control, with what changing it does under them.
private struct QuickRow: View {
    let item: SettingItem
    let focused: Bool
    let layout: MenuLayout

    static let width: CGFloat = 1286

    var body: some View {
        let u = layout
        VStack(alignment: .leading, spacing: u(12.25)) {
            HStack(spacing: 0) {
                Image(systemName: item.symbol)
                    .font(.system(size: u(51), weight: .semibold))
                    .foregroundStyle(Color(hex: focused ? 0x4f6da7 : 0x818a9f))
                    .frame(width: u(157))
                Text(item.title)
                    .font(.system(size: u(51), weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: u(20))
                control
            }
            .frame(height: u(96))
            if let note = item.note {
                let text = Text(note)
                    .font(.system(size: u(41)))
                    .foregroundStyle(Color(hex: focused ? 0xa0abc0 : 0xa0a4af))
                // A note that wraps takes a little more under it than the mockup's single line does.
                ViewThatFits(in: .horizontal) {
                    text.fixedSize()
                    text.fixedSize(horizontal: false, vertical: true).padding(.bottom, u(0.75))
                }
                .frame(width: u(1088), alignment: .leading)
                .padding(.leading, u(157))
                    .id(note)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: item.note)
        .padding(.vertical, u(31))
        .frame(width: u(Self.width), alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            if case .action = item.value {
                Feedback.play(.select)
                item.activate()
            }
        }
    }

    @ViewBuilder
    private var control: some View {
        let u = layout
        switch item.value {
        case .toggle(let on, let set):
            Button {
                set(!on)
                Feedback.play(.toggle(on: !on))
            } label: {
                QuickToggle(on: on, layout: u)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(item.title)
            .accessibilityValue(on ? "On" : "Off")
            .padding(.trailing, u(34))
        case .choice(let names, let index, let enabled, _):
            QuickSelector(item: item, value: names.indices.contains(index) ? names[index] : "", index: index,
                          back: stepChoice(index, by: -1, enabled: enabled) != index,
                          forward: stepChoice(index, by: 1, enabled: enabled) != index, layout: u)
                .padding(.trailing, u(40))
        case .level(let level, let set):
            QuickLevel(title: item.title, level: level, set: set, layout: u)
                .padding(.trailing, u(40))
        case .action(let text, _):
            HStack(spacing: u(24)) {
                if let text {
                    Text(text).font(.system(size: u(45)).monospacedDigit())
                }
                Image(systemName: "chevron.right").font(.system(size: u(44), weight: .bold))
            }
            .foregroundStyle(Color(hex: 0x898e9a))
            .padding(.trailing, u(68))
        case .info(let text):
            Text(text)
                .font(.system(size: u(45)).monospacedDigit())
                .foregroundStyle(Color(hex: 0x898e9a))
                .padding(.trailing, u(40))
        }
    }
}

private struct QuickToggle: View {
    let on: Bool
    let layout: MenuLayout
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        ZStack(alignment: .leading) {
            Capsule().fill(Color(hex: 0x252c37))
            Capsule().fill(Palette.accent).opacity(on ? 1 : 0)
            ZStack {
                Capsule().fill(Color(hex: 0x898b98))
                Capsule().fill(.white).opacity(on ? 1 : 0)
            }
            .frame(width: u(127), height: u(82))
            .offset(x: u(on ? 82 : 7))
            // With Reduce Motion the knob fades out of one end and into the other.
            .id(calm && on)
            .transition(.opacity)
        }
        .frame(width: u(216), height: u(96))
        .animation(.spring(response: 0.3, dampingFraction: 0.76), value: on)
    }
}

// ‹ value ›: the chevrons step, a tap on the value goes round.
private struct QuickSelector: View {
    let item: SettingItem
    let value: String
    let index: Int
    let back: Bool
    let forward: Bool
    let layout: MenuLayout
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        HStack(spacing: 0) {
            chevron("chevron.left", enabled: back, by: -1).offset(x: u(3.5))
            ZStack {
                Text(value)
                    .font(.system(size: u(48), weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .id(index)
                    .transition(calm ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: u(36))),
                        removal: .opacity.combined(with: .offset(y: -u(36)))))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                Feedback.play(.move)
                item.activate()
            }
            chevron("chevron.right", enabled: forward, by: 1).offset(x: -u(2))
        }
        .frame(width: u(549), height: u(96))
        .background(RoundedRectangle(cornerRadius: u(27), style: .continuous).fill(.white.opacity(0.07)))
        .animation(.easeOut(duration: 0.18), value: index)
    }

    private func chevron(_ symbol: String, enabled: Bool, by step: Int) -> some View {
        let u = layout
        return Button {
            Feedback.play(.move)
            item.step(by: step)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: u(44), weight: .bold))
                .foregroundStyle(Color(hex: 0x898e9a))
                .opacity(enabled ? 1 : 0.35)
                .frame(width: u(90), height: u(96))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
    }
}

// A level from 0 to 1, dragged or stepped, in the selector's box.
private struct QuickLevel: View {
    let title: String
    let level: Double
    let set: (Double) -> Void
    let layout: MenuLayout

    var body: some View {
        let u = layout
        let track = u(341), knob = u(64)
        let travel = track - knob
        HStack(spacing: 0) {
            Image(systemName: "sun.min").frame(width: u(90))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12)).frame(height: u(14))
                Capsule().fill(Palette.accent).frame(width: knob / 2 + travel * level, height: u(14))
                Capsule().fill(.white).frame(width: knob, height: u(48))
                    .offset(x: travel * level)
            }
            .frame(width: track, height: u(96))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                set(min(max(Double((drag.location.x - knob / 2) / travel), 0), 1))
            })
            .animation(.easeOut(duration: 0.12), value: level)
            .padding(.horizontal, u(14))
            Image(systemName: "sun.max").frame(width: u(90))
        }
        .font(.system(size: u(44), weight: .semibold))
        .foregroundStyle(Color(hex: 0x898e9a))
        .frame(width: u(549), height: u(96))
        .background(RoundedRectangle(cornerRadius: u(27), style: .continuous).fill(.white.opacity(0.07)))
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue("\(Int((level * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            set(stepLevel(level, by: direction == .increment ? 1 : -1))
        }
    }
}
