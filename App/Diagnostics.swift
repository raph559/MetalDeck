import Metal
import SwiftUI
import UIKit
import os

// A fact in Diagnostics: what it is, what was read, and a line under it.
struct DiagnosticFact: Identifiable, Equatable {
    let id: String
    let symbol: String
    let title: String
    let value: String
    var note: String?

    var item: SettingItem {
        SettingItem(id: "fact.\(id)", symbol: symbol, title: title, note: note, value: .info(value))
    }
}

// One of the logs in Application Support/Pinguin, MetalDeck's and the engine's.
struct LogFileInfo: Identifiable, Equatable {
    let name: String
    let bytes: Int64
    let modified: Date
    var id: String { name }
}

// Settings' Diagnostics: what the device and MetalDeck are, read again while it shows; the quick checks, whose results
// last the launch; the logs; and the report shared from all of them.
@MainActor
final class Diagnostics: ObservableObject {
    static let shared = Diagnostics()
    // The logs a bug report asks for, in its order.
    static let reportLogs = ["MetalDeck.log", "MetalDeck.previous.log", "NativeSession.log", "NativeHost.log"]
    static let liveLog = "MetalDeck.log"

    @Published private(set) var device: [DiagnosticFact] = []
    @Published private(set) var app: [DiagnosticFact] = []
    @Published private(set) var checks: [DiagnosticCheck: CheckState] = [:]
    @Published private(set) var logs: [LogFileInfo] = []
    @Published private(set) var runningAll = false
    // The lines of the log open in Settings.
    @Published private(set) var shownLog: [String] = []
    var log: (String) -> Void = { _ in }
    weak var service: SteamService?
    private let engine = MetalSessionController.engine
    private var support: URL { engine.supportDirectory() }
    // The open log's file as it was when its lines were read.
    private var shownFile: LogFileInfo?

    func state(_ check: DiagnosticCheck) -> CheckState { checks[check] ?? .notRun }

    // Read again every few seconds while Diagnostics shows, and the open log with it once its file has changed. Only
    // what changed is published, so the screen redraws only for it.
    func refresh(housing: HousingSide?, openLog: String?) async {
        let free = await deviceFreeSpace()
        let device = readDevice(free: free, housing: housing), app = readApp(), logs = readLogFiles()
        if self.device != device { self.device = device }
        if self.app != app { self.app = app }
        if self.logs != logs { self.logs = logs }
        if let openLog, logs.first(where: { $0.name == openLog }) != shownFile { loadLog(openLog) }
    }

    func loadLog(_ name: String) {
        shownFile = logs.first { $0.name == name }
        shownLog = readLogText(name).map(logLines) ?? []
    }

    func run(_ check: DiagnosticCheck) async {
        guard state(check) != .running else { return }
        checks[check] = .running
        let (passed, detail, seconds) = await (check.runsInGuest ? inEngineTurn(check) : timed(check))
        let done: CheckState = passed ? .passed(detail, seconds) : .failed(detail, seconds)
        checks[check] = done
        if let line = checkLogLine(check, done) { log(line) }
    }

    // A check's answer, and the seconds from its start to its answer.
    private func timed(_ check: DiagnosticCheck) async -> (Bool, String, TimeInterval) {
        let started = ProcessInfo.processInfo.systemUptime
        let (passed, detail) = await perform(check)
        return (passed, detail, ProcessInfo.processInfo.systemUptime - started)
    }

    // The engine runs its checks one after another and counts each one's 20 s from its call, time spent queued behind
    // another included: here a check waits for the one before it to answer, and starts with all its time.
    private var engineTurn: Task<Void, Never>?

    private func inEngineTurn(_ check: DiagnosticCheck) async -> (Bool, String, TimeInterval) {
        let before = engineTurn
        let turn = Task { @MainActor () -> (Bool, String, TimeInterval) in
            await before?.value
            return await self.timed(check)
        }
        engineTurn = Task { _ = await turn.value }
        return await turn.value
    }

    func runAll() async {
        guard !runningAll else { return }
        runningAll = true
        for check in DiagnosticCheck.allCases { await run(check) }
        runningAll = false
    }

