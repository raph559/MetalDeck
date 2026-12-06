import SwiftUI
import UIKit

@objc(MDHome)
public final class MDHome: NSObject {
    @MainActor @objc public static func makeController() -> UIViewController {
        let model = HomeModel()
        let host = UIHostingController(rootView: HomeView(model: model))
        model.host = host
        return host
    }
}

@MainActor
final class HomeModel: ObservableObject {
    @Published private(set) var lines: [String] = []
    @Published private(set) var busy = false
    @Published private(set) var steamInstalled = false
    weak var host: UIViewController?
    private let engine = MetalSessionController.engine
    private var autorunChecked = false
    private var support: URL { engine.supportDirectory() }

    init() {
        refresh()
        append("MetalDeck \(version). Open it with Launch with JIT in LiveContainer.")
    }

    func refresh() {
        steamInstalled = engine.steamInstalled()
    }

    var version: String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }

    func append(_ line: String?) {
        guard let line else { return }
        lines.append(line.replacingOccurrences(of: "PINGUIN ", with: ""))
        if lines.count > 5000 { lines.removeFirst(lines.count - 4000) }
    }

    // The engine's log files in Application Support/Pinguin, newest first.
    func logFiles() -> [String] {
        let folder = support
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        func modified(_ name: String) -> Date {
            let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return attributes?[.modificationDate] as? Date ?? .distantPast
        }
        return names.filter { $0.hasSuffix(".log") }.sorted { modified($0) > modified($1) }
    }

    // A log file's last 1 MiB: a long session's log can be far bigger.
    func readLog(_ name: String) -> [String] {
        guard let handle = FileHandle(forReadingAtPath: support.appendingPathComponent(name).path)
        else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 1 << 20 ? size - (1 << 20) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\0", with: "")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: "PINGUIN ", with: "") }
    }

    func play(_ kind: MetalSessionKind) {
        guard !busy, let host else { return }
        busy = true
        let session = MetalSessionController.shared
        session.lineHandler = { [weak self] line in self?.append(line) }
        session.endHandler = { [weak self] in
            guard let self else { return }
            self.busy = false
            self.refresh()
            self.append("The session has ended.")
        }
        session.presentSession(kind, from: host)
    }

    func installSteam() {
        guard !busy else { return }
        busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        append("Installing Steam (about 650 MB). Keep MetalDeck open; the screen stays on.")
        engine.installSteam(line: { [weak self] line in
            self?.append(line)
        }, done: { [weak self] error in
            guard let self else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            self.busy = false
            self.refresh()
            if let error {
                self.append("Steam install failed: \(error)")
            } else {
                self.append("Steam is installed. Steam needs MetalDeck opened with Launch with JIT.")
            }
        })
    }

    enum Check { case selfTest, vulkan, fex }

    func run(_ check: Check) {
        guard !busy else { return }
        busy = true
        let line: (String?) -> Void = { [weak self] text in self?.append(text) }
        let done: () -> Void = { [weak self] in
            self?.busy = false
            self?.refresh()
        }
        switch check {
        case .selfTest: engine.runSelfTest(line: line, done: done)
        case .vulkan: engine.runVulkanTest(line: line, done: done)
        case .fex: engine.runFEXTest(line: line, done: done)
        }
    }

    // tools/device.py writes the test to run into the support directory before it starts the app.
    func runAutorun() {
        guard !autorunChecked else { return }
        autorunChecked = true
        switch engine.takeAutorun() ?? "" {
        case "selftest": run(.selfTest)
        case "vktest": run(.vulkan)
        case "fextest": run(.fex)
        case "mines": play(.mines)
        case "gears": play(.gears)
        case "vkcube": play(.cube)
        case "x86cube": play(.x86Cube)
        case "opengl": play(.openGL)
        case "steam": play(.steam)
        case "steamdeck": play(.steamDeck)
        case "steamdeckcpu": play(.steamDeckCPU)
        case "steamhidden": play(.steamHidden)
        default: break
        }
    }
}

