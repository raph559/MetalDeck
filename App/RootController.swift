import UIKit

// The session screen stays in the window for the whole process, under the home: the engine draws to it whether or not
// it is seen. Showing a game fades the home away; the home drawn see-through over the screen is the in-game menu.
final class RootController: UIViewController {
    let session = MetalSessionController.shared
    let home: UIViewController
    private(set) var screenInFront = false
    var onAppear: ((UIWindow) -> Void)?
    var onScreenChange: (() -> Void)?
    var onHousing: ((HousingSide?) -> Void)?
    private var appeared = false

    init(home: UIViewController) {
        self.home = home
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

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

    private func reportHousing() {
        switch view.window?.windowScene?.interfaceOrientation {
        case .landscapeRight: onHousing?(.leading)
        case .landscapeLeft: onHousing?(.trailing)
        default: onHousing?(nil)
        }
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
