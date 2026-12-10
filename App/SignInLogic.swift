import Foundation

// The Steam sign-in page and the account page: which page shows, what lights, where the controller goes, the keyboard
// the controller types names and passwords with, and where everything stands on any screen.

enum AccountCard: Equatable {
    case signedIn, offline, connecting
}

enum SignInPage: Equatable {
    case signIn, steamGuard
    case account(AccountCard)

    var isAccount: Bool {
        if case .account = self { return true }
        return false
    }
}

// The account's card while Steam knows it, the sign-in page otherwise. Steam Guard takes the sign-in page's place while a
// typed sign-in waits on it.
func signInPage(_ store: StoreState, guardOpen: Bool) -> SignInPage {
    switch store {
    case .signedIn: return .account(.signedIn)
    case .error: return .account(.offline)
    case .connecting: return .account(.connecting)
    case .notSignedIn: return guardOpen ? .steamGuard : .signIn
    }
}

// Sign in lights once both fields hold something: the account's name without the spaces around it, the password as
// typed.
func signInReady(account: String, password: String) -> Bool {
    !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
}

let guardCodeLength = 5

// What the Steam Guard boxes hold of what was typed or pasted: letters and digits, upper case, five at most.
func guardCode(_ typed: String) -> String {
    String(typed.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(guardCodeLength))
}

// Verify lights once the code has all its characters.
func guardCodeReady(_ code: String) -> Bool { code.count == guardCodeLength }

// What a typed sign-in still needs, from Steam's EAuthSessionGuardType: 2 a code sent by email, 3 the Steam app's
// code, 4 an approval in the Steam app, 5 an approval from an email.
struct SteamGuardNeeds: Equatable {
    var emailCode = false
    var appCode = false
    var phone = false
    var emailLink = false

    init(types: [UInt32]) {
        emailCode = types.contains(2)
        appCode = types.contains(3)
        phone = types.contains(4)
        emailLink = types.contains(5)
    }

    var any: Bool { emailCode || appCode || phone || emailLink }
    var code: Bool { emailCode || appCode }
    // The code to send with the boxes' characters: the app's when Steam takes both.
    var codeType: UInt32 { appCode ? 3 : 2 }

    // The Steam Guard page's one line.
    var line: String {
        let approve = phone ? "Approve on your phone" : emailLink ? "Approve from Steam's email" : nil
        switch (approve, code) {
        case (let approve?, true): return "\(approve), or enter the code"
        case (let approve?, false): return approve
        case (nil, true): return appCode ? "Enter the code from the Steam app" : "Enter the code Steam emailed you"
        case (nil, false): return ""
        }
    }
}

// The QR code's life: asked for, shown, scanned and waiting for the phone's approval, run out, or not given.
enum QRPhase: Equatable {
    case loading, waiting, scanned, expired, failed

    // New code stands on the tile once the code is spent or never came.
    var offersNewCode: Bool { self == .expired || self == .failed }
    // The plate is veiled once the code can no longer be scanned.
    var veiled: Bool { self != .waiting }
}

enum CaptionMark: Equatable {
    case none, lit, dim, busy, problem
}

struct CaptionLine: Equatable {
    let mark: CaptionMark
    let text: String
}

// Under the code: the invitation, and under it the code's state; one line once something happened.
func qrCaption(_ phase: QRPhase) -> (line: CaptionLine, state: CaptionLine?) {
    let invitation = CaptionLine(mark: .none, text: "Or scan with the Steam app")
    switch phase {
    case .loading: return (invitation, nil)
    case .waiting: return (invitation, CaptionLine(mark: .lit, text: "Waiting for a scan"))
    case .scanned: return (CaptionLine(mark: .busy, text: "Approve on your phone"), nil)
    case .expired: return (CaptionLine(mark: .dim, text: "Code expired"), nil)
    case .failed: return (CaptionLine(mark: .problem, text: "Steam can't be reached"), nil)
    }
}

// Where the controller can be on each page.
enum SignInFocus: Hashable {
    case account, password, signIn, newCode
    case code, verify, another
    case refresh, signOut, reconnect

    // A field the controller types in with A.
    var types: Bool { self == .account || self == .password || self == .code }
}