struct HomeView: View {
    @ObservedObject var model: HomeModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if model.steamInstalled {
                        PlayRow(title: "Steam", detail: "Valve's ARM64 Linux client", symbol: "gamecontroller.fill") {
                            model.play(.steam)
                        }
                        PlayRow(title: "Steam Deck interface (test, GPU)",
                                detail: "Steam's gamepad interface drawn on the GPU; time how long it takes to appear",
                                symbol: "rectangle.on.rectangle") {
                            model.play(.steamDeck)
                        }
                        PlayRow(title: "Steam Deck interface (test, CPU)",
                                detail: "The same, drawn on the CPU as before, to compare",
                                symbol: "rectangle.on.rectangle") {
                            model.play(.steamDeckCPU)
                        }
                        PlayRow(title: "Steam hidden (test)",
                                detail: "The client signed in without its window; leave it 3 minutes for its memory",
                                symbol: "eye.slash") {
                            model.play(.steamHidden)
                        }
                    } else {
                        PlayRow(title: "Install Steam", detail: "About 650 MB from Valve, no JIT needed",
                                symbol: "arrow.down.circle.fill") {
                            model.installSteam()
                        }
                    }
                } header: {
                    Text("Play")
                }
                .disabled(model.busy)
                Section {
                    NavigationLink {
                        DiagnosticsView(model: model)
                    } label: {
                        Label("Diagnostics", systemImage: "stethoscope")
                    }
                    NavigationLink {
                        LogView(model: model)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Logs", systemImage: "text.alignleft")
                            if let last = model.lines.last {
                                Text(last)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .navigationTitle("MetalDeck")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if model.busy {
                        ProgressView()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            // A session is presented from the hosting controller, which is in the window only after this pass.
            DispatchQueue.main.async { model.runAutorun() }
        }
    }
}

private struct DiagnosticsView: View {
    @ObservedObject var model: HomeModel
    @State private var showLog = false
    // Until Steam installs its Linux runtime, Pinguin runs the x86 tests on its own x86 root (Pinguin 0a2c011),
    // which has not run under FEX on the phone yet.
    private let unconfirmed = "Without Steam's runtime: on Pinguin's own x86 root, not yet confirmed on the phone"

    var body: some View {
        List {
            Section {
                PlayRow(title: "Self-test", detail: "Shell, Python, signals and the JIT", symbol: "checkmark.seal") {
                    check(.selfTest)
                }
                PlayRow(title: "Vulkan check",
                        detail: "The GPU through KosmicKrisp, then the PC's vulkaninfo under FEX",
                        symbol: "cpu.fill") {
                    check(.vulkan)
                }
                PlayRow(title: "FEX check",
                        detail: "PC programs and libraries under FEX. \(unconfirmed)",
                        symbol: "memorychip") {
                    check(.fex)
                }
            } header: {
                Text("Checks")
            }
            .disabled(model.busy)
            Section {
                PlayRow(title: "Mines", detail: "X11 with xdemineur", symbol: "square.grid.3x3.fill") {
                    model.play(.mines)
                }
                PlayRow(title: "Vulkan cube", detail: "vkcube on KosmicKrisp", symbol: "cube.fill") {
                    model.play(.cube)
                }
                PlayRow(title: "OpenGL",
                        detail: "glxgears on zink, ARM64 then x86 under FEX",
                        symbol: "gearshape.2.fill") {
                    model.play(.openGL)
                }
                PlayRow(title: "x86 cube",
                        detail: "The PC's vkcube under FEX. \(unconfirmed)",
                        symbol: "cube") {
                    model.play(.x86Cube)
                }
            } header: {
                Text("Test sessions")
            }
            .disabled(model.busy)
        }
        .navigationTitle("Diagnostics")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    LogView(model: model)
                } label: {
                    Image(systemName: "text.alignleft")
                }
            }
        }
        .navigationDestination(isPresented: $showLog) {
            LogView(model: model)
        }
        .onAppear { model.refresh() }
    }

    // A check's results are its log, so it opens as the check starts.
    private func check(_ check: HomeModel.Check) {
        model.run(check)
        showLog = true
    }
}

private enum LogSource: Hashable {
    case live
    case file(String)

    var title: String {
        switch self {
        case .live: return "This launch"
        case .file(let name): return name
        }
    }
}

private struct LogView: View {
    @ObservedObject var model: HomeModel
    @State private var source = LogSource.live
    @State private var fileLines: [String] = []
    @State private var files: [String] = []

    private var lines: [String] { source == .live ? model.lines : fileLines }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Self.color(of: line))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .padding(12)
                .textSelection(.enabled)
            }
            .background(Color.black)
            .overlay {
                if lines.isEmpty {
                    Text("Nothing logged yet").foregroundStyle(.secondary)
                }
            }
            .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
            .onChange(of: lines.count) { count in proxy.scrollTo(count - 1, anchor: .bottom) }
        }
        .navigationTitle(source.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Picker("Log", selection: $source) {
                        Text("This launch").tag(LogSource.live)
                        ForEach(files, id: \.self) { name in
                            Text(name).tag(LogSource.file(name))
                        }
                    }
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                }
                ShareLink(item: lines.joined(separator: "\n"))
            }
        }
        .onAppear { files = model.logFiles() }
        .onChange(of: source) { source in
            if case .file(let name) = source { fileLines = model.readLog(name) }
        }
    }

    private static func color(of line: String) -> Color {
        if line.contains("FAIL") { return .red }
        if line.contains("PASS") || line.hasSuffix(": ok") { return .green }
        return Color(white: 0.85)
    }
}

private struct PlayRow: View {
    let title: String
    let detail: String
    let symbol: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .frame(width: 36)
                    .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }
}
