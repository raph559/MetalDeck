import SwiftUI

extension HomeState {
    // Options for a download: what X does, cancelling a game's download, and the game's page.
    func askDownloadOptions(_ entry: DownloadEntry, service: SteamService) {
        let choices = downloadOptions(entry, canAct: entry.canAct(service)).map { option in
            PromptChoice(title: option == .limit ? speedLimitLine(service.downloadLimit) : option.title, role: .normal,
                         symbol: option.symbol) { [weak self] in
                self?.runDownloadOption(option, entry, service: service)
            }
        }
        ask(Prompt(title: entry.game.name, message: "", choices: choices + [PromptChoice(title: "Close", role: .cancel,
                                                                                         run: {})],
                   eyebrow: "Download", layout: .list, game: entry.game))
    }

    // The limit's shortcuts, and Custom, which asks for any limit on a keypad.
    func askDownloadLimit(service: SteamService) {
        ask(downloadLimitPrompt(service.downloadLimit, choose: { service.setDownloadLimit($0) },
                                custom: { [weak self] in self?.askCustomLimit(service: service) }))
    }

    private func askCustomLimit(service: SteamService) {
        ask(customLimitPrompt(service.downloadLimit) { service.setDownloadLimit($0) })
    }

    // Cancel's question; its answer stops the download if it runs, then removes what it wrote.
    func askCancelDownload(_ entry: DownloadEntry, service: SteamService) {
        guard entry.cancellable else { return }
        ask(cancelDownloadPrompt(entry) { service.cancelDownload(entry.game) })
    }

    private func runDownloadOption(_ option: DownloadOption, _ entry: DownloadEntry, service: SteamService) {
        switch option {
        case .pause, .stop, .resume, .play:
            actions?.downloadAction(entry.id)
        case .cancel:
            askCancelDownload(entry, service: service)
        case .limit:
            askDownloadLimit(service: service)
        case .page:
            page = entry.id
        }
    }
}

// What the controller does on Downloads: it moves over the column and the list, X pauses, resumes or plays, Y cancels,
// A opens the game's page, and LB and RB go round the filters.
extension InputRouter {
    private var downloadsShown: [DownloadEntry] {
        downloadSections(downloadEntries(library: state.library, service: service), state.downloadsPlace.filter)
            .flatMap(\.entries)
    }

    func moveDownloads(_ direction: Direction) {
        let shown = downloadsShown
        state.downloadsPlace.fit(count: shown.count)
        if state.downloadsPlace.inColumn {
            switch direction {
            case .up, .down:
                if state.downloadsPlace.moveInColumn(by: direction == .up ? -1 : 1) { Feedback.play(.move) }
            case .right:
                if state.downloadsPlace.enter(count: shown.count) { Feedback.play(.move) }
            case .left:
                break
            }
            return
        }
        switch direction {
        case .up, .down:
            if state.downloadsFocus.move(by: direction == .up ? -1 : 1, in: shown.map(\.id)) { Feedback.play(.move) }
        case .left:
            state.downloadsPlace.toColumn()
            Feedback.play(.move)
        case .right:
            break
        }
    }

    func pressDownloads(_ button: PadButton) {
        let shown = downloadsShown
        state.downloadsFocus.update(shown.map(\.id))
        let focused = state.downloadsPlace.inColumn ? nil : shown.first { $0.id == state.downloadsFocus.id }
        switch button {
        case .a:
            if state.downloadsPlace.inColumn {
                if state.downloadsPlace.enter(count: shown.count) {
                    Feedback.play(.move)
                } else if downloadEntries(library: state.library, service: service).isEmpty {
                    // Nothing downloads anywhere: A goes where games are installed from.
                    Feedback.play(.select)
                    state.openLibrary()
                }
            } else if let focused, focused.hasPage {
                Feedback.play(.select)
                state.page = focused.id
            }
        case .x:
            if let focused { downloadAction(focused.id) }
        case .menu:
            if let focused {
                Feedback.play(.select)
                state.askDownloadOptions(focused, service: service)
            } else {
                openMenu()
            }
        case .b:
            Feedback.play(.back)
            state.show(.home)
        case .leftShoulder, .rightShoulder:
            Feedback.play(.move)
            state.downloadsPlace.cycle(by: button == .leftShoulder ? -1 : 1)
        case .y:
            if let focused, focused.cancellable {
                Feedback.play(.select)
                state.askCancelDownload(focused, service: service)
            }
        case .guide:
            break
        }
    }
}