// The page's places in columns, left to right, each top to bottom.
func signInFocusColumns(_ page: SignInPage, newCode: Bool, code: Bool) -> [[SignInFocus]] {
    switch page {
    case .signIn: return [[.account, .password, .signIn]] + (newCode ? [[.newCode]] : [])
    case .steamGuard: return [code ? [.code, .verify, .another] : [.another]]
    case .account(.signedIn): return [[.refresh, .signOut]]
    case .account(.offline): return [[.reconnect, .another]]
    case .account(.connecting): return []
    }
}

func defaultSignInFocus(_ columns: [[SignInFocus]]) -> SignInFocus? { columns.first?.first }

// Up and down within a column, left and right to the next one: a lone place stands at the middle of its neighbour, so
// New code leads back to Password, the field beside it.
func moveSignInFocus(_ focus: SignInFocus, _ direction: Direction, columns: [[SignInFocus]]) -> SignInFocus? {
    guard let column = columns.firstIndex(where: { $0.contains(focus) }),
          let row = columns[column].firstIndex(of: focus) else { return defaultSignInFocus(columns) }
    switch direction {
    case .up: return row > 0 ? columns[column][row - 1] : nil
    case .down: return row + 1 < columns[column].count ? columns[column][row + 1] : nil
    case .left, .right:
        let next = column + (direction == .left ? -1 : 1)
        guard columns.indices.contains(next) else { return nil }
        let from = columns[column], to = columns[next]
        let place = to.count == 1 ? 0 : from.count == 1 ? (to.count - 1) / 2 : min(row, to.count - 1)
        return to[place]
    }
}

// The controller's hint pill: A's word for what it is on, B's for the page.
func signInHints(_ page: SignInPage, focus: SignInFocus?) -> (a: String?, b: String) {
    let a = focus.map { $0.types ? "Edit" : "Select" }
    return (a, page == .signIn ? "Close" : "Back")
}

// The account Steam's files sign in with (registry.vdf's AutoLoginUser), for the account's card while Steam is offline
// or still connecting.
func autoLoginUser(registry: Data) -> String? {
    guard let vdf = try? VDF.text(registry),
          let name = vdf.at("Registry", "HKCU", "Software", "Valve", "Steam", "AutoLoginUser")?.string,
          !name.isEmpty else { return nil }
    return name
}

// The keyboard the controller types names, passwords and codes with: the search's ten columns, with Shift, a dot and
// an at sign, and a page of symbols, so every character a Steam password may hold is there.
enum SignInKey: Equatable {
    case character(Character), delete, space, shift, symbols, letters, done
}

struct SignInKeyboard: Equatable {
    struct Slot: Equatable {
        let key: SignInKey
        let start: Int
        let width: Int
    }

    enum Layout: Equatable {
        case letters, symbols
    }

    static func rows(_ layout: Layout) -> [[Slot]] {
        func keys(_ text: String, from start: Int = 0) -> [Slot] {
            text.enumerated().map { Slot(key: .character($1), start: start + $0, width: 1) }
        }
        switch layout {
        case .letters:
            return [keys("1234567890"), keys("qwertyuiop"),
                    keys("asdfghjkl") + [Slot(key: .delete, start: 9, width: 1)],
                    [Slot(key: .shift, start: 0, width: 1)] + keys("zxcvbnm.@", from: 1),
                    [Slot(key: .symbols, start: 0, width: 2), Slot(key: .space, start: 2, width: 6),
                     Slot(key: .done, start: 8, width: 2)]]
        case .symbols:
            return [keys("1234567890"), keys("!#$%^&*()-"),
                    keys("_=+[]{};:") + [Slot(key: .delete, start: 9, width: 1)],
                    keys("'\",<>/?\\|~"),
                    [Slot(key: .letters, start: 0, width: 2), Slot(key: .space, start: 2, width: 5),
                     Slot(key: .character("`"), start: 7, width: 1), Slot(key: .done, start: 8, width: 2)]]
        }
    }

    private(set) var layout = Layout.letters
    // Upper case for the next letter.
    private(set) var shifted = false
    private(set) var row = 1
    private(set) var column = 0

    var rows: [[Slot]] { Self.rows(layout) }

    private var slot: Int {
        rows[row].firstIndex { $0.start <= column && column < $0.start + $0.width } ?? 0
    }

    var key: SignInKey { rows[row][slot].key }

    func isFocused(row: Int, slot: Int) -> Bool { row == self.row && slot == self.slot }

    // What a character key shows and types.
    func face(_ character: Character) -> Character {
        shifted ? Character(character.uppercased()) : character
    }

