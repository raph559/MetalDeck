import Foundation

// The Library's measures, in the pixels of its 2991 by 1376 mockup, drawn for an iPhone 16 Pro. Its sizes follow the
// screen as every screen's do (screenScale); a wider screen shows more covers, never larger ones.
struct LibraryLayout {
    static let cover = CGSize(width: 332, height: 482)
    static let coverCorner: CGFloat = 20
    // From a cover to the next one's, across and down.
    static let pitch = CGSize(width: 396, height: 604)
    static let sidebar: CGFloat = 694
    static let hintBar: CGFloat = 122
    // The column's places: the first one's top, from one to the next, and their height.
    static let placeTop: CGFloat = 390
    static let placeStep: CGFloat = 128
    static let placeHeight: CGFloat = 120
    // The Library's six places end 1150 pixels down and its foot takes the last 188. A window too short for them even
    // at the smallest size shrinks everything until they fit.
    static let columnHeight: CGFloat = 1358
    // What the mockup leaves right of its last cover past the home's margin on that side. Wider, the rest goes between
    // the covers.
    static let shelfMargin: CGFloat = 160
    // Where the home's bar ends on the iPhone 16 Pro, in points from the right edge. The headers end as far past it as
    // their mockups draw them.
    static let barOn16Pro = CGFloat(barMargins(leading: 62, trailing: 62,
                                               unit: homeUnit(width: 874, height: 402)).trailing)
    // The controls beside the title need this much room to keep the mockup's single row: every iPhone with a housing
    // and every iPad has it, an iPhone SE or a narrow window doesn't.
    static let oneRowRoom: CGFloat = 1550

    let size: CGSize
    // Points to a pixel of the mockup.
    let scale: CGFloat
    // Where the column's places start from the left edge (columnMargin).
    let placesLeft: CGFloat
    // How far everything moves down where the top of the screen is taken, as the home's bar does.
    let top: CGFloat
    // The room iOS keeps on the right, which the covers stay clear of; the home's margin there; and where the home's
    // bar ends from the right edge.
    let trailingRoom: CGFloat
    let homeTrailing: CGFloat
    let barTrailing: CGFloat

    init(size: CGSize, leading: CGFloat, trailing: CGFloat, top: CGFloat) {
        self.size = size
        let unit = CGFloat(mockupUnit(width: Double(size.width), height: Double(size.height), designHeight: 1376))
        // The top inset pushes the column down by all but 36.7 of its pixels (top, below).
        let column = min(size.height / Self.columnHeight, (size.height - top) / (Self.columnHeight - 36.7))
        scale = min(unit, max(column, 0.01))
        let home = homeUnit(width: Double(size.width), height: Double(size.height))
        placesLeft = CGFloat(columnMargin(room: Double(leading), homeUnit: home))
        // The home's bar gives 30 of its units of top margin to the top inset: 36.7 of the Library's pixels.
        self.top = max(top - 36.7 * scale, 0)
        trailingRoom = trailing
        homeTrailing = CGFloat(sideMargin(room: Double(trailing), unit: home))
        barTrailing = CGFloat(barMargins(leading: Double(leading), trailing: Double(trailing), unit: home).trailing)
    }

    func callAsFunction(_ pixels: CGFloat) -> CGFloat { pixels * scale }

    func line(_ pixels: CGFloat) -> CGFloat { max(pixels * scale, 0.67) }

    // SF sets small text wider than the mockup draws it: letters close up by this share of the font's size.
    func closing(_ font: CGFloat, by share: CGFloat = 0.025) -> CGFloat { -font * share * scale }

    // Where the column's content stands from, the mockup's places being 85 pixels in, and where the column ends.
    var columnLeft: CGFloat { placesLeft - self(85) }

    var sidebarWidth: CGFloat { columnLeft + self(Self.sidebar) }

    // A header's right end, in points from the right edge: as far past the home's bar end as its mockup draws it on
    // the iPhone 16 Pro, where it stands `mockup` points from the edge.
    func pastBar(_ mockup: CGFloat) -> CGFloat { barTrailing + (mockup - Self.barOn16Pro) * scale * 1376 / 402 }

    // The Library's header ends 121 pixels from the right edge on the iPhone 16 Pro.
    var headerRight: CGFloat { pastBar(121 * 402 / 1376) }

