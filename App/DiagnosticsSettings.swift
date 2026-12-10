import SwiftUI

let runAllChecksID = "checks.all"
let shareReportID = "report"

func checkItemID(_ check: DiagnosticCheck) -> String { "check.\(check.rawValue)" }

// Settings' Diagnostics: the device, MetalDeck, the quick checks and the logs, read by Diagnostics.
@MainActor
func diagnosticsSections(state: HomeState) -> [SettingsSection] {
    let diagnostics = Diagnostics.shared
    let runAll = SettingItem(id: runAllChecksID, symbol: "play.circle.fill", title: "Run all",
                             note: "Every check, one after the other",
                             value: .action(diagnostics.runningAll ? "Running…" : "Run") {
                                 Task { await diagnostics.runAll() }
                             })
    let checks = DiagnosticCheck.allCases.map { check in
        let now = diagnostics.state(check)
        return SettingItem(id: checkItemID(check), symbol: check.symbol, title: check.title,
                           note: now.detail ?? check.purpose,
                           value: .action(checkStatus(now)) { Task { await diagnostics.run(check) } })
    }
    let now = Date()
    let logs = diagnostics.logs.map { file in
        let live = file.name == Diagnostics.liveLog
        return SettingItem(id: "log.\(file.name)", symbol: live ? "text.alignleft" : "doc.text",
                           title: live ? "This launch" : file.name,
                           note: logFileNote(bytes: file.bytes, modified: file.modified, now: now),
                           value: .action(nil) {
                               diagnostics.loadLog(file.name)
                               state.settingsPlace.openLog(file.name)
                           })
    }
    let report = SettingItem(id: shareReportID, symbol: "square.and.arrow.up", title: "Share report",
                             note: "Device, checks and logs in one file, without your Steam account's name or ID",
                             value: .action(nil) { diagnostics.shareReport() })
    return [
        SettingsSection(title: "Device", items: diagnostics.device.map(\.item)),
        SettingsSection(title: "MetalDeck", items: diagnostics.app.map(\.item)),
        SettingsSection(title: "Checks", items: [runAll] + checks),
        SettingsSection(title: "Logs", items: logs + [report]),
    ].filter { !$0.items.isEmpty }
}

// What A does on a Diagnostics row, for the controller's hints.
func diagnosticsHint(_ item: SettingItem) -> String? {
    if item.id == runAllChecksID || item.id.hasPrefix("check.") { return "Run" }
    if item.id == shareReportID { return "Share" }
    return nil
}

// A check's state beside its row: Run, a spinner while it runs, then OK or Failed with its time, in the colours of
// what is ready and what is wrong, or Not ready in grey for a step the user has not taken.
struct CheckPill: View {
    let state: CheckState
    let layout: SettingsLayout

    var body: some View {
        let s = layout
        ValuePill(layout: s, leading: 22, trailing: 26, spacing: 12) {
            icon(s)
                .frame(width: s(30), height: s(30))
            Text(checkStatus(state))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(state.isNotReady ? Color(hex: 0xacb5c2) : .white)
                .contentTransition(.opacity)
        }
        .animation(.easeInOut(duration: 0.2), value: checkStatus(state))
    }

    @ViewBuilder
    private func icon(_ s: SettingsLayout) -> some View {
        switch state {
        case .notRun:
            Image(systemName: "play.fill")
                .font(.system(size: s(20), weight: .bold))
                .foregroundStyle(Color(hex: 0x8499a9))
        case .running:
            ProgressView()
                .tint(.white)
                .scaleEffect(s(30) / 20)
                .transition(.opacity)
        case .passed:
            Image(systemName: "checkmark.circle.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(Palette.ready)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        case .notReady:
            Image(systemName: "minus.circle.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(Color(hex: 0x8499a9))
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(Palette.problem)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        }
    }
}

// A log in place of Diagnostics' rows: its name over its lines, the newest at the bottom. The controller scrolls it,
// B or the way back returns to the rows. This launch's log follows what is written to it.
struct LogPanel: View {
    let name: String
    let layout: SettingsLayout
    // The line the controller scrolled to; nil shows the end.
    let line: Int?
    let close: () -> Void
    @ObservedObject var diagnostics: Diagnostics

    var body: some View {
        let s = layout
        let lines = diagnostics.shownLog
        VStack(alignment: .leading, spacing: s(22)) {
            HStack(spacing: s(24)) {
                Button(action: close) {
                    ValuePill(layout: s, leading: 22, trailing: 28, spacing: 12) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: s(22), weight: .bold))
                        Text("Logs")
                    }
                    .contentShape(MinimumHit())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Back to Diagnostics")
                Text(name == Diagnostics.liveLog ? "This launch" : name)
                    .font(.system(size: s(32.5), weight: .semibold))
                    .tracking(s.closing(32.5))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: s(5)) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, text in
                            Text(text.isEmpty ? " " : text)
                                .font(.system(size: s(24), design: .monospaced))
                                .foregroundStyle(Self.color(logTone(text)))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(.horizontal, s(30))
                    .padding(.vertical, s(26))
                    .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if lines.isEmpty {
                        Text("Nothing logged yet")
                            .font(.system(size: s(28)))
                            .foregroundStyle(Color(hex: 0xacb5c2))
                    }
                }
                .cardBackground(s)
                .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
                .onChange(of: lines.count) { count in
                    if line == nil { proxy.scrollTo(count - 1, anchor: .bottom) }
                }
                .onChange(of: line) { target in
                    guard let target else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) }
                }
            }
        }
    }

    private static func color(_ tone: LogTone) -> Color {
        switch tone {
        case .fail: return Palette.problem
        case .pass: return Palette.ready
        case .plain: return Color(hex: 0xd5dae5)
        }
    }
}
