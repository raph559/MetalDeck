import CoreImage
import SwiftUI
import UIKit

// Sign in to Steam, and the account once signed in, drawn as the home draws itself: its room and lights, its glass, its
// selection ring and its lit button, its covers' reflection. signInGeometry places everything on any screen.
struct SignInScreen: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    @StateObject private var flow = SignInFlow()
    @FocusState private var typing: SignInFocus?
    // The iOS keyboard's top, while it is up.
    @State private var keyboardTop: CGFloat?
    // The screen as it was before a keyboard rose: the page keeps its size under it.
    @State private var restingSize: CGSize?
    @State private var restingInsets: EdgeInsets?
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        GeometryReader { geometry in
            let safe = geometry.safeAreaInsets
            let measured = CGSize(width: geometry.size.width + safe.leading + safe.trailing,
                                  height: geometry.size.height + safe.top + safe.bottom)
            let measuredInsets = homeInsets(safe, housing: state.housing)
            let size = keyboardTop == nil ? measured : restingSize ?? measured
            let insets = keyboardTop == nil ? measuredInsets : restingInsets ?? measuredInsets
            screen(size: size, insets: insets)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .ignoresSafeArea()
                .onAppear {
                    restingSize = measured
                    restingInsets = measuredInsets
                }
                .onChange(of: measured) { if keyboardTop == nil { restingSize = $0 } }
                .onChange(of: measuredInsets) { if keyboardTop == nil { restingInsets = $0 } }
        }
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear {
            state.signInFlow = flow
            flow.start(service: service) { state.cover = nil }
        }
        .onDisappear {
            flow.stop()
            if state.signInFlow === flow { state.signInFlow = nil }
        }
        .onChange(of: service.storeState) { _ in flow.storeChanged() }
        .onChange(of: typing) { flow.touched($0) }
        .onChange(of: flow.typing) { if typing != $0 { typing = $0 } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            let top = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.minY
            withAnimation(.easeOut(duration: Self.keyboardPace(note))) { keyboardTop = top }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
            withAnimation(.easeOut(duration: Self.keyboardPace(note))) { keyboardTop = nil }
        }
    }

    private static func keyboardPace(_ note: Notification) -> Double {
        (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double).flatMap { $0 > 0 ? $0 : nil }
            ?? 0.25
    }

    private func screen(size: CGSize, insets: EdgeInsets) -> some View {
        let p = PageLayout(size: size, insets: insets)
        let page = flow.page
        let g = signInGeometry(width: size.width, height: size.height, leading: insets.leading,
                               trailing: insets.trailing, error: flow.error != nil && page == .signIn)
        let padKeyboard = flow.keyboard.map { _ -> Double in
            Double(size.height - max(insets.bottom, 10)) - signInKeyboardHeight(scale: g.scale)
        }
        let keyboard = padKeyboard ?? keyboardTop.map { Double($0) }
        let row = keyboard.flatMap { signInNeedsRow(g, keyboardTop: $0) ? $0 : nil }
        return ZStack(alignment: .topLeading) {
            Backdrop(layout: p.home)
            lights(page, g)
            Group {
                switch page {
                case .signIn: signInPage(g, p: p, row: row)
                case .steamGuard: guardPage(g, p: p, row: row)
                case .account(let card): accountPage(card, g, p: p)
                }
            }
            .id(pageKey(page))
            .transition(calm ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            // The heading gives way to the row over a keyboard: the title goes up into the bar, where it fits.
            topBar(page, g, p: p, titled: g.titleInBar || row != nil)
            if pad.connected && flow.keyboard == nil && keyboardTop == nil {
                hints(page, g, p: p)
                    .transition(.opacity)
            }
            if let keys = flow.keyboard {
                padKeyboardPanel(keys, g, size: size, insets: insets)
                    .transition(calm ? .opacity : .offset(y: 40).combined(with: .opacity))
            }
        }
        .animation(calm ? .easeInOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.9), value: pageKey(page))
        .animation(.easeOut(duration: 0.2), value: flow.focus)
        .animation(.easeOut(duration: 0.25), value: row != nil)
        .animation(.easeOut(duration: 0.25), value: flow.keyboard != nil)
        .animation(.easeInOut(duration: 0.3), value: flow.qrPhase)
        .animation(.easeInOut(duration: 0.25), value: flow.error)
    }

    private func pageKey(_ page: SignInPage) -> String {
        switch page {
        case .signIn: return "sign in"
        case .steamGuard: return "steam guard"
        case .account: return "account"
        }
    }

    // MARK: The room

    @ViewBuilder
    private func lights(_ page: SignInPage, _ g: SignInGeometry) -> some View {
        switch page {
        case .signIn:
            coverLights(g.tile, strength: 1)
        case .steamGuard:
            let line = guardGeometry(g).line
            RoomGlow(color: SignInArt.key, opacity: 0.3, x: line.midX, y: line.y + 70 * g.scale,
                     radius: 300 * g.scale)
        case .account(let card):
            if card != .offline { coverLights(accountGeometry(g, card: card).avatar, strength: 0.8) }
        }
    }

    // The two lights a cover casts on the room, as the home places the focused one's.
    private func coverLights(_ frame: SignInFrame, strength: Double) -> some View {
        ZStack(alignment: .topLeading) {
            RoomGlow(color: SignInArt.key, opacity: 0.575 * strength, x: frame.x + 0.314 * frame.width,
                     y: frame.y + 0.191 * frame.height, radius: 1.093 * frame.width)
            RoomGlow(color: SignInArt.accent, opacity: 0.6 * strength, x: frame.x + 1.17 * frame.width,
                     y: frame.y + 0.166 * frame.height, radius: 1.21 * frame.width)
        }
        .allowsHitTesting(false)
    }

    // MARK: The top bar and the hints

    // Back and the status as on a game's page; the title between them where it fits, never over the status.
    private func topBar(_ page: SignInPage, _ g: SignInGeometry, p: PageLayout, titled: Bool) -> some View {
        let plain = HStack(alignment: .center, spacing: 0) {
            backButton(p)
            Spacer(minLength: 0)
            statusCapsule(p)
        }
        return Group {
            if titled, let title = title(page) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 18 * g.scale) {
                        backButton(p)
                        BarTitle(text: title, size: p(46), layout: p.home)
                        Spacer(minLength: 18 * g.scale)
                        statusCapsule(p)
                    }
                    plain
                }
            } else {
                plain
            }
        }
        .frame(height: p(69))
        .padding(.leading, p.left)
        .padding(.trailing, p.size.width - p.right)
        .padding(.top, p(35))
        .frame(width: p.size.width, alignment: .topLeading)
    }

    private func backButton(_ p: PageLayout) -> some View {
        Button {
            Feedback.play(.back)
            flow.dismiss()
        } label: {
            HStack(spacing: p(15)) {
                Image(systemName: "chevron.backward")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: p(19), height: p(31))
                Text(state.section.title)
                    .font(.system(size: p(34), weight: .medium))
                    .tracking(-p(0.68))
            }
            .foregroundStyle(.white)
            .padding(.leading, p(25))
            .padding(.trailing, p(27))
            .frame(height: p(69))
            .background(Glass(shape: Capsule(), rim: p.line(2.5), fill: 0.14))
            .contentShape(MinimumHit(reach: 8))
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .accessibilityLabel("Back")
    }

    // The status as a game's page shows it. Its quick settings would open under the page: here it only shows.
    private func statusCapsule(_ p: PageLayout) -> some View {
        StatusCapsule(service: service, padConnected: pad.connected, layout: p.home, quick: {}, openSignIn: {},
                      style: .page)
            .padding(.top, p(1))
    }

    private func title(_ page: SignInPage) -> String? {
        switch page {
        case .signIn: return "Sign in to Steam"
        case .steamGuard: return "Steam Guard"
        case .account: return nil
        }
    }

    @ViewBuilder
    private func heading(_ page: SignInPage, _ g: SignInGeometry, p: PageLayout) -> some View {
        if let frame = g.heading, let title = title(page) {
            BarTitle(text: title, size: p(58), layout: p.home)
                .frame(height: p(56))
                .offset(x: frame.x, y: frame.y)
        }
    }

    private func hints(_ page: SignInPage, _ g: SignInGeometry, p: PageLayout) -> some View {
        let words = signInHints(page, focus: flow.focus)
        return HintPill(glyphs: pad.glyphs, hints: (words.a.map { [(PadButton.a, $0)] } ?? []) + [(.b, words.b)],
                        unit: p.unit)
            .offset(x: g.hintX, y: g.hintY)
    }

    // MARK: The sign-in page

    // Where the fields and Sign in stand: in the page, or in one row over a keyboard. They are the same views either
    // way, only moved, so the field iOS types in keeps its keyboard. A row with room for one field keeps the other in
    // place, hidden.
    private struct FieldPlaces {
        let account, password, button: SignInFrame
        var hidden: SignInFocus?
    }

    private func fieldPlaces(_ g: SignInGeometry, row: Double?) -> FieldPlaces {
        guard let top = row else { return FieldPlaces(account: g.fields[0], password: g.fields[1], button: g.fields[2]) }
        let shown = signInRow(g, keyboardTop: top)
        if shown.fields.count == 2 {
            return FieldPlaces(account: shown.fields[0], password: shown.fields[1], button: shown.button)
        }
        let active: SignInFocus = flow.focus == .account || typing == .account ? .account : .password
        return FieldPlaces(account: shown.fields[0], password: shown.fields[0], button: shown.button,
                           hidden: active == .account ? .password : .account)
    }

    private func signInPage(_ g: SignInGeometry, p: PageLayout, row: Double?) -> some View {
        let places = fieldPlaces(g, row: row)
        return ZStack(alignment: .topLeading) {
            if row == nil {
                ZStack(alignment: .topLeading) {
                    heading(.signIn, g, p: p)
                    if let error = flow.error, let frame = g.error {
                        ErrorLine(text: error, p: p)
                            .frame(width: frame.width, height: frame.height, alignment: .leading)
                            .offset(x: frame.x + p(12), y: frame.y)
                            .transition(.opacity)
                    }
                    separator(g)
                    QRTile(text: flow.qrText, phase: flow.qrPhase, side: g.tile.width, inset: g.plateInset, p: p,
                           ringed: ringShown(.newCode)) {
                        flow.touch(.newCode)
                    }
                    .offset(x: g.tile.x, y: g.tile.y)
                    caption(g, p: p)
                }
                .transition(.opacity)
            }
            field(.account, frame: places.account, p: p)
                .opacity(places.hidden == .account ? 0 : 1)
                .allowsHitTesting(places.hidden != .account)
            field(.password, frame: places.password, p: p)
                .opacity(places.hidden == .password ? 0 : 1)
                .allowsHitTesting(places.hidden != .password)
            signInButton(places.button, p: p)
        }
    }

    private func signInButton(_ frame: SignInFrame, p: PageLayout) -> some View {
        LitButton(title: flow.signingIn ? "Signing in…" : "Sign in", symbol: "person.crop.circle",
                  enabled: flow.canSignIn, busy: flow.signingIn, size: CGSize(width: frame.width, height: frame.height),
                  p: p) {
            flow.touch(.signIn)
        }
        .background { ring(.signIn, size: CGSize(width: frame.width, height: frame.height), corner: litCorner(p), p: p) }
        .offset(x: frame.x, y: frame.y)
    }

    // A lit button's outer corner, which its ring follows.
    private func litCorner(_ p: PageLayout) -> CGFloat { 28 * p.unit * 0.944 }

    private func field(_ place: SignInFocus, frame: SignInFrame, p: PageLayout) -> some View {
        let account = place == .account
        let text = account ? flow.account : flow.password
        let padTyping = flow.keyboard != nil && flow.focus == place
        let lit = typing == place || padTyping || ringShown(place)
        return ZStack(alignment: .leading) {
            Glass(shape: Capsule(), rim: p.line(2.5), fill: lit ? 0.22 : 0.12)
            HStack(spacing: p(22)) {
                Image(systemName: account ? "person.fill" : "lock.fill")
                    .font(.system(size: p(30), weight: .semibold))
                    .foregroundStyle(Color(hex: lit ? 0xe3f4ff : 0xc5ccda))
                    .frame(width: p(34))
                ZStack(alignment: .leading) {
                    if text.isEmpty && !padTyping {
                        Text(account ? "Account name" : "Password")
                            .foregroundStyle(SignInArt.placeholder)
                            .allowsHitTesting(false)
                    }
                    // The text field stays under what the controller types, so the field never comes and goes.
                    Group {
                        if account {
                            TextField("", text: $flow.account)
                                .textContentType(.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.next)
                                .focused($typing, equals: .account)
                                .onSubmit { typing = .password }
                                .accessibilityLabel("Account name")
                        } else {
                            SecureField("", text: $flow.password)
                                .textContentType(.password)
                                .submitLabel(.go)
                                .focused($typing, equals: .password)
                                .onSubmit { flow.submit() }
                                .accessibilityLabel("Password")
                        }
                    }
                    .opacity(padTyping ? 0 : 1)
                    if padTyping {
                        HStack(spacing: p(9)) {
                            Text(account ? text : String(repeating: "•", count: text.count))
                                .lineLimit(1)
                                .truncationMode(.head)
                            Caret(p: p)
                        }
                    }
                }
                .font(.system(size: p(36), weight: .medium))
                .tracking(-p(0.6))
                .foregroundStyle(Color(hex: 0xfefcfb))
                .tint(SignInArt.caret)
            }
            .padding(.horizontal, p(34))
        }
        .frame(width: frame.width, height: frame.height)
        .background { ring(place, size: CGSize(width: frame.width, height: frame.height), corner: frame.height / 2, p: p) }
        .contentShape(Capsule())
        .onTapGesture { typing = place }
        .offset(x: frame.x, y: frame.y)
    }

    private func separator(_ g: SignInGeometry) -> some View {
        let line = g.separator
        let across = g.arrangement == .stacked
        return LinearGradient(stops: [.init(color: .white.opacity(0), location: 0),
                                      .init(color: .white.opacity(0.09), location: 0.25),
                                      .init(color: .white.opacity(0.09), location: 0.75),
                                      .init(color: .white.opacity(0), location: 1)],
                              startPoint: across ? .leading : .top, endPoint: across ? .trailing : .bottom)
            .frame(width: across ? line.width : 1, height: across ? 1 : line.height)
            .offset(x: line.x, y: line.y)
            .allowsHitTesting(false)
    }

    private func caption(_ g: SignInGeometry, p: PageLayout) -> some View {
        let lines = qrCaption(flow.qrPhase)
        return VStack(spacing: p(12)) {
            CaptionText(line: lines.line, size: p(34), weight: .medium, color: Color(hex: 0xdfe7f2), p: p)
            if let state = lines.state {
                CaptionText(line: state, size: p(29), weight: .regular, color: Color(hex: 0xa6acb3), p: p)
            }
        }
        .frame(width: g.caption.width)
        .offset(x: g.caption.x, y: g.caption.y)
        .id(flow.qrPhase)
        .transition(.opacity)
    }

    // MARK: Steam Guard

    // The code's boxes and Verify are the same views in the page and in the row over a keyboard, only moved, so the field
    // iOS types the code in keeps its keyboard.
    private func guardPage(_ g: SignInGeometry, p: PageLayout, row: Double?) -> some View {
        let needs = flow.needs ?? SteamGuardNeeds(types: [])
        let place = guardGeometry(g)
        let shown = row.flatMap { needs.code ? guardRow(g, keyboardTop: $0) : nil }
        return ZStack(alignment: .topLeading) {
            if shown == nil {
                guardText(needs, place, g, p: p)
                    .transition(.opacity)
            }
            if needs.code {
                codeBoxes(shown?.boxes ?? place.boxes, p: p)
                verifyButton(shown?.verify ?? place.verify, p: p)
            }
        }
    }

    // Steam Guard's heading, its line and Use another account: what gives way to the row over a keyboard.
    private func guardText(_ needs: SteamGuardNeeds, _ place: GuardGeometry, _ g: SignInGeometry,
                           p: PageLayout) -> some View {
        let another = CGSize(width: place.another.width, height: place.another.height)
        return ZStack(alignment: .topLeading) {
            heading(.steamGuard, g, p: p)
            HStack(spacing: p(16)) {
                if flow.guardError != nil {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.problem)
                } else if needs.phone || needs.emailLink {
                    Spinner(size: p(30), color: Color(hex: 0xdfe7f2))
                }
                Text(flow.guardError ?? needs.line)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .font(.system(size: p(34), weight: .medium))
            .tracking(-p(0.5))
            .foregroundStyle(flow.guardError == nil ? Color(hex: 0xdfe7f2) : SignInArt.problemText)
            .frame(width: place.line.width, height: place.line.height)
            .offset(x: place.line.x, y: place.line.y)
            GlassButton(title: "Use another account", color: Color(hex: 0xc5ccda), fill: 0.08,
                        lit: ringShown(.another), size: another, textSize: p(30), p: p) {
                flow.touch(.another)
            }
            .background { ring(.another, size: another, corner: another.height / 2, p: p) }
            .offset(x: place.another.x, y: place.another.y)
        }
    }

    private func verifyButton(_ frame: SignInFrame, p: PageLayout) -> some View {
        let size = CGSize(width: frame.width, height: frame.height)
        return LitButton(title: "Verify", symbol: "checkmark.shield.fill", enabled: flow.canVerify,
                         busy: flow.verifying, size: size, p: p) {
            flow.touch(.verify)
        }
        .background { ring(.verify, size: size, corner: litCorner(p), p: p) }
        .offset(x: frame.x, y: frame.y)
    }

    // The code's five boxes over one field iOS types in: a touch anywhere on them brings the keyboard.
    private func codeBoxes(_ frames: [SignInFrame], p: PageLayout) -> some View {
        let characters = Array(flow.code)
        let current = min(characters.count, guardCodeLength - 1)
        let typingHere = typing == .code || (flow.keyboard != nil && flow.focus == .code)
        let row = SignInFrame(x: frames[0].x, y: frames[0].y, width: frames[frames.count - 1].maxX - frames[0].x,
                              height: frames[0].height)
        return ZStack(alignment: .topLeading) {
            ForEach(frames.indices, id: \.self) { index in
                let frame = frames[index]
                let here = index == current && (typingHere || ringShown(.code))
                ZStack {
                    Glass(shape: RoundedRectangle(cornerRadius: p(18), style: .continuous), rim: p.line(2.5),
                          fill: here ? 0.22 : 0.1)
                    if index < characters.count {
                        Text(String(characters[index]))
                            .font(.system(size: 22 * p.unit / pageUnit(width: 874, height: 402), weight: .semibold,
                                          design: .monospaced))
                            .foregroundStyle(Color(hex: 0xfefcfb))
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    } else if here && typingHere {
                        Caret(p: p)
                    }
                }
                .frame(width: frame.width, height: frame.height)
                .background {
                    if index == current {
                        ring(.code, size: CGSize(width: frame.width, height: frame.height), corner: p(18), p: p)
                    }
                }
                .offset(x: frame.x, y: frame.y)
            }
            TextField("", text: $flow.code)
                .textContentType(.oneTimeCode)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($typing, equals: .code)
                .onSubmit { flow.verify() }
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(width: row.width, height: row.height)
                .contentShape(Rectangle())
                .offset(x: row.x, y: row.y)
                .accessibilityLabel("Steam Guard code")
        }
        .animation(.easeOut(duration: 0.15), value: flow.code)
    }

    // MARK: The account

    private func accountPage(_ card: AccountCard, _ g: SignInGeometry, p: PageLayout) -> some View {
        let place = accountGeometry(g, card: card)
        let s = g.scale
        let name = service.storeState.account ?? flow.savedAccount
        let corner = place.card.width * 0.075
        return ZStack(alignment: .topLeading) {
            BarTitle(text: "Steam account", size: p(59.5), layout: p.home)
                .frame(height: place.title.height)
                .offset(x: place.title.x, y: place.title.y)
            HStack(spacing: p(18)) {
                switch card {
                case .signedIn: LitDot(color: Palette.ready, layout: p.home)
                case .offline: Circle().fill(Color(hex: 0x8a94a3)).frame(width: p.home(15.3), height: p.home(15.3))
                case .connecting: Spinner(size: p(30), color: Color(hex: 0xcfd6e2))
                }
                Text(card == .signedIn ? "Signed in" : card == .offline ? "Steam offline" : "Connecting…")
            }
            .font(.system(size: p(34)))
            .tracking(-p(0.6))
            .foregroundStyle(Color(hex: 0xa6acb3))
            .frame(height: place.state.height)
            .offset(x: place.state.x, y: place.state.y)
            ZStack {
                Glass(shape: RoundedRectangle(cornerRadius: corner, style: .continuous), rim: p.line(2.5), fill: 0.08)
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(LinearGradient(stops: [.init(color: .white.opacity(0.08), location: 0),
                                                 .init(color: .white.opacity(0), location: 0.3)],
                                         startPoint: .top, endPoint: .bottom))
            }
            .frame(width: place.card.width, height: place.card.height)
            .offset(x: place.card.x, y: place.card.y)
            .allowsHitTesting(false)
            CardAvatar(avatar: card == .signedIn ? service.avatar : nil, card: card, size: place.avatar.width)
                .offset(x: place.avatar.x, y: place.avatar.y)
            if let name {
                Text(name)
                    .font(.system(size: 22 * s, weight: .bold))
                    .tracking(-0.3 * s)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: place.name.width - 40 * s)
                    .frame(width: place.name.width, height: place.name.height)
                    .offset(x: place.name.x, y: place.name.y)
            }
            accountButtons(card, place, p: p)
        }
    }

    @ViewBuilder
    private func accountButtons(_ card: AccountCard, _ place: AccountGeometry, p: PageLayout) -> some View {
        if place.buttons.count == 2 {
            let first = place.buttons[0], second = place.buttons[1]
            let size = CGSize(width: first.width, height: first.height)
            if card == .offline {
                LitButton(title: "Reconnect", symbol: "arrow.clockwise", enabled: true, busy: false, size: size, p: p) {
                    flow.touch(.reconnect)
                }
                .background { ring(.reconnect, size: size, corner: litCorner(p), p: p) }
                .offset(x: first.x, y: first.y)
                GlassButton(title: "Use another account", color: Color(hex: 0xc5ccda), fill: 0.08,
                            lit: ringShown(.another), size: size, p: p) {
                    flow.touch(.another)
                }
                .background { ring(.another, size: size, corner: size.height / 2, p: p) }
                .offset(x: second.x, y: second.y)
            } else {
                GlassButton(title: "Refresh library", symbol: "arrow.clockwise", lit: ringShown(.refresh), size: size,
                            p: p) {
                    flow.touch(.refresh)
                }
                .background { ring(.refresh, size: size, corner: size.height / 2, p: p) }
                .offset(x: first.x, y: first.y)
                GlassButton(title: "Sign out", symbol: "rectangle.portrait.and.arrow.right", color: SignInArt.signOut,
                            fill: 0.08, lit: ringShown(.signOut), size: size, p: p) {
                    flow.touch(.signOut)
                }
                .background { ring(.signOut, size: size, corner: size.height / 2, p: p) }
                .offset(x: second.x, y: second.y)
            }
        }
    }

    // MARK: The controller's keyboard

    private func padKeyboardPanel(_ keys: SignInKeyboard, _ g: SignInGeometry, size: CGSize,
                                  insets: EdgeInsets) -> some View {
        let s = g.scale
        let width = 42 * s, height = 32 * s, gap = 5 * s
        let shape = RoundedRectangle(cornerRadius: 16 * s, style: .continuous)
        let rows = keys.rows
        let words: [(PadButton, String)] = [(.a, "Type"), (.x, "Delete"), (.y, "Space"), (.b, "Close")]
        return HStack(alignment: .center, spacing: 20 * s) {
            VStack(spacing: gap) {
                ForEach(rows.indices, id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(rows[row].indices, id: \.self) { slot in
                            let item = rows[row][slot]
                            SignInKeyCap(key: item.key, shifted: keys.shifted,
                                         width: width * CGFloat(item.width) + gap * CGFloat(item.width - 1),
                                         height: height, focused: keys.isFocused(row: row, slot: slot), scale: s)
                                .onTapGesture { flow.type(item.key) }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8 * s) {
                ForEach(words.indices, id: \.self) { index in
                    HStack(spacing: 6 * s) {
                        Image(systemName: pad.glyphs[words[index].0] ?? "circle").font(.system(size: 17 * s))
                        Text(words[index].1)
                    }
                }
            }
            .font(.system(size: 13 * s, weight: .medium))
            .foregroundStyle(Palette.primary.opacity(0.85))
        }
        .padding(10 * s)
        .padding(.horizontal, 6 * s)
        // The search's keyboard's dark glass: a SwiftUI material would lay a grey veil over the page.
        .background {
            shape.fill(Color(hex: 0x161c28, opacity: 0.96))
                .overlay(Glass(shape: shape, rim: 1, fill: 0.05))
        }
        .padding(.bottom, max(insets.bottom, 10))
        .frame(width: size.width, height: size.height, alignment: .bottom)
    }

    // MARK: The ring

    // The controller's place shows only while a controller is there to move it.
    private func ringShown(_ place: SignInFocus) -> Bool { pad.connected && flow.focus == place }

    @ViewBuilder
    private func ring(_ place: SignInFocus, size: CGSize, corner: CGFloat, p: PageLayout) -> some View {
        if ringShown(place) {
            SelectionFrame(cover: size, unit: p.home.unit, corner: corner, hollow: true)
                .transition(.opacity)
        }
    }
}

// The page's colours beyond the home's palette: the QR tile's lights (the home mockup's key light and a deep blue
// beside it), the placeholders, the caret, an error's words and Sign out's.
enum SignInArt {
    static let key = Color(hex: 0x259edc)
    static let accent = Color(hex: 0x2b4fae)
    static let placeholder = Color(hex: 0x8b93a1)
    static let caret = Color(hex: 0x6ff3fc)
    static let problemText = Color(hex: 0xf3c7cc)
    static let signOut = Color(hex: 0xff9fac)
}

// A title as the home's bar writes MetalDeck: semibold, a line of light under it.
private struct BarTitle: View {
    let text: String
    let size: CGFloat
    let layout: HomeLayout

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold))
            .tracking(-size * 0.025)
            .foregroundStyle(Color(hex: 0xfcfeff))
            .lineLimit(1)
            .fixedSize()
            .overlay {
                GeometryReader { proxy in
                    BarLine(width: proxy.size.width * 0.82,
                            colors: [Color(hex: 0x2fb4ff, opacity: 0), Color(hex: 0x6ff3fc),
                                     Color(hex: 0x2fb4ff, opacity: 0)],
                            glow: Color(hex: 0x35c8f5), layout: layout)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2 + size * 0.86)
                }
            }
            .accessibilityAddTraits(.isHeader)
    }
}