    mutating func move(_ direction: Direction) -> Bool {
        let current = slot
        switch direction {
        case .left:
            guard current > 0 else { return false }
            column = rows[row][current - 1].start
        case .right:
            guard current < rows[row].count - 1 else { return false }
            column = rows[row][current + 1].start
        case .up:
            guard row > 0 else { return false }
            row -= 1
        case .down:
            guard row < rows.count - 1 else { return false }
            row += 1
        }
        return true
    }

    // A key pressed on `text`: what the text becomes, and whether the keyboard is done.
    mutating func press(_ key: SignInKey, on text: String) -> (text: String, done: Bool) {
        switch key {
        case .character(let character):
            let typed = face(character)
            if character.isLetter { shifted = false }
            return (text + String(typed), false)
        case .delete: return (String(text.dropLast()), false)
        case .space: return (text + " ", false)
        case .shift:
            shifted.toggle()
            return (text, false)
        case .symbols:
            layout = .symbols
            shifted = false
            return (text, false)
        case .letters:
            layout = .letters
            return (text, false)
        case .done: return (text, true)
        }
    }
}

// The QR code's modules: CoreImage's picture is cropped to its dark modules, then drawn with Steam's quiet zone of four
// modules around it on the light plate.
struct QRBounds: Equatable {
    let x, y, width, height: Int
}

func qrDarkBounds(width: Int, height: Int, dark: (Int, Int) -> Bool) -> QRBounds? {
    var minX = width, minY = height, maxX = -1, maxY = -1
    for y in 0..<height {
        for x in 0..<width where dark(x, y) {
            minX = min(minX, x)
            maxX = max(maxX, x)
            minY = min(minY, y)
            maxY = max(maxY, y)
        }
    }
    guard maxX >= minX, maxY >= minY else { return nil }
    return QRBounds(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
}

let qrQuietModules = 4

// A module's side on a plate `plate` points across, for a code `modules` modules across.
func qrModule(plate: Double, modules: Int) -> Double { plate / Double(modules + 2 * qrQuietModules) }

// Today's sheet draws the code 172 points across: the page never draws it smaller.
let qrSmallestPlate = 172.0

// Where the page's parts stand, in points, from its 2000 by 920 mockups: the game page's edges and top bar, the hints'
// pill where the question screens keep it, the fields and the code side by side where they fit, one above the other in
// a window too narrow for that.
struct SignInFrame: Equatable {
    var x, y, width, height: Double

    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }

    func overlaps(_ other: SignInFrame) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }
}

enum SignInArrangement: Equatable {
    case sideBySide, stacked
}

struct SignInGeometry: Equatable {
    let unit: Double
    let scale: Double
    let left, right: Double
    let barTop, barHeight: Double
    let hintX, hintY, hintHeight: Double
    // Between the top bar and the hints.
    let contentTop, contentBottom: Double
    let arrangement: SignInArrangement
    // The title stands in the top bar beside Back where the screen is short; elsewhere it heads the page.
    let titleInBar: Bool
    // The heading's line, when the title heads the page.
    let heading: SignInFrame?
    // Account name, Password and Sign in.
    let fields: [SignInFrame]
    // Steam's error, above the fields: the fields make room for it.
    let error: SignInFrame?
    let tile: SignInFrame
    let plateInset: Double
    let caption: SignInFrame
    let separator: SignInFrame
    // The page runs past the screen and scrolls: only a window narrower and shorter than any the mockups show.
    let height: Double

    var plate: Double { tile.width - 2 * plateInset }
    var fieldHeight: Double { fields[0].height }
    // Everything the page draws in its middle, for the keyboard's test.
    var blockBottom: Double { max(fields[2].maxY, caption.maxY) }
}

enum SignInMeasures {
    // In the page's units: the top bar, the hints' place and size, a field and the gaps under the first two.
    static let barTop = 35.0, barHeight = 69.0, hintRise = 88.0, hintHeight = 60.0
    static let field = 104.0, fieldGap = 36.0, buttonGap = 56.0, error = 80.0, plateInset = 26.0
    // In points on the iPhone 16 Pro, times the screen's scale: the fields' column, the code's tile, the gap on each side
    // of the line between them and its least, the lines under the code, and the heading's room.
    static let fieldsWidth = 300.0, tile = 236.0, gap = 112.0, leastGap = 40.0, caption = 54.0, heading = 72.0
    static let captionGap = 13.0
}