    private func perform(_ check: DiagnosticCheck) async -> (Bool, String) {
        switch check {
        case .jit:
            let available = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                engine.checkJIT { done.resume(returning: $0) }
            }
            guard available else { return (false, "No JIT: open MetalDeck with Launch with JIT in LiveContainer") }
            return (true, debuggerAttached() ? "Code memory authorised, debugger attached" : "Code memory authorised")
        case .fex:
            let answer = await withCheckedContinuation { (done: CheckedContinuation<(Bool, String?), Never>) in
                engine.checkFEX { ok, detail, _ in done.resume(returning: (ok, detail)) }
            }
            return fexCheckResult(ok: answer.0, detail: answer.1)
        case .vulkan:
            let answer = await withCheckedContinuation {
                (done: CheckedContinuation<([String: String]?, String?), Never>) in
                engine.vulkanDevice { info, error, _ in done.resume(returning: (info, error)) }
            }
            return vulkanCheckResult(info: answer.0, error: answer.1)
        case .opengl:
            let answer = await withCheckedContinuation { (done: CheckedContinuation<(Bool, String?, String?), Never>) in
                engine.checkOpenGL { ok, renderer, version, _ in done.resume(returning: (ok, renderer, version)) }
            }
            return openGLCheckResult(ok: answer.0, renderer: answer.1, version: answer.2)
        case .runtime:
            guard let runtime = service?.steamRuntime else { return (false, "Unknown") }
            guard runtime.installed else {
                return (false, "Not installed: it comes with the first Linux game installed")
            }
            return (true, runtime.build > 0 ? "Installed, build \(runtime.build)" : "Installed")
        case .steam:
            switch service?.storeState {
            case .signedIn?: return (true, "Signed in")
            case .connecting?: return (false, "Still connecting")
            case .notSignedIn?: return (false, "Not signed in")
            case .error(let message)?: return (false, message)
            case nil: return (false, "Unknown")
            }
        case .cdn:
            return await StoreBridge.cdnCheck()
        }
    }

    // Share report: the facts, the checks and the logs a bug report asks for, without the account's names and IDs, in a
    // file handed to iOS's share sheet.
    func shareReport() {
        guard let file = writeReport(), let top = topController() else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        top.present(sheet, animated: true)
    }

    private func writeReport() -> URL? {
        let now = Date()
        let row = { (fact: DiagnosticFact) in
            (title: fact.title, value: fact.note.map { "\(fact.value) (\($0))" } ?? fact.value)
        }
        let sections = [ReportSection(title: "Device", rows: device.map(row)),
                        ReportSection(title: "MetalDeck", rows: app.map(row))]
        let files = Self.reportLogs.compactMap { name in readLogText(name).map { (name: name, text: $0) } }
        let account = accountMarks()
        let text = diagnosticsReport(date: ISO8601DateFormatter().string(from: now), sections: sections,
                                     checks: DiagnosticCheck.allCases.map { ($0, state($0)) }, logs: files,
                                     names: account.names, ids: account.ids)
        let stamp = ISO8601DateFormatter.string(from: now, timeZone: .current,
                                                formatOptions: [.withFullDate, .withTime, .withDashSeparatorInDate])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("MetalDeck report \(stamp).txt")
        do {
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            log("MetalDeck: the diagnostics report could not be written: \(error.localizedDescription)")
            return nil
        }
        log("MetalDeck: diagnostics report written, \(formatSize(bytes: Int64(text.utf8.count)))")
        return file
    }

    // The account's names and SteamID64s as Steam and the logs write them: MetalDeck's session's name, and those Steam
    // keeps on the device.
    private func accountMarks() -> (names: [String], ids: [UInt64]) {
        let names = [service?.storeState.account].compactMap { $0 }
        guard let root = service?.steamRootPath,
              let data = FileManager.default.contents(atPath: root + "/config/loginusers.vdf"),
              let users = try? VDF.text(data) else { return (names, []) }
        return (names + loginUserNames(users), loginUserIDs(users))
    }

    private func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = scenes.flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    // A log's last mebibyte: a long session's log is far bigger.
    private func readLogText(_ name: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: support.appendingPathComponent(name).path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 1 << 20 ? size - (1 << 20) : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    private func readLogFiles() -> [LogFileInfo] {
        let folder = support
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let files = names.filter { $0.hasSuffix(".log") }.compactMap { name -> LogFileInfo? in
            let path = folder.appendingPathComponent(name).path
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
            return LogFileInfo(name: name, bytes: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                               modified: attributes[.modificationDate] as? Date ?? .distantPast)
        }
        // This launch's first, then the newest.
        let rank = { (file: LogFileInfo) in (file.name == Self.liveLog ? 1 : 0, file.modified) }
        return files.sorted { rank($0) > rank($1) }
    }

    private func readDevice(free: Int64?, housing: HousingSide?) -> [DiagnosticFact] {
        let process = ProcessInfo.processInfo
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        let size = screen?.bounds.size ?? .zero
        let scale = Double(screen?.scale ?? 0)
        let build = sysctlText("kern.osversion")
        return [
            DiagnosticFact(id: "model", symbol: "iphone", title: "Model", value: machine() ?? "Unknown"),
            DiagnosticFact(id: "chip", symbol: "cpu", title: "Chip", value: chip() ?? "Unknown"),
            DiagnosticFact(id: "ios", symbol: "apple.logo", title: "iOS",
                           value: build.map { "\(device.systemVersion) (\($0))" } ?? device.systemVersion),
            DiagnosticFact(id: "memory", symbol: "memorychip", title: "Memory",
                           value: memoryTitle(bytes: process.physicalMemory)),
            DiagnosticFact(id: "storage", symbol: "internaldrive", title: "Free storage",
                           value: free.map { formatSize(bytes: $0) } ?? "Unknown", note: "What iOS can free for apps"),
            DiagnosticFact(id: "thermal", symbol: "thermometer.medium", title: "Thermal state",
                           value: thermalTitle(process.thermalState.rawValue)),
            DiagnosticFact(id: "battery", symbol: "battery.75", title: "Battery",
                           value: batteryTitle(level: device.batteryLevel, state: device.batteryState.rawValue),
                           note: lowPowerNote(process.isLowPowerModeEnabled)),
            DiagnosticFact(id: "screen", symbol: "display", title: "Screen",
                           value: screenTitle(width: size.width, height: size.height, scale: scale,
                                              fps: screen?.maximumFramesPerSecond ?? 0),
                           note: housingNote(housing)),
        ]
    }

    private func readApp() -> [DiagnosticFact] {
        let commit = (Bundle.main.object(forInfoDictionaryKey: "PinguinCommit") as? String).map { String($0.prefix(8)) }
        let memory = processMemory()
        return [
            DiagnosticFact(id: "version", symbol: "app", title: "MetalDeck", value: appVersion()),
            DiagnosticFact(id: "pinguin", symbol: "cpu.fill", title: "Pinguin", value: commit ?? "Unknown",
                           note: "The engine's commit"),
            DiagnosticFact(id: "livecontainer", symbol: "shippingbox", title: "LiveContainer", value: liveContainer()),
            DiagnosticFact(id: "jit", symbol: "bolt", title: "JIT",
                           value: jitTitle(available: engine.jitAvailable, debugger: debuggerAttached())),
            DiagnosticFact(id: "process", symbol: "memorychip.fill", title: "Process memory",
                           value: processMemoryTitle(used: memory.used, available: memory.available),
                           note: "What MetalDeck uses, of what iOS lets it use"),
        ]
    }

    // The model as iOS names it, like iPhone17,1.
    private func machine() -> String? {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine.isEmpty ? nil : machine
    }

    // Metal names the GPU after the chip: "Apple A18 Pro GPU".
    private func chip() -> String? {
        guard let name = MTLCreateSystemDefaultDevice()?.name, !name.isEmpty else { return nil }
        return name.hasSuffix(" GPU") ? String(name.dropLast(4)) : name
    }

    private func sysctlText(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }

    // LiveContainer's name and version when MetalDeck runs inside it. There Bundle.main and dyld's first image are
    // MetalDeck's, so LiveContainer's own bundle is read where it keeps it: +[NSUserDefaults lcMainBundle].
    private func liveContainer() -> String {
        let getter = NSSelectorFromString("lcMainBundle")
        let defaults: AnyObject = UserDefaults.self
        guard defaults.responds(to: getter) else {
            let installed = Bundle.main.bundlePath.range(of: "/containers/Bundle/Application/",
                                                         options: .caseInsensitive) != nil
            return installed ? "Not used" : "Unknown"
        }
        let bundle = defaults.perform(getter)?.takeUnretainedValue() as? Bundle
        guard var host = bundle?.bundleURL else { return "Unknown" }
        // A guest in a process of its own runs from LiveContainer's LiveProcess extension, inside LiveContainer's app.
        if host.pathExtension == "appex" { host = host.deletingLastPathComponent().deletingLastPathComponent() }
        guard let info = Bundle(url: host)?.infoDictionary else { return "Unknown" }
        let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? "LiveContainer"
        return [name, info["CFBundleShortVersionString"] as? String].compactMap { $0 }.joined(separator: " ")
    }

    // StikDebug's debugger, which gives the JIT, while it is attached.
    private func debuggerAttached() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return false }
        return info.kp_proc.p_flag & P_TRACED != 0
    }

    // What the process takes, as iOS counts it against its limit, and what it may still take before iOS ends it.
    private func processMemory() -> (used: UInt64?, available: UInt64?) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let available = UInt64(os_proc_available_memory())
        return (status == KERN_SUCCESS ? info.phys_footprint : nil, available > 0 ? available : nil)
    }
}