// The page Play's art, lit when it can act; otherwise the home's Play when it can't, its spinner in the symbol's place
// while it works.
private struct LitButton: View {
    let title: String
    let symbol: String
    let enabled: Bool
    let busy: Bool
    let size: CGSize
    let p: PageLayout
    let action: () -> Void

    var body: some View {
        let unit = p.unit * 0.944
        let color = enabled ? Color.white : Palette.secondary
        Button(action: action) {
            HStack(spacing: p(20)) {
                Group {
                    if busy {
                        ProgressView().tint(color).scaleEffect(p(30) / 20)
                    } else {
                        Image(systemName: symbol).resizable().scaledToFit()
                    }
                }
                .frame(width: p(28), height: p(33))
                Text(title)
                    .font(.system(size: p(38), weight: .semibold))
                    .tracking(-p(0.76))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .foregroundStyle(color)
            .padding(.horizontal, p(24))
            .frame(width: size.width, height: size.height)
            .background {
                ZStack {
                    ZStack {
                        BreathingImage(image: HomeArt.playButton(size: size, unit: unit, part: .light), low: 0.75)
                        Image(uiImage: HomeArt.playButton(size: size, unit: unit, part: .shape)).resizable()
                    }
                    .padding(-HomeArt.playReach * unit)
                    .opacity(enabled ? 1 : 0)
                    Glass(shape: RoundedRectangle(cornerRadius: p(18), style: .continuous), rim: p.line(2.5), fill: 0.1)
                        .padding(p(8))
                        .opacity(enabled ? 0 : 1)
                }
            }
            .contentShape(MinimumHit(reach: 6))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .animation(.easeInOut(duration: 0.25), value: enabled)
        .animation(.easeInOut(duration: 0.2), value: busy)
    }
}

// A glass capsule button, as the bar's.
private struct GlassButton: View {
    let title: String
    var symbol: String?
    var color = Color(hex: 0xfefcfb)
    var fill = 0.12
    let lit: Bool
    let size: CGSize
    var textSize: CGFloat?
    let p: PageLayout
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: p(16)) {
                if let symbol { Image(systemName: symbol).font(.system(size: p(30), weight: .semibold)) }
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .font(.system(size: textSize ?? p(34), weight: .medium))
            .tracking(-p(0.68))
            .foregroundStyle(color)
            .padding(.horizontal, p(20))
            .frame(width: size.width, height: size.height)
            .background(Glass(shape: Capsule(), rim: p.line(2.5), fill: lit ? 0.22 : fill))
            .contentShape(MinimumHit(reach: 6))
        }
        .buttonStyle(PressStyle())
    }
}