func signInGeometry(width: Double, height: Double, leading: Double, trailing: Double, error: Bool = false)
    -> SignInGeometry {
    typealias M = SignInMeasures
    let unit = pageUnit(width: width, height: height), scale = screenScale(width: width, height: height)
    let left = max(103 * unit, leading + 6), right = min(width - 103 * unit, width - trailing - 6)
    let barTop = M.barTop * unit, barHeight = M.barHeight * unit
    let hintY = height - M.hintRise * unit, hintX = max(28 * unit, leading)
    let top = barTop + barHeight + 8, bottom = hintY - 8
    let room = right - left
    let fieldHeight = max(M.field * unit, 44)
    let errorHeight = error ? M.error * unit : 0
    let fieldsHeight = 3 * fieldHeight + (M.fieldGap + M.buttonGap) * unit
    let fieldsWidth = min(M.fieldsWidth * scale, room)
    let inset = M.plateInset * unit
    let caption = M.caption * scale, captionGap = M.captionGap * scale, headingHeight = M.heading * scale
    var tile = M.tile * scale
    // A short window keeps the code whole, down to today's size.
    tile = max(min(tile, bottom - top - caption), qrSmallestPlate + 2 * inset)

    func fieldFrames(x: Double, y: Double) -> (error: SignInFrame?, fields: [SignInFrame]) {
        let first = y + errorHeight
        let frames = [SignInFrame(x: x, y: first, width: fieldsWidth, height: fieldHeight),
                      SignInFrame(x: x, y: first + fieldHeight + M.fieldGap * unit, width: fieldsWidth,
                                  height: fieldHeight),
                      SignInFrame(x: x, y: first + 2 * fieldHeight + (M.fieldGap + M.buttonGap) * unit,
                                  width: fieldsWidth, height: fieldHeight)]
        return (error ? SignInFrame(x: x, y: y, width: fieldsWidth, height: errorHeight) : nil, frames)
    }

    if fieldsWidth + tile + 2 * M.leastGap * scale <= room {
        let gap = min(M.gap * scale, (room - fieldsWidth - tile) / 2)
        let blockWidth = fieldsWidth + 2 * gap + tile
        let x0 = left + (room - blockWidth) / 2, qx = x0 + fieldsWidth + 2 * gap
        let titleInBar = bottom - top < headingHeight + tile + caption
        let qy: Double
        var heading: SignInFrame?
        if titleInBar {
            qy = (top + bottom) / 2 - (tile + caption) / 2
        } else {
            let titleY = (top + bottom) / 2 - (headingHeight + tile + caption) / 2
            heading = SignInFrame(x: x0, y: titleY, width: blockWidth, height: headingHeight)
            qy = titleY + headingHeight
        }
        let fy = max(qy + tile / 2 - (errorHeight + fieldsHeight) / 2, top)
        let column = fieldFrames(x: x0, y: fy)
        // The lines under the code stand on its middle, within the page's edges.
        let middle = qx + tile / 2
        let captionWidth = min(tile + 120 * scale, 2 * (right - middle), 2 * (middle - left))
        return SignInGeometry(
            unit: unit, scale: scale, left: left, right: right, barTop: barTop, barHeight: barHeight, hintX: hintX,
            hintY: hintY, hintHeight: M.hintHeight * unit, contentTop: top, contentBottom: bottom,
            arrangement: .sideBySide, titleInBar: titleInBar, heading: heading, fields: column.fields,
            error: column.error, tile: SignInFrame(x: qx, y: qy, width: tile, height: tile), plateInset: inset,
            caption: SignInFrame(x: middle - captionWidth / 2, y: qy + tile + captionGap, width: captionWidth,
                                 height: caption - captionGap),
            separator: SignInFrame(x: (x0 + fieldsWidth + qx) / 2, y: qy + 10 * scale, width: 1,
                                   height: tile + 30 * scale),
            height: height)
    }

    // One column: the heading, the fields, a line across, then the code.
    let stackedTile = min(M.tile * scale, room)
    let parts = headingHeight + errorHeight + fieldsHeight + stackedTile + caption
    // The line's gaps give way first in a short window.
    let lineGap = max(12 * scale, min(28 * scale, (bottom - top - parts) / 2))
    let total = parts + 2 * lineGap
    let x0 = left + (room - fieldsWidth) / 2
    let startY = max(top, (top + bottom) / 2 - total / 2)
    let heading = SignInFrame(x: x0, y: startY, width: fieldsWidth, height: headingHeight)
    let column = fieldFrames(x: x0, y: startY + headingHeight)
    let lineY = column.fields[2].maxY + lineGap
    let qx = left + (room - stackedTile) / 2, qy = lineY + lineGap
    return SignInGeometry(
        unit: unit, scale: scale, left: left, right: right, barTop: barTop, barHeight: barHeight, hintX: hintX,
        hintY: hintY, hintHeight: M.hintHeight * unit, contentTop: top, contentBottom: bottom, arrangement: .stacked,
        titleInBar: false, heading: heading, fields: column.fields, error: column.error,
        tile: SignInFrame(x: qx, y: qy, width: stackedTile, height: stackedTile),
        plateInset: min(inset, (stackedTile - qrSmallestPlate) / 2),
        caption: SignInFrame(x: left, y: qy + stackedTile + captionGap, width: room, height: caption - captionGap),
        separator: SignInFrame(x: x0, y: lineY, width: fieldsWidth, height: 1),
        height: max(height, startY + total + (height - bottom)))
}

