import Foundation

// The Library's measures, in the pixels of its 2991 by 1376 mockup, drawn for an iPhone 16 Pro. Its sizes follow the
// screen's height as every screen's do; a wider screen shows more covers, never larger ones.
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
    // Every screen is drawn at least this many pixels across, an iPhone SE's 16:9 at its height. A narrower window, an
    // iPad's in Stage Manager, takes its size from its width, down to nine tenths of the iPhone 16 Pro's.
    static let narrowest: CGFloat = 2440
    // What the mockup leaves right of its last cover. Wider, the rest goes between the covers.
    static let shelfMargin: CGFloat = 300
    // The controls beside the title need this much room to keep the mockup's single row: every iPhone with a housing
    // and every iPad has it, an iPhone SE or a narrow window doesn't.
    static let oneRowRoom: CGFloat = 1550

    let size: CGSize
    // Points to a pixel of the mockup.
    let scale: CGFloat
    // How far the column stands right of the Library's, in the Library's pixels: Settings' mockup draws it further in.
    let inset: CGFloat
    // How far everything left of the games' right margin moves right, to clear a Dynamic Island or notch larger than
    // the mockup's.
    let shift: CGFloat
    // How far everything moves down where the top of the screen is taken, as the home's bar does.
    let top: CGFloat
    // The room iOS keeps on the right, which the covers stay clear of.
    let trailingRoom: CGFloat

    init(size: CGSize, leading: CGFloat, trailing: CGFloat, top: CGFloat, inset: CGFloat = 0) {
        self.size = size
        self.inset = inset
        let unit = CGFloat(mockupUnit(height: Double(size.height), designHeight: 1376))
        let smallest = CGFloat(mockupUnit(height: 0, designHeight: 1376))
        // The top inset pushes the column down by all but 36.7 of its pixels (top, below).
        let column = min(size.height / Self.columnHeight, (size.height - top) / (Self.columnHeight - 36.7))
        scale = min(unit, max(size.width / Self.narrowest, smallest), max(column, 0.01))
        shift = max(0, leading - 8 - (85 + inset) * scale)
        // The home's bar gives 30 of its units of top margin to the top inset: 36.7 of the Library's pixels.
        self.top = max(top - 36.7 * scale, 0)
        trailingRoom = trailing
    }

    func callAsFunction(_ pixels: CGFloat) -> CGFloat { pixels * scale }

    func line(_ pixels: CGFloat) -> CGFloat { max(pixels * scale, 0.67) }

    // SF sets small text wider than the mockup draws it: letters close up by this share of the font's size.
    func closing(_ font: CGFloat, by share: CGFloat = 0.025) -> CGFloat { -font * share * scale }

    // Where the column's own content starts.
    var columnLeft: CGFloat { inset * scale + shift }

    var sidebarWidth: CGFloat { (Self.sidebar + inset) * scale + shift }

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
    var headerRows: Int { (size.width - shift) / scale - 1179 - 121 >= Self.oneRowRoom ? 1 : 2 }

    private var headerLeft: CGFloat { self(776) + shift }

    // The title's place; on two rows, the first row, with the status at its right end.
    var titleFrame: CGRect {
        let y = top + self(55)
        if headerRows == 1 { return CGRect(x: headerLeft, y: y, width: self(375), height: self(89)) }
        return CGRect(x: headerLeft, y: y, width: max(size.width - self(121) - headerLeft, 0), height: self(89))
    }

    // The search, the order and, on one row, the status, standing against the right end.
    var controlsFrame: CGRect {
        if headerRows == 1 {
            return CGRect(x: self(1179) + shift, y: top + self(55),
                          width: max(size.width - self(1179 + 121) - shift, 0), height: self(89))
        }
        return CGRect(x: headerLeft, y: top + self(55 + 89 + 40), width: max(size.width - self(121) - headerLeft, 0),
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
        if fit == 1 && columns > 1 && margin > self(Self.shelfMargin) {
            spacing += (margin - self(Self.shelfMargin)) / CGFloat(columns)
        }
        // A cover, the gap to its name and the name's line. Every cell has this height, which places the ring.
        let cellHeight = cover.height + self(19) * fit + max(self(39) * fit, 9) * 1.2
        return ShelfGrid(cover: cover, spacing: spacing, columns: columns, cellHeight: cellHeight,
                         rowPitch: max(self(Self.pitch.height) * fit, cellHeight + 6), leading: leading, top: firstRow)
    }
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

// Settings' measures, in the pixels of its 2000 by 920 mockup. Its column is the Library's, standing 99 of the
// Library's pixels further right. Downloads uses them too.
struct SettingsLayout {
    static let columnInset: CGFloat = 99
    // Beside its control a setting keeps room for its icon and this much of its title and note; without it, the
    // control goes under them.
    static let noteWidth: CGFloat = 320
    // The iPhones' cards are 1209 of Settings' pixels wide or more. Narrower, Downloads puts the speed limit under the
    // graph's legends, the running download's speeds under what it has done, and a download's pills under its name.
    static let narrowCard: CGFloat = 1150
    let column: LibraryLayout

    init(size: CGSize, leading: CGFloat, trailing: CGFloat, top: CGFloat) {
        column = LibraryLayout(size: size, leading: leading, trailing: trailing, top: top, inset: Self.columnInset)
    }

    var size: CGSize { column.size }
    var shift: CGFloat { column.shift }
    var top: CGFloat { column.top }
    // Points to a pixel of Settings' mockup.
    var scale: CGFloat { column.scale * 1376 / 920 }

    func callAsFunction(_ pixels: CGFloat) -> CGFloat { pixels * scale }

    func line(_ pixels: CGFloat) -> CGFloat { max(pixels * scale, 0.67) }

    // SF sets small text wider than the mockup draws it: letters close up by this share of the font's size.
    func closing(_ font: CGFloat, by share: CGFloat = 0.025) -> CGFloat { -font * share * scale }

    // The title's row, from the title to the status' right end.
    var headerFrame: CGRect {
        let x = self(588) + shift
        return CGRect(x: x, y: top + column(55), width: max(size.width - self(84) - x, 0), height: column(89))
    }

    // The list beside the column, cut where it scrolls under the title.
    var listFrame: CGRect {
        let x = column.sidebarWidth, y = top + self(112)
        return CGRect(x: x, y: y, width: max(size.width - x, 0), height: max(size.height - y, 0))
    }

    // How far the cards stand in from the list's edges, and their width.
    var listLeading: CGFloat { self(587) + shift - column.sidebarWidth }
    var listTrailing: CGFloat { self(136) }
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
