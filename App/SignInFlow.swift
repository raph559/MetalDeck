import SwiftUI

// The sign-in page's work while it is up: the QR code's session, a typed sign-in and its Steam Guard, what the fields
// hold, and the place the controller is on. The page owns it; HomeState keeps a weak reference for the controller.
@MainActor
final class SignInFlow: ObservableObject {
    @Published var account = ""
    @Published var password = ""
    @Published var code = "" {
        didSet {
            let clean = guardCode(code)
            if clean != code { code = clean }
        }
    }
    @Published private(set) var qrPhase = QRPhase.loading
    // Steam's challenge, drawn as the QR code. It is never logged.
    @Published private(set) var qrText = ""
    @Published private(set) var signingIn = false
    @Published private(set) var verifying = false
    // What Steam Guard asks of a typed sign-in, while its page stands in for the sign-in page.
    @Published private(set) var needs: SteamGuardNeeds?
    @Published private(set) var error: String?
    @Published private(set) var guardError: String?
    @Published private(set) var focus: SignInFocus?
    // The controller's keyboard, typing in the focused field.
    @Published private(set) var keyboard: SignInKeyboard?
    // The field the iOS keyboard types in; the page's focus follows it.
    @Published var typing: SignInFocus?
    // The account Steam's files would sign in with, for its card while Steam is offline or connecting.
    @Published private(set) var savedAccount: String?

    private weak var service: SteamService?
    private var close: () -> Void = {}
    private var active = false
    // Answers to a session asked for before the page closed, or before a newer one, are dropped.
    private var qrRun = 0
    private var credRun = 0
    private var qrAsked = false
    private var qrSession: StoreQRSession?
    private var credSession: StoreCredentialsSession?
    private var qrPoll: Task<Void, Never>?
    private var credPoll: Task<Void, Never>?

    var page: SignInPage { signInPage(service?.storeState ?? .notSignedIn, guardOpen: needs != nil) }
    var canSignIn: Bool { signInReady(account: account, password: password) && !signingIn }
    var canVerify: Bool { guardCodeReady(code) && !verifying }

    private var columns: [[SignInFocus]] {
        signInFocusColumns(page, newCode: qrPhase.offersNewCode, code: needs?.code ?? false)
    }

    func start(service: SteamService, close: @escaping () -> Void) {
        self.service = service
        self.close = close
        active = true
        storeChanged()
    }

    // Leaving the page, whichever way: nothing of it keeps running, and the password and the code go.
    func stop() {
        active = false
        stopQR()
        stopCredentials()
        password = ""
        code = ""
        keyboard = nil
        typing = nil
    }

    func dismiss() {
        stop()
        close()
    }

    // The QR code runs only on the sign-in page, and only once Steam has no saved account signing in: asking for one
    // while it connects would replace that sign-in.
    func storeChanged() {
        guard active, let service else { return }
        switch service.storeState {
        case .error, .connecting: savedAccount = service.savedAccount
        default: break
        }
        if page == .signIn {
            if qrSession == nil && !qrAsked && qrPhase != .expired && qrPhase != .failed { startQR() }
        } else if page != .steamGuard {
            stopQR()
            stopCredentials()
            qrPhase = .loading
        }
        fixFocus()
    }

    // MARK: The QR code

    func startQR() {
        guard active else { return }
        stopQR()
        qrRun += 1
        let run = qrRun
        qrAsked = true
        qrPhase = .loading
        qrText = ""
        Task { [weak self] in
            let result = await StoreBridge.beginQR()
            guard let self, self.active, self.qrRun == run else {
                if case .success(let session) = result { StoreBridge.cancelAuth(sessionId: session.sessionId) }
                return
            }
            self.qrAsked = false
            switch result {
            case .success(let session):
                self.qrSession = session
                self.qrText = session.challengeUrl
                self.qrPhase = .waiting
                self.pollQR(session, run: run)
            case .failure(let error):
                self.qrPhase = .failed
                self.service?.log?("MetalDeck: Steam gave no QR code: \(error.localizedDescription)")
            }
            self.fixFocus()
        }
    }