// With a keyboard up, the page keeps its block where it fits above it; where it doesn't, the fields and their button
// make one row under the top bar.
func signInNeedsRow(_ geometry: SignInGeometry, keyboardTop: Double) -> Bool {
    geometry.blockBottom > keyboardTop - 8
}

struct SignInRow: Equatable {
    // Both fields where they fit side by side; only the one being typed in where they don't.
    let fields: [SignInFrame]
    let button: SignInFrame
}

func signInRow(_ geometry: SignInGeometry, keyboardTop: Double, fields count: Int = 2) -> SignInRow {
    let s = geometry.scale, h = geometry.fieldHeight
    let room = geometry.right - geometry.left
    let y = max((geometry.contentTop + keyboardTop - 8) / 2 - h / 2, geometry.contentTop)
    let gap = 14 * s
    var button = 150 * s
    var shown = count
    var width = (room - button - Double(shown) * gap) / Double(shown)
    if shown > 1 && width < 120 * s {
        shown = 1
        width = room - button - gap
    }
    if width < 120 * s {
        button = max(room - gap - 120 * s, 100 * s)
        width = room - button - gap
    }
    let frames = (0..<shown).map {
        SignInFrame(x: geometry.left + Double($0) * (width + gap), y: y, width: width, height: h)
    }
    return SignInRow(fields: frames, button: SignInFrame(x: geometry.right - button, y: y, width: button, height: h))
}

// Steam Guard over a keyboard: the boxes from the left and Verify after them. A narrow window narrows the boxes, then
// Verify, which ends at the page's edge.
func guardRow(_ geometry: SignInGeometry, keyboardTop: Double) -> (boxes: [SignInFrame], verify: SignInFrame) {
    let s = geometry.scale
    let line = signInRow(geometry, keyboardTop: keyboardTop)
    let gap = 10 * s, room = geometry.right - geometry.left
    var boxWidth = 46 * s
    var verify = SignInFrame(x: geometry.left + 5 * boxWidth + 4 * gap + 22 * s, y: line.button.y, width: 170 * s,
                             height: line.button.height)
    if verify.maxX > geometry.right {
        boxWidth = min(46 * s, max(34 * s, (room - 100 * s - 14 * s - 4 * gap) / 5))
        verify.x = geometry.left + 5 * boxWidth + 4 * gap + 14 * s
        verify.width = geometry.right - verify.x
    }
    let boxes = (0..<guardCodeLength).map {
        SignInFrame(x: geometry.left + Double($0) * (boxWidth + gap), y: line.button.y, width: boxWidth,
                    height: line.button.height)
    }
    return (boxes, verify)
}

// Steam Guard, in the middle of the page: its line, the five boxes, Verify and Use another account.
struct GuardGeometry: Equatable {
    let line: SignInFrame
    let boxes: [SignInFrame]
    let verify: SignInFrame
    let another: SignInFrame
}

