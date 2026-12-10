import Foundation

// Where the PS menu and quick settings stand on any screen, in points. Their sizes are the 2991 by 1376 mockups' on the
// iPhone 16 Pro and follow the screen as every screen does (screenScale). A window too small for them at 0.9
// shrinks them, and a taller screen shows more under the side menu's rows.
struct MenuMetrics: Equatable {
    // In the mockups' units. The side menu's rows start `contentX` from its mockup's left edge, its header and account
    // a little further in, and they end at `rowsEnd` in a game as away from one.
    static let contentX = 254.0
    static let headerX = 281.0
    static let headerWidth = 896.0
    static let rowWidth = 977.0
    static let rowHeight = 170.5
    static let rowSpacing = 14.17
    static var rowPitch: Double { rowHeight + rowSpacing }
    static let inGameRowsTop = 397.75
    static let rowsEnd = 1122.25
    static let pillHeight = 116.0
    static let quickRowWidth = 1286.0
    static let quickLeading = 40.0
    // Quick settings' selector, and how far it ends from its row's edge, where the rows' scroll view stops taking
    // touches.
    static let selectorWidth = 549.0
    static let selectorTrailing = 40.0
    static let chevronWidth = 90.0
    // Quick settings' hint pill, at the bottom left of the screen.
    static let quickHintsWidth = 566.0
    // Between the rows, what is shown under them and the bottom pill.
    static let extraGap = 48.0
    // A title over what is shown under the rows, with its space.
    static let extraTitle = 68.0
    static let coverSpacing = 32.0
    static let artHeight = 289.0
    static let artSpacing = 24.0
    static let factHeight = 92.0
    // The smallest a finger is given, in points.
    static let touch = 44.0

    let width: Double
    let height: Double
    let unit: Double
    // From the left edge to the side menu's rows, and from the right edge to quick settings' rows.
    let margin: Double
    let trailingMargin: Double
    // How far down the top of both menus moves to clear what iOS keeps there.
    let topShift: Double
    private let bottomInset: Double

    init(width: Double, height: Double, top: Double = 0, leading: Double = 0, bottom: Double = 0,
         trailing: Double = 0) {
        self.width = width
        self.height = height
        bottomInset = bottom
        // The side menu stacks to the mockup's height, and quick settings take its rows' width beside a sensor housing.
        let widest = Self.quickLeading + Self.quickRowWidth + 83
        unit = min(mockupUnit(width: width, height: height, designHeight: 1376), height / 1376,
                   max(width - max(leading, trailing), 1) / widest)
        let homeUnit = unit * 1376 / 1125
        margin = menuMargin(room: leading, homeUnit: homeUnit)
        trailingMargin = quickTrailing(room: trailing, homeUnit: homeUnit, menuUnit: unit)
        topShift = max(top - 50 * unit, 0)
    }

    var sideWidth: Double { margin + (1272 - Self.contentX) * unit }
    var quickWidth: Double { (Self.quickLeading + Self.quickRowWidth) * unit + trailingMargin }
    // The hint and figures pill's distance from the bottom.
    var pillPadding: Double { max(97 * unit, bottomInset) }
    var pillFrame: CGRect {
        CGRect(x: margin, y: height - pillPadding - Self.pillHeight * unit, width: Self.rowWidth * unit,
               height: Self.pillHeight * unit)
    }

    // In units: where the rows start. Away from a game, with no header, they end where those over one do.
    static func rowsTop(inGame: Bool, count: Int) -> Double {
        inGame ? inGameRowsTop : rowsEnd - Double(count) * rowPitch + rowSpacing
    }

    func rowFrame(_ index: Int, inGame: Bool, count: Int) -> CGRect {
        let top = Self.rowsTop(inGame: inGame, count: count) + Double(index) * Self.rowPitch
        return CGRect(x: margin, y: topShift + top * unit, width: Self.rowWidth * unit, height: Self.rowHeight * unit)
    }

    // The game being played, or away from one the account, with the line under it.
    func headerFrame(inGame: Bool) -> CGRect {
        let top = inGame ? 70.0 : 50.0, bottom = inGame ? 396.7 : 196.4
        return CGRect(x: margin + (Self.headerX - Self.contentX) * unit, y: topShift + top * unit,
                      width: Self.headerWidth * unit, height: (bottom - top) * unit)
    }

    // The room a taller screen leaves between the rows and the bottom pill, in units; none on a phone.
    var spareRoom: Double {
        let rowsBottom = topShift + Self.rowsEnd * unit
        return max((pillFrame.minY - rowsBottom) / unit - 2 * Self.extraGap, 0)
    }

    // Something `units` high under the rows, as wide as the header.
    func extraFrame(height units: Double) -> CGRect {
        CGRect(x: headerFrame(inGame: false).minX, y: topShift + (Self.rowsEnd + Self.extraGap) * unit,
               width: Self.headerWidth * unit, height: units * unit)
    }

    // Away from a game: as many of the recent games' covers as fit under the rows, larger ones when they show as many.
    func recentGrid(games: Int) -> MenuRecentGrid? {
        var best: MenuRecentGrid?
        for columns in [3, 4] {
            let cover = (Self.headerWidth - Double(columns - 1) * Self.coverSpacing) / Double(columns)
            let rows = Int((spareRoom - Self.extraTitle + Self.coverSpacing) / (cover * 1.5 + Self.coverSpacing))
            let count = min(games, max(rows, 0) * columns)
            if count > 0 && count > best?.count ?? 0 {
                best = MenuRecentGrid(columns: columns, count: count, coverWidth: cover)
            }
        }
        return best
    }

