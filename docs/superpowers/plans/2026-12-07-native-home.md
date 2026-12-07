# Native home Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace MetalDeck's list home with a native, art-first library home, a game page and Play, over a Steam client that runs signed in without its web helper, and starts games through Pinguin's launcher.

**Architecture:** A Foundation-only library reader parses Steam's files (binary and text VDF) into games. A Swift `RootController` keeps the session screen (`MetalSessionController`'s view) in the window at all times, with the SwiftUI home above it; showing a game means fading the home away, and the PS overlay is the home drawn see-through over the game. A Swift `SteamService` drives the engine: JIT check, background Steam start, sign-in state, launch, close, install, quit.

**Tech Stack:** Swift 5 mode (swiftc 6.4) and SwiftUI for iOS 16.0 with `-warnings-as-errors`; Objective-C for the session screen; Pinguin's `PinguinEngine` and `Gamepad.h` APIs at Pinguin main 58eab49 or later; native Linux swiftc in WSL for the reader's tests.

**Spec:** `docs/superpowers/specs/2026-12-07-native-home-design.md` (layout: `docs/superpowers/specs/2026-12-07-native-home-mockup.html`).

## Global Constraints

- AGENTS.md applies: no engine changes here; `external/pinguin` moves only by `git submodule update --remote external/pinguin`, committed with the build; zero compiler and linker warnings except the filtered `ld64.lld` iOS notice; `main`, the app delegate and the scene delegate stay Objective-C; files use LF.
- New app sources go flat in `App/` (`tools/package.py` globs `App/*.swift` and `App/*.m`, not subfolders).
- iOS 16.0 APIs only: no `@Observable`, no two-argument `onChange`, no `sensoryFeedback`, no `scrollPosition`, no `.snappy`. Haptics through `UIImpactFeedbackGenerator`.
- Colours: background `#101216`, accent `#1f6fd1`. No Valve names, logos, icons, sounds or colours as MetalDeck's own; game art from Steam's cache is fine.
- Type: the system font, display weights for titles, at most three sizes per screen, monospaced digits for numbers, sentence-case labels (no all-caps). Where the mockup's styling (uppercase labels, white outline, 16:9 Installed tiles) disagrees with the spec's Screens principles, the principles win; the mockup binds structure and order only.
- Landscape only, status bar hidden, home indicator auto-hidden.
- Commit messages carry no `Co-Authored-By` or other bot trailers.
- Test harnesses and Steam fixtures stay local and untracked: the fixtures are the user's account data, and test-only scripts never go in the repo. The reader's harness lives in `build/hometests/` (ignored by `build/`).
- Never start MetalDeck or a session on the phone from the PC. Each build is installed right away with the untracked `tools/device.py --host 10.1.8.44` (no `--test`), then reported as "installed, not started".
- Steam's root on the phone is `<supportDirectory>/NativeRoot/home/deck/.local/share/Steam`; a guest path `P` is the host path `<supportDirectory>/NativeRoot` + `P`.

## Review Focus

1. **Steam missing, or not signed in for good.** A phone without Steam must show the Install Steam panel. A client whose token expired must reach "Sign in to Steam" 45 s after `steamClientRunning` first turns YES, not 45 s after the start, because a client recovering from an unclean stop re-extracts for about 25 s first.
2. **A launch that fails.** `launchSteamGame` returning NO, or `exit` with −1 or a status within 5 s, must land back on the game page with a one-line message. It must never leave a spinner or a black screen.
3. **The client dying under the home.** If `steamClientRunning` turns NO while the state is connecting or signed in, and no stop was asked, the chip shows "Steam stopped" with a restart action. Play stays disabled.
4. **Library edge cases.**
   - A game whose appmanifest exists but is still downloading.
   - A game in a second library folder: launch with the full guest path.
   - A name with non-ASCII characters, e.g. "The Lord of the Rings Online™".
   - An owned game with no art: a generated tile.
   - The free-for-all package 0: only games played.
5. **Memory.** The image cache empties when a game starts. Covers are downsampled to their on-screen pixel size, never decoded at full size.

The first, second and third items get their checks in Task 4's phone notes. The fourth gets tests in Tasks 1–2, the fifth a code requirement in Task 5.

---

## Slice A: build 75. Reader, home, background Steam, Play by touch

### Task 1: VDF parsers

**Files:**
- Create: `App/VDF.swift` (Foundation only)
- Test: `build/hometests/VDFTests.swift`, run by `build/hometests/run.sh` (both local)

