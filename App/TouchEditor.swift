import Combine
import SwiftUI
import UIKit

// The layout being edited, the control picked in it, and the panels open over it.
@MainActor
final class TouchEditorModel: ObservableObject {
    // What the list of outputs changes: a button's or trigger's outputs, a stick's double tap, one of a stick's four
    // keys, or one of a d-pad's arms.
    enum Slot: Equatable {
        case outputs, click, key(Int), arm(Int)
    }

    // A question the bar asks before it acts.
    enum Ask: Equatable {
        case reset, discard
    }

    let family: TouchFamily
    let gameID: UInt32?
    let gameName: String?
    let overGame: Bool
    // What Reset goes back to: a game's layout to its family's default, a default to MetalDeck's own.
    let familyLayout: TouchLayout
    let builtIn: TouchLayout
    // Where Done keeps the layout: the game's own, or the default of its family.
    @Published private(set) var forGame: Bool
    @Published private(set) var layout: TouchLayout
    @Published var selected: Int? {
        didSet { if selected != oldValue { slot = nil } }
    }
    @Published var slot: TouchEditorModel.Slot?
    @Published var adding = false
    @Published var ask: Ask?
    private let started: TouchLayout
    // The screen, as the editor was laid out.
    var screen = TouchScreen(bounds: .zero)
    var finish: ((Bool) -> Void)?
    // A line for the log for each thing the player does in the editor, so it can be checked on the phone.
    var note: ((String) -> Void)?

    // Over a game, Done keeps the layout for it or for its family; from Settings, for the game or the family edited.
    init(layout: TouchLayout, family: TouchFamily, familyLayout: TouchLayout, builtIn: TouchLayout, gameID: UInt32?,
         gameName: String?, overGame: Bool) {
        self.layout = layout
        started = layout
        self.family = family
        self.familyLayout = familyLayout
        self.builtIn = builtIn
        self.gameID = gameID
        self.gameName = gameName
        self.overGame = overGame && gameID != nil
        forGame = gameID != nil
    }

    var control: TouchControl? { selected.flatMap(layout.control) }

    var changed: Bool { layout != started }

    var fallback: TouchLayout { forGame ? familyLayout : builtIn }

    var fallbackName: String { forGame ? "the default for \(family.title.lowercased())" : "MetalDeck's layout" }

    func update(_ control: TouchControl) {
        layout.update(control)
    }

    func set(_ value: TouchValue, _ number: Double) {
        guard let control else { return }
        update(value.setting(number, on: control))
    }

    func setForGame(_ forGame: Bool) {
        guard forGame != self.forGame else { return }
        self.forGame = forGame
        Feedback.play(.move)
        note?("keep for \(forGame ? "this game" : "all \(family.title.lowercased())")")
    }

    // The controls to add and a control's panel are never open at once.
    func toggleAdding() {
        adding.toggle()
        if adding { selected = nil }
        ask = nil
        Feedback.play(.select)
    }

    func add(_ addition: TouchAddition) {
        let center = CGPoint(x: screen.bounds.midX, y: screen.bounds.midY)
        let control = addedControl(addition, id: layout.nextID, family: family, center: center, screen: screen)
        layout.controls.append(control)
        adding = false
        selected = control.id
        Feedback.play(.select)
        note?("added a \(addition.title.lowercased()) (control \(control.id))")
    }

    func removeSelected() {
        guard let control else { return }
        layout.remove(control.id)
        selected = nil
        Feedback.play(.back)
        note?("removed control \(control.id), a \(control.kind.title.lowercased())")
    }

    func askReset() {
        adding = false
        ask = .reset
        Feedback.play(.select)
        note?("reset asked")
    }

    func reset() {
        layout = fallback
        selected = nil
        ask = nil
        Feedback.play(.confirm)
        note?("reset to \(fallbackName)")
    }

    // The bar's question answered yes: Reset goes back, Discard leaves.
    func confirm() {
        switch ask {
        case .reset?: reset()
        case .discard?: cancel()
        case nil: break
        }
    }

    // The bar's question answered no.
    func keep() {
        guard let asked = ask else { return }
        ask = nil
        Feedback.play(.back)
        note?(asked == .reset ? "reset not done" : "kept editing")
    }

    func setMode(_ mode: StickMode) {
        guard let control else { return }
        update(settingMode(mode, on: control, screen: screen))
    }

    func setTarget(_ target: StickTarget) {
        guard let control else { return }
        update(settingTarget(target, on: control))
    }