    // The way back, at the top of the column.
    var backFrame: CGRect {
        CGRect(x: columnLeft + self(120), y: top + self(55), width: self(236), height: self(89))
    }

    func placeFrame(_ row: Int) -> CGRect {
        CGRect(x: columnLeft + self(85), y: top + self(Self.placeTop + CGFloat(row) * Self.placeStep),
               width: self(560), height: self(Self.placeHeight))
    }

    // A place's touches, as MinimumHit gives them: 44 points high, but never past halfway to the next place.
    func placeTarget(_ row: Int) -> CGRect {
        let frame = placeFrame(row)
        let reach = min(CGFloat(hitPad(Double(frame.height))), self(Self.placeStep - Self.placeHeight) / 2)
        return frame.insetBy(dx: 0, dy: -reach)
    }

    // The header: the title, then the search, the order and the status on its right. Without the room for them, the
    // title shares its row with the status and the search and the order take a row of their own under them.
    var headerRows: Int {
        (size.width - headerRight - sidebarWidth) / scale - (1179 - Self.sidebar) >= Self.oneRowRoom ? 1 : 2
    }

    // The header stands as far right of the column as the mockup draws it.
    private var headerLeft: CGFloat { sidebarWidth + self(776 - Self.sidebar) }

    // The title's place; on two rows, the first row, with the status at its right end.
    var titleFrame: CGRect {
        let y = top + self(55)
        if headerRows == 1 { return CGRect(x: headerLeft, y: y, width: self(375), height: self(89)) }
        return CGRect(x: headerLeft, y: y, width: max(size.width - headerRight - headerLeft, 0), height: self(89))
    }

    // The search, the order and, on one row, the status, standing against the right end.
    var controlsFrame: CGRect {
        if headerRows == 1 {
            let x = sidebarWidth + self(1179 - Self.sidebar)
            return CGRect(x: x, y: top + self(55), width: max(size.width - headerRight - x, 0), height: self(89))
        }
        return CGRect(x: headerLeft, y: top + self(55 + 89 + 40), width: max(size.width - headerRight - headerLeft, 0),
                      height: self(89))
    }

    // Where the games are cut as they scroll under the header, and the first row's top below that.
    var shelfTop: CGFloat { top + self(150) + (headerRows == 1 ? 0 : self(89 + 40)) }
    var firstRow: CGFloat { self(222 - 150) }

    var shelfFrame: CGRect {
        CGRect(x: sidebarWidth, y: shelfTop, width: max(size.width - sidebarWidth, 0),
               height: max(size.height - shelfTop, 0))
    }

    var hintFrame: CGRect {
        CGRect(x: sidebarWidth, y: size.height - self(Self.hintBar), width: max(size.width - sidebarWidth, 0),
               height: self(Self.hintBar))
    }

    // The grid in a shelf this wide, its covers `fit` of their size while a keyboard takes room.
    func shelfGrid(width: CGFloat, fit: CGFloat) -> ShelfGrid {
        let cover = CGSize(width: self(Self.cover.width) * fit, height: self(Self.cover.height) * fit)
        let pitch = self(Self.pitch.width) * fit
        let leading = self(776 - Self.sidebar)
        let room = max(self(68), trailingRoom)
        let columns = max(1, Int((width - leading - room + pitch - cover.width) / pitch))
        var spacing = pitch - cover.width
        let margin = width - leading - (CGFloat(columns) * pitch - spacing)
        // A keyboard's smaller covers keep the mockup's gaps.
        let widest = homeTrailing + self(Self.shelfMargin)
        if fit == 1 && columns > 1 && margin > widest {
            spacing += (margin - widest) / CGFloat(columns)
        }
        // A cover, the gap to its name and the name's line. Every cell has this height, which places the ring.
        let cellHeight = cover.height + self(19) * fit + max(self(39) * fit, 9) * 1.2
        return ShelfGrid(cover: cover, spacing: spacing, columns: columns, cellHeight: cellHeight,
                         rowPitch: max(self(Self.pitch.height) * fit, cellHeight + 6), leading: leading, top: firstRow)
    }
}