**Interfaces:**
- Produces:
  - `indirect enum VDF: Equatable { case object([String: VDF]); case string(String); case int(Int64); case float(Double) }`. Object keys are stored lowercased.
  - `subscript(key: String) -> VDF?`: case-insensitive.
  - `func at(_ path: String...) -> VDF?`
  - `var string: String?` (a `.int` gives its decimal), `var int: Int64?` (a numeric `.string` parses), `var object: [String: VDF]?`
  - `static func text(_ data: Data) throws -> VDF`: the whole file is one object.
  - `static func binary(_ data: Data, at offset: inout Int, keys: [String]?) throws -> VDF`: reads key/values until the `0x08` end byte. With `keys`, each key is a UInt32 index into the table; without, it is a NUL-terminated string.
  - `enum VDFError: Error { case truncated(at: Int), unknownType(UInt8, at: Int), syntax(at: Int) }`

- [ ] **Step 1: Write the failing tests** (`build/hometests/VDFTests.swift`; `run.sh` compiles `App/VDF.swift`, `App/SteamLibrary.swift`, `App/HomeLogic.swift` and every `build/hometests/*.swift` with `swiftc -warnings-as-errors -o build/hometests/tests`, then runs it with `STEAMDATA=<scratchpad>/steamdata2`; a failed expectation prints the file and line and exits 1):
  - `textNested`: `"A" { "B" "1" "c" { "D" "x" } }` gives `at("a","b")?.int == 1` and `at("A","C","d")?.string == "x"`.
  - `textEscapes`: `"k" "say \"hi\"\\n"` gives `"say \"hi\"\n"`. Unquoted tokens (`key value`), `//` comments and `[$WIN32]` conditions are skipped.
  - `textTruncated`: `"a" { "b"` throws `VDFError`.
  - `binaryInlineKeys`: bytes `00 'r' 00 | 01 'n' 00 'x' 00 | 02 'i' 00 05 00 00 00 | 07 'q' 00 <8 bytes = 2^40> | 08 | 08` give `at("r","n")?.string == "x"`, `at("r","i")?.int == 5` and `at("r","q")?.int == 1<<40`, with the offset left after the last `08`.
  - `binaryTableKeys`: the same object with keys as UInt32 indexes into `["r","n"]`.
  - `binaryUnknownType`: type byte `0x0B` throws `.unknownType(0x0B, at:)`.
- [ ] **Step 2: Run `build/hometests/run.sh`** in WSL. Expected: the compile fails (`VDF` not defined).
- [ ] **Step 3: Implement `App/VDF.swift`.**
  - Binary types: 0 object, 1 string, 2 int32, 3 float32, 4 pointer (int32), 6 colour (int32), 7 uint64, 10 int64, 8 end. Type 5 (wide string) throws `unknownType`.
  - Strings decode as UTF-8, falling back to Windows-1252 when not valid.
  - Text: Valve KeyValues, quoted or unquoted tokens, escapes `\" \\ \n \t`.
- [ ] **Step 4: Run `build/hometests/run.sh`.** Expected: `VDF: 6 passed`.
- [ ] **Step 5: Commit** `App/VDF.swift`: "Home: read Steam's text and binary KeyValues"

### Task 2: Steam library reader

**Files:**
- Create: `App/SteamLibrary.swift` (Foundation only)
- Test: `build/hometests/LibraryTests.swift` (local; builds a fake Steam root in a temp folder from `$STEAMDATA` files)

**Interfaces:**
- Consumes: `VDF` (Task 1).
- Produces:
  - `struct LaunchEntry: Equatable { let executable: String; let arguments: [String]; let workingDir: String? }`. Backslashes in paths become `/`.
  - `struct GameArt: Equatable { var cover, hero, heroBlur, logo: URL? }`: host file URLs that exist.
  - `enum InstallState: Equatable { case notInstalled; case downloading(done: Int64, total: Int64); case installed(guestDir: String, sizeOnDisk: Int64) }`.
  - `struct Game: Identifiable, Equatable`, with:
    - `let id: UInt32`, `let name: String`;
    - `var art: GameArt`, `var lastPlayed: Date?`, `var playtimeMinutes: Int`, `var install: InstallState`;
    - `let launch: LaunchEntry?` (nil: Windows-only);
    - `var canRunHere: Bool { launch != nil }`.
  - `struct Library: Equatable`, with:
    - `var games: [UInt32: Game]`;
    - `var recent: [Game]`: up to 10 with a lastPlayed, latest first;
    - `var installed: [Game]`: installed, latest played first, then by name;
    - `var all: [Game]`: by name, case-insensitive, ignoring a leading "The ".
  - `enum SteamLibrary { static func load(steamRoot: URL, guestRoot: URL) throws -> Library }`
  - `func splitArguments(_ line: String) -> [String]`

