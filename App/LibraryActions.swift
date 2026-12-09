import SwiftUI

// What the library's buttons, covers and column do, by touch as with the controller.
extension HomeState {
    // As the home's Play: it plays or installs; a game that can't start opens on its page, which says why.
    func playFromLibrary(_ game: Game, service: SteamService) {
        if homePlay(game, service: service).enabled {
            actions?.primary(game)
        } else {
            Feedback.play(.select)
            page = game.id
        }
    }

    func askFilter() {
        ask(libraryFilterPrompt(sort: librarySort, controllerOnly: extras.controllerOnly) { [weak self] order, only in
            self?.setSort(order)
            self?.extras.controllerOnly = only
        })
    }

    // Steam's collections for the account signed in; the last ones read stay while a new read runs or when it fails.
    func readCollections(signedIn: Bool) async {
        guard signedIn else {
            extras.collections = nil
            extras.collectionsFailed = false
            return
        }
        let read = await StoreBridge.loadCollections()
        guard !Task.isCancelled else { return }
        extras.collections = read ?? extras.collections
        extras.collectionsFailed = extras.collections == nil
    }

    func askOptions(_ game: Game, service: SteamService) {
        let play = homePlay(game, service: service)
        let other = pageSecondary(game, service: service)
        let otherEntry = other.map { (title: $0 == .cancel ? "Cancel download" : $0.title, symbol: $0.symbol) }
        ask(libraryOptionsPrompt(game, primary: play.enabled ? (play.title.capitalized, play.symbol) : nil,
                                 favorite: extras.favorites.contains(game.id),
                                 secondary: otherEntry) { [weak self] option in
            switch option {
            case .primary: self?.actions?.primary(game)
            case .page: self?.page = game.id
            case .favorite: self?.extras.toggleFavorite(game.id)
            case .secondary: self?.actions?.secondary(game)
            }
        })
    }

    // Moving down the column shows each tab as it is reached; Settings waits for A.
    func focusSidebar(_ place: LibrarySidebarItem) {
        sidebarFocus = place
        if case .tab(let tab) = place { switchTab(tab) }
    }

    // A tab tapped, or Settings.
    func chooseSidebar(_ place: LibrarySidebarItem) {
        keyboardOpen = false
        sidebarFocus = nil
        switch place {
        case .tab(let tab): switchTab(tab)
        case .settings: show(.settings)
        }
    }
}

extension InputRouter {
    // Left from the first column goes into the column of tabs, right comes back.
    func moveLibrary(_ direction: Direction) {
        if let place = state.sidebarFocus {
            switch direction {
            case .up, .down:
                let next = place.moved(by: direction == .up ? -1 : 1)
                guard next != place else { return }
                state.focusSidebar(next)
            case .right:
                state.sidebarFocus = nil
            case .left:
                return
            }
            Feedback.play(.move)
        } else if state.grid.move(direction) {
            Feedback.play(.move)
        } else if direction == .left {
            state.sidebarFocus = .tab(state.libraryTab)
            Feedback.play(.move)
        }
    }

    func pressLibrary(_ button: PadButton) {
        switch button {
        case .a:
            if let place = state.sidebarFocus {
                Feedback.play(.select)
                state.chooseSidebar(place)
            } else if state.extras.listsCollections(state.libraryTab) {
                Feedback.play(.select)
                state.openShelf(state.grid.index)
            } else if let game = state.shelfGame {
                state.playFromLibrary(game, service: service)
            }
        case .b:
            Feedback.play(.back)
            if state.sidebarFocus != nil {
                state.sidebarFocus = nil
            } else if state.libraryTab == .collections && state.extras.opened != nil {
                state.closeCollection()
            } else {
                state.closeLibrary()
            }
        case .x:
            Feedback.play(.select)
            state.askFilter()
        case .y:
            state.sidebarFocus = nil
            state.keyboardOpen = true
        case .leftShoulder, .rightShoulder:
            let next = button == .leftShoulder ? state.libraryTab.previous : state.libraryTab.next
            Feedback.play(.move)
            state.switchTab(next)
            if state.sidebarFocus != nil { state.sidebarFocus = .tab(next) }
        case .menu:
            if state.sidebarFocus == nil, let game = state.shelfGame {
                Feedback.play(.select)
                state.askOptions(game, service: service)
            } else {
                openMenu()
            }
        case .guide:
            break
        }
    }
}
