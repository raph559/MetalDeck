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
        var items = [hud, frameLimit, scaling, fullScreen] + generation + [rumbleItem]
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

// Holding PS: the settings a player changes while playing, from the right.
struct QuickAccessPanel: View {
    @ObservedObject var state: HomeState
    @ObservedObject var settings: EngineSettings
    @ObservedObject var pad: PadInput
    let inGame: Bool
    let insets: EdgeInsets

    var body: some View {
        let items = settings.quickItems(inGame: inGame) { state.actions?.showKeyboard() }
        let bottom = max(insets.bottom, 12) + 8
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(Palette.accent)
                Text("Quick settings")
                    .foregroundStyle(Palette.primary)
                Spacer(minLength: 8)
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                }
            }
            .font(.system(size: 19, weight: .bold))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            SettingRow(item: item, focused: pad.connected && state.quickFocus == index)
                                .id(item.id)
                                .transition(.settingRow)
                        }
                    }
                    .animation(.easeInOut(duration: 0.25), value: items.map(\.id))
                    .padding(.bottom, bottom + (pad.connected ? 46 : 0))
                }
                .fadesAtBottom()
                .onChange(of: state.quickFocus) { focus in
                    guard items.indices.contains(focus) else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(items[focus].id, anchor: .center) }
                }
            }
        }
        .padding(.top, insets.top + 18)
        .padding(.leading, 12)
        .padding(.trailing, insets.trailing + 12)
        .overlay(alignment: .bottomTrailing) {
            HintBar(pad: pad, hints: [(.a, "Change"), (.b, "Close")])
                .padding(.trailing, insets.trailing + 12)
                .padding(.bottom, bottom)
        }
        .frame(width: 400 + insets.trailing)
        .frame(maxHeight: .infinity)
        // Nearly opaque: what is behind, the home's art or the game, made the notes hard to read.
        .background(Palette.background.opacity(0.94))
        .background(.regularMaterial)
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
        }
        .onAppear { settings.readBrightness() }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            settings.readBrightness()
        }
    }
}