- [ ] **Step 1: Write the failing tests.** The fake root has:
  - `appcache/appinfo.vdf`, `appcache/packageinfo.vdf`, `config/loginusers.vdf` and `userdata/456927596/config/localconfig.vdf` from `$STEAMDATA`;
  - a written `config/libraryfolders.vdf` with folder "0" at `/home/deck/.local/share/Steam` and folder "1" at `/mnt/sd`;
  - `steamapps/appmanifest_3606890.acf` with `StateFlags` 4, `installdir` "Upload Labs" and `SizeOnDisk` 612000000;
  - `<guestRoot>/mnt/sd/steamapps/appmanifest_284160.acf` with `StateFlags` 4 and `installdir` "BeamNG.drive";
  - `steamapps/appmanifest_252950.acf` with `StateFlags` 1026, `BytesToDownload` 1000 and `BytesDownloaded` 250;
  - empty files at `appcache/librarycache/3606890/847029681ebb59e73a67f697840dbe6bbf575917/library_capsule.jpg`, `.../f654270cece8c5845fcc312271ac072cbf225de5/library_hero_blur.jpg` and `appcache/librarycache/40960/library_600x900.jpg`.

  The tests:
  - `ownedCount`: `all.count == 176`.
  - `linuxCount`: `all.filter(\.canRunHere).count == 43`.
  - `packageZeroOnlyPlayed`: Spacewar (480) is in `games`.
  - `uploadLabs`: game 3606890 has
    - `launch == LaunchEntry(executable: "Upload Labs.x86_64", arguments: [], workingDir: nil)`;
    - `install == .installed(guestDir: "/home/deck/.local/share/Steam/steamapps/common/Upload Labs", sizeOnDisk: 612000000)`;
    - `playtimeMinutes == 453`;
    - `art.cover` ending in `847029681ebb59e73a67f697840dbe6bbf575917/library_capsule.jpg`;
    - `art.heroBlur` set and `art.hero == nil`.
  - `secondLibrary`: 284160 has `install == .installed(guestDir: "/mnt/sd/steamapps/common/BeamNG.drive", sizeOnDisk: 0)`.
  - `downloading`: 252950 has `install == .downloading(done: 250, total: 1000)`.
  - `flatCover`: 40960's `art.cover` ends in `40960/library_600x900.jpg`.
  - `unicodeName`: 212500's name is `"The Lord of the Rings Online™"`.
  - `recentOrder`: `recent.first?.id == 3606890`.
  - `arguments`:
    - `splitArguments("--rendering-driver opengl3") == ["--rendering-driver", "opengl3"]`;
    - `splitArguments("-a \"two words\" b") == ["-a", "two words", "b"]`;
    - `splitArguments("  ") == []`.
- [ ] **Step 2: Run `build/hometests/run.sh`.** Expected: the compile fails (`SteamLibrary` not defined).
- [ ] **Step 3: Implement `App/SteamLibrary.swift`.** The rules, from the spec:
  - **appinfo:**
    - magic `0x07564429` (v29): an Int64 string-table offset follows the universe, and the table is a UInt32 count, then NUL-terminated keys;
    - magic `0x07564428` (v28): inline keys;
    - each record is appid UInt32 (0 ends the file), size UInt32, then 60 bytes skipped (4+4+8+20+4+20), then the KeyValues;
    - the next record starts at `size` bytes after the size field.
  - **packageinfo:**
    - magic `0x06565528`: 8 more header bytes per record;
    - each record is package id UInt32 (`0xFFFFFFFF` ends the file), skip 20+4 (+8 for v28), then KeyValues `{ "<id>": { appids: {...} } }`.
  - **Owned:** `common/type` is "game" (case-insensitive), and the game is in a package other than 0, or in package 0 with a LastPlayed > 0.
  - **Launch entry:** the `config/launch` keys sorted numerically. Take the first entry whose `type` is empty or "default" and whose `config/oslist` (comma-separated) contains "linux", or whose oslist is empty and whose executable doesn't end in `.exe` or `.bat`.
  - **Art:** from `common/library_assets_full/{library_capsule,library_hero,library_hero_blur,library_logo}`.
    - Prefer `image2x` over `image`, and "english" over any other language.
    - Use a file only if it exists under `appcache/librarycache/<appid>/`.
    - The cover falls back to `library_600x900_2x.jpg`, then `library_600x900.jpg`; the hero to `library_hero.jpg`; the logo to `logo.png`.
  - **User:** `config/loginusers.vdf`'s user with MostRecent "1", else the one with the highest Timestamp. The account id is SteamID64 & 0xFFFFFFFF. Read `apps/<appid>/{LastPlayed,Playtime}` under `UserLocalConfigStore/Software/Valve/Steam` in that user's `localconfig.vdf`.
  - **Install:** for each `libraryfolders/<n>/path`, read `<guestRoot><path>/steamapps/appmanifest_<appid>.acf`.
    - `StateFlags & 4` → installed, at `<path>/steamapps/common/<installdir>`;
    - else `BytesToDownload > 0` → downloading;
    - else not installed.
  - **Parsing:** the reader opens files with `Data(contentsOf:options: .alwaysMapped)`.
