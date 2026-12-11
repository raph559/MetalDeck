import CoreHaptics
import GameController
import SwiftUI

// A device without a Taptic Engine, as most iPads, has no haptics to give: its Haptics row is left out, the setting kept.
private let hapticsAvailable = CHHapticEngine.capabilitiesForHardware().supportsHaptics

func appVersion() -> String {
    let bundle = Bundle.main
    let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    return "\(version) (\(build))"
}

struct SettingsSection: Identifiable {
    let title: String
    let items: [SettingItem]
    var id: String { title }
}

// The speed limit's row: its switch, and its value beside it while it is on.
let limitSettingID = "downloadLimit"

func settingsRowKind(_ item: SettingItem) -> SettingsRowKind {
    switch item.value {
    case .toggle(let on, _): return item.id == limitSettingID ? .pair(second: on) : .toggle
    case .choice(_, let index, let enabled, _): return .choice(back: stepChoice(index, by: -1, enabled: enabled) != index)
    case .level(let level, _): return .choice(back: level > 0)
    case .action: return .action
    case .info: return .info
    }
}

// Every setting MetalDeck has, under the mockup's categories.
@MainActor
func settingsSections(_ category: SettingsCategory, state: HomeState, service: SteamService) -> [SettingsSection] {
    let settings = state.settings
    switch category {
    case .general:
        var sound = [SettingItem(id: "interfaceSounds", symbol: "speaker.wave.2.fill", title: "Interface sounds",
                                 note: "Navigation and menu sound effects",
                                 value: .toggle(settings.interfaceSounds) { settings.interfaceSounds = $0 })]
        if hapticsAvailable {
            sound.append(SettingItem(id: "haptics", symbol: "hand.tap.fill", title: "Haptics",
                                     note: "Taps as you move and choose, and at startup",
                                     value: .toggle(settings.haptics) { settings.haptics = $0 }))
        }
        return [
            SettingsSection(title: "Steam", items: [
                SettingItem(id: "account", symbol: "person.crop.circle", title: "Steam account",
                            note: "Sign in, refresh the library or sign out",
                            value: .action(service.storeState.accountLine) { state.cover = .signIn }),
                SettingItem(id: "steamForGames", symbol: "link", title: "Steam for games",
                            note: "Let games talk to Steam using your account (no web helper)",
                            value: .toggle(service.steamForGames) { on in
                                if on { state.ask(steamForGamesNotice(service)) } else { service.setSteamForGames(false) }
                            }),
                SettingItem(id: "autoUpdate", symbol: "arrow.triangle.2.circlepath", title: "Update games automatically",
                            note: "Install a game's new version when Steam releases it, one game at a time",
                            value: .toggle(service.autoUpdate) { service.setAutoUpdate($0) }),
            ]),
            SettingsSection(title: "Downloads", items: [
                // Its switch and its value take their own taps and the controller's A.
                SettingItem(id: limitSettingID, symbol: "speedometer", title: "Limit download speed",
                            note: "Every download shares it, the running ones too",
                            value: .toggle(service.limitOn) { _ in }),
                SettingItem(id: "speedUnit", symbol: "number", title: "Show speeds in",
                            note: "Megabytes or megabits a second; sizes stay in bytes",
                            value: .choice(SpeedUnit.allCases.map(\.title), service.speedUnit.rawValue,
                                           SpeedUnit.allCases.map { _ in true }) { index in
                                service.setSpeedUnit(SpeedUnit(rawValue: index) ?? .megabytes)
                            }),
            ]),
            SettingsSection(title: "Startup", items: [
                SettingItem(id: "startup", symbol: "sparkles", title: "Startup animation",
                            note: "The logo when MetalDeck opens",
                            value: .toggle(settings.startupShown) { settings.startupShown = $0 }),
            ]),
            SettingsSection(title: hapticsAvailable ? "Sound and haptics" : "Sound", items: sound),
        ]
    case .performance:
        let items = settings.gameItems
        return performanceSections(items.map(\.id)).map { section in
            SettingsSection(title: section.title, items: section.ids.compactMap { id in items.first { $0.id == id } })
        }
    case .controller:
        return [
            SettingsSection(title: "Connected", items: [connectedController()]),
            SettingsSection(title: "On-screen controls", items: touchSettingItems()),
            SettingsSection(title: "Games", items: touchGameItems(state.library)),
            SettingsSection(title: "Buttons", items: [
                SettingItem(id: "psButton", symbol: "playstation.logo", title: "PS button",
                            note: "Add LiveContainer to Home Button Overrides in iOS, so PS opens MetalDeck's menu",
                            value: .action("Open Settings") { openControllerSettings() }),
            ]),
            SettingsSection(title: "Vibration", items: settings.gameItems.filter { $0.id == "rumble" }),
        ].filter { !$0.items.isEmpty }
    case .diagnostics:
        return diagnosticsSections(state: state)
    case .about:
        return [
            SettingsSection(title: "MetalDeck", items: [
                SettingItem(id: "version", symbol: "info.circle", title: "Version", value: .info(appVersion())),
            ] + whatsNewItems(state) + [
                SettingItem(id: "source", symbol: "chevron.left.forwardslash.chevron.right", title: "Source code",
                            note: "Free software under the GPL-3.0 license",
                            value: .action("GitHub") { openLink("https://github.com/raph559/MetalDeck") }),
            ]),
            SettingsSection(title: "Engine", items: [
                SettingItem(id: "engine", symbol: "cpu", title: "Pinguin",
                            note: "Runs the games' Linux code: FEX for x86-64, Metal for Vulkan and OpenGL",
                            value: .action("GitHub") { openLink("https://github.com/raph559/pinguin") }),
            ]),
            SettingsSection(title: "Device", items: [
                SettingItem(id: "device", symbol: "iphone", title: deviceModel(),
                            note: "iOS \(UIDevice.current.systemVersion)", value: .info(memorySize())),
            ]),
            SettingsSection(title: "Support", items: [
                SettingItem(id: supportSettingID, symbol: "heart.fill", title: "Made with love by raph559",
                            value: .action("Buy me a coffee") { openLink(supportLink) }),
            ]),
        ]
    }
}

