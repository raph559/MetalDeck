# Steam for games, without the Steam client

## Why

MetalDeck should feel like a Steam Deck. On a Deck, a game finds Steam running: the player's account, the games they
own, achievements, cloud saves, Workshop items. In MetalDeck today a game finds nothing. The session runs games without
the Steam client, and Pinguin's changelog says so: "Nothing serves Steamworks in it, so a game that needs
`SteamAPI_Init` to succeed quits." People Playground starts but says it cannot communicate with Steam. A game that
requires Steam closes.

The user does not want the Steam client's web helper, ever. So MetalDeck has to answer games itself, in the client's
place, with the account it already signs in for downloads.

MetalDeck is a public open-source project (GPL-3.0). Everything below is judged as published code used by other people
with their own accounts.

## Goals

- A game launched from MetalDeck finds Steam running and signed in as the player, as it does on a Deck.
- What the game asks about the account is answered truthfully from Valve's servers: who the player is, which apps and
  DLC they own, their achievements and stats, their cloud files, their Workshop subscriptions.
- The game's own files are never changed. The game loads Valve's `libsteam_api.so` as shipped.
- Starting a game is not slower than today.

## Non-goals

- The Steam client's interface, store, friends chat or overlay. MetalDeck's own screens play that part (side menu, quick
  access).
- Multiplayer, matchmaking, lobbies, Steam networking, and games with anti-cheat (VAC, EAC, BattlEye). They are the
  likeliest to get an account flagged, so they stay out until a separate decision.
- Windows games under Proton in the first steps. The same library can serve them later through Proton's
  `lsteamclient`, which loads a Linux `steamclient.so`.

## Anti-goals: what would make this a failure even if it works

These rules are part of the design, not polish.

1. **No ownership is ever made up.** Every "does this account own app/DLC X" is answered from the licenses Valve's
   servers send for the signed-in account. Unknown means no. A game the player does not own does not start in a way it
   would not on a Deck.
2. **No copy protection is removed or worked around.** Games wrapped in Steam's DRM (SteamStub) or that need an
   encrypted app ticket get the real one from Valve's servers, or they do not run. Nothing in MetalDeck strips or
   patches a game.
3. **No Steamworks SDK files in the repository.** The SDK's licence is for Valve's partners. Interface layouts come from
   sources whose licence allows it, and each source is named in the code's notice.
4. **No game file is replaced.** The game's own `steam_api` stays.
5. **Users know the risk.** The README and the first launch say that MetalDeck stands in for the Steam client, that
   Valve has not approved it, and what that could mean for an account. The service is on by choice.

## How a game finds Steam today

From People Playground's `libsteam_api.so` (Valve's, as shipped, read from the phone):

- It reads the app id from `SteamAppId`, `SteamGameId` or `steam_appid.txt`. Pinguin already sets `SteamAppId`,
  `SteamGameId`, `SteamOverlayGameId` and `SteamClientLaunch=1` when it launches a game.
- It checks that Steam runs through `~/.steam/steam.pid`, then loads `~/.steam/sdk64/steamclient.so` (`%s/.steam/%s`).
- From that library it calls `CreateInterface` for `SteamClient021` (or `017`), and through it the versioned
  interfaces: `SteamUser023`, `SteamFriends017`, `SteamUtils010`, `STEAMAPPS_INTERFACE_VERSION008`,
  `STEAMUSERSTATS_INTERFACE_VERSION013`, `STEAMREMOTESTORAGE_INTERFACE_VERSION016`, `STEAMUGC_INTERFACE_VERSION020`,
  `STEAMHTTP_INTERFACE_VERSION003`, `SteamInput006` and others.
- Callbacks are pumped through `Steam_BGetCallback` / `Steam_FreeLastCallback` and the manual dispatch exports.

In the guest root, `~/.steam/sdk64` points to `~/.local/share/Steam/linux64`, which holds Valve's real `steamclient.so`
from an earlier install of the client. That library looks for a running client over its IPC, finds none, and the game
reports that Steam is unreachable.

## Approaches

**A. MetalDeck's own `steamclient.so` (chosen).** MetalDeck ships an x86-64 Linux library with the entry points Valve's
`steam_api` looks for (`CreateInterface`, `Steam_BGetCallback`, `Steam_FreeLastCallback`, `Steam_GetAPICallResult`,
the breakpad stubs). The session points `~/.steam/sdk64` at it. It answers each interface by asking MetalDeck's Steam
session, which already holds the signed-in connection to Valve's servers.
- For: no game file changes. One library serves every game that uses `steam_api`, and Proton games later. The answers
  come from the player's real account.
- Against: many interfaces in several versions, each a C++ vtable with an exact layout. Most methods can return
  "unavailable" honestly, but the ones that matter have to be right.

**B. Replace the game's `libsteam_api.so`** (as Goldberg does). Rejected. It changes the game's files, which breaks
anti-goal 4, a game update undoes it, and it is the method used to run unowned games.

**C. Keep Valve's `steamclient.so` and imitate the client's IPC.** Rejected. The protocol between Valve's library and
the client is private and binary, changes with client updates, and gives nothing over A.

**D. Run the real Steam client in the session.** Rejected by the user: it needs the web helper, and it is what made
starting slow before.

## Design

### Parts and where they live

