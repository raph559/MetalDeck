import SwiftUI

extension HomeState {
    // Options for a download: what X does, cancelling a game's download, and the game's page.
    func askDownloadOptions(_ entry: DownloadEntry, service: SteamService) {
        let choices = downloadOptions(entry, canAct: entry.canAct(service)).map { option in
            PromptChoice(title: option.title, role: .normal, symbol: option.symbol) { [weak self] in
                self?.runDownloadOption(option, entry, service: service)
            }
        }
        ask(Prompt(title: entry.game.name, message: "", choices: choices + [PromptChoice(title: "Close", role: .cancel,
                                                                                         run: {})],
                   eyebrow: "Download", layout: .list, game: entry.game))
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
        case .page:
            page = entry.id
        }
    }
}

// What the controller does on Downloads: it moves over the column, the speed limit beside the graph and the list, X
// pauses, resumes or plays, Y cancels, A opens the game's page, and LB and RB go round the filters.
extension InputRouter {
    private var downloadsShown: [DownloadEntry] {
        downloadSections(downloadEntries(library: state.library, service: service), state.downloadsPlace.filter)
            .flatMap(\.entries)
    }

    func moveDownloads(_ direction: Direction) {
        if state.downloadsPlace.wheels != nil {
            rollLimit(&state.downloadsPlace.wheels, direction)
            return
        }
        let shown = downloadsShown
        state.downloadsPlace.fit(count: shown.count)
        if state.downloadsPlace.limit != nil {
            if state.downloadsPlace.moveOnLimit(direction, valueShown: service.limitOn, listed: shown.count) {
                Feedback.play(.move)
            }
            return
        }
        if state.downloadsPlace.inColumn {
            switch direction {
            case .up, .down:
                if state.downloadsPlace.moveInColumn(by: direction == .up ? -1 : 1) { Feedback.play(.move) }
            case .right:
                if !state.downloadsPlace.enter(count: shown.count) { state.downloadsPlace.toLimit() }
                Feedback.play(.move)
            case .left:
                break
            }
            return
        }
        let focused = shown.first { $0.id == state.downloadsFocus.id }
        switch direction {
        case .up:
            state.downloadsPlace.leavePill()
            // Above the first entry is the speed limit.
            if !state.downloadsFocus.move(by: -1, in: shown.map(\.id)) { state.downloadsPlace.toLimit() }
            Feedback.play(.move)
        case .down:
            state.downloadsPlace.leavePill()
            if state.downloadsFocus.move(by: 1, in: shown.map(\.id)) { Feedback.play(.move) }
        case .left:
            if let focused, state.downloadsPlace.movePill(.left, canAct: focused.canAct(service),
                                                          cancellable: focused.cancellable) {
                Feedback.play(.move)
            } else {
                state.downloadsPlace.toColumn()
                Feedback.play(.move)
            }
        case .right:
            if let focused, state.downloadsPlace.movePill(.right, canAct: focused.canAct(service),
                                                          cancellable: focused.cancellable) {
                Feedback.play(.move)
            }
        }
    }

    func pressDownloads(_ button: PadButton) {
        if state.downloadsPlace.wheels != nil {
            pressLimitWheels(&state.downloadsPlace.wheels, button)
            return
        }
        if let stop = state.downloadsPlace.limit, button == .a {
            // A value turned off by touch is gone: the controller is on the switch.
            let on: LimitStop = service.limitOn ? stop : .toggle
            if pressLimit(on, wheels: &state.downloadsPlace.wheels) { state.downloadsPlace.toSwitch() }
            return
        }
        let shown = downloadsShown
        state.downloadsFocus.update(shown.map(\.id))
        let inList = !state.downloadsPlace.inColumn && state.downloadsPlace.limit == nil
        let focused = inList ? shown.first { $0.id == state.downloadsFocus.id } : nil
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
            } else if let focused, let pill = state.downloadsPlace.pill {
                switch pill {
                case .action:
                    downloadAction(focused.id)
                case .cancel:
                    guard focused.cancellable else { return }
                    Feedback.play(.select)
                    state.askCancelDownload(focused, service: service)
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

// The speed limit's controls with the controller, in Settings and in Downloads.
extension InputRouter {
    // While the wheels show, the cross rolls the digit it is on, or goes to another.
    func rollLimit(_ wheels: inout LimitWheels?, _ direction: Direction) {
        guard var rolled = wheels else { return }
        if rolled.press(direction) { Feedback.play(.move) }
        wheels = rolled
    }

    // While the wheels show, A and ≡ set the value and B leaves it as it was; nothing else reaches the screen under
    // them.
    func pressLimitWheels(_ wheels: inout LimitWheels?, _ button: PadButton) {
        guard let rolled = wheels else { return }
        switch button {
        case .a, .menu:
            guard rolled.canSet else { return }
            Feedback.play(.confirm)
            service.setDownloadLimit(bytes: limitBytes(steps: rolled.steps, unit: rolled.unit,
                                                       keeping: service.limitValue))
            wheels = nil
        case .b:
            Feedback.play(.back)
            wheels = nil
        case .x, .y, .leftShoulder, .rightShoulder, .guide:
            break
        }
    }

    // A on the switch turns the limit off, or goes straight to its value to turn it on; A on the value rolls it, in the
    // unit speeds show in, from the last value set. Whether the limit was turned off, which takes the value away.
    func pressLimit(_ stop: LimitStop, wheels: inout LimitWheels?) -> Bool {
        if stop == .toggle && service.limitOn {
            Feedback.play(.toggle(on: false))
            service.turnDownloadLimitOff()
            return true
        }
        Feedback.play(.select)
        wheels = LimitWheels(steps: limitSteps(service.limitValue, unit: service.speedUnit), unit: service.speedUnit)
        return false
    }
}