    func setArms(_ mapping: ArmsMapping) {
        guard var control, let arms = ArmsMapping.presets[mapping] else { return }
        control.arms = arms
        update(control)
    }

    // What the list shows lit for the slot open.
    var chosen: [TouchOutput] {
        guard let control, let slot else { return [] }
        switch slot {
        case .outputs, .click: return control.outputs
        case .key(let index): return control.keys.indices.contains(index) ? [.key(control.keys[index])] : []
        case .arm(let index): return control.arms.indices.contains(index) ? control.arms[index] : []
        }
    }

    // A slot of one key takes only keys; the others take anything.
    var keysOnly: Bool {
        if case .key = slot { return true }
        return false
    }

    // An output tapped in the list: a button's outputs and a stick's double tap toggle it, up to four at once; a key or
    // an arm takes it alone and the list closes.
    func choose(_ output: TouchOutput) {
        guard var control, let slot else { return }
        switch slot {
        case .outputs:
            control.outputs = togglingOutput(output, in: control.outputs)
        case .click:
            control.outputs = control.outputs.isEmpty ? [output] : togglingOutput(output, in: control.outputs)
        case .key(let index):
            guard case .key(let keysym) = output, control.keys.indices.contains(index) else { return }
            control.keys[index] = keysym
            self.slot = nil
        case .arm(let index):
            guard control.arms.indices.contains(index) else { return }
            control.arms[index] = [output]
            self.slot = nil
        }
        update(control)
        Feedback.play(.move)
    }

    // A stick's double tap can do nothing.
    func clearClick() {
        guard var control else { return }
        control.outputs = []
        update(control)
        Feedback.play(.move)
    }

    func done() {
        Feedback.play(.panel(open: false))
        note?("done, \(changed ? "with changes" : "nothing changed"), kept for \(forGame ? "the game" : family.title.lowercased())")
        finish?(true)
    }

    func cancel() {
        if changed && ask != .discard {
            adding = false
            ask = .discard
            Feedback.play(.select)
            note?("cancel asked, the changes would be lost")
            return
        }
        Feedback.play(.back)
        note?(changed ? "cancelled, the changes are dropped" : "cancelled, nothing had changed")
        finish?(false)
    }
}

// The editor's canvas: the controls as they are drawn over the game. A finger moves the one it lands on, anywhere on
// the screen, lining it up with the middle and with the others; the round handle at its corner, or a pinch, resizes
// the one picked.
final class TouchEditorCanvas: UIView, UIGestureRecognizerDelegate {
    private let model: TouchEditorModel
    private var views: [Int: TouchControlView] = [:]
    private let guides = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let handle = UIView()
    private var drag: Drag?
    private var pinchStart: CGSize?
    private var watching: Set<AnyCancellable> = []

    private enum Drag {
        case move(id: Int, center: CGPoint, finger: CGPoint)
        case resize(id: Int, size: CGSize, finger: CGPoint)
    }

    init(model: TouchEditorModel) {
        self.model = model
        super.init(frame: .zero)
        for shape in [guides, ring] { layer.addSublayer(shape) }
        guides.strokeColor = UIColor(red: 0x27 / 255, green: 0x9d / 255, blue: 1, alpha: 0.9).cgColor
        guides.lineWidth = 1
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor(red: 0x27 / 255, green: 0x9d / 255, blue: 1, alpha: 1).cgColor
        ring.lineWidth = 2
        ring.zPosition = 10
        handle.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        handle.layer.cornerRadius = 12
        handle.backgroundColor = .white
        handle.layer.borderColor = ring.strokeColor
        handle.layer.borderWidth = 3
        handle.isUserInteractionEnabled = false
        handle.alpha = 0
        handle.layer.zPosition = 11
        addSubview(handle)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        // A published value comes before the model holds it: what it sends is the value to draw.
        model.$layout.sink { [weak self] layout in self?.sync(layout) }.store(in: &watching)
        model.$selected.sink { [weak self] selected in self?.placeRing(on: selected, animated: true) }.store(in: &watching)
    }

    required init?(coder: NSCoder) { nil }

