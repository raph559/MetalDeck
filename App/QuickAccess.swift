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
    var expanded: Bool?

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
    @Published var overlayExpanded = false

    init() {
        session.settingsChanged = { [weak self] in self?.revision += 1 }
        TouchControls.shared.changed = { [weak self] in self?.revision += 1 }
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

    // The rows under one tab of quick settings. A game whose picture fills the screen as it starts is the game they
    // speak of, before it runs.
    func quickItems(inGame: Bool, starting: UInt32?, tab: QuickTab,
                    keyboard: @escaping () -> Void) -> [SettingItem] {
        switch tab {
        case .performance:
            return [hud] + overlayItems + [frameLimit] + quickGeneration
        case .screen:
            let light = SettingItem(id: "brightness", symbol: "sun.max.fill", title: "Brightness",
                                    value: .level(brightness) { [weak self] in self?.setBrightness($0) })
            return scalingItems(for: GameResolution.shared.game ?? starting) + [fullScreen, light]
        case .controls:
            var items = [touchModeItem()]
            if inGame, let hide = touchHideItem() { items.append(hide) }
            if inGame, let family = touchFamilyItem() { items += [family, touchEditItem()] }
            items.append(rumbleItem)
            if inGame {
                items.append(SettingItem(id: "keyboard", symbol: "keyboard", title: "Keyboard",
                                         note: "Types into the game", value: .action(nil, keyboard)))
            }
            return items
        }
    }

    // Settings' Games section: what each game starts with; a resolution set over a game stays that game's.
    var gameItems: [SettingItem] {
        generation + [frameLimit] + scalingItems(for: nil) + [fullScreen, hud, rumbleItem]
    }

    // Quick settings turns frame generation on and off; on, its preset and multiplier come under it.
    private var quickGeneration: [SettingItem] {
        let session = self.session
        let off = MetalSessionController.generationOff
        let mode = session.generationMode
        let toggle = SettingItem(id: "generation", symbol: "square.stack.3d.up.fill", title: "Frame generation",
                                 note: "Interpolate frames between game frames",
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
                    note: "On the controller, or the phone without one",
                    value: .toggle(rumble) { [weak self] in self?.rumble = $0 })
    }

    private var hud: SettingItem {
        let session = self.session
        return SettingItem(id: "hud", symbol: "speedometer", title: "Performance overlay",
                           value: .toggle(session.hudShown) { session.hudShown = $0 })
    }

    private var overlayItems: [SettingItem] {
        let session = self.session
        let names = MetalSessionController.hudMetricNames
        let enabled = names.indices.map { session.hudMetricEnabled(at: $0) }
        let count = enabled.filter { $0 }.count
        let customize = SettingItem(id: "overlay", symbol: "slider.horizontal.3", title: "Customize overlay",
                                    value: .action("\(count)/\(names.count)") { [weak self] in
                                        self?.overlayExpanded.toggle()
                                    }, expanded: overlayExpanded)
        guard overlayExpanded else { return [customize] }
        let metrics = names.indices.map { index in
            SettingItem(id: "metric-\(index)", symbol: "chart.bar", title: names[index],
                        value: .toggle(enabled[index]) { session.setHudMetric(at: index, enabled: $0) })
        }
        let reset = SettingItem(id: "resetMetrics", symbol: "arrow.counterclockwise", title: "Restore default metrics",
                                value: .action(nil) { session.resetHudMetrics() })
        return [customize] + metrics + [reset]
    }

    private var fullScreen: SettingItem {
        let session = self.session
        return SettingItem(id: "fullscreen", symbol: "aspectratio", title: "Full screen",
                           note: "Into the display's rounded corners",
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

    // Below the display's resolution, the preset comes under Scaling. Over a game, both are that game's; otherwise,
    // and in Settings, the general ones a game takes until it has its own.
    private func scalingItems(for game: UInt32?) -> [SettingItem] {
        let row = scaling(for: game)
        return GameResolution.shared.percent(for: game) < 100 ? [row, resolution(for: game)] : [row]
    }

    private func scaling(for game: UInt32?) -> SettingItem {
        let session = self.session, resolutions = GameResolution.shared
        let upscalers = MetalSessionController.upscalerNames, notes = MetalSessionController.upscalerNotes
        let names = ["Native"] + upscalers
        let index = scalingChoice(renderScale: resolutions.percent(for: game), upscaler: session.upscaler,
                                  upscalers: upscalers.count)
        var note: String? = "No upscaling"
        if index > 0 { note = notes.indices.contains(index - 1) ? notes[index - 1] : nil }
        return SettingItem(id: "scale", symbol: "arrow.up.left.and.arrow.down.right", title: "Scaling", note: note,
                           value: .choice(names, index, names.map { _ in true }) { choice in
                               let percent = resolutions.percent(for: game)
                               if choice == 0 {
                                   if percent < 100 { resolutions.keepPreset(percent, for: game) }
                                   resolutions.set(100, for: game)
                                   return
                               }
                               session.upscaler = choice - 1
                               if percent >= 100 {
                                   let last = resolutions.lastPreset(for: game)
                                   resolutions.set(renderScaleAfterNative(last: last), for: game)
                               }
                           })
    }

    private func resolution(for game: UInt32?) -> SettingItem {
        let resolutions = GameResolution.shared
        let names = renderPresets.map(\.title)
        return SettingItem(id: "resolution", symbol: "display", title: "Resolution",
                           note: resolutions.waits(for: game) ? "At its next start: it keeps its size"
                               : "At once. Some games keep their own size",
                           value: .choice(names, renderPresetIndex(resolutions.percent(for: game)),
                                          names.map { _ in true }) {
                               resolutions.set(renderPresets[$0].percent, for: game)
                           })
    }

    private var frameGeneration: SettingItem {
        let session = self.session
        let names = MetalSessionController.generationNames
        let off = MetalSessionController.generationOff
        let modes = [off] + (0..<off)
        let index = modes.firstIndex(of: session.generationMode) ?? 0
        return SettingItem(id: "generation", symbol: "square.stack.3d.up.fill", title: "Frame generation",
                           note: "Makes frames between the game's",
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
                           note: "Frames shown for each of the game's",
                           value: .choice(names, choices.firstIndex(of: current) ?? 0,
                                          choices.map { session.multiplierFits($0) }) { session.multiplier = choices[$0] })
    }
}

extension AnyTransition {
    // A row that a setting brings in, like the multiplier under frame generation, slides out from the row above it.
    static let settingRow = AnyTransition.opacity.combined(with: .move(edge: .top))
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
        let tab = state.quickTab
        let items = settings.quickItems(inGame: inGame, starting: state.startingGame, tab: tab) {
            state.actions?.showKeyboard()
        }
        let focus = pad.connected && items.indices.contains(state.quickFocus) ? items[state.quickFocus].id : nil
        let side = CGFloat(state.quickTabStep) * u(140)
        VStack(alignment: .leading, spacing: 0) {
            header
            QuickTabs(selected: tab, glyphs: pad.connected ? pad.glyphs : nil, layout: u) { chosen in
                guard chosen != state.quickTab else { return }
                Feedback.play(.move)
                state.quickFocus = 0
                state.quickTab = chosen
            }
            .modifier(Entrance(shown: shown, offset: CGSize(width: u(80), height: 0), delay: 0.035, calm: calm))
            ZStack(alignment: .top) {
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
                    .onChange(of: settings.overlayExpanded) { _ in
                        if let index = items.firstIndex(where: { $0.expanded != nil }) { state.quickFocus = index }
                    }
                }
                .id(tab)
                // The rows leaving only fade: their transition is the one from before the change, which may have gone
                // the other way.
                .transition(calm ? .opacity : .asymmetric(insertion: .offset(x: side).combined(with: .opacity),
                                                          removal: .opacity))
            }
            .animation(calm ? .easeOut(duration: 0.18) : .spring(response: 0.32, dampingFraction: 0.88), value: tab)
        }
        .frame(width: u(QuickRow.width))
        .padding(.leading, u(MenuMetrics.quickLeading))
        .padding(.trailing, u.trailingMargin)
        .padding(.top, u.metrics.topShift)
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

// Quick settings' tabs under the title: a tap or a bumper changes tab, and the lit plate glides to it.
private struct QuickTabs: View {
    let selected: QuickTab
    // The connected controller's glyphs, for its bumpers at the ends; nil without one.
    let glyphs: [PadButton: String]?
    let layout: MenuLayout
    let choose: (QuickTab) -> Void
    @Namespace private var glide
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        HStack(spacing: u(12)) {
            if let glyphs { bumper(glyphs[.leftShoulder] ?? "l1.rectangle.roundedbottom") }
            ForEach(QuickTab.allCases, id: \.self) { tab in
                let on = tab == selected
                Button {
                    choose(tab)
                } label: {
                    HStack(spacing: u(18)) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: u(40), weight: .semibold))
                            .foregroundStyle(Color(hex: on ? 0x8fb0ec : 0x818a9f))
                        Text(tab.title)
                            .font(.system(size: u(41), weight: .semibold))
                            .foregroundStyle(on ? .white : Color(hex: 0x9fa4af))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: u(92))
                    .background {
                        if on {
                            Capsule()
                                .fill(LinearGradient(colors: FocusPlate.panel, startPoint: .leading, endPoint: .trailing))
                                .overlay(Capsule().strokeBorder(Color(hex: 0x4f6da7, opacity: 0.55), lineWidth: u.line(2)))
                                .matchedGeometryEffect(id: "plate", in: glide)
                        }
                    }
                    .contentShape(MinimumHit())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            if let glyphs { bumper(glyphs[.rightShoulder] ?? "r1.rectangle.roundedbottom") }
        }
        .frame(width: u(QuickRow.width - 46))
        .padding(.leading, u(23))
        .padding(.bottom, u(18))
        .animation(calm ? .easeOut(duration: 0.18) : .spring(response: 0.32, dampingFraction: 0.86), value: selected)
    }

    private func bumper(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: u(44), weight: .medium))
            .foregroundStyle(Color(hex: 0x9fa4af))
            .frame(width: u(64))
    }

    private func u(_ value: CGFloat) -> CGFloat { layout(value) }
}

