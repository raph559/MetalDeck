import SwiftUI
import UIKit

// What the console prints about this phone and its library.
@MainActor
func consoleFacts(library: Library, playedHere: Int) -> ConsoleFacts {
    let commit = (Bundle.main.object(forInfoDictionaryKey: "PinguinCommit") as? String).map { String($0.prefix(8)) }
    let games = library.all
    let most = games.max { $0.playtimeMinutes < $1.playtimeMinutes }
    return ConsoleFacts(version: appVersion(), device: deviceModel(), system: UIDevice.current.systemVersion,
                        memoryGB: Int((Double(ProcessInfo.processInfo.physicalMemory) / 1e9).rounded()),
                        pinguin: commit, games: games.count, installed: games.filter(\.isInstalled).count,
                        playedSeconds: playedHere, mostPlayed: most.map { ($0.name, $0.playtimeMinutes) })
}

// About's hidden console: a Linux boot that prints its lines one by one, the banner, then a prompt whose cursor
// blinks. Once it is all printed, a tap anywhere but the coffee link closes it, as any button of the controller does.
struct BootConsole: View {
    let lines: [ConsoleLine]
    let insets: EdgeInsets
    // Everything is printed: from now on a tap or a button closes it.
    let printed: () -> Void
    let close: () -> Void
    // The lines printed so far; the banner and the prompt come after the last.
    @State private var shown = 0
    @Environment(\.accessibilityReduceMotion) private var calm

    private static let green = Color(hex: 0x3ddc84)
    private static let blue = Color(hex: 0x40a6f3)
    private static let grey = Color(hex: 0x5d6b82)
    private static let ink = Color(hex: 0xc9d2e3)

    var body: some View {
        GeometryReader { geometry in
            let leading = max(insets.leading, 24), trailing = max(insets.trailing, 24)
            // The longest line, about 84 characters, fills the width at most; a monospaced character is 0.6 of the size.
            let size = min(max((geometry.size.width - leading - trailing) / (84 * 0.6), 9), 16)
            ZStack(alignment: .topLeading) {
                Color(hex: 0x030507)
                VStack(alignment: .leading, spacing: size * 0.45) {
                    ForEach(lines.indices, id: \.self) { index in
                        if index < shown {
                            row(lines[index]).transition(.opacity)
                        }
                    }
                    if shown > lines.count {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(consoleBanner.indices, id: \.self) { Text(consoleBanner[$0]) }
                        }
                        .foregroundColor(Color(hex: 0x1a9fff))
                        .padding(.top, size * 0.6)
                        .transition(.opacity)
                    }
                    if shown > lines.count + 1 {
                        prompt.padding(.top, size * 0.6).transition(.opacity)
                    }
                }
                .font(.system(size: size, design: .monospaced))
                .foregroundColor(Self.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.leading, leading)
                .padding(.trailing, trailing)
                .padding(.top, max(insets.top, 16) + size)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
        }
        .ignoresSafeArea()
        .accessibilityAction(.escape, close)
        .task {
            for step in 1...(lines.count + 2) {
                try? await Task.sleep(nanoseconds: calm ? 60_000_000 : 230_000_000)
                withAnimation(.easeOut(duration: 0.15)) { shown = step }
            }
            printed()
        }
    }

    @ViewBuilder
    private func row(_ line: ConsoleLine) -> some View {
        switch line.kind {
        case .kernel(let time):
            Text("[" + String(repeating: " ", count: max(12 - time.count, 0)) + time + "] ").foregroundColor(Self.grey)
                + Text(line.text)
        case .ok:
            Text("[") + Text("  OK  ").foregroundColor(Self.green) + Text("] ") + Text(line.text)
        case .support:
            HStack(spacing: 0) {
                Text("[") + Text(" INFO ").foregroundColor(Self.blue) + Text("] Made with ")
                    + Text("♥").foregroundColor(Color(hex: 0xff4d6d)) + Text(" by raph559. ")
                Button {
                    openLink(supportLink)
                } label: {
                    Text("Buy me a coffee").underline().foregroundColor(Color(hex: 0xffc93c))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var prompt: some View {
        HStack(spacing: 0) {
            Text("deck@metaldeck").foregroundColor(Self.green) + Text(":") + Text("~").foregroundColor(Self.blue)
                + Text("$ ")
            TimelineView(.periodic(from: .now, by: 0.53)) { context in
                Rectangle()
                    .fill(Self.ink)
                    .frame(width: 8, height: 16)
                    .opacity(Int(context.date.timeIntervalSinceReferenceDate / 0.53) % 2 == 0 ? 1 : 0)
            }
            .frame(width: 8, height: 16)
        }
    }
}