func guardGeometry(_ geometry: SignInGeometry) -> GuardGeometry {
    let s = geometry.scale, u = geometry.unit
    let box = (width: 46 * s, height: max(54 * s, 44)), gap = 10 * s
    let rowWidth = 5 * box.width + 4 * gap
    let lineHeight = 50 * u, another = max(69 * u, 44)
    let total = lineHeight + 14 * s + box.height + 18 * s + geometry.fieldHeight + 14 * s + another
    let top = geometry.heading.map { $0.maxY } ?? geometry.contentTop
    let y = max(top, (top + geometry.contentBottom) / 2 - total / 2)
    let cx = (geometry.left + geometry.right) / 2, x0 = cx - rowWidth / 2
    let boxesY = y + lineHeight + 14 * s
    let verifyY = boxesY + box.height + 18 * s
    let lineWidth = min(geometry.right - geometry.left, 520 * s)
    return GuardGeometry(
        line: SignInFrame(x: cx - lineWidth / 2, y: y, width: lineWidth, height: lineHeight),
        boxes: (0..<guardCodeLength).map {
            SignInFrame(x: x0 + Double($0) * (box.width + gap), y: boxesY, width: box.width, height: box.height)
        },
        verify: SignInFrame(x: x0, y: verifyY, width: rowWidth, height: geometry.fieldHeight),
        another: SignInFrame(x: cx - 120 * s, y: verifyY + geometry.fieldHeight + 14 * s, width: 240 * s,
                             height: another))
}

// The account's page: the title and its state on the left, the card on the right, or one above the other in a narrow
// window. A screen with room to spare draws them together in its middle; a phone puts them at its edges.
struct AccountGeometry: Equatable {
    let title: SignInFrame
    let state: SignInFrame
    let card: SignInFrame
    let avatar: SignInFrame
    let name: SignInFrame
    let buttons: [SignInFrame]
}

func accountGeometry(_ geometry: SignInGeometry, card kind: AccountCard) -> AccountGeometry {
    let s = geometry.scale
    let slot = min(330 * s, geometry.right - geometry.left), block = 360 * s, gap = 110 * s
    // The title's least room: "Steam account" and the state's line under it.
    let least = 240 * s, leastGap = 40 * s
    let height = (kind == .connecting ? 170 : 290) * s
    let room = geometry.right - geometry.left
    let cy = (geometry.contentTop + geometry.contentBottom) / 2
    let button = max(44 * s, 44)
    let titleX: Double, titleY: Double, titleWidth: Double, card: SignInFrame
    if room - block - slot >= gap {
        let x0 = geometry.left + (room - block - gap - slot) / 2
        titleX = x0
        titleY = cy - 70 * s
        titleWidth = block
        card = SignInFrame(x: x0 + block + gap, y: cy - height / 2, width: slot, height: height)
    } else if least + leastGap + slot <= room {
        titleX = geometry.left
        titleY = cy - 70 * s
        titleWidth = room - slot - leastGap
        card = SignInFrame(x: geometry.right - slot, y: cy - height / 2, width: slot, height: height)
    } else {
        let total = 100 * s + height
        let y = max(geometry.contentTop, cy - total / 2)
        titleX = geometry.left + (room - slot) / 2
        titleY = y
        titleWidth = slot
        card = SignInFrame(x: titleX, y: y + 100 * s, width: slot, height: height)
    }
    let avatar = 84 * s
    let buttonWidth = card.width - 44 * s
    let buttons = kind == .connecting ? [] : [
        SignInFrame(x: card.x + 22 * s, y: card.y + 170 * s, width: buttonWidth, height: button),
        SignInFrame(x: card.x + 22 * s, y: card.y + 226 * s + (button - 44 * s), width: buttonWidth, height: button),
    ]
    return AccountGeometry(
        title: SignInFrame(x: titleX, y: titleY, width: titleWidth, height: 40 * s),
        state: SignInFrame(x: titleX, y: titleY + 50 * s, width: titleWidth, height: 24 * s),
        card: card,
        avatar: SignInFrame(x: card.midX - avatar / 2, y: card.y + 24 * s, width: avatar, height: avatar),
        name: SignInFrame(x: card.x, y: card.y + (kind == .connecting ? 124 : 122) * s, width: card.width,
                          height: 30 * s),
        buttons: buttons)
}

// The controller's keyboard: keys 42 by 32 points and 5 apart on the iPhone 16 Pro, on a plate with the hints beside
// them, at the foot of the screen.
func signInKeyboardHeight(scale: Double) -> Double { (5 * 32 + 4 * 5 + 20) * scale }
