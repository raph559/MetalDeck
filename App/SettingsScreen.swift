import SwiftUI

func appVersion() -> String {
    let bundle = Bundle.main
    let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    return "\(version) (\(build))"
}

struct SettingsGroup {
    let title: String
    let items: [SettingItem]
}

@MainActor
func settingsGroups(state: HomeState, service: SteamService) -> [SettingsGroup] {
    let settings = state.settings
    let account = service.storeState.accountLine
    return [
        SettingsGroup(title: "Steam", items: [
            SettingItem(id: "account", symbol: "person.crop.circle.fill", title: "Steam account",
                        note: "Sign in, refresh the library or sign out",
                        value: .action(account) { state.cover = .signIn }),
            SettingItem(id: "steamForGames", symbol: "link", title: "Steam for games",
                        note: "Let games talk to Steam using your account (no web helper)",
                        value: .toggle(service.steamForGames) { on in
                            if on { state.ask(steamForGamesNotice(service)) } else { service.setSteamForGames(false) }
                        }),
        ]),
        SettingsGroup(title: "Startup", items: [
            SettingItem(id: "startup", symbol: "sparkles", title: "Startup animation",
                        note: "The logo when MetalDeck opens",
                        value: .toggle(settings.startupShown) { settings.startupShown = $0 }),
        ]),
        SettingsGroup(title: "Sound and haptics", items: [
            SettingItem(id: "interfaceSounds", symbol: "speaker.wave.2.fill", title: "Interface sounds",
                        note: "Soft sounds as you move and choose, and at startup, at the volume the buttons set",
                        value: .toggle(settings.interfaceSounds) { settings.interfaceSounds = $0 }),
            SettingItem(id: "haptics", symbol: "hand.tap.fill", title: "Haptics",
                        note: "Taps as you move and choose, and at startup",
                        value: .toggle(settings.haptics) { settings.haptics = $0 }),
        ]),
        SettingsGroup(title: "Games", items: settings.gameItems),
        SettingsGroup(title: "Controller", items: [
            SettingItem(id: "psButton", symbol: "playstation.logo", title: "PS button",
                        note: "Add LiveContainer to Home Button Overrides in iOS, so PS opens MetalDeck's menu",
                        value: .action("Open Settings") { openControllerSettings() }),
        ]),
        SettingsGroup(title: "System", items: [
            SettingItem(id: "diagnostics", symbol: "stethoscope", title: "Diagnostics",
                        note: "Checks and test sessions", value: .action(nil) { state.cover = .diagnostics }),
            SettingItem(id: "logs", symbol: "text.alignleft", title: "Logs",
                        note: "This launch and the engine's log files", value: .action(nil) { state.cover = .logs }),
        ]),
        SettingsGroup(title: "About", items: [
            SettingItem(id: "version", symbol: "info.circle.fill", title: "MetalDeck", value: .info(appVersion())),
        ]),
    ]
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

struct SettingsScreen: View {
    @ObservedObject var state: HomeState
    @ObservedObject var settings: EngineSettings
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets

    var body: some View {
        let groups = settingsGroups(state: state, service: service)
        let ids = groups.flatMap(\.items).map(\.id)
        ZStack(alignment: .topLeading) {
            Palette.background
            LinearGradient(colors: [Palette.accent.opacity(0.12), .clear], startPoint: .top, endPoint: .center)
            ScreenColumn(insets: insets) { width in
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .headerRow(insets)
                        .padding(.top, insets.top + 10)
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(groups.indices, id: \.self) { group in
                                    Text(groups[group].title)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Palette.secondary)
                                        .padding(.top, group == 0 ? 4 : 18)
                                        .padding(.leading, 12)
                                        .padding(.bottom, 2)
                                    ForEach(groups[group].items) { item in
                                        SettingRow(item: item, focused: pad.connected
                                                       && ids.indices.contains(state.settingsFocus)
                                                       && ids[state.settingsFocus] == item.id)
                                            .id(item.id)
                                            .transition(.settingRow)
                                    }
                                }
                            }
                            .animation(.easeInOut(duration: 0.25), value: ids)
                            .frame(width: width, alignment: .leading)
                            .padding(.top, 14)
                            .padding(.bottom, max(insets.bottom, 16) + 56)
                        }
                        .frame(width: width)
                        .onChange(of: state.settingsFocus) { focus in
                            guard ids.indices.contains(focus) else { return }
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(ids[focus], anchor: .center) }
                        }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.startLocation.x < insets.leading + 30 && value.translation.width > 80
                && abs(value.translation.height) < 60 {
                state.leaveSettings()
            }
        })
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                Feedback.play(.back)
                state.leaveSettings()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.backward")
                    Text(state.settingsBackTitle)
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.primary.opacity(0.85))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            Text("Settings")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.primary)
            Spacer()
        }
    }
}