    // Over a game: its wide picture when it has one and three facts still fit under it, and as many facts as fit.
    func gameCard(facts: Int, hasArt: Bool) -> MenuGameCardSize? {
        let room = spareRoom - Self.extraTitle
        let picture = Self.artHeight + Self.artSpacing
        if hasArt && room >= picture + 3 * Self.factHeight {
            return MenuGameCardSize(art: true, facts: min(facts, Int((room - picture) / Self.factHeight)))
        }
        let shown = min(facts, Int(room / Self.factHeight))
        return shown >= 2 ? MenuGameCardSize(art: false, facts: shown) : nil
    }

    // The status capsule at the top right is as wide as its texts, about 800 of the home's units with a short account
    // name at the bar's size: it shows only where that clears the side menu, and SideMenu leaves out a wider one.
    func statusCapsuleFits(homeUnit: Double, barTrailing: Double) -> Bool {
        width - barTrailing - 800 * homeUnit >= sideWidth + 8
    }

    // Over a game the Keyboard capsule stands at the bar's right end, under the status capsule or in its place where
    // that one doesn't show, at most 340 of the home's units wide: none where that would reach the side menu. In
    // points, from the home's bar.
    func keyboardCapsuleFrame(homeUnit: Double, barTop: Double, barTrailing: Double, statusShown: Bool) -> CGRect? {
        let height = BarMeasures.height * homeUnit, capsule = 340 * homeUnit
        guard width - barTrailing - capsule >= sideWidth + 8 else { return nil }
        return CGRect(x: width - barTrailing - capsule, y: barTop + (statusShown ? height + 20 * homeUnit : 0),
                      width: capsule, height: height)
    }

    var quickHintsFit: Bool { (Self.quickHintsWidth + 24) * unit <= width - quickWidth }

    // How far past its drawing, on each side, a control `units` across takes touches to be a finger wide.
    func touchPadding(_ units: Double) -> Double { max((Self.touch - units * unit) / 2, 0) }

    // A selector's chevron takes touches out of its box as far as the row goes, and the rest into the box: the one at
    // the left has the row's title beside it, the one at the right only the selector's margin.
    func chevronReach(trailing: Bool) -> (leading: Double, trailing: Double) {
        let needed = 2 * touchPadding(Self.chevronWidth)
        let titleRoom = Self.quickRowWidth - Self.selectorTrailing - Self.selectorWidth
        let out = min(needed, (trailing ? Self.selectorTrailing : titleRoom) * unit)
        return trailing ? (needed - out, out) : (out, needed - out)
    }
}

struct MenuRecentGrid: Equatable {
    let columns: Int
    let count: Int
    // In units.
    let coverWidth: Double

    var coverHeight: Double { coverWidth * 1.5 }
    var rows: Int { (count + columns - 1) / columns }
    var height: Double {
        MenuMetrics.extraTitle + Double(rows) * coverHeight + Double(rows - 1) * MenuMetrics.coverSpacing
    }
}

struct MenuGameCardSize: Equatable {
    let art: Bool
    let facts: Int

    var height: Double {
        MenuMetrics.extraTitle + (art ? MenuMetrics.artHeight + MenuMetrics.artSpacing : 0)
            + Double(facts) * MenuMetrics.factHeight
    }
}

// The recent games' covers the side menu draws under its rows, in order.
struct MenuCovers: Equatable {
    var games: [UInt32] = []
    var columns = 1
}

// The controller's move in the side menu. Its focus counts the rows from the top, then the covers line by line; over a
// game there are only rows.
func menuMove(_ focus: Int, _ direction: Direction, rows: Int, covers: MenuCovers, inGame: Bool) -> Int {
    let count = inGame ? 0 : covers.games.count
    let focus = min(max(focus, 0), rows + count - 1)
    guard focus >= rows else {
        switch direction {
        case .up: return max(focus - 1, 0)
        case .down: return min(focus + 1, rows + count - 1)
        case .left, .right: return focus
        }
    }
    let columns = max(covers.columns, 1)
    let cover = focus - rows
    let column = cover % columns, line = cover / columns
    switch direction {
    case .up: return line == 0 ? rows - 1 : focus - columns
    // A shorter last line takes the focus on its last cover.
    case .down: return line < (count - 1) / columns ? rows + min(cover + columns, count - 1) : focus
    case .left: return column > 0 ? focus - 1 : focus
    case .right: return column < columns - 1 && cover + 1 < count ? focus + 1 : focus
    }
}

// The game whose cover the focus is on, if it is on one.
func menuCover(_ focus: Int, rows: Int, covers: MenuCovers, inGame: Bool) -> UInt32? {
    let index = focus - rows
    return !inGame && covers.games.indices.contains(index) ? covers.games[index] : nil
}

// The update mark takes its host's size, the scale of its cover, but never under 0.9 of its smallest size on the iPhone
// 16 Pro, the Library's.
func updateBadgeSide(_ side: Double) -> Double { max(side, 0.9 * 49 * 402 / 1376) }