// The code: a glass tile with a cover's corner, the code's modules dark on a light plate inside it with Steam's four
// modules of quiet zone, the light catching its top, and its reflection under it as a focused cover's. A plain veil
// covers the plate once the code can't be scanned.
private struct QRTile: View {
    let text: String
    let phase: QRPhase
    let side: CGFloat
    let inset: CGFloat
    let p: PageLayout
    let ringed: Bool
    let newCode: () -> Void
    @State private var code: QRPicture?
    @State private var reflection: CGImage?

    var body: some View {
        let corner = side * 0.075
        let plate = side - 2 * inset
        let plateShape = RoundedRectangle(cornerRadius: max(corner - inset, p(6)), style: .continuous)
        ZStack {
            Glass(shape: RoundedRectangle(cornerRadius: corner, style: .continuous), rim: p.line(2.5), fill: 0.12)
            ZStack {
                plateShape.fill(SignInPlate.gradient)
                if let code {
                    let module = qrModule(plate: plate, modules: code.modules)
                    Image(decorative: code.image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: module * CGFloat(code.modules), height: module * CGFloat(code.modules))
                        .accessibilityLabel("QR code to scan with the Steam app")
                }
                plateShape.fill(SignInPlate.veil).opacity(phase.veiled ? 1 : 0)
            }
            .frame(width: plate, height: plate)
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(LinearGradient(stops: [.init(color: .white.opacity(0.08), location: 0),
                                             .init(color: .white.opacity(0), location: 0.3)],
                                     startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
            switch phase {
            case .loading:
                ProgressView().tint(.white).transition(.opacity)
            case .scanned:
                CheckBadge(size: 62 * p.unit / pageUnit(width: 874, height: 402))
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            case .expired, .failed:
                let size = CGSize(width: p(250), height: p(88))
                GlassButton(title: "New code", symbol: "arrow.clockwise", lit: ringed, size: size, p: p, action: newCode)
                    .background {
                        if ringed {
                            SelectionFrame(cover: size, unit: p.home.unit, corner: size.height / 2, hollow: true)
                                .transition(.opacity)
                        }
                    }
                    .transition(.opacity)
            case .waiting:
                EmptyView()
            }
        }
        .frame(width: side, height: side)
        .background(alignment: .top) {
            if let reflection {
                let pixel = side / CGFloat(ArtLoader.reflectionWidth)
                Image(decorative: reflection, scale: 1)
                    .resizable()
                    .frame(width: CGFloat(reflection.width) * pixel, height: CGFloat(reflection.height) * pixel)
                    .offset(y: side + p.home(6) - CGFloat(ArtLoader.reflectionTop) * pixel)
                    .allowsHitTesting(false)
            }
        }
        .task(id: text.hashValue) { code = QRPicture.make(text) }
        .task(id: "\(code.map { ObjectIdentifier($0.image).hashValue } ?? 0) \(phase.veiled)") {
            let fraction = inset / max(side, 1)
            reflection = SignInPlate.picture(code: code, inset: fraction, veiled: phase.veiled)
                .flatMap { ArtLoader.reflection(of: $0, height: ArtLoader.reflectionWidth, focused: true) }
        }
    }
}

enum SignInPlate {
    static let gradient = LinearGradient(colors: [Color(hex: 0xf4f8fd), Color(hex: 0xe2e9f2)], startPoint: .top,
                                         endPoint: .bottom)
    static let veil = Color(hex: 0x0d121c, opacity: 0.93)

    // The tile as its reflection sees it, `reflectionWidth` pixels across.
    @MainActor
    static func picture(code: QRPicture?, inset fraction: CGFloat, veiled: Bool) -> CGImage? {
        let side = CGFloat(ArtLoader.reflectionWidth)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            UIColor(red: 0xc4 / 255, green: 0xd6 / 255, blue: 0xf5 / 255, alpha: 0.12).setFill()
            context.fill(rect)
            let plate = rect.insetBy(dx: side * fraction, dy: side * fraction)
            let path = UIBezierPath(roundedRect: plate, cornerRadius: max(side * (0.075 - fraction), 2))
            context.cgContext.saveGState()
            path.addClip()
            let colors = [UIColor(red: 0xf4 / 255, green: 0xf8 / 255, blue: 0xfd / 255, alpha: 1).cgColor,
                          UIColor(red: 0xe2 / 255, green: 0xe9 / 255, blue: 0xf2 / 255, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                                         locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: CGPoint(x: 0, y: plate.minY),
                                                     end: CGPoint(x: 0, y: plate.maxY), options: [])
            }
            if let code {
                let module = qrModule(plate: plate.width, modules: code.modules)
                let quiet = CGFloat(qrQuietModules) * module
                context.cgContext.interpolationQuality = .none
                UIImage(cgImage: code.image).draw(in: CGRect(x: plate.minX + quiet, y: plate.minY + quiet,
                                                             width: module * CGFloat(code.modules),
                                                             height: module * CGFloat(code.modules)))
            }
            if veiled {
                UIColor(red: 0x0d / 255, green: 0x12 / 255, blue: 0x1c / 255, alpha: 0.93).setFill()
                context.fill(plate)
            }
            context.cgContext.restoreGState()
        }
        return image.cgImage
    }
}

// Steam's challenge as a QR code: CoreImage's picture, one pixel a module, cropped to its dark modules, since the
// plate draws the quiet zone itself.
struct QRPicture: Equatable {
    let image: CGImage
    let modules: Int

