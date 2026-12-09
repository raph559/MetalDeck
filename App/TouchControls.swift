import Combine
import GameController
import UIKit

// The on-screen controls: when they show, which layout the game in front plays with, and the layouts kept.
@MainActor
final class TouchControls: ObservableObject {
    static let shared = TouchControls()
    private static let modeKey = "touchControls"
    private static let hapticsKey = "touchControlsHaptics"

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
    private(set) var family = TouchFamily.controller
    private var shown = false
    private var shownScope: TouchLayoutScope?
    private var cancellables: Set<AnyCancellable> = []
    // The layout editor, over everything while it is open.
    @Published private(set) var editing = false
    private var editor: TouchEditorView?
    weak var root: UIViewController?
    // After the editor opens or closes, for the controller's way and the controls over the game.
    var editorChanged: (() -> Void)?
    var gameName: ((UInt32) -> String?)?
    // Quick settings' Edit over a game: the menus go and the editor comes.
    var editRequested: (() -> Void)?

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

    // What is in front: a game with nothing over it, which game, and which family's layout it starts from.
    func gameChanged(free: Bool, game: UInt32?, family: TouchFamily) {
        guard free != gameFree || game != self.game || family != self.family else { return }
        gameFree = free
        self.game = game
        self.family = family
        update()
    }

    func update() {
        let show = touchControlsShown(mode: mode, controllerConnected: controllerConnected, gameInFront: gameFree,
                                      covered: editing)
        guard show else {
            if shown { disappear() }
            return
        }
        let (layout, scope) = layouts.inUse(game: game, family: family)
        if layout != overlay.layout { overlay.apply(layout) }
        if !shown || scope != shownScope {
            log?("MetalDeck: on-screen controls shown (\(mode.title)\(controllerConnected ? ", a controller is connected" : "")), "
                 + "\(layoutName(scope)) layout, \(layout.controls.count) controls")
        }
        shownScope = scope
        if !shown { appear() }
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
        openEditor(game: game, family: family)
    }

    // From Settings: a family's default.
    func edit(_ family: TouchFamily) {
        openEditor(game: nil, family: family)
    }

    // The controller's B: Done.
    func finishEditing() {
        editor?.model.done()
    }

    private func openEditor(game: UInt32?, family: TouchFamily) {
        guard editor == nil, let root, let host = root.view else { return }
        let layout = game.map { layouts.inUse(game: $0, family: family).layout } ?? layouts.layout(for: family)
        let model = TouchEditorModel(layout: layout, family: family, familyLayout: layouts.layout(for: family),
                                     gameID: game, gameName: game.flatMap { gameName?($0) })
        model.finish = { [weak self] keep in self?.closeEditor(keeping: keep) }
        let view = TouchEditorView(model: model)
        view.frame = host.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.addChild(view.host)
        host.addSubview(view)
        view.host.didMove(toParent: root)
        editor = view
        editing = true
        log?("MetalDeck: on-screen controls editor opened for \(game.map { "game \($0)" } ?? family.title.lowercased())")
        editorChanged?()
        view.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled { view.canvas.transform = CGAffineTransform(scaleX: 0.97, y: 0.97) }
        UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut]) {
            view.alpha = 1
            view.canvas.transform = .identity
        }
    }

    private func closeEditor(keeping keep: Bool) {
        guard let view = editor else { return }
        if keep { keepEdited(view.model) }
        editor = nil
        view.isUserInteractionEnabled = false
        view.endEditing(true)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn]) {
            view.alpha = 0
        } completion: { _ in
            view.host.willMove(toParent: nil)
            view.removeFromSuperview()
            view.host.removeFromParent()
        }
        editing = false
        editorChanged?()
        update()
    }

    // Done: the layout goes where the editor says. One the same as what it would fall back to isn't kept, so a game
    // follows its family's default and a default MetalDeck's own; a game's layout kept for its family is its own no
    // more.
    private func keepEdited(_ model: TouchEditorModel) {
        let layout = model.layout
        if model.forGame, let game = model.gameID {
            if layout == layouts.layout(for: model.family) { layouts.reset(.game(game)) } else { layouts.save(layout, for: .game(game)) }
        } else {
            if layout == .builtIn(model.family) {
                layouts.reset(.family(model.family))
            } else {
                layouts.save(layout, for: .family(model.family))
            }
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

    func resetGames() {
        layouts.resetGames()
        store()
    }

    private func store() {
        do {
            try layouts.write(Self.layoutsURL)
        } catch {
            log?("MetalDeck: the on-screen controls' layouts weren't saved: \(error.localizedDescription)")
        }
        changed?()
        update()
    }
}