    private func pollQR(_ session: StoreQRSession, run: Int) {
        guard let service else { return }
        let (root, registry) = (service.steamRootPath, service.registryVdfPath)
        qrPoll = Task { [weak self] in
            while !Task.isCancelled {
                let result = await StoreBridge.pollAuth(sessionId: session.sessionId, steamRoot: root,
                                                        registryVdf: registry)
                guard let self, !Task.isCancelled, self.active, self.qrRun == run else { return }
                switch result {
                case .success(.approved(let account)):
                    self.approved(account)
                    return
                case .success(.pending(let challenge, let scanned)):
                    if !challenge.isEmpty && challenge != self.qrText { self.qrText = challenge }
                    if scanned && self.qrPhase != .scanned { self.qrPhase = .scanned }
                case .success(.expired):
                    self.spentQR(.expired)
                    return
                case .failure(let error):
                    self.service?.log?("MetalDeck: the QR sign-in stopped: \(error.localizedDescription)")
                    self.spentQR(.failed)
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(max(session.interval, 2) * 1_000_000_000))
            }
        }
    }

    private func spentQR(_ phase: QRPhase) {
        if let id = qrSession?.sessionId { StoreBridge.cancelAuth(sessionId: id) }
        qrSession = nil
        qrPoll = nil
        qrPhase = phase
        fixFocus()
    }

    private func stopQR() {
        qrRun += 1
        qrAsked = false
        qrPoll?.cancel()
        qrPoll = nil
        if let id = qrSession?.sessionId { StoreBridge.cancelAuth(sessionId: id) }
        qrSession = nil
    }

    // MARK: A typed sign-in

    func submit() {
        guard active, canSignIn else { return }
        Feedback.play(.confirm)
        error = nil
        keyboard = nil
        typing = nil
        signingIn = true
        credRun += 1
        let run = credRun
        let (name, secret) = (account.trimmingCharacters(in: .whitespacesAndNewlines), password)
        Task { [weak self] in
            let result = await StoreBridge.beginCredentials(account: name, password: secret)
            guard let self, self.active, self.credRun == run else {
                if case .success(let session) = result { StoreBridge.cancelAuth(sessionId: session.sessionId) }
                return
            }
            switch result {
            case .success(let session):
                self.credSession = session
                // The password stays drawn while Steam signs in; Steam Guard's page takes the fields' place.
                let needs = SteamGuardNeeds(types: session.confirmations.map(\.type))
                if needs.any {
                    self.password = ""
                    self.signingIn = false
                    self.needs = needs
                    self.stopQR()
                    self.focus = nil
                    self.fixFocus()
                }
                self.pollCredentials(session, run: run)
            case .failure(let error):
                self.refused(error.localizedDescription)
            }
        }
    }