// The controller iOS has connected, with its battery when it gives it.
@MainActor
private func connectedController() -> SettingItem {
    guard let pad = GCController.controllers().first(where: { $0.extendedGamepad != nil }) else {
        return SettingItem(id: "controller", symbol: "gamecontroller", title: "No controller",
                           note: "Pair one in iOS's Bluetooth settings", value: .info(""))
    }
    let battery = pad.battery.flatMap { battery in
        battery.batteryState == .unknown ? nil : "\(Int((battery.batteryLevel * 100).rounded()))% battery"
    }
    return SettingItem(id: "controller", symbol: "gamecontroller.fill", title: pad.vendorName ?? "Controller",
                       note: "Connected", value: .info(battery ?? ""))
}

// The model as iOS names it, like iPhone17,1.
func deviceModel() -> String {
    var info = utsname()
    uname(&info)
    let machine = withUnsafeBytes(of: &info.machine) { raw in
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
    return machine.isEmpty ? UIDevice.current.model : machine
}

// iOS gives a little less than the nominal size; counted in decimal gigabytes it still rounds to it.
private func memorySize() -> String {
    "\(Int((Double(ProcessInfo.processInfo.physicalMemory) / 1e9).rounded())) GB of memory"
}

let supportSettingID = "support"

@MainActor
func openLink(_ address: String) {
    guard let url = URL(string: address) else { return }
    UIApplication.shared.open(url)
}

// Settings' Game Controller page has no documented link: the undocumented one, then Settings itself, then
// LiveContainer's own page there.
@MainActor
func openControllerSettings() {
    let links = ["App-prefs:General&path=GAME_CONTROLLER", "App-prefs:", UIApplication.openSettingsURLString]
        .compactMap(URL.init(string:))
    func open(_ index: Int) {
        guard links.indices.contains(index) else { return }
        UIApplication.shared.open(links[index]) { opened in if !opened { open(index + 1) } }
    }
    open(0)
}

@MainActor
func steamForGamesNotice(_ service: SteamService) -> Prompt {
    Prompt(title: "Steam for games",
           message: "MetalDeck will act as Steam for the games you start, signed in with your real account. This is "
               + "MetalDeck's own Steam service, not Valve's Steam client, and Valve has not approved it: using it "
               + "may put your Steam account at risk. It never bypasses DRM or fakes ownership: games only see what "
               + "your account owns. You can turn it off at any time.",
           choices: [PromptChoice(title: "Enable", role: .normal) { service.setSteamForGames(true) },
                     PromptChoice(title: "Cancel", role: .cancel) {}],
           focus: 1)
}

// Settings as the mockup draws it: the Library's column with the categories, and the chosen one's settings in cards.
// The controller moves over the column and the rows; a frame of light glides to the row it is on.
struct SettingsScreen: View {
    @ObservedObject var state: HomeState
    @ObservedObject var settings: EngineSettings
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets
    // The parts come in one after the other once the screen is up.
    @State private var entered = false
    // The keyboard is up for the speed limit's value.
    @State private var limitTyping = false
    @ObservedObject private var diagnostics = Diagnostics.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var rowLight

    // In the mockup's pixels: the first header's top, below where the rows are cut as they scroll under the title.
    private static let firstHeader: CGFloat = 149.3 - 112

    var body: some View {
        GeometryReader { geometry in
            let s = SettingsLayout(size: geometry.size, insets: insets)
            let place = state.settingsPlace
            ZStack(alignment: .topLeading) {
                LibraryBackground()
                rows(s, place: place)
                    .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: s(74)), delay: 0.08,
                                       calm: reduceMotion))
                header(s)
                    .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: -s(27)), delay: 0.04,
                                       calm: reduceMotion))
                column(s, place: place)
                    .modifier(Entrance(shown: entered, offset: CGSize(width: -s(100), height: 0), delay: 0,
                                       calm: reduceMotion))
                if pad.connected {
                    PadHints(glyphs: pad.glyphs, hints: hints(place), unit: s.scale)
                        .padding(.trailing, max(edgeRowMargin(insets.trailing), s(28)))
                        .padding(.bottom, max(insets.bottom, s(28)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .allowsHitTesting(false)
                        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: s(60)), delay: 0.12,
                                           calm: reduceMotion))
                        .transition(.opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(.easeInOut(duration: 0.25), value: pad.connected)
            .onAppear { DispatchQueue.main.async { entered = true } }
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.startLocation.x < insets.leading + 30 && value.translation.width > 80
                && abs(value.translation.height) < 60 {
                state.leaveSettings()
            }
        })
        .onDisappear {
            state.settingsPlace.wheels = nil
            state.settingsPlace.closeLog()
        }
        // Diagnostics' facts, read once as Settings opens so its cards are there before it shows, then with the open
        // log every two seconds while it shows.
        .task(id: state.settingsPlace.category == .diagnostics) {
            repeat {
                await diagnostics.refresh(housing: state.housing, openLog: state.settingsPlace.log)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            } while state.settingsPlace.category == .diagnostics && !Task.isCancelled
        }
    }

    private func column(_ s: SettingsLayout, place: SettingsPlace) -> some View {
        let m = s.column
        return SideColumn(layout: m, back: state.settingsBackTitle,
                          places: SettingsCategory.allCases.map { ColumnPlace(title: $0.title, symbol: $0.symbol) },
                          selected: place.category.rawValue, focused: pad.connected && place.inColumn,
                          home: { state.leaveSettings() },
                          choose: { index in
                              if let category = SettingsCategory(rawValue: index) { state.settingsPlace.show(category) }
                          }) {
            Text(versionLine(appVersion()))
                .font(.system(size: m(38)).monospacedDigit())
                .tracking(m.closing(38, by: 0.03))
                .foregroundStyle(Color(hex: 0x8d93a6))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .place(x: m.columnLeft + m(85), y: m.size.height - m(97.6), width: m(560), height: m(46))
        }
    }

    private func header(_ s: SettingsLayout) -> some View {
        ScreenHeader(title: "Settings", layout: s) { named in
            StatusCapsule(service: service, padConnected: pad.connected, layout: HomeLayout(size: s.size, insets: insets),
                          quick: { state.actions?.openQuick() }, openSignIn: { state.cover = .signIn }, style: .library,
                          nameShown: named)
        }
    }

    // The chosen category's settings. Another category comes in from the side of the column it lies on.
    // A log open in Diagnostics comes in from the right in place of its rows.
    private func rows(_ s: SettingsLayout, place: SettingsPlace) -> some View {
        let list = s.listFrame
        return ZStack(alignment: .topLeading) {
            if let log = place.log {
                LogPanel(name: log, layout: s, line: place.logLine, close: closeLog, diagnostics: diagnostics)
                    .padding(.leading, s.listLeading)
                    .padding(.trailing, s.listTrailing)
                    .padding(.top, s(Self.firstHeader))
                    .padding(.bottom, s(110) + insets.bottom)
                    .frame(width: list.width, height: list.height, alignment: .topLeading)
                    .transition(reduceMotion ? .opacity : .offset(x: s(80)).combined(with: .opacity))
            } else {
                categoryRows(s, place: place, width: list.width)
                    .frame(width: list.width, height: list.height, alignment: .topLeading)
                    .id(place.category)
                    .transition(categoryTransition(s, move: place.move))
            }
        }
        .place(list, alignment: .topLeading)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.9),
                   value: place.category)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.9),
                   value: place.log)
    }

    private func closeLog() {
        Feedback.play(.back)
        state.settingsPlace.closeLog()
    }

    // A check's pill in place of its row's plain value.
    private func checkControl(_ item: SettingItem, _ s: SettingsLayout) -> AnyView? {
        if item.id == runAllChecksID {
            return AnyView(CheckPill(state: diagnostics.runningAll ? .running : .notRun, layout: s))
        }
        guard let check = DiagnosticCheck.allCases.first(where: { checkItemID($0) == item.id }) else { return nil }
        return AnyView(CheckPill(state: diagnostics.state(check), layout: s))
    }

    private func categoryTransition(_ s: SettingsLayout, move: ShelfMove) -> AnyTransition {
        let removal = AnyTransition.opacity.animation(.easeOut(duration: 0.14))
        guard !reduceMotion else { return .asymmetric(insertion: .opacity, removal: removal) }
        let insertion: AnyTransition = move == .up ? .offset(y: -s(60)) : .offset(y: s(60))
        return .asymmetric(insertion: insertion.combined(with: .opacity), removal: removal)
    }

    private func categoryRows(_ s: SettingsLayout, place: SettingsPlace, width: CGFloat) -> some View {
        let sections = settingsSections(place.category, state: state, service: service)
        let items = sections.flatMap(\.items)
        let focusedID = pad.connected && !place.inColumn && items.indices.contains(place.row) ? items[place.row].id
            : nil
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: s(48.3)) {
                    ForEach(sections) { section in
                        SettingsCard(section: section, layout: s, focused: focusedID, light: rowLight,
                                     lead: { gameCover($0, s) },
                                     under: { touchGame($0, in: state.library) != nil ? s.gameControlsUnder
                                                  : s.controlUnder(settingsRowKind($0)) },
                                     control: { limitControl($0, s, place: place, focusedID: focusedID)
                                                    ?? checkControl($0, s) ?? gameControl($0, s) }) { item in
                            tap(item, in: items)
                        }
                        .id("section \(section.title)")
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: focusedID)
                .animation(.easeInOut(duration: 0.25), value: items.map(\.id))
                .padding(.leading, s.listLeading)
                .padding(.trailing, s.listTrailing)
                .padding(.top, s(Self.firstHeader))
                // Room under the rows for the speed limit's row to come up above the keyboard.
                .padding(.bottom, (limitTyping ? s(560) : s(80)) + insets.bottom)
                .frame(width: width, alignment: .leading)
            }
            .onChange(of: limitTyping) { typing in
                guard typing else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) {
                    proxy.scrollTo(limitSettingID, anchor: .top)
                }
            }
            .onChange(of: focusedID) { id in
                guard let id else { return }
                // The first row of a section brings its header into view with it.
                let first = sections.first { $0.items.first?.id == id }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                    proxy.scrollTo(first.map { "section \($0.title)" } ?? id, anchor: nil)
                }
            }
        }
    }

    // The speed limit's switch and value, in its row; the controller's ring on the one it is on.
    private func limitControl(_ item: SettingItem, _ s: SettingsLayout, place: SettingsPlace,
                              focusedID: String?) -> AnyView? {
        guard item.id == limitSettingID else { return nil }
        let focus: LimitStop? = focusedID == limitSettingID ? (place.onValue ? .value : .toggle) : nil
        return AnyView(LimitControl(service: service, layout: s, focus: focus, wheels: place.wheels,
                                    typingChanged: { limitTyping = $0 }))
    }

    // A game's row in Controller: its cover, and its stepper or own layout with Edit.
    private func gameCover(_ item: SettingItem, _ s: SettingsLayout) -> AnyView? {
        touchGame(item, in: state.library).map { AnyView(TouchGameCover(game: $0, layout: s)) }
    }

    private func gameControl(_ item: SettingItem, _ s: SettingsLayout) -> AnyView? {
        touchGame(item, in: state.library).map { game in
            AnyView(TouchGameControl(item: item, layout: s) { editTouchGame(game) })
        }
    }

    // What A does on the row the controller is on, and the buttons that work everywhere on Settings.
    private func hints(_ place: SettingsPlace) -> [PadHint] {
        if place.wheels != nil { return limitWheelHints }
        if place.log != nil {
            return [PadHint(buttons: [.b], label: "Back"),
                    PadHint(buttons: [.leftShoulder, .rightShoulder], label: "Category")]
        }
        var hints: [PadHint] = []
        if place.inColumn {
            hints.append(PadHint(buttons: [.a], label: "Select"))
        } else {
            let items = settingsSections(place.category, state: state, service: service).flatMap(\.items)
            if items.indices.contains(place.row), touchGame(items[place.row], in: state.library) != nil {
                hints += touchGameHints(items[place.row])
            } else if items.indices.contains(place.row) {
                switch settingsRowKind(items[place.row]) {
                case .toggle: hints.append(PadHint(buttons: [.a], label: "Switch"))
                case .choice: hints.append(PadHint(buttons: [.a], label: "Change"))
                case .action: hints.append(PadHint(buttons: [.a], label: diagnosticsHint(items[place.row]) ?? "Open"))
                case .info: break
                case .pair:
                    let label = place.onValue && service.limitOn ? "Change" : service.limitOn ? "Turn off" : "Turn on"
                    hints.append(PadHint(buttons: [.a], label: label))
                }
            }
        }
        return hints + [PadHint(buttons: [.b], label: "Back"),
                        PadHint(buttons: [.leftShoulder, .rightShoulder], label: "Category")]
    }

    // A tap changes the setting as A does, and puts the controller there.
    private func tap(_ item: SettingItem, in items: [SettingItem]) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { state.settingsPlace.focusRow(index) }
        if item.id == "version" {
            state.versionTapped()
            return
        }
        guard settingsRowKind(item) != .info, item.id != limitSettingID else { return }
        Feedback.play(item.cue)
        item.activate()
    }
}

