import CoreImage
import SwiftUI
import UIKit

// Native Steam sign-in (QR code or account + password + Steam Guard), with no web helper.
struct SignInSheet: View {
    @ObservedObject var service: SteamService
    let onClose: () -> Void

    enum Tab: String, CaseIterable {
        case qr = "QR Code"
        case password = "Account"
    }

    @State private var tab = Tab.qr
    @State private var qrSession: StoreQRSession?
    @State private var qrUrl = ""
    @State private var qrScanned = false
    @State private var qrBusy = false
    @State private var account = ""
    @State private var password = ""
    @State private var credSession: StoreCredentialsSession?
    @State private var guardCode = ""
    @State private var credBusy = false
    @State private var error: String?
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()
            VStack(spacing: 18) {
                header
                if case .signedIn(let signedInAccount) = service.storeState {
                    signedInBody(account: signedInAccount)
                } else {
                    Picker("Sign-in method", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                    if tab == .qr {
                        qrBody
                    } else {
                        passwordBody
                    }
                }
                if let error {
                    Text(error)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.problem)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 16)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if !service.storeState.isSignedIn && tab == .qr { startQR() }
        }
        .onChange(of: service.storeState.isSignedIn) { signedIn in
            if signedIn {
                stopPolling()
            } else if tab == .qr {
                startQR()
            }
        }
        .onChange(of: tab) { next in
            error = nil
            stopPolling()
            if next == .qr && !service.storeState.isSignedIn { startQR() }
        }
        .onDisappear { stopPolling() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(service.storeState.isSignedIn ? "Steam Account" : "Sign in to Steam")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Palette.primary)
                Text("Connects directly to Steam without the web helper.")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
            }
            Spacer()
            Button {
                Feedback.play(.back)
                stopPolling()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.primary)
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
    }

    private func signedInBody(account: String) -> some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                AccountBadge(avatar: service.avatar, ring: Palette.ready, size: 44)
                Text(account)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Palette.primary)
            }
            Text("Signed in natively. Downloads and library updates run directly in MetalDeck.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 12) {
                Button {
                    Feedback.play(.select)
                    service.refreshLibrary()
                    onClose()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise")
                        Text("Refresh library")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                Button {
                    Feedback.play(.confirm)
                    error = nil
                    service.signOut()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                        Text("Sign out")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.problem)
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .background(Palette.problem.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    private var qrBody: some View {
        HStack(spacing: 28) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.white)
                    .frame(width: 196, height: 196)
                if let image = QRRenderer.image(for: qrUrl) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 172, height: 172)
                } else if qrBusy {
                    ProgressView().tint(.black)
                } else {
                    Image(systemName: "qrcode")
                        .font(.system(size: 48))
                        .foregroundStyle(.gray)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(qrScanned ? "Approve in the Steam mobile app" : "Scan with the Steam mobile app")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                Text("Open Steam on another phone or tablet, tap the Steam Guard tab, and scan this code.")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
                    .frame(maxWidth: 320, alignment: .leading)
                Button {
                    Feedback.play(.select)
                    startQR()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise")
                        Text("Refresh QR code")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(qrBusy)
            }
        }
    }

    private var passwordBody: some View {
        VStack(spacing: 12) {
            if let session = credSession {
                guardView(session)
            } else {
                VStack(spacing: 10) {
                    TextField("Steam account name", text: $account)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(Palette.primary)
                    SecureField("Password", text: $password)
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(Palette.primary)
                    Button {
                        Feedback.play(.confirm)
                        submitCredentials()
                    } label: {
                        HStack(spacing: 8) {
                            if credBusy { ProgressView().tint(.white) }
                            Text(credBusy ? "Signing in…" : "Sign in")
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(credBusy || account.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                }
                .frame(maxWidth: 360)
            }
        }
    }

    @ViewBuilder
    private func guardView(_ session: StoreCredentialsSession) -> some View {
        let codeConfirmation = session.confirmations.first { $0.type == 3 || $0.type == 2 }
        let wantsPush = session.confirmations.contains { $0.type == 4 || $0.type == 5 }
        VStack(spacing: 12) {
            if wantsPush {
                HStack(spacing: 10) {
                    ProgressView().tint(Palette.accent)
                    Text("Approve this sign-in in the Steam mobile app")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.primary)
                }
            }
            if let conf = codeConfirmation {
                Text(conf.type == 2 ? "Or enter the code sent to \(conf.message.isEmpty ? "your email" : conf.message)"
                     : "Or enter your Steam Guard authenticator code")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
                HStack(spacing: 10) {
                    TextField("5-character code", text: $guardCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(Palette.primary)
                    Button {
                        Feedback.play(.confirm)
                        submitCode(sessionId: session.sessionId, codeType: conf.type)
                    } label: {
                        Text("Verify")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .frame(height: 44)
                            .background(Palette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(credBusy || guardCode.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .frame(maxWidth: 360)
            }
            Button("Use another account") {
                stopPolling()
                credSession = nil
                guardCode = ""
                error = nil
            }
            .font(.system(size: 13))
            .foregroundStyle(Palette.secondary)
        }
    }

    private func startQR() {
        stopPolling()
        error = nil
        qrUrl = ""
        qrScanned = false
        qrBusy = true
        Task {
            let result = await StoreBridge.beginQR()
            qrBusy = false
            switch result {
            case .success(let session):
                qrSession = session
                qrUrl = session.challengeUrl
                startPolling(sessionId: session.sessionId, interval: session.interval)
            case .failure(let err):
                error = err.localizedDescription
            }
        }
    }

    private func submitCredentials() {
        error = nil
        credBusy = true
        let (user, pass) = (account, password)
        Task {
            let result = await StoreBridge.beginCredentials(account: user, password: pass)
            credBusy = false
            switch result {
            case .success(let session):
                credSession = session
                password = ""
                startPolling(sessionId: session.sessionId, interval: session.interval)
            case .failure(let err):
                error = err.localizedDescription
            }
        }
    }

    private func submitCode(sessionId: UInt64, codeType: UInt32) {
        error = nil
        credBusy = true
        let code = guardCode
        Task {
            let result = await StoreBridge.submitGuardCode(sessionId: sessionId, code: code, codeType: codeType)
            credBusy = false
            if case .failure(let err) = result {
                error = err.localizedDescription
            }
        }
    }

    private func startPolling(sessionId: UInt64, interval: Double) {
        pollTask?.cancel()
        let (steamRoot, registry) = (service.steamRootPath, service.registryVdfPath)
        pollTask = Task {
            while !Task.isCancelled {
                let result = await StoreBridge.pollAuth(sessionId: sessionId, steamRoot: steamRoot,
                                                        registryVdf: registry)
                guard !Task.isCancelled else { return }
                switch result {
                case .success(.approved(let signedIn)):
                    service.didSignInNatively(signedIn)
                    onClose()
                    return
                case .success(.expired(let msg)):
                    error = msg
                    qrSession = nil
                    credSession = nil
                    return
                case .success(.pending(let nextUrl, let interacted)):
                    if !nextUrl.isEmpty { qrUrl = nextUrl }
                    if interacted { qrScanned = true }
                case .failure(let err):
                    error = err.localizedDescription
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(max(interval, 2.0) * 1_000_000_000))
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        if let id = qrSession?.sessionId { StoreBridge.cancelAuth(sessionId: id) }
        if let id = credSession?.sessionId { StoreBridge.cancelAuth(sessionId: id) }
        qrSession = nil
        credSession = nil
    }
}

private enum QRRenderer {
    private static let context = CIContext()

    static func image(for text: String) -> UIImage? {
        guard !text.isEmpty, let data = text.data(using: .ascii),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage,
              let cg = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
