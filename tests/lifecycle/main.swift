import Foundation

private var checks = 0
private var failures = 0

private func check(_ passed: Bool, _ label: String, line: Int = #line) {
    checks += 1
    if !passed {
        failures += 1
        print("FAIL lifecycle/main.swift:\(line) \(label)")
    }
}

private let game = Game(id: 1, name: "Fixture", art: GameArt(), lastPlayed: nil, playtimeMinutes: 0,
                        install: .installed(guestDir: "/fixture", sizeOnDisk: 1), launch: nil)

private func exits() {
    let cases: [(Int32, Double, Bool, GameEnd)] = [
        (-1, 0, true, .didNotStart), (0, 60, true, .didNotStart),
        (0, 4.9, false, .closedAtOnce), (0, 5, false, .quit),
        (127 << 8, 8, false, .exited(code: 127)), (1 << 8, 40, true, .exited(code: 1))
    ]
    for (status, seconds, loading, expected) in cases {
        let end = GameEnd(status: status, seconds: seconds, closedByPlayer: false, beforeFirstFrame: loading)
        check(end == expected, "exit status \(status) after \(seconds) seconds gave \(end)")
        check((gameEndPrompt(game, end: end) != nil) == (expected != .quit), "prompt for \(expected)")
    }
    for signal: Int32 in [4, 6, 7, 9, 11, 15] {
        for status in [signal, signal | 128, (128 + signal) << 8] {
            let end = GameEnd(status: status, seconds: 12, closedByPlayer: false)
            check(end == .crashed(signal: signal), "decode signal from \(status)")
            let prompt = gameEndPrompt(game, end: end)
            check(prompt?.problem == true && prompt?.message.contains("SIG") == true, "signal \(signal) is visible")
            check(GameEnd(status: status, seconds: 1, closedByPlayer: true) == .quit, "explicit stop \(status)")
        }
    }
}

private func windows() {
    var window = IdleWindowWatch(xFrames: 100)
    func ready(_ time: Double, _ frames: UInt64, title: String? = "Panel", cpu: Double = 0,
               reading: Double = 0, translating: Double = 0) -> Bool {
        window.ready(window: title, xFrames: frames, cores: cpu, megabytesPerSecond: reading,
                     blocksPerSecond: translating, at: time)
    }
    check(!ready(0, 101, title: nil) && window.state == .window, "desktop before a window")
    check(!ready(5, 100) && window.state == .frame, "old frames belong to the previous session")
    check(!ready(6, 101, cpu: 0.8), "one frame while loading")
    check(!ready(12, 101, cpu: 0.8), "time alone cannot reveal an active one-frame window")
    check(!ready(13, 101) && !ready(15.9, 101) && ready(16, 101), "quiet static window")
    check(!ready(17, 102, title: "Other", cpu: 0.6), "window switch resets the timer")
    check(!ready(20, 103, title: "Other", cpu: 0.6), "repaint resets the busy window timer")
    check(ready(23, 103, title: "Other", cpu: 0.6), "stable menu with active timers")
    check(!ready(24, 103, reading: 1) && window.state == .reading, "loading files")
    check(!ready(28, 103, translating: 50) && window.state == .translating, "translation in progress")
    check(!ready(31, 103, cpu: .nan) && window.state == .cpu, "unavailable CPU measurement")
    check(!ready(34, 103) && ready(37, 103), "settle again after loading")

    var frames = FrameWatch()
    check(!frames.steady(frames: 120, at: 1), "no baseline")
    check(!frames.steady(frames: 159, at: 3), "19.5 fps")
    check(frames.steady(frames: 169, at: 3.5), "20 fps")
    check(!frames.steady(frames: 200, at: 3.5), "same timestamp")
    check(!frames.steady(frames: 2, at: 5), "reset frame counter")
    check(frames.steady(frames: 32, at: 6), "steady after counter reset")
}

private func summary(_ text: String) -> String {
    "(2 more of the lines just before, such as \"\(text)\")"
}