    private var screen: TouchScreen { TouchScreen(bounds: bounds, insets: TouchInsets(safeAreaInsets)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        sync(model.layout)
    }

    // The views follow the layout: new controls grow in, removed ones fade out, the rest take their place and size.
    private func sync(_ layout: TouchLayout) {
        let calm = UIAccessibility.isReduceMotionEnabled
        let ids = Set(layout.controls.map(\.id))
        for (id, view) in views where !ids.contains(id) {
            views[id] = nil
            UIView.animate(withDuration: 0.18, animations: {
                view.alpha = 0
                if !calm { view.transform = CGAffineTransform(scaleX: 0.7, y: 0.7) }
            }, completion: { _ in view.removeFromSuperview() })
        }
        let screen = self.screen
        for control in layout.controls {
            let frame = control.frame(on: screen)
            let center = keptOnScreen(CGPoint(x: frame.midX, y: frame.midY), size: frame.size, bounds: bounds)
            if let view = views[control.id] {
                if view.control != control { view.apply(control) }
                view.scale = screen.scale
                if case .move(let id, _, _) = drag, id == control.id { continue }
                view.bounds = CGRect(origin: .zero, size: frame.size)
                view.center = center
            } else {
                let view = TouchControlView(control: control)
                view.editing = true
                view.scale = screen.scale
                view.bounds = CGRect(origin: .zero, size: frame.size)
                view.center = center
                insertSubview(view, belowSubview: handle)
                views[control.id] = view
                guard window != nil else { continue }
                let shown = view.alpha
                view.alpha = 0
                if !calm { view.transform = CGAffineTransform(scaleX: 0.6, y: 0.6) }
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
                    view.alpha = shown
                    view.transform = .identity
                }
            }
        }
        placeRing(on: model.selected, animated: false)
    }

    // The ring around the control picked glides to the next one picked; the handle sits on its corner.
    private func placeRing(on selected: Int?, animated: Bool) {
        let view = selected.flatMap { views[$0] }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || UIAccessibility.isReduceMotionEnabled)
        CATransaction.setAnimationDuration(0.22)
        if let view {
            let frame = view.frame.insetBy(dx: -6, dy: -6)
            let corner = isRound(view.control) ? frame.width / 2 : min(frame.width, frame.height) / 2
            ring.path = UIBezierPath(roundedRect: frame, cornerRadius: corner).cgPath
            ring.opacity = 1
        } else {
            ring.opacity = 0
        }
        CATransaction.commit()
        let place = {
            if let view {
                let frame = view.frame.insetBy(dx: -6, dy: -6)
                let corner = isRound(view.control) ? CGPoint(x: frame.midX + frame.width * 0.354, y: frame.midY + frame.height * 0.354)
                    : CGPoint(x: frame.maxX, y: frame.maxY)
                // A zone flush with the screen's corner keeps its handle on the screen.
                let inset = self.bounds.insetBy(dx: 22, dy: 22)
                self.handle.center = CGPoint(x: min(max(corner.x, inset.minX), inset.maxX),
                                             y: min(max(corner.y, inset.minY), inset.maxY))
            }
            self.handle.alpha = view == nil ? 0 : 1
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState], animations: place)
        } else {
            place()
        }
    }

    private func control(at point: CGPoint) -> TouchControl? {
        touchedControl(model.layout.controls.compactMap { control in views[control.id].map { (control, $0.frame) } },
                       at: point, margin: 6)
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture is UIPanGestureRecognizer else { return true }
        let point = gesture.location(in: self)
        return (model.selected != nil && handle.frame.insetBy(dx: -14, dy: -14).contains(point)) || control(at: point) != nil
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if model.selected != nil && handle.frame.insetBy(dx: -14, dy: -14).contains(point) { return }
        let picked = selectionAfterTap(on: control(at: point), selected: model.selected)
        model.adding = false
        model.ask = nil
        if picked != model.selected {
            model.selected = picked
            Feedback.play(picked == nil ? .back : .move)
        }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            model.adding = false
            model.ask = nil
            if let id = model.selected, let view = views[id], handle.frame.insetBy(dx: -14, dy: -14).contains(point) {
                drag = .resize(id: id, size: view.bounds.size, finger: point)
            } else if let control = control(at: point), let view = views[control.id] {
                if model.selected != control.id { model.selected = control.id }
                drag = .move(id: control.id, center: view.center, finger: point)
                bringSubviewToFront(view)
                bringSubviewToFront(handle)
            }
        case .changed:
            switch drag {
            case .move(let id, let center, let finger)?:
                guard let view = views[id] else { return }
                let target = CGPoint(x: center.x + point.x - finger.x, y: center.y + point.y - finger.y)
                let others = views.filter { $0.key != id }.map(\.value.frame)
                let snap = snappedCenter(target, size: view.bounds.size, bounds: bounds, others: others)
                view.center = snap.center
                drawGuides(snap)
                placeRing(on: id, animated: false)
            case .resize(let id, let size, let finger)?:
                guard let control = model.layout.control(id) else { return }
                let wanted = CGSize(width: size.width + (point.x - finger.x) * 2, height: size.height + (point.y - finger.y) * 2)
                model.update(resizingControl(control, to: wanted, scale: screen.scale))
            case nil:
                break
            }
        default:
            if case .move(let id, _, _)? = drag, let view = views[id], let control = model.layout.control(id) {
                drag = nil
                model.update(movingControl(control, to: view.center, screen: screen))
            }
            drag = nil
            drawGuides(nil)
        }
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard let id = model.selected, let control = model.layout.control(id) else { return }
        switch gesture.state {
        case .began:
            pinchStart = control.size
        case .changed:
            guard let start = pinchStart else { return }
            let scale = screen.scale
            model.update(resizingControl(control, to: CGSize(width: Double(start.width * gesture.scale) * scale,
                                                              height: Double(start.height * gesture.scale) * scale),
                                         scale: scale))
        default:
            pinchStart = nil
        }
    }

    // The lines a moving control took, across the whole screen.
    private func drawGuides(_ snap: SnapResult?) {
        let path = UIBezierPath()
        if let x = snap?.vertical {
            path.move(to: CGPoint(x: x, y: Double(bounds.minY)))
            path.addLine(to: CGPoint(x: x, y: Double(bounds.maxY)))
        }
        if let y = snap?.horizontal {
            path.move(to: CGPoint(x: Double(bounds.minX), y: y))
            path.addLine(to: CGPoint(x: Double(bounds.maxX), y: y))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guides.path = path.cgPath
        CATransaction.commit()
    }
}