- [ ] **Step 4: Run `build/hometests/run.sh`.** Expected: `Library: 12 passed`, and the VDF tests still pass.
- [ ] **Step 5: Commit** `App/SteamLibrary.swift`: "Home: the owned library, art, playtime and launch entries from Steam's files"

### Task 3: Home logic (formatting, focus, stick repeat)

**Files:**
- Create: `App/HomeLogic.swift` (Foundation only)
- Test: `build/hometests/HomeLogicTests.swift` (local)

**Interfaces:**
- Produces:
  - `func formatPlaytime(minutes: Int) -> String`
  - `func formatLastPlayed(_ date: Date?, now: Date, calendar: Calendar) -> String`
  - `func formatSize(bytes: Int64) -> String`
  - `enum Direction { case up, down, left, right }`
  - `struct FocusGrid`, with:
    - `init(rowCounts: [Int])`, `var row: Int`, `var column: Int { columns[row] }`;
    - `mutating func setRowCounts(_ counts: [Int])`;
    - `mutating func move(_ d: Direction) -> Bool`;
    - `mutating func focus(row: Int, column: Int)`.
  - `struct RepeatGate`, with:
    - `init(initialDelay: TimeInterval = 0.4, interval: TimeInterval = 0.12)`;
    - `mutating func update(_ held: Direction?, at time: TimeInterval) -> Direction?`.
  - `func stickDirection(x: Float, y: Float, threshold: Float = 0.5) -> Direction?`

- [ ] **Step 1: Write the failing tests:**
  - **Playtime:**
    - `formatPlaytime(minutes: 453) == "7 h 33 min"`;
    - `formatPlaytime(minutes: 45) == "45 min"`;
    - `formatPlaytime(minutes: 120) == "2 h"`;
    - `formatPlaytime(minutes: 0) == "Never played"`.
  - **Last played** (UTC Gregorian calendar, now = 2026-12-07 21:00):
    - same day → "Today";
    - 2026-12-06 → "Yesterday";
    - 2026-12-03 → "Thursday";
    - 2026-10-02 → "2 Oct";
    - 2025-10-02 → "2 Oct 2025";
    - nil → "Never".
  - **Size:**
    - `formatSize(bytes: 612_000_000) == "612 MB"`;
    - `formatSize(bytes: 34_200_000_000) == "34.2 GB"`;
    - `formatSize(bytes: 150_000_000_000) == "150 GB"`.
  - **Focus grid:** `FocusGrid(rowCounts: [5, 0, 3])`:
    - `.right` ×10 leaves column 4;
    - `.down` goes to row 2, column 2 (the empty row is skipped, the column clamped);
    - `.up` comes back to row 0, column 4 (each row remembers its column);
    - `.up` at row 0 returns false;
    - `setRowCounts([2, 0, 3])` clamps row 0's column to 1.
  - **Repeat gate:** `RepeatGate()`:
    - `update(.right, at: 0) == .right`;
    - `update(.right, at: 0.3) == nil`;
    - `update(.right, at: 0.41) == .right`;
    - `update(.right, at: 0.5) == nil`;
    - `update(.right, at: 0.54) == .right`;
    - `update(nil, at: 0.6) == nil`;
    - `update(.left, at: 0.61) == .left`.
  - **Stick:**
    - `stickDirection(x: 0.8, y: 0.3) == .right`;
    - `stickDirection(x: 0.2, y: -0.9) == .down`;
    - `stickDirection(x: 0.3, y: 0.3) == nil`.
- [ ] **Step 2: Run `build/hometests/run.sh`.** Expected: the compile fails.
- [ ] **Step 3: Implement `App/HomeLogic.swift`.**
  - Dates use an `en_GB` `DateFormatter` with templates `EEEE`, `d MMM` and `d MMM yyyy`.
  - Sizes are decimal: MB below 1 GB, one decimal below 100 GB, none above.
- [ ] **Step 4: Run `build/hometests/run.sh`.** Expected: all three suites pass.
- [ ] **Step 5: Commit** `App/HomeLogic.swift`: "Home: playtime, dates and sizes, and controller focus across rows"

### Task 4: Root container, session screen in place, background Steam service

