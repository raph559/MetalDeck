# Home v2: game pages, Library and search

The user's words after build 78: the game page felt empty, the home wasn't very ergonomic, there was no way to search, and downloading a game needed Steam's own window. This builds on the native home (`2026-12-07-native-home-design.md`).

## Goals

- A game's page worth opening: what the game is, what it looks like, what it needs.
- Every game reachable in a few presses or taps, and found by typing part of its name.
- Install from MetalDeck's own screens, without Steam's window.
- A controller and touch reach everything; neither is second-class.

Non-goals: Steam's store (buying, wishlists), reviews' text, friends, achievements, Windows games' compatibility verdicts.

## The home

Rows: Recent, Installed, Ready to install. Installed includes games Steam is downloading, so a game whose install starts moves from Ready to install to Installed and stays focused. Ready to install is every owned game with a Linux build that isn't installed. The full library moved to the Library screen.

The top bar adds Search and Library buttons and, while Steam downloads, a chip with the game and its percentage that opens its page. The menu adds Library and Search. On a controller, X opens the Library and Y the search.

## The Library

Three tabs: Installed (with downloads), Runs here (games with a Linux launch entry), All games. Three orders: A–Z (ignoring a leading "The"), Recently played, Most played. A search field filters by name. The match ignores case, accents and punctuation. Names that start with the query come first, then names whose words start with the query's words, then names that hold it anywhere; ties keep the chosen order. Typing "the" keeps The Witcher on screen.

Controller: L1 and R1 switch tabs, X cycles the order, Y opens an on-screen keyboard (A types, X deletes, Y adds a space, B or down past its last row closes it). Touch: tabs, an order menu, the search field with the iOS keyboard, Home, and a swipe from the left edge. Leaving the Library clears the search.

## A game's page

The first screen is unchanged: art, title, Play or Install with its reason, last played, playtime. Below it:

- About: the store's short description and genres.
- Screenshots: thumbnails in a row; A or a tap shows one full screen; left and right, the arrows or a swipe go through them.
- Details: developer, publisher, release date, review summary and percentage, Metacritic, controller support, what it runs on, the download and space a Linux install needs ("About …", from the public depot manifests of the Linux or OS-neutral depots in English, hidden when appinfo has no size), languages, the store's feature list.

appinfo gives the details offline, at once. The description, genres, features and screenshots come from `store.steampowered.com/api/appdetails` (no account, no key). It is asked only when a page opens, with a 10 s timeout. The answer is kept in Caches for three days, and the screenshots as files. Offline, a stale copy is shown; without one, the page shows appinfo's details alone. A failed request is not retried for 60 s.

Controller: up and down go between the action, the screenshots and the details. A plays or installs only from the action. B goes back to where the page was opened from, the home or the Library.

## Sign-in, Install, and Play (no web helper)

Neither the Steam client nor `steamwebhelper` is ever launched.

- **Sign-in and library:** MetalDeck links its pure-Rust `Stores/` crate (`libmetaldeckstores.a`). At launch it signs in to Steam CM using any saved `local.vdf` refresh token; otherwise the user opens the native `SignInSheet` (QR code via `IAuthenticationService/BeginAuthSessionViaQR` or credentials + RSA + Steam Guard), which saves the token in the standard Steam `local.vdf` / `loginusers.vdf` / `registry.vdf` layout and fetches owned games directly from Steam CM.
- **Install, cancel, uninstall:** `Install` downloads Linux and OS-neutral depots directly from Steam's CDN into `steamapps/common/`, writes `appmanifest_<appid>.acf` and registers `libraryfolders.vdf`, reporting live byte progress to the game page and top bar while keeping the screen awake. Cancelling stops the download and removes any unfinished manifest while leaving written chunks resumable; `Uninstall` removes the game files and unregisters the manifest.
- **Play:** Pinguin's clientless game session (`startSteamGameSessionWithLine:attach:`, Pinguin `5e76d0c`) starts Xtigervnc, matchbox, FEXServer and the x86 launch chain directly without starting Valve's Steam client, and `launchSteamGame:` runs installed Linux games. Games that require Steamworks (`SteamAPI_Init`) wait on headless Steamworks support in Pinguin.

## Calls I made

- The page calls Steam's public store. Cost: a request per page opened more than three days after the last, from the phone's address.
- Sizes are labelled "About". Shared redistributables, DLC and optional depots are left out.
- Zero `steamwebhelper` and zero Steam client window: all sign-in, library sync, downloads, cancel and uninstalls stay native inside MetalDeck.
- No Steam Deck compatibility badge: Valve's trade dress, and its verdicts are about Proton.