    private static let context = CIContext()

    static func make(_ text: String) -> QRPicture? {
        guard !text.isEmpty, let data = text.data(using: .ascii),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage,
              let full = context.createCGImage(output, from: output.extent) else { return nil }
        let width = full.width, height = full.height
        var grey = [UInt8](repeating: 255, count: width * height)
        let drawn = grey.withUnsafeMutableBytes { buffer -> Bool in
            guard let bitmap = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            bitmap.draw(full, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn, let bounds = qrDarkBounds(width: width, height: height, dark: { grey[$1 * width + $0] < 128 }),
              let cropped = full.cropping(to: CGRect(x: bounds.x, y: bounds.y, width: bounds.width,
                                                     height: bounds.height)) else { return nil }
        return QRPicture(image: cropped, modules: bounds.width)
    }

    static func == (a: QRPicture, b: QRPicture) -> Bool { a.image === b.image }
}

private struct CaptionText: View {
    let line: CaptionLine
    let size: CGFloat
    let weight: Font.Weight
    let color: Color
    let p: PageLayout

    var body: some View {
        HStack(spacing: p(16)) {
            switch line.mark {
            case .none: EmptyView()
            case .lit: LitDot(color: Color(hex: 0x48e0fa), layout: p.home)
            case .dim: Circle().fill(Color(hex: 0x8a94a3)).frame(width: p.home(15.3), height: p.home(15.3))
            case .busy: Spinner(size: p(30), color: color)
            case .problem: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.problem)
            }
            Text(line.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .font(.system(size: size, weight: weight))
        .tracking(-p(0.5))
        .foregroundStyle(color)
    }
}

private struct ErrorLine: View {
    let text: String
    let p: PageLayout

    var body: some View {
        HStack(spacing: p(14)) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.problem)
            Text(text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(SignInArt.problemText)
        }
        .font(.system(size: p(31)))
        .tracking(-p(0.5))
    }
}

// The row title's dot: lit, with its glow.
private struct LitDot: View {
    let color: Color
    let layout: HomeLayout

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: layout(15.3), height: layout(15.3))
            .background {
                Circle()
                    .fill(EllipticalGradient(colors: [color.opacity(0.45), color.opacity(0)]))
                    .frame(width: layout(46), height: layout(46))
            }
    }
}

private struct Spinner: View {
    let size: CGFloat
    let color: Color