// Where a column's places start from the left edge: beside a housing, 8 points inside the room iOS keeps for it, where
// the mockups have them on the iPhone 16 Pro; elsewhere the home's margin, the corners' clearance and the design's gap.
// The room a mockup drew for an island never adds to it.
func columnMargin(room: Double, homeUnit: Double) -> Double {
    hasHousing(leading: room, trailing: 0) ? room - 8 : sideMargin(room: room, unit: homeUnit)
}

// The covers' grid in the shelf: their size, the gap between two across, and where the first one stands.
struct ShelfGrid: Equatable {
    let cover: CGSize
    let spacing: CGFloat
    let columns: Int
    let cellHeight: CGFloat
    let rowPitch: CGFloat
    let leading: CGFloat
    let top: CGFloat

    var pitch: CGFloat { cover.width + spacing }
    var width: CGFloat { CGFloat(columns) * pitch - spacing }
}

// Settings' measures, in the pixels of its 2000 by 920 mockup. Downloads uses them too. Its column is the Library's:
// the mockup draws it 99 of the Library's pixels wider, the room it kept for the island it was drawn beside, and what
// stands right of it keeps its distance from it.
struct SettingsLayout {
    static let columnInset: CGFloat = 99
    // Beside its control a setting keeps room for its icon and this much of its title and note; without it, the
    // control goes under them.
    static let noteWidth: CGFloat = 320
    // The iPhones' cards are 1275 of Settings' pixels wide or more. Narrower, Downloads puts the speed limit under the
    // graph's legends, the running download's speeds under what it has done, and a download's pills under its name.
    static let narrowCard: CGFloat = 1250
    let column: LibraryLayout

    init(size: CGSize, leading: CGFloat, trailing: CGFloat, top: CGFloat) {
        column = LibraryLayout(size: size, leading: leading, trailing: trailing, top: top)
    }

    var size: CGSize { column.size }
    var top: CGFloat { column.top }
    // Points to a pixel of Settings' mockup.
    var scale: CGFloat { column.scale * 1376 / 920 }

    func callAsFunction(_ pixels: CGFloat) -> CGFloat { pixels * scale }

    func line(_ pixels: CGFloat) -> CGFloat { max(pixels * scale, 0.67) }

    // SF sets small text wider than the mockup draws it: letters close up by this share of the font's size.
    func closing(_ font: CGFloat, by share: CGFloat = 0.025) -> CGFloat { -font * share * scale }

    // How far right of the column the mockup draws what stands at `x` of its pixels.
    private func pastColumn(_ x: CGFloat) -> CGFloat { self(x) - column(LibraryLayout.sidebar + Self.columnInset) }

    // The title's row, from the title to the status' right end, 84 pixels from the right edge on the iPhone 16 Pro.
    var headerFrame: CGRect {
        let x = column.sidebarWidth + pastColumn(588)
        let right = column.pastBar(84 * 402 / 920)
        return CGRect(x: x, y: top + column(55), width: max(size.width - right - x, 0), height: column(89))
    }

    // The list beside the column, cut where it scrolls under the title.
    var listFrame: CGRect {
        let x = column.sidebarWidth, y = top + self(112)
        return CGRect(x: x, y: y, width: max(size.width - x, 0), height: max(size.height - y, 0))
    }

    // How far the cards stand in from the list's edges, and their width; beside an island they keep 8 points inside
    // its room at least, as the column does.
    var listLeading: CGFloat { pastColumn(587) }
    var listTrailing: CGFloat { max(self(136), column.trailingRoom - 8) }
    var cardWidth: CGFloat { max(listFrame.width - listLeading - listTrailing, 0) }

    var narrow: Bool { cardWidth / scale < Self.narrowCard }

    // Whether a setting's control goes under its text.
    func controlUnder(_ kind: SettingsRowKind) -> Bool {
        37 + 42 + 29 + Self.noteWidth + 24 + widestControl(kind) + 32 > cardWidth / scale
    }
}

// The widest a setting's control gets, in Settings' pixels: the speed limit's while its value is typed, a stepper with
// a long value, a pill with a line of text.
func widestControl(_ kind: SettingsRowKind) -> CGFloat {
    switch kind {
    case .pair: return 520
    case .choice: return 360
    case .action: return 400
    case .toggle: return 100
    case .info: return 300
    }
}