struct PadHint: Identifiable {
    let buttons: [PadButton]
    let label: String
    var id: String { label }
}

// The controller's buttons and what they do here, on the dark pill the other screens use; LB and RB share a hint.
struct PadHints: View {
    let glyphs: [PadButton: String]
    let hints: [PadHint]
    let unit: CGFloat

    var body: some View {
        HStack(spacing: unit * 38) {
            ForEach(hints) { hint in
                HStack(spacing: unit * 16) {
                    HStack(spacing: unit * 6) {
                        ForEach(hint.buttons, id: \.self) { button in
                            Image(systemName: glyphs[button] ?? "circle")
                                .resizable()
                                .scaledToFit()
                                .frame(width: unit * 32, height: unit * 32)
                        }
                    }
                    Text(hint.label)
                        .font(.system(size: unit * 28, weight: .medium))
                        .tracking(-unit * 0.7)
                }
                .transition(.opacity)
            }
        }
        .foregroundStyle(Color(hex: 0xebf0f8))
        .lineLimit(1)
        .padding(.horizontal, unit * 24)
        .frame(height: unit * 60)
        .background(Capsule().fill(Color(hex: 0x242830, opacity: 0.96)))
        .fixedSize()
        .animation(.easeInOut(duration: 0.2), value: hints.map(\.label))
    }
}