// The editor over everything: a veil over the game, or the app's dark ground over the home, the canvas, and over it
// the bar, the controls to add and the panel of the control picked. Each of those three is a view of its own, framed
// here: a finger reaches it exactly where it is drawn, and the canvas everywhere else.
final class TouchEditorController: UIViewController {
    let model: TouchEditorModel
    let canvas: TouchEditorCanvas
    private let bar: UIHostingController<TouchEditorBar>
    private let palette: UIHostingController<AddPalette>
    private let panel: UIHostingController<PanelRoot>
    private var watching: Set<AnyCancellable> = []
    private var refreshing = false
    private var panelLeading: Bool?
    private var laidOutLogged = false
    // The screen and safe area the chrome was last framed for, and its sizes there.
    private var framedFor: (bounds: CGRect, insets: UIEdgeInsets)?
    private var metrics: EditorMetrics?
    // Where the player put the bar, kept for every layout; and, while it is dragged, its frame when the drag began.
    private static let barPlaceKey = "touchEditorBarPlace"
    private var barPlace = TouchEditorController.savedBarPlace
    private var dragStart: CGRect?

    init(model: TouchEditorModel) {
        self.model = model
        canvas = TouchEditorCanvas(model: model)
        let metrics = EditorMetrics(scale: 1)
        bar = UIHostingController(rootView: TouchEditorBar(state: EditorBarState(model), metrics: metrics, act: { _ in }))
        palette = UIHostingController(rootView: AddPalette(metrics: metrics, add: { _ in }))
        panel = UIHostingController(rootView: PanelRoot(model: model, metrics: metrics))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = model.overGame ? UIColor(white: 0, alpha: 0.45)
            : UIColor(red: 0x07 / 255, green: 0x0a / 255, blue: 0x10 / 255, alpha: 1)
        canvas.frame = view.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(canvas)
        // Framed here, inside the safe area: only the number pad moves the panel's content.
        if #available(iOS 16.4, *) {
            panel.safeAreaRegions = .keyboard
            bar.safeAreaRegions = []
            palette.safeAreaRegions = []
        }
        let hosts: [UIViewController] = [panel, bar, palette]
        for host in hosts {
            addChild(host)
            host.view.backgroundColor = .clear
            // What shows of it is where it takes a finger.
            host.view.clipsToBounds = true
            view.addSubview(host.view)
            host.didMove(toParent: self)
        }

