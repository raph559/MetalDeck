import Combine
import UIKit

// The session screen stays in the window for the whole process, under the home: the engine draws to it whether or not
// it is seen. Showing a game fades the home away; the home drawn see-through over the screen is the in-game menu.
final class RootController: UIViewController {
    let session = MetalSessionController.shared
    let home: UIViewController
    private(set) var screenInFront = false
    var onAppear: ((UIWindow) -> Void)?
    var onScreenChange: (() -> Void)?
    var onHousing: ((HousingSide?, String) -> Void)?
    var log: ((String) -> Void)?
    private var appeared = false
    private var landscapeAsked = false
    private var housingRead: UIInterfaceOrientation?
    private var housingSide: HousingSide?
    private var geometryWatch: NSKeyValueObservation?
    private var watches: [AnyCancellable] = []
    private static let housingKey = "housingSide"

    init(home: UIViewController) {
        self.home = home
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    func keep(_ watch: AnyCancellable) {
        watches.append(watch)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        for child in [session, home] {
            addChild(child)
            child.view.frame = view.bounds
            child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(child.view)
            child.didMove(toParent: self)
        }
        home.view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !appeared, let window = view.window else { return }
        appeared = true
        onAppear?(window)
        reportHousing()
        // Under LiveContainer the scene can start out saying portrait with the view in landscape, and set its real
        // orientation later without a rotation.
        geometryWatch = window.windowScene?.observe(\.effectiveGeometry) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.reportHousing() }
        }
        NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            // The interface turns a moment after the device does.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                self?.reportHousing()
            }
        }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
    }

    // Turning the phone from one landscape side to the other keeps the view's size, so the side is read again after.
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.reportHousing() }
    }

    // Every layout reads the side again, so a rotation callback that never comes can't leave it stale.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if appeared { reportHousing() }
    }

    private func reportHousing() {
        guard let scene = view.window?.windowScene else { return }
        let interface = scene.effectiveGeometry.interfaceOrientation
        holdLandscape(scene, interface)
        let device = UIDevice.current.orientation
        let safe = view.safeAreaInsets
        let side: HousingSide?
        switch interface {
        // Without a housing, the safe area keeps nothing more than the corners clear on the sides.
        case _ where !hasHousing(leading: safe.left, trailing: safe.right): side = nil
        case .landscapeRight: side = .leading
        case .landscapeLeft: side = .trailing
        // A landscape view in an interface that says otherwise: the device's side, which is the other way round, or,
        // with the phone lying flat, the side last seen.
        case _ where view.bounds.width > view.bounds.height:
            switch device {
            case .landscapeLeft: side = .leading
            case .landscapeRight: side = .trailing
            default: side = UserDefaults.standard.string(forKey: Self.housingKey).flatMap(HousingSide.init(rawValue:))
            }
        default: side = nil
        }
        if let side, interface.isLandscape || device.isLandscape {
            UserDefaults.standard.set(side.rawValue, forKey: Self.housingKey)
        }
        guard interface != housingRead || side != housingSide else { return }
        housingRead = interface
        housingSide = side
        onHousing?(side, "interface \(interface.rawValue), device \(device.rawValue), view \(view.bounds.size), "
                   + "safe area left \(safe.left), right \(safe.right), top \(safe.top), bottom \(safe.bottom)")
    }

    // On an iPad, LiveContainer's scene can come up in portrait whatever MetalDeck supports: ask for landscape then.
    // A portrait scene drawn in landscape (seen at LiveContainer starts) is left alone.
    private func holdLandscape(_ scene: UIWindowScene, _ interface: UIInterfaceOrientation) {
        if interface.isLandscape { landscapeAsked = false }
        guard interface.isPortrait, view.bounds.height > view.bounds.width, !landscapeAsked else { return }
        landscapeAsked = true
        log?("MetalDeck: the scene is in portrait (view \(view.bounds.size)), asking for landscape")
        setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { [weak self] error in
            Task { @MainActor [weak self] in
                self?.log?("MetalDeck: landscape refused: \(error.localizedDescription)")
            }
        }
    }

    // The safe area comes once the view is in its window, and the housing is read from it.
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        if appeared { reportHousing() }
    }

    func showScreen(_ front: Bool, animated: Bool) {
        guard front != screenInFront else { return }
        screenInFront = front
        session.screenShown = front
        home.view.isUserInteractionEnabled = !front
        if !front { home.view.isHidden = false }
        let change = { self.home.view.alpha = front ? 0 : 1 }
        let done: (Bool) -> Void = { _ in
            if self.screenInFront { self.home.view.isHidden = true }
        }
        if animated {
            UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState],
                           animations: change, completion: done)
        } else {
            change()
            done(true)
        }
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        onScreenChange?()
    }

    // The home drawn see-through over the screen while it stays in front: the in-game menu.
    func showHomeOverScreen(_ over: Bool, done: (() -> Void)? = nil) {
        guard screenInFront else {
            done?()
            return
        }
        home.view.isUserInteractionEnabled = over
        if over {
            home.view.alpha = 0
            home.view.isHidden = false
        }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState],
                       animations: { self.home.view.alpha = over ? 1 : 0 },
                       completion: { _ in
                           if self.screenInFront && !self.home.view.isUserInteractionEnabled {
                               self.home.view.isHidden = true
                           }
                           done?()
                       })
        onScreenChange?()
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { screenInFront ? .all : [] }
}