private func failuresAndRecovery() {
    let pathError = "Error 2 encountered while resolving executable path: No such file or directory"
    var unresolved = LaunchFailureWatch()
    unresolved.record("[0.1] " + pathError, at: 1)
    check(unresolved.failedExecutableLookup(at: 1.1, exitStatus: 256), "failed path lookup preserves first launch")
    let detail = unresolved.detail(at: 1.1, exitStatus: 256)
    let failure = gameEndPrompt(game, end: .exited(code: 1), detail: detail)
    check(failure?.message.contains("executable") == true && failure?.message.contains("exit code 1") == true,
          "report executable lookup failure alongside the exit code")
    check(!unresolved.pending && unresolved.detail(at: 1.1) == nil, "path failure cannot close a running game")
    check(unresolved.detail(at: 1.1, exitStatus: 0) == nil, "ignore a resolved lookup")
    check(unresolved.detail(at: 1.1, exitStatus: 11) == nil, "retain a later crash reason")
    unresolved.record(summary(pathError), at: 6)
    check(unresolved.detail(at: 7, exitStatus: 256) == nil, "an old lookup failure cannot explain a later exit")

    let fatal = "[launcher:FATAL:zygote] Failed to launch zygote process"
    let blocked = "Failed to launch child process"
    let missing = "SteamAPI_Init() failed. SteamAPI_IsSteamRunning() failed."
    check(lineNeedsSteamClient(missing), "recognise missing Steam")
    check(!lineNeedsSteamClient("[21.0] " + summary(missing)), "quoted Steam line cannot trigger a prompt")
    func close(_ watch: inout LaunchFailureWatch, _ time: Double, x: UInt64 = 1, gpu: UInt64? = nil,
               cpu: Double = 0, read: Double = 0, blocks: Double = 0, active: Bool = true) -> Bool {
        watch.shouldClose(xFrames: x, gameFrames: gpu, cores: cpu, megabytesPerSecond: read,
                          blocksPerSecond: blocks, active: active, at: time)
    }
    var failed = LaunchFailureWatch()
    failed.record(fatal, at: 0)
    check(!failed.pending, "isolated helper failure")
    var old = failed
    old.record(summary(fatal), at: 20)
    old.record(blocked, at: 20)
    check(!old.pending && old.detail(at: 20) == nil, "summary cannot renew expired evidence")
    check(!close(&old, 20) && !close(&old, 25), "no auto-close on a quoted failure")

    failed.record(blocked, at: 1)
    check(failed.pending && failed.detail(at: 1) != nil, "current fatal error and stalled helper")
    check(!close(&failed, 1) && !close(&failed, 5.9), "wait for five quiet seconds")
    var stopped = failed
    check(close(&stopped, 6), "unrecovered failure closes")
    for activity in ["CPU", "read", "translate", "background"] {
        var watch = failed
        check(!close(&watch, 7, cpu: activity == "CPU" ? 0.5 : 0, read: activity == "read" ? 1 : 0,
                     blocks: activity == "translate" ? 100 : 0, active: activity != "background"), activity)
        check(!close(&watch, 8) && !close(&watch, 12.9) && close(&watch, 13), "restart timer after \(activity)")
    }
    var recovered = failed
    check(!close(&recovered, 7, x: 2) && !recovered.pending, "repaint during startup")
    check(!close(&recovered, 13, x: 2), "recovered launcher stays open")
    var playing = failed
    check(!close(&playing, 7, gpu: 10) && playing.pending, "a queued frame delays shutdown")
    check(!close(&playing, 8, gpu: 11) && !close(&playing, 17, gpu: 12) && !playing.pending,
          "stale failure expires while rendering")

    let wait = "fork deadlock: pid 33 waits while pid 22 is frozen"
    var retry = LaunchFailureWatch()
    retry.record(wait + " (tid 33, syscall 22, 1 threads, exchanged 0)", at: 0)
    retry.record("epoll_wait: Resource deadlock avoided", at: 0)
    check(!retry.pending, "one failed exchange can recover")
    var other = retry
    other.record("fork deadlock: pid 44 waits while pid 22 is frozen", at: 6)
    other.record("epoll_wait: Resource deadlock avoided", at: 6)
    check(!other.pending, "separate workers cannot corroborate a stall")
    retry.record(wait + " (tid 36, syscall 22, 3 threads, exchanged 1)", at: 6)
    retry.record("epoll_wait: Resource deadlock avoided", at: 6)
    check(retry.pending && retry.detail(at: 6) != nil, "repeated wait by the same process pair")

    let report = wait + " (tid 33, syscall 22, 3 threads, exchanged 1); pid 22 gave its turn back in syscall "
    var diagnostic = LaunchFailureWatch()
    diagnostic.record(report + "73", at: 0)
    var mismatched = diagnostic
    mismatched.record(report.replacingOccurrences(of: "pid 22 gave", with: "pid 23 gave") + "63", at: 6)
    mismatched.record("epoll_wait: Resource deadlock avoided", at: 6)
    check(!mismatched.pending, "a different parent cannot confirm the wait")
    diagnostic.record(report + "63", at: 6)
    check(!diagnostic.pending, "a parent yielding is insufficient to confirm a failed launch")
    diagnostic.record("epoll_wait: Resource deadlock avoided", at: 6)
    check(diagnostic.pending, "changing parent syscalls preserve the stalled process pair")

    let renderer = "[599.8] [ERROR:zygote_host_impl_linux.cc(486)] Failed to adjust OOM score of renderer with pid 243: No such file or directory"
    let fault = "[602.4] I guest fault 1: signal 7 code 1 address 0xa167a81d, host pc 0x118adf9b0, guest rip 0xfa2f70b0 (libcef.so+0xde50b0)"
    let ended = "[602.5] pid 243 (/usr/bin/FEX, 32-bit x86) ended with signal 7 (core); parent 216, forked without exec"
    func launch(_ lines: [String], frames: UInt64? = 4) -> LaunchFailureWatch {
        var watch = LaunchFailureWatch()
        for (index, line) in lines.enumerated() {
            watch.record(line, at: Double(index), launchXFrames: frames)
        }
        return watch
    }
    let evidence = [renderer, fault, ended]
    check(!launch(evidence, frames: nil).pending, "ignore a renderer failure after reveal")
    for lines in [[renderer, fault], [renderer, ended], [fault, ended], [renderer, fault, summary(ended)],
                  [renderer, fault, ended.replacingOccurrences(of: "243", with: "233")],
                  [renderer, fault.replacingOccurrences(of: "libcef", with: "other"), ended]] {
        check(!launch(lines).pending, "require a matching renderer crash \(lines)")
    }
    var crash = launch(evidence)
    check(crash.pending && crash.detail(at: 3)?.contains("SIGBUS") == true, "diagnose a dead launcher renderer")
    check(!close(&crash, 3, x: 4) && !close(&crash, 6, x: 4, cpu: 0.21), "hold the idle window during recovery")
    var repaint = crash
    check(!close(&repaint, 8, x: 5) && !repaint.pending, "a fresh X frame cancels closure")
    var shown = crash
    check(!close(&shown, 8, x: 4, gpu: 0) && !shown.pending, "a reveal cancels closure")
    var replacement = crash
    replacement.record("[ERROR:renderer_main.cc(212)] Starting", at: 7, launchXFrames: 4)
    check(!replacement.pending && replacement.detail(at: 7) == nil, "allow a replacement renderer to start")
    check(close(&crash, 8, x: 4), "close the stalled launcher after five quiet seconds")
}