// A setting in quick settings: its icon, title and control, with what changing it does under them.
private struct QuickRow: View {
    let item: SettingItem
    let focused: Bool
    let layout: MenuLayout

    static let width: CGFloat = MenuMetrics.quickRowWidth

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
        .frame(minHeight: MenuMetrics.touch)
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
                    .touchArea(vertical: u.metrics.touchPadding(96))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(item.title)
            .accessibilityValue(on ? "On" : "Off")
            .padding(.trailing, u(34))
        case .choice(let names, let index, let enabled, _):
            QuickSelector(item: item, value: names.indices.contains(index) ? names[index] : "", index: index,
                          back: stepChoice(index, by: -1, enabled: enabled) != index,
                          forward: stepChoice(index, by: 1, enabled: enabled) != index, layout: u)
                .padding(.trailing, u(MenuMetrics.selectorTrailing))
        case .level(let level, let set):
            QuickLevel(title: item.title, level: level, set: set, layout: u)
                .padding(.trailing, u(40))
        case .action(let text, _):
            HStack(spacing: u(24)) {
                if let text {
                    Text(text).font(.system(size: u(45)).monospacedDigit())
                }
                Image(systemName: "chevron.right").font(.system(size: u(44), weight: .bold))
                    .rotationEffect(.degrees(item.expanded == true ? 90 : 0))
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
            .padding(.vertical, u.metrics.touchPadding(96))
            .contentShape(Rectangle())
            .onTapGesture {
                Feedback.play(.move)
                item.activate()
            }
            .padding(.vertical, -u.metrics.touchPadding(96))
            chevron("chevron.right", enabled: forward, by: 1).offset(x: -u(2))
        }
        .frame(width: u(MenuMetrics.selectorWidth), height: u(96))
        .background(RoundedRectangle(cornerRadius: u(27), style: .continuous).fill(.white.opacity(0.07)))
        .animation(.easeOut(duration: 0.18), value: index)
    }

    private func chevron(_ symbol: String, enabled: Bool, by step: Int) -> some View {
        let u = layout
        let reach = u.metrics.chevronReach(trailing: step > 0)
        return Button {
            Feedback.play(.move)
            item.step(by: step)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: u(44), weight: .bold))
                .foregroundStyle(Color(hex: 0x898e9a))
                .opacity(enabled ? 1 : 0.35)
                .frame(width: u(MenuMetrics.chevronWidth), height: u(96))
                .touchArea(vertical: u.metrics.touchPadding(96), leading: reach.leading, trailing: reach.trailing)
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
            .padding(.vertical, u.metrics.touchPadding(96))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                set(min(max(Double((drag.location.x - knob / 2) / travel), 0), 1))
            })
            .padding(.vertical, -u.metrics.touchPadding(96))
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