        // The bar goes where it is dragged; a drag on it never presses its buttons.
        bar.view.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragBar(_:))))
        for hidden in [palette.view!, panel.view!] {
            hidden.alpha = 0
            hidden.isHidden = true
        }
        // A change of the model comes before the model holds it: the chrome is laid out again once it does.
        model.objectWillChange.sink { [weak self] _ in self?.refreshSoon() }.store(in: &watching)
    }

    // Framed again only for a new screen size or safe area, so a layout pass never cuts a fade short.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds, insets = view.safeAreaInsets
        if let framed = framedFor, framed.bounds == bounds, framed.insets == insets { return }
        framedFor = (bounds, insets)
        let screen = TouchScreen(bounds: bounds, insets: TouchInsets(insets))
        model.screen = screen
        // Sizes and fonts follow the screen's scale.
        let metrics = EditorMetrics(scale: screen.scale)
        if metrics != self.metrics {
            self.metrics = metrics
            palette.rootView = AddPalette(metrics: metrics) { [weak self] addition in self?.model.add(addition) }
            panel.rootView = PanelRoot(model: model, metrics: metrics)
        }
        refresh(animated: false)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    func animateIn() {
        view.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled { canvas.transform = CGAffineTransform(scaleX: 0.97, y: 0.97) }
        UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut]) {
            self.view.alpha = 1
            self.canvas.transform = .identity
        }
    }

    func animateOut(done: @escaping () -> Void) {
        view.isUserInteractionEnabled = false
        view.endEditing(true)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn], animations: {
            self.view.alpha = 0
        }, completion: { _ in done() })
    }

    private func refreshSoon() {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshing = false
            self.refresh(animated: true)
        }
    }

    private func act(_ action: EditorBarAction) {
        switch action {
        case .scope(let forGame): model.setForGame(forGame)
        case .add: model.toggleAdding()
        case .reset: model.askReset()
        case .cancel: model.cancel()
        case .done: model.done()
        case .confirm: model.confirm()
        case .keep: model.keep()
        }
    }

    private static var savedBarPlace: EditorBarPlace {
        guard let saved = UserDefaults.standard.array(forKey: barPlaceKey) as? [Double], saved.count == 2 else {
            return EditorBarPlace()
        }
        return EditorBarPlace(x: saved[0], y: saved[1]).clamped
    }

    // The bar follows the finger inside the safe area; dropped, it keeps that place and the panel and the controls to
    // add make room around it.
    @objc private func dragBar(_ drag: UIPanGestureRecognizer) {
        let area = model.screen.area
        switch drag.state {
        case .began:
            dragStart = CGRect(origin: CGPoint(x: bar.view.center.x - bar.view.bounds.width / 2,
                                               y: bar.view.center.y - bar.view.bounds.height / 2),
                               size: bar.view.bounds.size)
            UIView.animate(withDuration: 0.15) { self.bar.view.transform = CGAffineTransform(scaleX: 1.04, y: 1.04) }
        case .changed:
            guard let start = dragStart else { return }
            let moved = drag.translation(in: view)
            let place = editorBarPlace(frame: start.offsetBy(dx: moved.x, dy: moved.y), area: area)
            let frame = editorBarFrame(size: start.size, area: area, place: place)
            bar.view.center = CGPoint(x: frame.midX, y: frame.midY)
        case .ended, .cancelled, .failed:
            guard let start = dragStart else { return }
            dragStart = nil
            let frame = CGRect(origin: CGPoint(x: bar.view.center.x - start.width / 2,
                                               y: bar.view.center.y - start.height / 2), size: start.size)
            barPlace = editorBarPlace(frame: frame, area: area)
            UserDefaults.standard.set([barPlace.x, barPlace.y], forKey: Self.barPlaceKey)
            model.note?(String(format: "bar moved to %.2f across, %.2f down", barPlace.x, barPlace.y))
            UIView.animate(withDuration: 0.2) { self.bar.view.transform = .identity }
            refresh(animated: true)
        default:
            break
        }
    }

    // The bar stands where the player put it, the bottom's middle at first, over any control there, with the controls
    // to add over or under it; the panel of the control picked takes the side of the screen away from that control,
    // clear of the bar.
    private func refresh(animated: Bool) {
        let screen = model.screen, bounds = screen.bounds
        guard bounds.width > 0, bounds.height > 0, let metrics else { return }
        let area = screen.area
        bar.rootView = TouchEditorBar(state: EditorBarState(model), metrics: metrics) { [weak self] action in
            self?.act(action)
        }
        let size = bar.sizeThatFits(in: CGSize(width: editorBarRoom(area: area), height: 200))
        let barFrame = editorBarFrame(size: size, area: area, place: barPlace)
        if dragStart == nil {
            place(bar.view, barFrame, animated: animated && !bar.view.isHidden && bar.view.alpha > 0)
        }
        if !laidOutLogged {
            laidOutLogged = true
            let insets = screen.insets
            model.note?(String(format: "laid out on a %.0fx%.0f screen, safe area %.0f %.0f %.0f %.0f, scale %.3f, "
                               + "bar at %.0f,%.0f %.0fx%.0f", Double(bounds.width), Double(bounds.height),
                               insets.top, insets.left, insets.bottom, insets.right, screen.scale,
                               Double(barFrame.minX), Double(barFrame.minY), Double(barFrame.width),
                               Double(barFrame.height)))
        }
        reveal(bar.view, true, from: .zero, scale: 0.96, animated: animated)
        if model.adding {
            let size = palette.sizeThatFits(in: CGSize(width: bounds.width - 20, height: 400))
            let center = paletteCenter(bar: barFrame, size: size, area: area)
            place(palette.view, CGRect(x: Double(center.x - size.width / 2), y: Double(center.y - size.height / 2),
                                       width: Double(size.width), height: Double(size.height)),
                  animated: animated && !palette.view.isHidden)
        }
        reveal(palette.view, model.adding, from: CGPoint(x: 0, y: 12), animated: animated)
        if let control = model.control {
            let controlFrame = control.frame(on: screen)
            let leading = controlFrame.midX > bounds.midX
            let frame = editorPanelFrame(control: controlFrame, screen: screen, bar: barFrame)
            if panelLeading != nil && panelLeading != leading && !panel.view.isHidden {
                // To the other side: out where it was, in where it goes.
                panelLeading = leading
                reveal(panel.view, false, from: CGPoint(x: leading ? 40 : -40, y: 0), animated: animated) { [weak self] in
                    guard let self, self.model.control != nil, self.panelLeading == leading else { return }
                    self.place(self.panel.view, frame, animated: false)
                    self.reveal(self.panel.view, true, from: CGPoint(x: leading ? -40 : 40, y: 0), animated: animated)
                }
            } else {
                panelLeading = leading
                place(panel.view, frame, animated: animated && !panel.view.isHidden)
                reveal(panel.view, true, from: CGPoint(x: leading ? -40 : 40, y: 0), animated: animated)
            }
        } else {
            reveal(panel.view, false, from: CGPoint(x: panelLeading == true ? -40 : 40, y: 0), animated: animated)
            panelLeading = nil
        }
    }

    // A frame set through bounds and centre, which hold under a transform where a frame doesn't.
    private func place(_ view: UIView, _ frame: CGRect, animated: Bool) {
        let move = {
            view.bounds = CGRect(origin: .zero, size: frame.size)
            view.center = CGPoint(x: frame.midX, y: frame.midY)
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: move)
        } else {
            move()
        }
    }

    // In from `offset` and `scale` with a fade, or back out the same way; with Reduce Motion, the fade alone. A hidden
    // view takes no touches.
    private func reveal(_ view: UIView, _ shown: Bool, from offset: CGPoint, scale: CGFloat = 1, animated: Bool,
                        then: (() -> Void)? = nil) {
        let calm = UIAccessibility.isReduceMotionEnabled
        let away = calm ? .identity : CGAffineTransform(translationX: offset.x, y: offset.y).scaledBy(x: scale, y: scale)
        if shown {
            view.isUserInteractionEnabled = true
            guard view.isHidden || view.alpha < 1 else {
                then?()
                return
            }
            if view.isHidden {
                view.isHidden = false
                view.alpha = 0
                view.transform = away
            }
            let change = {
                view.alpha = 1
                view.transform = .identity
            }
            if animated {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
                               options: [.beginFromCurrentState, .allowUserInteraction], animations: change,
                               completion: { _ in then?() })
            } else {
                change()
                then?()
            }
        } else {
            view.isUserInteractionEnabled = false
            guard !view.isHidden else {
                then?()
                return
            }
            let change = {
                view.alpha = 0
                view.transform = away
            }
            let finish = { (_: Bool) in
                if !view.isUserInteractionEnabled {
                    view.isHidden = true
                    view.transform = .identity
                }
                then?()
            }
            if animated {
                UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseIn],
                               animations: change, completion: finish)
            } else {
                change()
                finish(true)
            }
        }
    }
}