private func graphics() {
    let refused = "vulkan: refused 640 KiB, room 24 KiB"
    let error = "AssetLoadException: Failed to create texture!"
    let dialog = "window: \(game.name): Error"
    check(!lineIsGraphicsRefusal(summary(refused)), "quoted refusal does not renew memory pressure")
    let cases = [
        ([refused], false), ([refused, error], false), ([refused, error, "window: Other: Error"], false),
        ([refused, error, "vulkan: refused 896 KiB, room 0 KiB", dialog], false),
        ([refused, error, "[19.1] " + summary(refused), dialog], true),
        ([refused, error, dialog], true)
    ]
    for (lines, expected) in cases {
        var exit = TextureExitWatch()
        var startup = LaunchFailureWatch()
        for (index, line) in lines.enumerated() {
            exit.record(line)
            startup.record(line, at: Double(index), gameName: game.name)
        }
        check(exit.confirmed(for: game.name) == expected, "graphics exit \(lines)")
        check(startup.textureError == expected && startup.pending == expected, "graphics startup \(lines)")
    }
}

private func sessions() throws {
    let start = Date(timeIntervalSince1970: 1_000)
    var history = PlayHistory()
    history.start(game.id, at: start)
    history.drop()
    check(!history.hasPlayedHere(game.id), "failed start leaves no session")
    history.start(game.id, at: start)
    check(history.recordGraphicsRefusal(at: start), "first graphics refusal")
    history.stillRunning(at: start.addingTimeInterval(10))
    history.stillRunning(at: start.addingTimeInterval(100))
    check(history.recordMemory(availableMiB: 240, unityFolder: "Studio/Fixture"), "record low memory")
    check(!history.recordMemory(availableMiB: 290), "small recovery keeps memory warning")
    check(history.running?.recentGraphicsRefusal(at: start.addingTimeInterval(100)) == false, "expired refusal")
    var restored = try JSONDecoder().decode(PlayHistory.self, from: JSONEncoder().encode(history))
    restored.closeInterrupted()
    check(restored.running == nil && restored.secondsHere == 10, "interrupted play excludes suspended time")
    check(restored.unityCrashes?[game.id] == "Studio/Fixture", "retry after interruption under memory pressure")
    restored.start(game.id, at: start.addingTimeInterval(120))
    check(restored.running?.graphicsRefusedAt == nil, "second launch starts clean")
    restored.end(at: start.addingTimeInterval(125))
    check(restored.unityCrashes?[game.id] == nil && restored.secondsHere == 15, "clean exit clears retry")
    check(history.recordMemory(availableMiB: 512), "memory recovers")
    history.closeInterrupted()
    check(history.unityCrashes?[game.id] == nil, "interruption without pressure does not force a retry")
}

exits()
windows()
failuresAndRecovery()
graphics()
try sessions()
if failures > 0 {
    print("FAIL \(failures) of \(checks) checks")
    exit(1)
}
print("PASS \(checks) checks")
