import Foundation

// The home's mockup is 1125 units high on the iPhone 16 Pro, the game page's and the questions' 920.
func homeUnit(width: Double, height: Double) -> Double { mockupUnit(width: width, height: height, designHeight: 1125) }
func pageUnit(width: Double, height: Double) -> Double { mockupUnit(width: width, height: height, designHeight: 920) }

// A status alone in the middle of a screen has nothing more to show on a larger one, so it grows past screenScale's
// 1.25: with the screen's size to the power 0.7, in the home's 1125-high units.
func statusUnit(width: Double, height: Double) -> Double {
    let scale = max(min(height / 402, width / narrowestScreen), 0.9)
    return 402 / 1125 * pow(scale, 0.7)
}

// Apple's smallest comfortable tap is 44 points across: a target drawn smaller reaches past its drawing on each side,
// at least `reach` points.
func hitPad(_ length: Double, reach: Double = 0) -> Double { max(reach, (44 - length) / 2) }

// The question screens follow their 2000 by 920 mockup: the heading at (315, 173), the game's cover at (316, 316),
// 288 by 432, and the answers from x 680, 1005 wide, all in a block 1370 units wide. The mockup's frame stands in the
// middle of the screen, and the block moves up if its answers would reach the controller's hints, which keep the
// bottom left corner. A screen the block doesn't fit even then draws it smaller.
struct QuestionFit: Equatable {
    // Points per mockup unit, and where the mockup's frame starts, in points.
    let unit: Double
    let x: Double
    let y: Double
    // The hints' pill, in points.
    let hintX: Double
    let hintY: Double
}

enum QuestionMeasures {
    static let left = 315.0, right = 1685.0, top = 173.0
    // The cover's foot: the answers' block ends there, or lower when they are more.
    static let coverBottom = 748.0
    // From the hints' pill to the mockup's foot, the pill's height, and what the block keeps from it and the top.
    static let hintRise = 88.0, hintHeight = 60.0, gap = 16.0
}

func questionFit(width: Double, height: Double, leading: Double, trailing: Double, top: Double,
                 contentBottom: Double = QuestionMeasures.coverBottom) -> QuestionFit {
    typealias M = QuestionMeasures
    let base = pageUnit(width: width, height: height)
    let margin = 16.0
    // The block's height with the room it keeps above the hints and under the screen's top.
    let tall = contentBottom - M.top + M.hintRise + M.gap
    let wideFit = (width - leading - trailing - 2 * margin) / (M.right - M.left)
    let tallFit = (height - top - margin) / tall
    let unit = min(base, wideFit, tallFit)
    let w = width / unit, h = height / unit
    let leadingUnits = (leading + margin) / unit, trailingUnits = (trailing + margin) / unit
    // The iPhone 16 Pro's screen is 2000.2 of these units wide, and the mockup's frame starts at its left edge.
    var dx = (w - 874 / pageUnit(width: 874, height: 402)) / 2
    dx = max(dx, leadingUnits - M.left)
    dx = min(dx, w - trailingUnits - M.right)
    let hintTop = h - M.hintRise
    var dy = (h - 920) / 2
    dy = min(dy, hintTop - M.gap - contentBottom)
    dy = max(dy, (top + margin) / unit - M.top)
    return QuestionFit(unit: unit, x: dx * unit, y: dy * unit, hintX: max(28 * unit, leading), hintY: hintTop * unit)
}

// On a game's page the tools, 85 units each and 25 apart, end at the content's right edge beside Play's facts, which
// start 400 units right of its left edge and take up to 760 units with their dividers. Where the facts would run into
// them, the tools rise to the badge's line, whose right part is free.
func pageToolsRaised(left: Double, right: Double, tools: Int) -> Bool {
    let toolsWidth = Double(tools) * 85 + Double(max(tools - 1, 0)) * 25
    return left + 400 + 760 + 40 > right - toolsWidth
}

