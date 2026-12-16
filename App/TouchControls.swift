import Combine
import GameController
import UIKit

// The on-screen controls: when they show, which layout the game in front plays with, and the layouts kept.
@MainActor
final class TouchControls: ObservableObject {
    static let shared = TouchControls()
    private static let modeKey = "touchControls"
    private static let hapticsKey = "touchControlsHaptics"
    private static let aimingKey = "touchControlsAimingGames"

    private static var layoutsURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MetalDeck/touch-layouts.json")
    }

    @Published private(set) var layouts: TouchLayouts
    let overlay = TouchControlsView()
    var log: ((String) -> Void)?
    // After a setting or a layout changes, for the rows that show them.
    var changed: (() -> Void)?
    private var controllerConnected = false
    // A game is in front with nothing drawn over it.
    private var gameFree = false
    private(set) var game: UInt32?
    // Steam's rule for the game in front; the player's choice for it comes first.
    private var steamFamily = TouchFamily.controller
    private var shown = false
    private var hiding = MenuHiding(aimingGames: Set((UserDefaults.standard.array(forKey: TouchControls.aimingKey)
            as? [Int] ?? []).compactMap { UInt32(exactly: $0) }))
    private var shownScope: TouchLayoutScope?
    private var cancellables: Set<AnyCancellable> = []
    // The layout editor, over everything while it is open.
    @Published private(set) var editing = false
    private var editor: TouchEditorController?
    weak var root: UIViewController?
    // After the editor opens or closes, for the controller's way and the controls over the game.
    var editorChanged: (() -> Void)?
    var gameName: ((UInt32) -> String?)?
    // Quick settings' Edit over a game: the menus go and the editor comes.
    var editRequested: (() -> Void)?
    // A game's family chosen, for the controller of a game running.
    var familyChosen: ((UInt32) -> Void)?

    private init() {
        layouts = TouchLayouts.read(Self.layoutsURL)
        overlay.alpha = 0
        overlay.isHidden = true
        overlay.haptics = UserDefaults.standard.object(forKey: Self.hapticsKey) as? Bool ?? true
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            Task { @MainActor in self?.overlay.releaseAll() }
        }
    }

    var mode: TouchControlsMode {
        get { TouchControlsMode(rawValue: UserDefaults.standard.integer(forKey: Self.modeKey)) ?? .automatic }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.modeKey)
            objectWillChange.send()
            log?("MetalDeck: on-screen controls \(newValue.title.lowercased())")
            changed?()
            update()
        }
    }

    var haptics: Bool {
        get { overlay.haptics }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.hapticsKey)
            objectWillChange.send()
            overlay.haptics = newValue
            changed?()
        }
    }

    // The controls go over the game's screen, under its menu button. Their Guide reaches the app as the controller's PS
    // does, through the engine.
    func attach(to session: MetalSessionController, pad: PadInput) {
        overlay.frame = session.view.bounds
        session.addControlsView(overlay)
        overlay.screenChanged = { [weak self] in self?.update() }
        overlay.keyboardToggled = { [weak self, weak session] in
            session?.toggleKeyboard()
            self?.log?("MetalDeck: on-screen controls opened or closed the keyboard")
        }
        overlay.xPixelsPerPoint = { [weak session] in
            session.map { pixelsPerPoint(xScreen: $0.xScreenSize, shown: $0.shownScreenSize) } ?? 1
        }
        overlay.note = { [weak self] line in self?.log?("MetalDeck: on-screen controls: \(line)") }
        overlay.passTap = { [weak session] touch, event in session?.passTap(touch, event: event) }
        overlay.holdingChanged = { [weak self] holding in self?.holdingChanged(holding) }
        overlay.tapsInPlace = { [weak self] in self.map { tapClicksInPlace($0.hiding.pointer) } ?? false }
        pad.$connected
            .sink { [weak self] connected in
                guard let self, connected != self.controllerConnected else { return }
                self.controllerConnected = connected
                self.update()
            }
            .store(in: &cancellables)
        // The engine lets the on-screen controller go as any controller comes or goes, a second one too; what the
        // controls hold goes again once its own handler has run.
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.shown else { return }
                    self.overlay.resend()
                }
            }
        }
    }

    // What is in front: a game with nothing over it, which game, and Steam's rule for it.
    func gameChanged(free: Bool, game: UInt32?, steam: TouchFamily) {
        hiding.gameChanged(game)
        guard free != gameFree || game != self.game || steam != steamFamily else { return }
        if game != self.game { overlay.flushSwipes() }
        gameFree = free
        self.game = game
        steamFamily = steam
        update()
    }

    // The family the game in front plays with.
    var family: TouchFamily {
        game.map { layouts.family(of: $0, steam: steamFamily) } ?? steamFamily
    }

    // A game's family in Settings, and the player's choice of it.
    func family(of game: Game) -> TouchFamily {
        layouts.family(of: game.id, steam: TouchFamily(steam: game))
    }

    func choose(_ family: TouchFamily, for game: Game) {
        choose(family, for: game.id, steam: TouchFamily(steam: game))
    }

    // Quick settings over a game: the family of the game in front.
    func chooseInGame(_ family: TouchFamily) {
        guard let game else { return }
        choose(family, for: game, steam: steamFamily)
    }

    private func choose(_ family: TouchFamily, for appid: UInt32, steam: TouchFamily) {
        layouts.choose(family, for: appid, steam: steam)
        log?("MetalDeck: on-screen controls: game \(appid) plays with \(layoutName(.family(family))) layout"
             + (family == steam ? ", Steam's rule" : ", chosen over Steam's rule"))
        store()
        familyChosen?(appid)
    }

    // Over a game whose controls the mode shows: whether they are hidden there, and the player hiding or showing them.
    var hideOffered: Bool {
        game != nil && touchControlsShown(mode: mode, controllerConnected: controllerConnected, gameInFront: true,
                                          covered: false)
    }

    var hiddenInGame: Bool {
        get { !hiding.shown }
        set {
            hiding.choose(shown: !newValue)
            log?(hiding.choice == nil ? "MetalDeck: on-screen controls shown again by hand, MetalDeck's to show once more"
                 : "MetalDeck: on-screen controls \(newValue ? "hidden" : "shown") by hand until the game ends")
            objectWillChange.send()
            changed?()
            update()
        }
    }

    // A game started, the same one again too: what was chosen or seen over its last start goes, and the engine tells
    // its pointer until it ends.
    func gameStarted(_ game: UInt32) {
        hiding.gameStarted(game)
        log?("MetalDeck: on-screen controls: watching game \(game)'s pointer")
        pinguin_gamepad_set_cursor_handler { [weak self] captured, cursorShown in
            self?.pointerChanged(captured: captured, cursorShown: cursorShown)
        }
    }

    // Nothing more is watched of the pointer, and nothing is known of it.
    func gameEnded() {
        pinguin_gamepad_set_cursor_handler(nil)
        let wasShown = hiding.shown
        hiding.gameStarted(nil)
        hidingChanged(from: wasShown)
    }

    // What the engine says of the game's pointer: a game seen taking it to aim is kept, and its controls go while it
    // shows a free cursor.
    func pointerChanged(captured: Bool, cursorShown: Bool) {
        let wasShown = hiding.shown, pointer = GamePointer(captured: captured, cursorShown: cursorShown)
        if pointer != hiding.pointer {
            log?("MetalDeck: on-screen controls: the game's pointer is \(pointer.title); a tap in a zone clicks "
                 + (tapClicksInPlace(pointer) ? "where the pointer is" : "at the finger"))
        }
        if hiding.pointerChanged(pointer), let game {
            UserDefaults.standard.set(hiding.aimingGames.sorted().map(Int.init), forKey: Self.aimingKey)
            log?("MetalDeck: on-screen controls: game \(game) took the pointer to aim, so they go while it shows a free "
                 + "cursor")
        }
        hidingChanged(from: wasShown)
    }

    private func holdingChanged(_ holding: Bool) {
        let wasShown = hiding.shown
        hiding.holdingChanged(holding)
        hidingChanged(from: wasShown)
    }

    private func hidingChanged(from wasShown: Bool) {
        guard hiding.shown != wasShown else { return }
        log?("MetalDeck: on-screen controls " + (hiding.shown ? "back over the game" : "go while the game shows a cursor"))
        objectWillChange.send()
        changed?()
        update()
    }

    func update() {
        let show = touchControlsShown(mode: mode, controllerConnected: controllerConnected, gameInFront: gameFree,
                                      covered: editing) && hiding.shown
        guard show else {
            if shown { disappear() }
            return
        }
        let screen = TouchScreen(bounds: overlay.bounds, insets: TouchInsets(overlay.safeAreaInsets))
        if overlay.window != nil { upgrade(on: screen) }
        let (layout, scope) = layouts.inUse(game: game, family: family, on: screen)
        if layout != overlay.layout { overlay.apply(layout) }
        if !shown || scope != shownScope {
            let chosen = family != steamFamily ? " (chosen over Steam's rule)" : ""
            log?("MetalDeck: on-screen controls shown (\(mode.title)\(controllerConnected ? ", a controller is connected" : "")), "
                 + "\(layoutName(scope)) layout\(chosen), \(layout.controls.count) controls")
        }
        shownScope = scope
        if !shown { appear() }
    }

    // A file before version 3 kept its layouts in this screen's points, and one before version 4 a stick's sensitivity
    // at twice the number: the first time the screen is known, they are kept in the iPhone 16 Pro's units from the
    // screen's edges and at half the number instead, each control staying where it was and each stick as sensitive.
    private func upgrade(on screen: TouchScreen) {
        guard layouts.upgradeNeeded, !screen.bounds.isEmpty else { return }
        let from = layouts.version
        layouts = layouts.upgraded(on: screen)
        let points = from < 3 ? "in the iPhone 16 Pro's units at a scale of " + String(format: "%.3f", screen.scale)
            + " and " : ""
        log?("MetalDeck: on-screen controls' layouts of version \(from) kept \(points)with their sensitivities' numbers "
             + "halved, for the same feel")
        write()
    }

    private func layoutName(_ scope: TouchLayoutScope) -> String {
        switch scope {
        case .family(let family): return family == .controller ? "the controller games'" : "the keyboard and mouse games'"
        case .game: return "the game's own"
        }
    }

    // In with a fade, settling from a little larger; with Reduce Motion only the fade.
    private func appear() {
        shown = true
        overlay.isHidden = false
        overlay.isUserInteractionEnabled = true
        overlay.prepareHaptics()
        if !UIAccessibility.isReduceMotionEnabled && overlay.alpha == 0 {
            overlay.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
        }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.overlay.alpha = 1
            self.overlay.transform = .identity
        }
    }

    private func disappear() {
        shown = false
        shownScope = nil
        overlay.detach()
        overlay.isUserInteractionEnabled = false
        log?("MetalDeck: on-screen controls hidden")
        UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseIn]) {
            self.overlay.alpha = 0
        } completion: { _ in
            if !self.shown { self.overlay.isHidden = true }
        }
    }

    // Over a game: the layout it plays with, kept for it alone or for its whole family.
    func editInGame() {
        guard let game else { return }
        openEditor(game: game, family: family, overGame: true)
    }

    // From Settings: a family's default.
    func edit(_ family: TouchFamily) {
        openEditor(game: nil, family: family, overGame: false)
    }

    // From Settings: a game's own layout, which starts from its family's.
    func edit(_ game: Game) {
        openEditor(game: game.id, family: family(of: game), overGame: false, name: game.name)
    }

    // The controller's B: Done.
    func finishEditing() {
        editor?.model.done()
    }

    private func openEditor(game: UInt32?, family: TouchFamily, overGame: Bool, name: String? = nil) {
        guard editor == nil, let root, let host = root.view else { return }
        let screen = TouchScreen(bounds: host.bounds, insets: TouchInsets(host.safeAreaInsets))
        if host.window != nil { upgrade(on: screen) }
        let familyLayout = layouts.layout(for: family, on: screen)
        let layout = game.map { layouts.inUse(game: $0, family: family, on: screen).layout } ?? familyLayout
        let model = TouchEditorModel(layout: layout, family: family, familyLayout: familyLayout,
                                     builtIn: .builtIn(family, on: screen), gameID: game,
                                     gameName: name ?? game.flatMap { gameName?($0) }, overGame: overGame)
        model.finish = { [weak self] keep in self?.closeEditor(keeping: keep) }
        model.note = { [weak self] line in self?.log?("MetalDeck: on-screen controls editor: \(line)") }
        let editor = TouchEditorController(model: model)
        root.addChild(editor)
        editor.view.frame = host.bounds
        editor.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(editor.view)
        editor.didMove(toParent: root)
        self.editor = editor
        editing = true
        let what = game.map { "game \($0) (\(family.title.lowercased())' layout)" } ?? family.title.lowercased()
        log?("MetalDeck: on-screen controls editor opened for \(what)\(overGame ? " over it" : " from Settings")")
        editorChanged?()
        editor.animateIn()
    }

    private func closeEditor(keeping keep: Bool) {
        guard let editor else { return }
        if keep { keepEdited(editor.model) }
        self.editor = nil
        editor.animateOut {
            editor.willMove(toParent: nil)
            editor.view.removeFromSuperview()
            editor.removeFromParent()
        }
        editing = false
        log?("MetalDeck: on-screen controls editor closed")
        editorChanged?()
        update()
    }

    // Done: the layout goes where the editor says. One the same as what it would fall back to isn't kept, so a game
    // follows its family's default and a default MetalDeck's own; a game's layout kept for its family is its own no
    // more.
    private func keepEdited(_ model: TouchEditorModel) {
        let layout = model.layout
        if model.forGame, let game = model.gameID {
            if layout == model.familyLayout { layouts.reset(.game(game)) } else { layouts.save(layout, for: .game(game)) }
        } else {
            if layout == model.builtIn { layouts.reset(.family(model.family)) } else { layouts.save(layout, for: .family(model.family)) }
            if let game = model.gameID { layouts.reset(.game(game)) }
        }
        log?("MetalDeck: on-screen controls kept for \(model.forGame ? "the game" : model.family.title.lowercased()), "
             + "\(layout.controls.count) controls")
        store()
    }

    func save(_ layout: TouchLayout, for scope: TouchLayoutScope) {
        layouts.save(layout, for: scope)
        store()
    }

    func reset(_ scope: TouchLayoutScope) {
        layouts.reset(scope)
        store()
    }

    private func store() {
        write()
        changed?()
        update()
    }

    private func write() {
        do {
            try layouts.write(Self.layoutsURL)
        } catch {
            log?("MetalDeck: the on-screen controls' layouts weren't saved: \(error.localizedDescription)")
        }
    }
}

extension TouchInsets {
    init(_ insets: UIEdgeInsets) {
        self.init(top: Double(insets.top), left: Double(insets.left), bottom: Double(insets.bottom),
                  right: Double(insets.right))
    }
}
