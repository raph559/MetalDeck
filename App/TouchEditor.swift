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
    // Where Done keeps the layout: the game's own, or the default of its family.
    @Published var forGame: Bool
    @Published private(set) var layout: TouchLayout
    @Published var selected: Int? {
        didSet { if selected != oldValue { slot = nil } }
    }
    @Published var slot: TouchEditorModel.Slot?
    @Published var adding = false
    @Published var ask: Ask?
    private let started: TouchLayout
    private let familyLayout: TouchLayout
    // The canvas's safe area and bounds, as it was laid out.
    @Published var area = CGRect.zero
    @Published var bounds = CGRect.zero
    // Where the bar and the panels are drawn: only there do touches go to them rather than to the canvas.
    var chromeFrames: [String: CGRect] = [:]
    var finish: ((Bool) -> Void)?

    init(layout: TouchLayout, family: TouchFamily, familyLayout: TouchLayout, gameID: UInt32?, gameName: String?) {
        self.layout = layout
        started = layout
        self.family = family
        self.familyLayout = familyLayout
        self.gameID = gameID
        self.gameName = gameName
        overGame = gameID != nil
        forGame = gameID != nil
    }

    var control: TouchControl? { selected.flatMap(layout.control) }

    var changed: Bool { layout != started }

    // What Reset goes back to: the family's default for a game, MetalDeck's own for a default.
    var fallback: TouchLayout { forGame ? familyLayout : .builtIn(family) }

    var fallbackName: String { forGame ? "the default for \(family.title.lowercased())" : "MetalDeck's layout" }

    func update(_ control: TouchControl) {
        layout.update(control)
    }

    func set(_ value: TouchValue, _ number: Double) {
        guard let control else { return }
        update(value.setting(number, on: control))
    }

    func add(_ kind: TouchControlKind) {
        let center = CGPoint(x: area.midX, y: area.midY)
        let control = newControl(kind, id: layout.nextID, family: family, center: center, area: area, bounds: bounds)
        layout.controls.append(control)
        adding = false
        selected = control.id
        Feedback.play(.select)
    }

    func removeSelected() {
        guard let selected else { return }
        layout.remove(selected)
        self.selected = nil
        Feedback.play(.back)
    }

    func reset() {
        layout = fallback
        selected = nil
        ask = nil
        Feedback.play(.confirm)
    }

    func setFloating(_ floating: Bool) {
        guard let control else { return }
        update(settingFloating(floating, on: control, area: area, bounds: bounds))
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
        finish?(true)
    }

    func cancel() {
        if changed && ask != .discard {
            ask = .discard
            Feedback.play(.select)
            return
        }
        Feedback.play(.back)
        finish?(false)
    }
}

// The editor's canvas: the controls as they are drawn over the game. A finger moves the one it lands on, lining it up
// with the middle and with the others; the round handle at its corner, or a pinch, resizes the one picked.
final class TouchEditorCanvas: UIView, UIGestureRecognizerDelegate {
    private let model: TouchEditorModel
    private var views: [Int: TouchControlView] = [:]
    private let guides = CAShapeLayer()
    private let outline = CAShapeLayer()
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
        for shape in [outline, guides, ring] { layer.addSublayer(shape) }
        outline.fillColor = UIColor.clear.cgColor
        outline.strokeColor = UIColor(white: 1, alpha: 0.12).cgColor
        outline.lineWidth = 1
        outline.lineDashPattern = [4, 6]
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

    private var area: CGRect { bounds.inset(by: safeAreaInsets) }

    override func layoutSubviews() {
        super.layoutSubviews()
        if model.area != area { model.area = area }
        if model.bounds != bounds { model.bounds = bounds }
        outline.path = UIBezierPath(roundedRect: area, cornerRadius: 16).cgPath
        sync(model.layout)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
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
        for control in layout.controls {
            let frame = control.frame(in: area)
            let center = keptOnScreen(CGPoint(x: frame.midX, y: frame.midY), size: frame.size, bounds: bounds)
            if let view = views[control.id] {
                if view.control != control { view.apply(control) }
                if case .move(let id, _, _) = drag, id == control.id { continue }
                view.bounds = CGRect(origin: .zero, size: frame.size)
                view.center = center
            } else {
                let view = TouchControlView(control: control)
                view.editing = true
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
                self.handle.center = corner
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
        model.layout.controls.last { control in
            guard let view = views[control.id] else { return false }
            return controlContains(control, frame: view.frame, point: point, margin: 6)
        }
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
        let picked = control(at: gesture.location(in: self))?.id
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
                let snap = snappedCenter(target, size: view.bounds.size, area: area, bounds: bounds, others: others)
                view.center = snap.center
                drawGuides(snap)
                placeRing(on: id, animated: false)
            case .resize(let id, let size, let finger)?:
                guard let control = model.layout.control(id) else { return }
                let wanted = CGSize(width: size.width + (point.x - finger.x) * 2, height: size.height + (point.y - finger.y) * 2)
                model.update(resizingControl(control, to: wanted))
            case nil:
                break
            }
        default:
            if case .move(let id, _, _)? = drag, let view = views[id], let control = model.layout.control(id) {
                drag = nil
                model.update(movingControl(control, to: view.center, area: area, bounds: bounds))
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
            model.update(resizingControl(control, to: CGSize(width: start.width * gesture.scale,
                                                              height: start.height * gesture.scale)))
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

// The editor over everything: a veil over the game, or the app's dark ground over the home, the canvas, and the bar
// and panels drawn in SwiftUI over it, which let a finger through wherever they draw nothing.
final class TouchEditorView: UIView {
    let model: TouchEditorModel
    let canvas: TouchEditorCanvas
    let host: UIHostingController<TouchEditorChrome>

    init(model: TouchEditorModel) {
        self.model = model
        canvas = TouchEditorCanvas(model: model)
        host = UIHostingController(rootView: TouchEditorChrome(model: model))
        super.init(frame: .zero)
        backgroundColor = model.overGame ? UIColor(white: 0, alpha: 0.45)
            : UIColor(red: 0x07 / 255, green: 0x0a / 255, blue: 0x10 / 255, alpha: 1)
        host.view.backgroundColor = .clear
        for view in [canvas, host.view!] {
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event), !isHidden, isUserInteractionEnabled else { return nil }
        if model.chromeFrames.values.contains(where: { $0.contains(point) }) {
            return host.view.hitTest(convert(point, to: host.view), with: event) ?? canvas
        }
        return canvas
    }
}