// The game page's picture is as high as Steam's 3.1 to 1 art across the iPhone 16 Pro, times the screen's scale, so
// the title, Play and the tabs stand where its shade is the mockup's on every screen; elsewhere the art fills it and
// loses a little at its edges.
func pageHeroHeight(width: Double, height: Double) -> Double { 874 / 3.1 * screenScale(width: width, height: height) }

// Game Info's screenshots stand two to a row beside the text, one when two would leave the text under 600 units.
func infoShotColumns(width: Double) -> Int { width - 2 * 422 - 30 - 48 >= 600 ? 2 : 1 }

// Game Info shows three rows of screenshots at most, about as tall as the text beside them; Media has them all.
func infoShotCount(_ shots: Int, columns: Int) -> Int { min(shots, max(columns, 1) * 3) }

// Media's screenshots: four to a row on the iPhone 16 Pro, 413 units wide; a wider page gets more of them rather than
// larger ones, at most 430 units each, never fewer than three.
func mediaColumns(width: Double) -> Int { max(3, Int(((width + 30) / 460).rounded(.up))) }

// The launch screen's words and logo keep their iPhone 16 Pro size times the screen's scale, at the same share of the
// screen's height, in the middle of its width.
struct CurtainFrames: Equatable {
    let unit: Double
    let logo: (x: Double, y: Double, width: Double, height: Double)
    let name: (x: Double, y: Double, width: Double, height: Double)

    static func == (a: CurtainFrames, b: CurtainFrames) -> Bool {
        a.unit == b.unit && a.logo == b.logo && a.name == b.name
    }
}

func curtainFrames(width: Double, height: Double) -> CurtainFrames {
    let scale = screenScale(width: width, height: height)
    func centred(_ w: Double, _ h: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        let fw = min(w * scale, width), fh = h * scale
        return (width / 2 - fw / 2, height * 0.4 - fh / 2, fw, fh)
    }
    // The iPhone 16 Pro's, 874 by 402 points: 42 and 60 hundredths of its width, 26 of its height.
    return CurtainFrames(unit: homeUnit(width: width, height: height), logo: centred(0.42 * 874, 0.26 * 402),
                         name: centred(0.6 * 874, 0.26 * 402))
}

// The top bar's pieces stand on every screen as tall as the game page's and the sign-in page's back capsule, 69 of their
// 920 units, and write at its sizes: the home's and the Library's mockups drew theirs smaller, and the user found them
// too small beside the sign-in page's (build 230). In the home's units.
enum BarMeasures {
    // A piece's height, and the back capsule's words.
    static let height = 69 * 1125 / 920.0
    static let words = 34 * 1125 / 920.0
    // The status capsule's figures on a game's page.
    static let figures = 37.9
    // The home's mockup drew its bar 73.5 units high and its words 31: its places and gaps grow by the first share, its
    // words and their symbols by the second.
    static let grow = height / 73.5
    static let wordGrow = words / 31
}

// What the home's bar shows: Search's and Library's words, MetalDeck's, a running download's chip with or without the
// download's name, and the account's name in the status capsule.
enum HomeBarChip: Equatable {
    case named, bare, none
}

struct HomeBarShape: Equatable {
    let labels: Bool
    let word: Bool
    let chip: HomeBarChip
    let name: Bool
}

// The home's bar from its fullest to its barest: a narrow screen or window gives up the download's name first, then
// the words, the download's chip, and last the account's name, keeping its picture.
let homeBarShapes = [
    HomeBarShape(labels: true, word: true, chip: .named, name: true),
    HomeBarShape(labels: true, word: true, chip: .bare, name: true),
    HomeBarShape(labels: false, word: true, chip: .bare, name: true),
    HomeBarShape(labels: false, word: false, chip: .bare, name: true),
    HomeBarShape(labels: false, word: false, chip: .none, name: true),
    HomeBarShape(labels: false, word: false, chip: .none, name: false),
]