// A section: its name over a card of its settings, a line between each two.
private struct SettingsCard: View {
    let section: SettingsSection
    let layout: SettingsLayout
    let focused: String?
    let light: Namespace.ID
    // A row's own picture and control, in place of its setting's icon and control, and whether the control goes under
    // its text.
    let lead: (SettingItem) -> AnyView?
    let under: (SettingItem) -> Bool
    let control: (SettingItem) -> AnyView?
    let tap: (SettingItem) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = layout
        VStack(alignment: .leading, spacing: 0) {
            Text(section.title.uppercased())
                .sectionTitle(s)
                .padding(.leading, s(1))
                .padding(.bottom, s(15.6))
            VStack(spacing: 0) {
                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                    SettingsRow(item: item, layout: s, focused: focused == item.id, light: light, lead: lead(item),
                                under: under(item), control: control(item)) { tap(item) }
                        .id(item.id)
                        .transition(reduceMotion ? .opacity : .settingRow)
                    if index < section.items.count - 1 {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: s.line(2))
                            .padding(.horizontal, s(32))
                    }
                }
            }
            .cardBackground(s)
        }
    }
}

extension View {
    // Settings' card: a faint glass with a thin rim.
    func cardBackground(_ s: SettingsLayout) -> some View {
        let shape = RoundedRectangle(cornerRadius: s(26), style: .continuous)
        return background(shape.fill(Color.white.opacity(0.072)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.09), lineWidth: s.line(2)))
    }

    // A section's name over its card, as Settings' mockup writes it.
    func sectionTitle(_ s: SettingsLayout) -> some View {
        font(.system(size: s(27), weight: .semibold))
            .tracking(s(1.2))
            .foregroundStyle(Color(hex: 0x8f97a7))
    }
}