**Files:**
- Create: `App/RootController.swift`, `App/SteamService.swift`
- Modify:
  - `App/MetalSessionController.h`, `App/MetalSessionController.m`;
  - `App/Home.swift` (`MDHome.makeController` returns the root; HomeModel's test sessions go through the service);
  - `App/Info.plist` (landscape only).

**Interfaces:**
- Consumes: `Library`, `Game` (Task 2).
- Produces:
  - **`MetalSessionController`:**
    - `MetalSessionKind` keeps only Mines, Gears, Cube, X86Cube, OpenGL and Desktop. The four Steam kinds go.
    - `typedef NS_ENUM(NSInteger, MetalScreenMode) { MetalScreenTest, MetalScreenGame, MetalScreenSteam }` and `@property(nonatomic) MetalScreenMode mode`. The menu's last item is "Stop session", "Close the game" or "Back to MetalDeck".
    - `- (void)startTestSession:(MetalSessionKind)kind`: replaces `presentSession:from:`, with no presentation; `endHandler` runs when it has stopped.
    - `- (void)prepareSteamSession`: frame generation setup and `_running = YES`, as `startSession:` did.
    - `- (void)attachScreen:(int)fd`: now public.
    - `- (void)whenNextFrameWithin:(NSTimeInterval)limit ready:(void (^)(void))ready`: `ready` runs once on the main queue, at the next RFB frame or after `limit`.
    - `- (void)steamSessionEnded`: clears the screen, `_running = NO`.
    - `- (NSString *)steamGeometryForWindow:(UIWindow *)window`: the whole display at 800 lines, the old `steamGeometryWithHeight:800 wholeDisplay:YES` on the given window.
    - `@property(nonatomic, copy, nullable) void (^leaveHandler)(void)`: the menu's "Close the game" or "Back to MetalDeck".
    - `@property(nonatomic) BOOL screenShown`: drives the HUD and the first responder.
  - **`final class RootController: UIViewController`** (Swift, landscape only, status bar hidden, home indicator auto-hidden, system gestures deferred while the screen is in front):
    - children are `MetalSessionController.shared` (full display, below) and the home `UIHostingController` (above, clear background);
    - `func showScreen(_ front: Bool, animated: Bool)`: a 0.35 s cross-fade; the hidden home ends with `isHidden = true`;
    - `var screenInFront: Bool`.
  - **`@MainActor final class SteamService: ObservableObject`**, with:
    - `enum State: Equatable { case notInstalled, checkingJIT, noJIT, starting, connecting, signedIn, notSignedIn, stopped, stopping }`;
    - `@Published private(set) var state: State`;
    - `@Published private(set) var launching: UInt32?`, `@Published private(set) var playing: UInt32?`;
    - `@Published var notice: String?`;
    - `func begin(in window: UIWindow)`;
    - `func play(_ game: Game)`, `func closeGame()`;
    - `func suspend(then: @escaping () -> Void)` (for Diagnostics), `func quitApp()`;
    - `var canPlay: Bool { state == .signedIn && playing == nil && launching == nil }`.

- [ ] **Step 1: `MetalSessionController` in place.**
  - The controller is never presented modally.
  - The Steam-only parts go: the `_steam` branch of `stop`, `quitSteam`, the "Steam commands (test)" menu and the `steam://open/main` probe.
  - `stop` (test sessions) ends with `stopEngine`, whose completion calls `endHandler` instead of dismissing.
  - In the display-closed path, `_status` shows "The display closed." only in `MetalScreenTest` mode.
  - `receive_frame` triggers a pending `whenNextFrameWithin:` block.
- [ ] **Step 2: `RootController`**, as specified above.
  - `App/main.m` is unchanged: `MDHome.makeController()` now builds the root around the hosting controller.
  - `App/Info.plist` lists only the two landscape orientations.
- [ ] **Step 3: `SteamService.begin(in:)`.**
  - `steamInstalled()` NO → `.notInstalled`.
  - Otherwise `.checkingJIT`, then `checkJIT`. NO → `.noJIT`.
  - YES → `prepareSteamSession`, then set:
    - `steamDeckInterface = false`, `steamWebHelperGPU = false`, `steamArguments = nil`;
    - `steamWebHelperFlags = ["--enable-low-end-device-mode"]`;
    - `steamWebHelperOff = false`, `steamWebHelperUntilSignedIn = true`;
    - `steamGeometry = steamGeometryForWindow(window)`;
    - `steamSignInChanged`.
  - Then `startSteam(line:attach:)`, whose attach calls `attachScreen`. State `.starting`.
  - A 1 s timer:
    - `steamClientRunning` turning YES → `.connecting`, and a 45 s sign-in deadline starts → `.notSignedIn` if it passes;
    - `steamClientRunning` turning NO without a stop asked → `.stopped`.
  - `steamSignInChanged(true)` → `.signedIn`.
  - The engine's lines go to `HomeModel.append`.
- [ ] **Step 4: `play` and `closeGame`.**
  - `play`:
    - empties the art cache (Task 5);
    - sets `launching`;
    - calls `launchSteamGame(id, installDir: guestDir, executable:, arguments:, directory: workingDir, exit:)`.
  - NO → `notice = "<name> didn't start. The log has the details."`.
  - YES → `whenNextFrameWithin(20)`, then `playing = id`, `mode = MetalScreenGame`, `showScreen(true)`, guest input on.
  - The `exit` callback:
    - clears `playing` and `launching`;
    - shows the home with that game's page;
    - sets a notice when the status is −1 or the game ran less than 5 s;
    - reloads the library at once and again after 5 s.
  - `closeGame` → `stopSteamGame(done:)`; the exit callback does the rest.
  - `leaveHandler` in game mode → `closeGame`.
- [ ] **Step 5: `suspend` and `quitApp`.**
  - `suspend(then:)`:
    - the game first (`stopSteamGame`);
    - then `shutdownSteamWaiting(8)`;
    - then `engine.stop(done:)`;
    - then `steamSessionEnded`, `.stopped`, `then()`.
  - `quitApp()`: the same, then `exit(0)`.
  - HomeModel's checks and test sessions call `suspend`, then the check. When the check ends, they call `begin` again.
- [ ] **Step 6: Run `python3 tools/package.py --check`** in WSL (a script file run with `wsl.exe -d Ubuntu-24.04 -- bash -l <script>`). Expected: the binary links, and nothing but the iOS notice line is printed.
- [ ] **Step 7: Commit** "Home: a root screen under the home, and Steam started in the background once JIT is there"

Phone notes for this slice (the user checks; nothing is started from the PC):
- Steam's chip reaches "Signed in" without a window showing.
- Play on Upload Labs shows the game fullscreen.
- "Close the game" from the `...` menu returns to its page.
- A refused launch (e.g. a game whose folder is missing) shows the notice.

### Task 5: The home and the game page (touch)

**Files:**
- Create:
  - `App/Art.swift`: the image loader and generated tiles;
  - `App/HomeScreen.swift`: the home, rows, backdrop, top bar and menu panel;
  - `App/GamePage.swift`: the game page and the launch view.
- Modify: `App/Home.swift`. The old list `HomeView` and its Steam rows go; HomeModel, the Diagnostics and Logs views and `PlayRow` stay for Diagnostics.

**Interfaces:**
- Consumes:
  - `SteamService` (Task 4);
  - `Library`, `Game`, `GameArt`, `InstallState` (Task 2);
  - the formatters and `FocusGrid` (Task 3).
- Produces:
  - `@MainActor final class HomeState: ObservableObject`, with:
    - `@Published var library: Library`, `@Published var focus: FocusGrid`;
    - `@Published var page: UInt32?` (nil: the home), `@Published var menuOpen: Bool`;
    - `func reload()`: the reader runs on a utility queue and publishes on the main one;
    - `var focusedGame: Game?`.
  - `actor ArtLoader`, with:
    - `static let shared`;
    - `func image(_ url: URL, maxPixel: Int) async -> CGImage?`: ImageIO `CGImageSourceCreateThumbnailAtIndex`, always with `kCGImageSourceCreateThumbnailFromImageAlways` and `kCGImageSourceShouldCacheImmediately`, an `NSCache` keyed by path and size, a 120 MB cost limit;
    - `func empty()`.
  - `struct ArtView: View { let url: URL?; let fallback: Game; let pixelSize: CGFloat }`: a placeholder tile that fades (0.25 s) to the image.
  - `struct GeneratedTile: View { let game: Game }`: a dark two-stop gradient whose hue comes from `game.id`, with the name in the display font.

- [ ] **Step 1: The art loader and the tiles.**
  - `ArtView` loads in `.task(id: url)`.
  - It asks for the pixel size of its frame times the screen scale, never more.
- [ ] **Step 2: The home screen.** Starting values:
  - **Backdrop:** the focused game's `heroBlur`, else `hero` or `cover` with `.blur(radius: 30)`, aspect-fill. Over it:
    - a vertical gradient of `#101216` at 0.35 → 0.95;
    - a leading gradient of 0.9 → 0 over 45% of the width.
    - It cross-fades (0.45 s ease-in-out) keyed by the game id.
  - **Top bar:**
    - the "M" circle (accent) and "MetalDeck";
    - a status chip (`.ultraThinMaterial`): green "Signed in", amber "Connecting to Steam…", grey "Steam isn't running" or "Open with Launch with JIT", red "Not signed in" or "Steam stopped";
    - the time (`TimelineView(.everyMinute)`) and the battery (`UIDevice` battery monitoring);
    - a `...` button that opens the menu panel.
  - **Rows:** "Recent", "Installed" and "Library", in a vertical `ScrollView` with `ScrollViewReader`. Each row is a horizontal `ScrollView` of 2:3 covers, rounded 10 pt, with a soft black shadow.
    - Recent covers are 0.42 × screen height high, its first card 1.2× that.
    - Installed and Library covers are 0.30 ×.
    - Under Recent: the focused game's name (semibold, 22) and a facts line (secondary, 13, monospaced digits): "played today · 7 h 33 min · installed".
  - **Focus:**
    - the focused cover scales to 1.08 with an accent glow (`shadow(color: accent.opacity(0.7), radius: 16)`);
    - the animation is `.spring(response: 0.32, dampingFraction: 0.86)`;
    - the focused row's title is primary, the others secondary;
    - the focused cover scrolls into view with `scrollTo(id, anchor: .center)`.
  - **Touch:**
    - a tap focuses the cover and opens its page, with a light haptic;
    - rows scroll freely.
  - **Steam not installed:** the rows give way to a centred panel with Install Steam (the existing `installSteam` flow), then `begin` again.
- [ ] **Step 3: The game page.**
  - **Hero:** full-bleed hero (or cover), aspect-fill, scaling 1.04 → 1.0 over 0.35 s on entry. A leading gradient covers 0–40% at 0.95, plus a bottom gradient.
  - **Title:** the logo, at most 45% of the width and 28% of the height, else the name (heavy, 34).
  - **Meta line:** "Linux · runs on MetalDeck", "Windows only" or "Not installed".
  - **Primary button** (52 pt high, at least 190 wide, accent):
    - Play (`play.fill`), enabled when `service.canPlay` and the game is installed;
    - otherwise disabled, with the reason as its subtitle:
      - "Connecting to Steam…" with a small spinner;
      - "Steam is offline", plus a secondary "Sign in to Steam" button (Task 8);
      - "Open MetalDeck with Launch with JIT";
      - "Needs Windows support" (Windows-only);
      - Install (Task 8) or "Downloading 42%" (with a thin progress bar).
  - **Facts row** at the bottom: "Last played", "Playtime", "Size". Labels 12 secondary, values 17 semibold, monospaced digits.
  - **Back:** a "Home" back control top-left.
  - **Haptic:** a medium one on Play.
  - **Launch view:** while `service.launching == page`, the page's content gives way to the logo, a spinner and "Starting <name>…". `notice` shows as a banner at the bottom for 5 s.
- [ ] **Step 4: The menu panel**, from the right edge on `.ultraThinMaterial`:
  - Diagnostics and Logs open the existing views in a `fullScreenCover` with a `NavigationStack` and a Done button;
  - "Quit MetalDeck" asks for confirmation, then calls `service.quitApp()` with a full-screen "Quitting…".
- [ ] **Step 5: Run `python3 tools/package.py --check`.** Expected: it links, with no warnings.
- [ ] **Step 6: Commit** "Home: an art-first library, the game page and Play"

### Task 6: Build 75 and install

- [ ] **Step 1:** `git submodule update --remote external/pinguin`. Expected: the pin moves to 58eab49 or later.
- [ ] **Step 2:** Set `CFBundleVersion` to 75 in `App/Info.plist`.
- [ ] **Step 3:** Run `python3 tools/package.py` in WSL. Expected: `build/MetalDeck-0.4.0.ipa`, and its `Payload/MetalDeck.app/MetalDeck` is newer than the start of the build.
- [ ] **Step 4: Commit** `App/Info.plist` and `external/pinguin`: "Build 75 on Pinguin <short sha>: the native home, Steam in the background, Play"
- [ ] **Step 5:** `tools/device.py --host 10.1.8.44`, then check the installed build reads 75. Report it as installed, not started.

## Slice B: build 76. Controller

### Task 7: Pad navigation and the PS overlay

**Files:**
- Create: `App/PadInput.swift`
- Modify:
  - `App/MetalDeck-Bridging.h` (`#import "Gamepad.h"`);
  - `App/HomeScreen.swift`, `App/GamePage.swift`, `App/SteamService.swift`.

**Interfaces:**
- Consumes: `RepeatGate`, `stickDirection`, `FocusGrid`, `HomeState`, `RootController.showScreen`.
- Produces:
  - `@MainActor final class PadInput: ObservableObject`, with:
    - `@Published var connected: Bool`;
    - `@Published var glyphs: [String: String]`: SF symbol names for "a", "b" and "menu", from each button's `sfSymbolsName`;
    - `var onDirection: ((Direction) -> Void)?`, `var onButton: ((PadButton) -> Void)?`;
    - `func start()`.
  - `enum PadButton { case a, b, menu, guide }`

- [ ] **Step 1: `PadInput.start()`.**
  - It calls `pinguin_gamepad_set_listener`, and keeps the D-pad and left-stick direction from the pad's current values.
  - A 60 Hz `Timer` runs while a direction is held and feeds `RepeatGate`.
  - A, B and Menu fire on the press edge only.
  - `pinguin_gamepad_set_guide_handler` fires `.guide` on press, for the app's whole life.
  - It doesn't touch `valueChangedHandler`.
  - `GCControllerDidConnect` and `GCControllerDidDisconnect` update `connected` and `glyphs`.
- [ ] **Step 2: Routing**, by what is in front:
  - **Home:** directions move `FocusGrid`, with a light haptic when it moved; A opens the page; Menu opens the panel.
  - **Page:** A plays (or installs); B returns home.
  - **Panel:** up and down move, A picks, B closes.
  - **Screen in front, game mode:** `.guide` turns guest input off and shows the in-game overlay. That is the home layer over the live game, with a `.ultraThinMaterial` dim, the logo or the name, "Resume" (accent) and "Close the game".
    - B or Resume → overlay off, guest input on.
    - Close → `closeGame`.
  - **Screen in front, Steam mode:** `.guide` → leave Steam's window (Task 8).
  - **Guest input:** `pinguin_gamepad_set_guest_input(true)` exactly while the screen is in front with no overlay.
- [ ] **Step 3: Button hints** bottom-right, only while `connected`: the glyph and "Open"/"Play", and the glyph and "Back".
- [ ] **Step 4:** `python3 tools/package.py --check`. Expected: it links, with no warnings.
- [ ] **Step 5: Commit** "Home: the controller moves through the library, and PS brings the game's menu over the game"
- [ ] **Step 6: Build 76** as in Task 6, steps 1–5: submodule update, version 76, package, commit, install.

## Slice C: build 77. Install, Steam's window, autorun, cleanup

### Task 8: Steam's window, sign-in and Install

**Files:**
- Modify: `App/SteamService.swift`, `App/GamePage.swift`, `App/HomeScreen.swift`

**Interfaces:**
- Produces, on `SteamService`:
  - `func showSteam(reason: SteamWindowReason)`, with `enum SteamWindowReason { case signIn, menu, install(UInt32) }`;
  - `func leaveSteam()`;
  - `@Published private(set) var opening: Bool`: true while waiting for the helper.

- [ ] **Step 1: `showSteam`.**
  - **signIn:** `showSteamWindow()` at once (the helper still runs). Then `mode = MetalScreenSteam` and `showScreen(true)`. Turning `.signedIn` leaves the window by itself.
  - **menu:**
    - `restoreSteamWebHelper()`, `opening = true` ("Opening Steam…" on the home), 12 s;
    - then `showSteamWindow()`, then the screen in Steam mode.
  - **install(id):**
    - the same wait;
    - then `openSteamURL("steam://install/<id>")`, then the screen.
- [ ] **Step 2: `leaveSteam()`**, from `.guide` or "Back to MetalDeck":
  - when signed in, `stopSteamWebHelper()`;
  - then `showScreen(false)`;
  - then `reload()`.
- [ ] **Step 3: Download progress.**
  - While any game is `.downloading`, or a page is open after an Install, `HomeState` reloads every 3 s.
  - The page's primary button shows "Downloading 42%" with a progress bar.
- [ ] **Step 4: Wiring.**
  - The menu panel gets "Steam" first.
  - The page's "Sign in to Steam" and the home's chip, when it reads "Not signed in", call `showSteam(.signIn)`.
  - The "Steam stopped" chip restarts: `suspend`, then `begin`.
- [ ] **Step 5:** `python3 tools/package.py --check`. Expected: it links, with no warnings.
- [ ] **Step 6: Commit** "Home: Install and sign-in open Steam's own window, and the web helper ends again after"

### Task 9: Autorun, cleanup, README, build 77

**Files:**
- Modify: `App/Home.swift`, `App/SteamService.swift`, `README.md`, the spec's status line

- [ ] **Step 1: Autorun.**
  - `begin` reads `takeAutorun()` first.
  - The check and test names run their check, without Steam, then `begin` again.
  - `play:<appid>` starts Steam, then plays that game once `.signedIn` and the library is loaded.
- [ ] **Step 2: Cleanup.**
  - Check that no "steamhidden", "steamdeck", "Steam hidden" or "Steam commands" strings are left in `App/` (`grep -rn` gives nothing).
  - Check that the four Steam session kinds are gone from `MetalSessionKind`.
- [ ] **Step 3: README.**
  - Roadmap items 1–2 now say: the client stays signed in without its interface, the engine launches games, and the home reads Steam's files.
  - "Run" step 3: tap Install Steam once; then the library appears and Steam signs in in the background.
- [ ] **Step 4:** (done with the plan) The spec's status reads approved.
- [ ] **Step 5: Build 77** as in Task 6: submodule update, version 77, package, commit "Build 77 on Pinguin <sha>: Install and Steam's window from the home, autorun play:<appid>", install.