    private func pollCredentials(_ session: StoreCredentialsSession, run: Int) {
        guard let service else { return }
        let (root, registry) = (service.steamRootPath, service.registryVdfPath)
        credPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(session.interval, 2) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                let result = await StoreBridge.pollAuth(sessionId: session.sessionId, steamRoot: root,
                                                        registryVdf: registry)
                guard let self, !Task.isCancelled, self.active, self.credRun == run else { return }
                switch result {
                case .success(.approved(let account)):
                    self.approved(account)
                    return
                case .success(.pending):
                    break
                case .success(.expired(let message)):
                    self.refused(message.isEmpty ? "Sign-in session expired" : message)
                    return
                case .failure(let error):
                    self.refused(error.localizedDescription)
                    return
                }
            }
        }
    }

    // Steam said no: back to the fields, its word above them, the password to type again.
    private func refused(_ message: String) {
        stopCredentials()
        password = ""
        error = message
        Feedback.play(.back)
        storeChanged()
        focus = .password
    }

    func verify() {
        guard active, let session = credSession, let needs, needs.code, canVerify else { return }
        Feedback.play(.confirm)
        verifying = true
        guardError = nil
        keyboard = nil
        typing = nil
        let run = credRun, value = code
        Task { [weak self] in
            let result = await StoreBridge.submitGuardCode(sessionId: session.sessionId, code: value,
                                                           codeType: needs.codeType)
            guard let self, self.active, self.credRun == run else { return }
            self.verifying = false
            // A code Steam took is followed by the approval the poll reads.
            if case .failure(let error) = result {
                self.guardError = error.localizedDescription
                self.code = ""
                self.focus = .code
            }
        }
    }

    // Use another account, or B, on Steam Guard: the typed sign-in is dropped and the sign-in page comes back.
    func leaveGuard() {
        stopCredentials()
        storeChanged()
    }

    private func stopCredentials() {
        credRun += 1
        credPoll?.cancel()
        credPoll = nil
        if let id = credSession?.sessionId { StoreBridge.cancelAuth(sessionId: id) }
        credSession = nil
        needs = nil
        code = ""
        guardError = nil
        verifying = false
        signingIn = false
    }

    private func approved(_ account: StoreAccount) {
        service?.didSignInNatively(account)
        dismiss()
    }

    // MARK: The account's card

    func refreshLibrary() {
        Feedback.play(.select)
        service?.refreshLibrary()
        dismiss()
    }

    func signOut() {
        Feedback.play(.confirm)
        service?.signOut()
    }

    func reconnect() {
        Feedback.play(.confirm)
        service?.connectStore()
    }

    // MARK: Focus, touch and the controller

    private func fixFocus() {
        let places = columns.flatMap { $0 }
        if let focus, places.contains(focus) { return }
        focus = defaultSignInFocus(columns)
        if let keyboarded = focus, !keyboarded.types { keyboard = nil }
    }

    // A field touched takes the focus, and the controller's keyboard steps aside for iOS's.
    func touched(_ field: SignInFocus?) {
        typing = field
        guard let field else { return }
        focus = field
        keyboard = nil
    }

    func touch(_ place: SignInFocus) {
        focus = place
        activate(place)
    }

    func move(_ direction: Direction) {
        if var keys = keyboard {
            if keys.move(direction) {
                keyboard = keys
                Feedback.play(.move)
            }
            return
        }
        guard let focus, let next = moveSignInFocus(focus, direction, columns: columns) else { return }
        self.focus = next
        typing = nil
        Feedback.play(.move)
    }

    func press(_ button: PadButton) {
        if let keys = keyboard {
            switch button {
            case .a: type(keys.key)
            case .x: type(.delete)
            case .y: type(.space)
            case .b:
                Feedback.play(.back)
                keyboard = nil
            default: break
            }
            return
        }
        switch button {
        case .a:
            if let focus { activate(focus) }
        case .b:
            Feedback.play(.back)
            if page == .steamGuard {
                leaveGuard()
            } else {
                dismiss()
            }
        default: break
        }
    }

    private func activate(_ place: SignInFocus) {
        switch place {
        case .account, .password, .code:
            Feedback.play(.select)
            typing = nil
            keyboard = SignInKeyboard()
        case .signIn: submit()
        case .newCode:
            Feedback.play(.select)
            startQR()
        case .verify: verify()
        case .another:
            if page == .steamGuard {
                Feedback.play(.back)
                leaveGuard()
            } else {
                signOut()
            }
        case .refresh: refreshLibrary()
        case .signOut: signOut()
        case .reconnect: reconnect()
        }
    }

    func type(_ key: SignInKey) {
        guard var keys = keyboard, let focus else { return }
        let typed = keys.press(key, on: text(focus))
        Feedback.play(.move)
        setText(typed.text, focus)
        guard typed.done else {
            keyboard = keys
            return
        }
        keyboard = nil
        // Done moves on: from the account's name to the password, from there to Sign in, from the code to Verify.
        self.focus = moveSignInFocus(focus, .down, columns: columns) ?? focus
    }

    private func text(_ field: SignInFocus) -> String {
        switch field {
        case .account: return account
        case .password: return password
        case .code: return code
        default: return ""
        }
    }

    private func setText(_ text: String, _ field: SignInFocus) {
        switch field {
        case .account: account = text
        case .password: password = text
        case .code: code = text
        default: break
        }
    }
}