// One setting: its icon, title and line under it, and on the right what it is now; where the list is too narrow for
// that beside them, what it is goes under them.
private struct SettingsRow: View {
    let item: SettingItem
    let layout: SettingsLayout
    let focused: Bool
    let light: Namespace.ID
    let lead: AnyView?
    let under: Bool
    let control: AnyView?
    let tap: () -> Void

    var body: some View {
        let s = layout
        Group {
            if under {
                VStack(alignment: .trailing, spacing: s(16)) {
                    HStack(spacing: 0) {
                        icon
                        text.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    value
                }
            } else {
                HStack(spacing: 0) {
                    icon
                    text
                    Spacer(minLength: s(24))
                    value
                }
            }
        }
        .padding(.vertical, s(28))
        .frame(minHeight: s(132))
        .background {
            if focused {
                RowLight(layout: s, corner: 19)
                    .padding(s(7))
                    .matchedGeometryEffect(id: "row light", in: light)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(focused ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, tap)
    }

    @ViewBuilder
    private var icon: some View {
        let s = layout
        if let lead {
            lead
        } else {
            Image(systemName: item.symbol)
                .resizable()
                .scaledToFit()
                .frame(width: s(42), height: s(42))
                .foregroundStyle(Color(hex: item.id == supportSettingID ? 0xff4d6d : 0x40a6f3))
                .padding(.leading, s(37))
                .padding(.trailing, s(29))
        }
    }

    private var text: some View {
        let s = layout
        return VStack(alignment: .leading, spacing: s(7.5)) {
            Text(item.title)
                .font(.system(size: s(32.5), weight: .semibold))
                .tracking(s.closing(32.5))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let note = item.note {
                Text(note)
                    .font(.system(size: s(26)))
                    .tracking(s.closing(26))
                    .foregroundStyle(Color(hex: 0xacb5c2))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var value: some View {
        Group {
            if let control { control } else { SettingsControl(item: item, layout: layout) }
        }
        .padding(.trailing, layout(32))
    }
}

// The frame on the row the controller is on, in the column's colours. Drawn as lines, not a painted glow, so it keeps
// its shape as it glides between rows of different heights.
struct RowLight: View {
    let layout: SettingsLayout
    // In the mockup's pixels.
    let corner: CGFloat

    var body: some View {
        let s = layout
        let shape = RoundedRectangle(cornerRadius: s(corner), style: .continuous)
        let edge = LinearGradient(colors: [Color(hex: 0x4ff0f8), Color(hex: 0x2f8cf0)], startPoint: .leading,
                                  endPoint: .trailing)
        shape.fill(LinearGradient(colors: [Color(hex: 0x144c60), Color(hex: 0x203f54), Color(hex: 0x1d3856)],
                                  startPoint: .leading, endPoint: .trailing))
            .opacity(0.9)
            .overlay(shape.stroke(edge, lineWidth: s(12)).opacity(0.14))
            .overlay(shape.stroke(edge, lineWidth: s(6)).opacity(0.3))
            .overlay(shape.strokeBorder(edge, lineWidth: s(3)))
            .allowsHitTesting(false)
    }
}

// What a setting is now: a switch, a value to step through, a value that opens something, or a fact. A stepper keeps
// the room of the widest of `room`, so rows of the same values line up.
struct SettingsControl: View {
    let item: SettingItem
    let layout: SettingsLayout
    var room: [String] = []

    var body: some View {
        let s = layout
        switch item.value {
        case .toggle(let on, _):
            SettingsSwitch(on: on, layout: s)
        case .choice(let names, let index, let enabled, _):
            stepper(names.indices.contains(index) ? names[index] : "",
                    back: stepChoice(index, by: -1, enabled: enabled) != index,
                    forward: stepChoice(index, by: 1, enabled: enabled) != index)
        case .level(let level, _):
            stepper("\(Int((level * 100).rounded()))%", back: level > 0, forward: level < 1)
        case .action(let text, _) where item.id == supportSettingID:
            HStack(spacing: s(14)) {
                Image(systemName: "cup.and.saucer.fill")
                Text(text ?? "").lineLimit(1)
            }
            .font(.system(size: s(30), weight: .bold))
            .tracking(s.closing(30))
            .foregroundStyle(Color(hex: 0x2a1a0c))
            .padding(.leading, s(22))
            .padding(.trailing, s(26))
            .frame(height: s(63))
            .background(Capsule().fill(LinearGradient(colors: [Color(hex: 0xffd54a), Color(hex: 0xffb21f)],
                                                      startPoint: .top, endPoint: .bottom)))
        case .action(let text, _):
            if let text {
                ValuePill(layout: s, leading: 27, trailing: 26, spacing: 20) {
                    Text(text)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                    chevron("chevron.right", enabled: true)
                }
                .animation(.easeInOut(duration: 0.25), value: text)
            } else {
                chevron("chevron.right", enabled: true)
                    .padding(.trailing, s(26))
            }
        case .info(let text):
            Text(text)
                .font(.system(size: s(29)).monospacedDigit())
                .tracking(s.closing(29))
                .foregroundStyle(Color(hex: 0xacb5c2))
                .lineLimit(1)
        }
    }

    // ‹ value ›: the arrows step it, a tap on the row goes round.
    private func stepper(_ value: String, back: Bool, forward: Bool) -> some View {
        let s = layout
        return ValuePill(layout: s, leading: 6, trailing: 6, spacing: 4) {
            arrow("chevron.left", enabled: back, by: -1)
            ZStack {
                ForEach(room, id: \.self) { Text($0).monospacedDigit().lineLimit(1).hidden() }
                Text(value)
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            .frame(minWidth: s(80))
            arrow("chevron.right", enabled: forward, by: 1)
        }
        .animation(.easeInOut(duration: 0.2), value: value)
    }

    private func arrow(_ symbol: String, enabled: Bool, by step: Int) -> some View {
        let s = layout
        return Button {
            Feedback.play(.move)
            item.step(by: step)
        } label: {
            chevron(symbol, enabled: enabled)
                .frame(width: s(44), height: s(63))
                .contentShape(MinimumHit())
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .accessibilityLabel(step < 0 ? "Previous" : "Next")
    }

    private func chevron(_ symbol: String, enabled: Bool) -> some View {
        let s = layout
        return Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .frame(width: s(12), height: s(21))
            .foregroundStyle(Color(hex: 0x8499a9).opacity(enabled ? 1 : 0.35))
    }
}

// The pill a value sits in, as the account's does in the mockup. Paddings and spacing are in the mockup's pixels.
struct ValuePill<Content: View>: View {
    let layout: SettingsLayout
    let leading: CGFloat
    let trailing: CGFloat
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let s = layout
        HStack(spacing: s(spacing)) { content }
            .font(.system(size: s(30), weight: .semibold))
            .tracking(s.closing(30))
            .foregroundStyle(.white)
            .padding(.leading, s(leading))
            .padding(.trailing, s(trailing))
            .frame(height: s(63))
            .background(Capsule().fill(Color.white.opacity(0.095)))
    }
}

// A screen's title, the status at the right end of its row. Where the status leaves too little room, the title
// shrinks a little rather than run under it.
struct ScreenHeader<Status: View>: View {
    let title: String
    let layout: SettingsLayout
    // The status, with the account's name or without it, where the title leaves it no room.
    @ViewBuilder let status: (_ named: Bool) -> Status

    var body: some View {
        let s = layout
        ViewThatFits(in: .horizontal) {
            row(named: true)
            row(named: false)
        }
        .place(s.headerFrame, alignment: .leading)
        .frame(width: s.size.width, height: s.headerFrame.maxY, alignment: .topLeading)
    }

    private func row(named: Bool) -> some View {
        let s = layout
        let m = s.column
        return HStack(spacing: 0) {
            Text(title)
                .font(.system(size: m(73), weight: .bold))
                .tracking(m.closing(73, by: 0.01))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .layoutPriority(1)
            Spacer(minLength: s(20))
            status(named)
        }
    }
}

// The mockup's switch: blue with the knob on the right when on.
struct SettingsSwitch: View {
    let on: Bool
    let layout: SettingsLayout

    var body: some View {
        let s = layout
        Capsule()
            .fill(on ? Color(hex: 0x279dff) : Color.white.opacity(0.16))
            .frame(width: s(100), height: s(61))
            .overlay(alignment: on ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .frame(width: s(51), height: s(51))
                    .padding(s(5))
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: on)
            .accessibilityValue(on ? "On" : "Off")
    }
}
