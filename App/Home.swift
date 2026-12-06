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
    @Published private(set) var pcRuntimeInstalled = false
    weak var host: UIViewController?
    private let engine = MetalSessionController.engine
    private var autorunChecked = false

    init() {
        refresh()
        append("MetalDeck \(version). Open it with Launch with JIT in LiveContainer.")
    }

    func refresh() {
        steamInstalled = engine.steamInstalled()
        pcRuntimeInstalled = Self.hasPCRuntime(in: engine.supportDirectory())
    }

    // Pinguin's x86 tests take their programs and libraries from Steam's Linux runtime (PinguinEngine's
    // prepareFEXRoot), which Steam downloads with the first PC game.
    private static func hasPCRuntime(in support: URL) -> Bool {
        let runtime = support.appendingPathComponent(
            "NativeRoot/home/deck/.local/share/Steam/steamapps/common/SteamLinuxRuntime_4")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: runtime.path)) ?? []
        return names.contains { $0.hasPrefix("steamrt4_platform_") }
    }

    var version: String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }

    func append(_ line: String?) {
        guard let line else { return }
        lines.append(line.replacingOccurrences(of: "MD NATIVE ", with: ""))
        if lines.count > 400 { lines.removeFirst(lines.count - 300) }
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
                } footer: {
                    Text("Engine checks and test sessions.")
                }
                LogSection(lines: model.lines)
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
    private let needsRuntime = "Needs Steam's Linux runtime, which comes with the first PC game"

    var body: some View {
        List {
            Section {
                PlayRow(title: "Self-test", detail: "Shell, Python, signals and the JIT", symbol: "checkmark.seal") {
                    model.run(.selfTest)
                }
                PlayRow(title: "Vulkan check",
                        detail: model.pcRuntimeInstalled ? "The GPU through KosmicKrisp, then the PC's vulkaninfo"
                            : "The GPU through KosmicKrisp. The PC half needs Steam's Linux runtime",
                        symbol: "cpu.fill") {
                    model.run(.vulkan)
                }
                PlayRow(title: "FEX check",
                        detail: model.pcRuntimeInstalled ? "PC programs and libraries under FEX" : needsRuntime,
                        symbol: "memorychip") {
                    model.run(.fex)
                }
                .disabled(!model.pcRuntimeInstalled)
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
                        detail: model.pcRuntimeInstalled ? "glxgears on zink, ARM64 then x86 under FEX"
                            : "glxgears on zink, ARM64 only. The x86 half needs Steam's Linux runtime",
                        symbol: "gearshape.2.fill") {
                    model.play(.openGL)
                }
                PlayRow(title: "x86 cube",
                        detail: model.pcRuntimeInstalled ? "The PC's vkcube under FEX" : needsRuntime,
                        symbol: "cube") {
                    model.play(.x86Cube)
                }
                .disabled(!model.pcRuntimeInstalled)
            } header: {
                Text("Test sessions")
            }
            .disabled(model.busy)
            LogSection(lines: model.lines)
        }
        .navigationTitle("Diagnostics")
        .onAppear { model.refresh() }
    }
}

private struct LogSection: View {
    let lines: [String]

    var body: some View {
        Section {
            ForEach(Array(lines.suffix(80).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Log")
        }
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