| Part | Where | Does |
| --- | --- | --- |
| Guest library `steamclient.so` | MetalDeck, new `SteamClient/` folder, built in WSL as x86-64 Linux; packaged into the guest root under `/opt/metaldeck/steam/linux64/` | Entry points and interfaces Valve's `steam_api` loads. Holds no account data; asks the host. |
| Steam service | MetalDeck, `Stores/src/steam/` (Rust), new modules | Answers the guest library's requests from the signed-in session: identity, licenses, stats, cloud, Workshop. |
| Bridge | MetalDeck host side, relayed by Pinguin | A host Unix socket served by the app, relayed into the guest the way Pinguin's `--export-unix GUEST=HOST` already relays one (`external/pinguin/docs/embedding.md`). |
| Session setup | Pinguin, for the session without the client | Links `~/.steam/sdk64` (and `sdk32` later) to the directory MetalDeck names; makes `~/.steam/steam.pid` name a live guest process; exports the bridge socket into the session's guest. |
| Cloud sync around a game | MetalDeck, Swift + Stores | Before launch: fetch changed cloud files. After exit: upload changed ones. As the Deck does. |

Pinguin's part is small and generic (a session option: "Steam library directory" and "bridge socket path"). Per
AGENTS.md, MetalDeck asks for it in the Pinguin thread and only moves the submodule once Pinguin has published it.

### Requests over the bridge

One request/response protocol, plus events from the host (for callbacks). Length-prefixed messages; JSON at first for
readability, a binary format only if a profile asks for it. The guest library queues host events as Steamworks
callbacks with the game's callback ids and struct layouts. Calls that take time (`SteamAPICall_t` results) complete
when the host answers.

### Online, offline and other devices

As on a Deck:

- **The game is announced as played.** While a game runs, the Stores session tells Valve's servers the account plays
  it (`ClientGamesPlayed`), from step 1. Auth tickets, stat writes and playtime depend on it. This changes what the
  Stores session does today (`cm_runtime.rs`: "No persona or friends traffic"), so it starts only with the service
  switched on.
- **Another device already playing.** Valve allows one game at a time per account. MetalDeck asks the player, as Steam
  does: play here (the other device's game is stopped by Valve) or cancel. Nothing is kicked without asking.
- **Online to friends.** The player shows online and in game while a game runs, as on a Deck. Their online state outside
  games stays as today until step 5.
- **Offline.** With no connection, an expired login or Valve's servers down, games run in Steam's offline mode: the
  account and licenses from the last successful sign-in, saved on the phone (encrypted like the saved login), answer
  ownership. A license list never seen from Valve is never assumed. Achievements and stats earned offline are queued and
  sent at the next sign-in. Cloud sync is skipped with a notice and runs at the next launch online.

### Interface layouts

The repository holds MetalDeck's own description of each interface's vtable (method order and signatures), written for
this project. No Valve file is copied in. The facts are taken from the headers Valve itself publishes in Proton's
`lsteamclient` and checked against the shipped `libsteam_api.so` binaries of the games tested. Headers copied from the
Steamworks SDK (Goldberg's `sdk_includes`, open-steamworks) are not used.

### Steps

Each step ends with People Playground (and one second game per step, chosen for that step) on the phone, and the
session log showing which interfaces and methods the game called, including the ones answered "unavailable".

1. **Steam is there.** `ISteamClient`, `ISteamUser` (Steam ID, logged on, `GetAuthSessionTicket` from Valve's servers
   or an honest failure), `ISteamApps` (owned apps and DLC from licenses, installed DLC, language, build id),
   `ISteamUtils` (app id, server time, country, overlay off), `ISteamFriends` (persona name and state of the player
   only). Every other interface exists and answers "unavailable" the way the SDK documents for an offline client. The
   message "cannot communicate with Steam" is gone. A game that needs `SteamAPI_Init` starts.
2. **Achievements and stats.** `ISteamUserStats`: schema, the player's values, unlocks and stores sent to Valve's
   servers, global percentages. An achievement unlocked in MetalDeck shows on the player's profile.
3. **Cloud saves.** Host-side sync of `remote/` and Auto-Cloud paths before launch and after exit, using the app's
   cloud configuration from PICS; `ISteamRemoteStorage` file calls served from the synced folder. A conflict asks the
   player which copy to keep, as the Deck does.
4. **Workshop.** Subscribed items downloaded to `steamapps/workshop/content/<appid>/<item>` with the depot code Stores
   already has; `ISteamUGC` queries, subscribe and unsubscribe.
5. **Presence.** "Playing X" visible to friends, rich presence strings.

Multiplayer and anti-cheat games are a separate design.

### What the player sees

- Settings → Steam: "Steam for games" with a line on what it does and a link to the risk notice; on by choice.
- A game's page and the caption keep their current states; a game that refuses to start because Steam answered "not
  owned" says so in plain words.
- Achievements unlocked during a game show as a MetalDeck notice (the side menu can list them later).

## Constraints

- Build with zero warnings; the guest library is built in WSL with the system's x86-64 toolchain and checked the same
  way as the rest.
- The guest library must not slow a game's start: it answers `SteamAPI_Init` from what the host already holds, with no
  network round trip on that path.
- Logs never contain tickets, tokens or cloud file contents.
- Steam's servers are reached only through the existing Stores session; no second sign-in.

## Left to the builder

- The language of the guest library (C++ for exact vtables, or Rust with explicit vtable structs), as long as the ABI
  matches the Itanium layout the game's `steam_api` expects, and the sources of the interface layouts meet anti-goal 3.
- Which older interface versions to serve beyond those People Playground asks for, decided from the games the user owns
  and plays.
- The bridge's message format details, and the guest process `steam.pid` names (a small stand-in process the session
  starts is enough).
- How a cloud conflict is laid out on screen, within MetalDeck's existing look.