    var body: some View {
        ProgressView()
            .tint(color)
            .scaleEffect(size / 20)
            .frame(width: size, height: size)
    }
}

// The system's caret, in the home's cyan, for what the controller types.
private struct Caret: View {
    let p: PageLayout
    @State private var shown = true

    var body: some View {
        Capsule()
            .fill(SignInArt.caret)
            .frame(width: max(p(4.6), 2), height: p(46))
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true)) { shown = false }
            }
    }
}

private struct CheckBadge: View {
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(hex: 0x4fdc9c), Color(hex: 0x1f9d5c)], startPoint: .topLeading,
                                 endPoint: .bottomTrailing))
            .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: max(size * 0.03, 1)))
            .overlay {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .background {
                Circle()
                    .fill(RadialGradient(colors: [Palette.ready.opacity(0.45), Palette.ready.opacity(0)],
                                         center: .center, startRadius: size * 0.3, endRadius: size * 0.9))
                    .frame(width: size * 1.8, height: size * 1.8)
            }
            .accessibilityLabel("Scanned")
    }
}

// The account's picture, as the bar shows it: a ring in the state's colour standing off it, and a dot.
private struct CardAvatar: View {
    let avatar: URL?
    let card: AccountCard
    let size: CGFloat
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        let ring = card == .signedIn ? Color(hex: 0x64b59b) : card == .offline ? Color(hex: 0x6b7383) : Palette.glow
        let line = size * 0.035, gap = size * 0.05
        ZStack {
            Circle().strokeBorder(ring, lineWidth: line)
            Group {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(colors: [Color(hex: 0x2b3442), Color(hex: 0x1a212c)], startPoint: .topLeading,
                                       endPoint: .bottomTrailing)
                        Image(systemName: "person.fill")
                            .font(.system(size: size * 0.4))
                            .foregroundStyle(Color(hex: 0x8f9bab))
                    }
                }
            }
            .clipShape(Circle())
            .padding(line + gap)
            if card != .connecting {
                Circle()
                    .fill(card == .signedIn ? Color(hex: 0x37c657) : Color(hex: 0x8a94a3))
                    .overlay(Circle().strokeBorder(Color(hex: 0x121a26), lineWidth: size * 0.035))
                    .frame(width: size * 0.22, height: size * 0.22)
                    .frame(width: size, height: size, alignment: .bottomTrailing)
                    .offset(x: -size * 0.04, y: -size * 0.04)
            }
        }
        .frame(width: size, height: size)
        .task(id: avatar) {
            guard let avatar, let file = await RemoteImages.shared.file(for: avatar) else {
                image = nil
                return
            }
            let loaded = await ArtLoader.shared.image(file, maxPixel: Int(size * scale))
            withAnimation(.easeOut(duration: 0.3)) { image = loaded }
        }
    }
}

// The search's key, with Shift's upper case and the sign-in keyboard's own keys.
private struct SignInKeyCap: View {
    let key: SignInKey
    let shifted: Bool
    let width: CGFloat
    let height: CGFloat
    let focused: Bool
    let scale: CGFloat

    var body: some View {
        Group {
            switch key {
            case .character(let character): Text(String(shifted ? Character(character.uppercased()) : character))
            case .space: Image(systemName: "space")
            case .delete: Image(systemName: "delete.left")
            case .shift: Image(systemName: shifted ? "shift.fill" : "shift")
            case .symbols: Text("&123")
            case .letters: Text("ABC")
            case .done: Text("Done")
            }
        }
        .font(.system(size: 15 * scale, weight: .semibold))
        .foregroundStyle(focused ? .white : Palette.primary)
        .frame(width: width, height: height)
        .background(focused ? Palette.accent : Color.white.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 8 * scale, style: .continuous))
        .scaleEffect(focused ? 1.06 : 1)
        .animation(.easeOut(duration: 0.12), value: focused)
    }
}
