# Steam Service Stage 1 ("Steam is there") Implementation Plan

> **For agentic workers:** Implement task-by-task, verifying each task's tests before moving to the next. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Stage 1 of `docs/superpowers/specs/2026-12-08-steam-service-design.md` so a Linux game launched from MetalDeck finds Steam running and signed in as the player's real account (removing People Playground's "cannot communicate with Steam" error and allowing games that require `SteamAPI_Init` to start), with zero `steamwebhelper`, zero Valve SDK files, and zero game-file modifications.

**Architecture:** MetalDeck compiles its own clean-room x86-64 Linux `steamclient.so` (`SteamClient/`) and stages it into the guest root at `/opt/metaldeck/steam/linux64/steamclient.so`. When the user enables **Settings → Steam → Steam for games**, Pinguin points `~/.steam/sdk64` at that directory, writes a live guest PID to `~/.steam/steam.pid`, and exposes a guest `AF_UNIX` listener (`/tmp/metaldeck-steam.sock`) backed by MetalDeck's Rust `Stores/` host session. On `SteamAPI_Init`, `steamclient.so` fetches a single precomputed session snapshot from the host over the Unix socket (zero network round-trip) and serves `ISteamClient`, `ISteamUser`, `ISteamApps`, `ISteamUtils`, `ISteamFriends` from memory, with every other Steamworks interface returning honest "unavailable" answers and logging its first call.

**Tech Stack:**
- Rust (`Stores/`, `aarch64-apple-ios` static lib + native Linux tests with `-D warnings`)
- C++20 (`SteamClient/`, x86-64 Linux shared library with `-fno-exceptions -fno-rtti -Wall -Wextra -Werror`, zero `libstdc++` runtime dependency, `GLIBC <= 2.17`)
- Swift 5 / SwiftUI (`App/`, iOS 16.0+, `-warnings-as-errors`)
- Pinguin engine (`external/pinguin`, updated only by submodule bump once Pinguin publishes Task 0)

**Spec:** `docs/superpowers/specs/2026-12-08-steam-service-design.md`

## Global Constraints

- `AGENTS.md` applies: no direct edits in `external/pinguin`; zero compiler and linker warnings (only the filtered `ld64.lld` iOS platform notice); `main`, app delegate and scene delegate remain Objective-C; LF line endings on all files; no `Co-Authored-By` or bot trailers in commits.
- **Anti-goal 1 (truthful ownership):** every ownership query (`BIsSubscribed`, `BIsSubscribedApp`, `BIsDlcInstalled`, `ConnectToGlobalUser`) is answered strictly from Valve's license list (or the encrypted offline cache from the last real logon). Unknown = `false`.
- **Anti-goal 2 (no DRM bypass):** `GetAuthSessionTicket` and `RequestEncryptedAppTicket` use Valve's real CM messages or fail honestly; nothing strips or patches DRM.
- **Anti-goal 3 (clean-room headers):** zero Valve Steamworks SDK files in the repository. Interface layouts are written for MetalDeck from Valve's publicly licensed Proton `lsteamclient` headers and verified against shipped `libsteam_api.so` binaries; every source is attributed in `SteamClient/NOTICE.md`.
- **Anti-goal 4 (untouched game files):** games load their shipped `libsteam_api.so` unchanged.
- **Anti-goal 5 (informed opt-in):** **Settings → Steam → Steam for games** defaults to **off**, shows a plain-language risk notice before enabling, and `README.md` documents the account risk.
- **No startup regression:** `SteamAPI_Init` must not perform network I/O; it reads the snapshot the host already holds in memory.
- **No secrets in logs:** never log refresh tokens, session tickets, or encrypted ticket bytes.
- **Fast installs:** `steamclient.so` (~100–200 KB) is bundled in `MetalDeck.app/steamclient.so` and staged into `NativeRoot/opt/metaldeck/steam/linux64/` at runtime so `NativeRoot.tar` stays unchanged and `tools/device.py` stays fast.
- **Device policy:** never auto-start MetalDeck on the phone from the PC; install via `tools/device.py --host 10.1.8.44` (no `--test`), and never request dedicated measurement runs.

## Review Focus

1. **Unowned app refusal:** launching or connecting with an `app_id` absent from `owned_apps` must fail `ConnectToGlobalUser` / refuse launch cleanly, never return `true`.
2. **Offline mode:** when offline with a saved encrypted license snapshot, owned games start and report `BLoggedOn() == true` / `BIsSubscribed() == true`, while `GetAuthSessionTicket` fails honestly; with no saved snapshot, ownership answers `false`.
3. **Playing on another device:** if `CMsgClientPlayingSessionState` reports `playing_blocked == true`, MetalDeck asks the player ("Play here" / "Cancel") before sending `ClientGamesPlayed` with kick/override.
4. **ABI accuracy:** `steamclient.so` must have exact Itanium C++ vtable slot order for `SteamClient017..021`, `SteamUser019..023`, `STEAMAPPS_INTERFACE_VERSION008`, `SteamUtils009..010`, `SteamFriends015..017`, zero `libstdc++` dependency, and `GLIBC <= 2.17`.
5. **Opt-out safety:** when **Steam for games** is off, `steamSDKDirectory` is `nil`, no bridge socket listens, and MetalDeck behaves identically to build 93.

---

## Task 0: Pinguin engine hooks (coordinate in Pinguin thread)

**Owner:** Pinguin project (`external/pinguin` — requested in the Pinguin thread, integrated in Task 7 via `git submodule update --remote external/pinguin`).
Note: Tasks 1–6 do not block on Task 0 and can be built and fully verified on Linux/WSL in parallel.

**Requested generic additions (zero Steamworks logic in Pinguin):**
1. **Host-side guest `AF_UNIX` listener** (`include/pinguin.h`, `core/sys_net.c`):
   - `int pinguin_native_listen_unix(const char *guest_path, void (*on_accept)(int host_fd, void *ctx), void *ctx);`
   - `void pinguin_native_unlisten_unix(const char *guest_path);`
   - Registers `guest_path` in `sys_net.c`'s guest `AF_UNIX` table; each guest `connect()` allocates a host `socketpair(AF_UNIX, SOCK_STREAM, 0, pair)`, hands `pair[0]` to the guest fd, and invokes `on_accept(pair[1], ctx)` (same ownership model as `pinguin_native_set_audio_sink`).
   - Objective-C wrapper on `PinguinEngine`:
     - `- (BOOL)listenGuestUnixPath:(NSString *)guestPath accept:(void (^)(int fd))accept;`
     - `- (void)stopGuestUnixPath:(NSString *)guestPath;`
2. **Optional SDK directory & live session PID** (`ios/Engine/PinguinEngine.h`, `PinguinEngine.m`):
   - `@property(nonatomic, copy) NSString *steamSDKDirectory;` (guest path, e.g. `@"/opt/metaldeck/steam/linux64"`).
   - In `startSteamGameSessionWithLine:attach:`:
     - When `steamSDKDirectory` is non-nil: replace/point `~/.steam/sdk64` at `steamSDKDirectory` and write the live guest PID of the session's `Xtigervnc` (or `matchbox-window-manager`) process to `~/.steam/steam.pid`; remove `~/.steam/steam.pid` on `stopWithDone:`.
     - When `steamSDKDirectory` is nil: keep default `linkSteamSDKs:` behavior and remove stale `~/.steam/steam.pid`.

- [ ] **Step 1:** Send the exact specification above to the Pinguin thread once the user approves this plan.

---

## Task 1: Steam CM session state, `ClientGamesPlayed`, auth tickets, and offline license cache (`Stores/`)

**Files:**
- Modify: `Stores/src/steam/emsg.rs`
- Modify: `Stores/src/steam/pb/cmsg_clientserver_login.rs`
- Modify: `Stores/src/steam/pb/mod.rs`
- Create: `Stores/src/steam/pb/cmsg_client_games.rs`
- Create: `Stores/src/steam/offline_cache.rs`
- Modify: `Stores/src/steam/cm_client.rs`
- Modify: `Stores/src/steam/cm_runtime.rs`
- Modify: `Stores/src/steam/session.rs`
- Modify: `Stores/src/steam/mod.rs`

**Interfaces:**
- `emsg.rs`: add `CLIENT_CHANGE_STATUS = 716`, `CLIENT_GAMES_PLAYED = 742`, `CLIENT_PERSONA_STATE = 766`, `CLIENT_AUTH_LIST = 5457`, `CLIENT_AUTH_LIST_ACK = 5458`, `CLIENT_PLAYING_SESSION_STATE = 5600`, `CLIENT_REQUEST_ENCRYPTED_APP_TICKET = 5511`, `CLIENT_REQUEST_ENCRYPTED_APP_TICKET_RESPONSE = 5512`.
- `CMsgClientLogonResponse`: decode `account_flags` (field 15, uint32) and `ip_country_code` (field 16, string). Store `country_code`, `persona_name` (from `CLIENT_PERSONA_STATE` / fallback `loginusers.vdf` `PersonaName`), and `server_time_offset_secs` on `CMClientCore`.
- `cmsg_client_games.rs`:
  - `CMsgClientGamesPlayed { games_played: Vec<GamePlayed> }` (`GamePlayed { game_id: u64, game_os_type: u32 }`)
  - `CMsgClientPlayingSessionState { playing_blocked: bool, playing_app: u32 }`
  - `CMsgClientChangeStatus { persona_state: u32, player_name: String }`
  - `CMsgClientAuthList { tokens_left: u32, last_request_seq: u32, last_request_seq_from_server: u32, tickets: Vec<AuthTicket>, app_ids: Vec<u32>, message_sequence: u32 }` and `CMsgClientAuthListAck`
  - `CMsgClientRequestEncryptedAppTicket` / `CMsgClientRequestEncryptedAppTicketResponse`
- `offline_cache.rs`:
  - `struct OfflineLicenseCache { pub steam_id: u64, pub account: String, pub persona_name: String, pub country: String, pub owned_apps: Vec<u32>, pub owned_depots: Vec<u32>, pub updated_at: u64 }`
  - `save_offline_cache(steam_root: &Path, cache: &OfflineLicenseCache) -> Result<(), String>` (encrypts JSON with AES-256-CBC using key derived from `account.to_lowercase()` via existing crypto helpers in `signin.rs`, writes atomically to `config/metaldeck_licenses.bin`).
  - `load_offline_cache(steam_root: &Path, account: &str, steam_id: u64) -> Option<OfflineLicenseCache>` (verifies `steam_id` matches; returns `None` on missing/corrupt/mismatched file).
  - `clear_offline_cache(steam_root: &Path)` (called on sign-out).
- `Session` additions:
  - `country_code(&self) -> String`, `persona_name(&self) -> String`, `server_time(&self) -> u32`
  - `playing_session_state(&self) -> (bool, u32)` (`playing_blocked`, `playing_app`)
  - `set_playing_game(&self, app_id: Option<u32>) -> Result<(), String>` (sends `ClientChangeStatus(Online)` then `ClientGamesPlayed` when `Some(app_id)`, or empty `ClientGamesPlayed` when `None`)
  - `register_auth_ticket(&self, app_id: u32) -> Result<(u32, Vec<u8>), i32>` (builds Steam session ticket and registers CRC via `CLIENT_AUTH_LIST`, awaits `CLIENT_AUTH_LIST_ACK`, or returns `EResult`)
  - `cancel_auth_ticket(&self, ticket_handle: u32)`
  - `request_encrypted_app_ticket(&self, app_id: u32, user_data: &[u8]) -> Result<Vec<u8>, i32>`

- [ ] **Step 1:** Write unit tests for `cmsg_client_games.rs` codecs, `CMsgClientLogonResponse` country/flags decoding, `CMsgClientPlayingSessionState` handling in `CMClientRuntime`, and `offline_cache` encrypt/decrypt/mismatch/tamper cases.
- [ ] **Step 2:** Implement `emsg.rs`, `cmsg_clientserver_login.rs`, `cmsg_client_games.rs`, `offline_cache.rs`, and wire `CMClientCore` / `CMClientRuntime` / `Session`.
- [ ] **Step 3:** Run `RUSTFLAGS="-D warnings" cargo test` in `Stores/` (WSL) and confirm all tests pass with zero warnings.

---

## Task 2: Host-side Steamworks bridge server and C FFI (`Stores/`)

**Files:**
- Create: `Stores/src/steam/bridge.rs`
- Modify: `Stores/src/steam/mod.rs`
- Modify: `Stores/src/ffi.rs`
- Modify: `Stores/include/metaldeck_stores.h`

**Protocol (`AF_UNIX` `SOCK_STREAM`):**
- Wire framing: `[u32 little-endian payload_len][UTF-8 JSON bytes]`, hard cap `1 MiB`.
- Requests (guest → host): `{"id": 1, "op": "hello", "params": {"app_id": 1118200, "pid": 42, "client_version": "SteamClient021"}}`
- Responses (host → guest): `{"id": 1, "ok": true, "result": {...}}` or `{"id": 1, "ok": false, "error": "..."}`
- Events (host → guest, `id` omitted): `{"event": "callback", "callback_id": 163, "api_call": 0, "data": {...}}`

**Stage 1 operations:**
- `hello`: verifies `app_id` against `owned_apps` (from live `Session` library, or `OfflineLicenseCache` when offline). If not owned, returns `{"owned": false}`. If owned, returns `{"owned": true, "online": bool, "steam_id": "...", "account": "...", "persona_name": "...", "country": "...", "server_time": u32, "app_id": u32, "build_id": u32, "install_dir": "...", "language": "...", "owned_apps": [...], "installed_apps": {...}}` — zero network calls!
- `check_app`: returns `{"subscribed": bool, "installed": bool, "build_id": u32, "install_dir": "..."}` from live/cached licenses + `appmanifest_<id>.acf`.
- `get_auth_ticket`: calls `Session::register_auth_ticket`, emits `GetAuthSessionTicketResponse_t` callback (163) asynchronously on completion; returns honest error if offline.
- `cancel_auth_ticket`: removes ticket handle and updates `ClientAuthList`.
- `request_encrypted_app_ticket`: calls `Session::request_encrypted_app_ticket` and completes the `SteamAPICall_t` with `EncryptedAppTicketResponse_t` (154).
- `log_unimplemented`: deduplicates `(interface, method)` per game session and logs once via `steam::log` (never logs tickets/tokens).

**C FFI (`metaldeck_stores.h`):**
- `void md_stores_bridge_configure(uint32_t app_id, const char *steam_root, const char *language);`
- `int md_stores_bridge_attach_fd(int fd);` (takes ownership of `fd`, spawns detached reader/writer thread; closes `fd` on EOF or `md_stores_bridge_stop`)
- `void md_stores_bridge_stop(void);`
- `char *md_stores_check_launch_state(uint32_t app_id, const char *steam_root);` → JSON `{"owned": bool, "online": bool, "playingBlocked": bool, "playingApp": u32}`
- `char *md_stores_set_playing(uint32_t app_id);` (`0` clears playing state)

- [ ] **Step 1:** Write Rust integration tests in `bridge.rs` using `std::os::unix::net::UnixStream::pair()`:
  - Owned app `hello` returns complete snapshot in <5 ms with zero network calls.
  - Unowned app `hello` returns `owned: false`.
  - Offline mode with valid encrypted cache answers `owned: true` for cached app and `false` for uncached app; without cache answers `false`.
  - Oversized/malformed frame closes connection cleanly without panicking.
  - `log_unimplemented` logs each `(interface, method)` once per session.
- [ ] **Step 2:** Implement `Stores/src/steam/bridge.rs`, wire FFI in `Stores/src/ffi.rs` and `Stores/include/metaldeck_stores.h`.
- [ ] **Step 3:** Run `RUSTFLAGS="-D warnings" cargo test` and iOS cross-compile `python3 tools/package.py --check`.

---

## Task 3: Clean-room interface layouts (`SteamClient/include/`)

**Files:**
- Create: `SteamClient/NOTICE.md`
- Create: `SteamClient/include/steam_types.h`
- Create: `SteamClient/include/interfaces.h`

**Clean-room rules:**
- Author every struct and abstract C++ interface class for MetalDeck from Valve's publicly licensed Proton `lsteamclient` headers (recording the exact commit/license in `SteamClient/NOTICE.md`), cross-checked against People Playground's shipped `libsteam_api.so` (`CreateInterface` strings and call sites).
- Never copy Valve's Steamworks SDK files (`sdk_includes`, `open-steamworks`).
- Add `static_assert` checks on struct packing/sizes (`CallbackMsg_t`, `GetAuthSessionTicketResponse_t`, `EncryptedAppTicketResponse_t`, `CSteamID`) to catch ABI drift at compile time.
- Cover versions queried by People Playground and common Unity/Godot/Linux titles:
  - `SteamClient017`, `SteamClient020`, `SteamClient021`
  - `SteamUser019`, `SteamUser021`, `SteamUser023`
  - `STEAMAPPS_INTERFACE_VERSION008`
  - `SteamUtils009`, `SteamUtils010`
  - `SteamFriends015`, `SteamFriends017`
  - Unavailable stubs (return documented offline/unavailable values + log once): `ISteamUserStats` (`011`..`013`), `ISteamRemoteStorage` (`014`..`016`), `ISteamUGC` (`015`..`020`), `ISteamHTTP` (`003`), `ISteamInput` (`005`..`006`), `ISteamController`, `ISteamMatchmaking`, `ISteamMatchmakingServers`, `ISteamNetworking`, `ISteamNetworkingUtils`, `ISteamNetworkingSockets`, `ISteamScreenshots`, `ISteamMusic`, `ISteamHTMLSurface`, `ISteamInventory`, `ISteamVideo`, `ISteamParentalSettings`, `ISteamRemotePlay`, `ISteamTimeline`.

- [ ] **Step 1:** Verify People Playground's `libsteam_api.so` exact `CreateInterface` version strings and exported callback hooks (read-only inspection of the local copy or Proton's `lsteamclient` header list).
- [ ] **Step 2:** Write `SteamClient/NOTICE.md`, `SteamClient/include/steam_types.h`, and `SteamClient/include/interfaces.h`.

---

## Task 4: Guest x86-64 `steamclient.so` implementation & build wiring (`SteamClient/` + `tools/package.py`)

**Files:**
- Create: `SteamClient/src/json_mini.h` (tiny zero-alloc/malloc JSON reader & writer, no `libstdc++`)
- Create: `SteamClient/src/bridge_client.h` & `SteamClient/src/bridge_client.cpp`
- Create: `SteamClient/src/callbacks.h` & `SteamClient/src/callbacks.cpp`
- Create: `SteamClient/src/steam_client.cpp`
- Create: `SteamClient/src/stubs.cpp`
- Create: `SteamClient/src/exports.cpp`
- Modify: `tools/package.py`

**Implementation details:**
- **Zero `libstdc++`, old glibc floor:** compile with `g++ -m64 -O2 -std=c++20 -fno-exceptions -fno-rtti -fPIC -shared -fvisibility=hidden -D_FORTIFY_SOURCE=0 -Wall -Wextra -Werror -Wl,--no-undefined -nodefaultlibs -lc -lgcc`. Add a check in `tools/package.py` verifying `readelf --dyn-syms` / `readelf --version-info` contains no `libstdc++` and no `GLIBC` symbol newer than `2.17`.
- **Bridge client (`bridge_client.cpp`):**
  - Connects to `/tmp/metaldeck-steam.sock` (or `METALDECK_STEAM_SOCKET` env override for PC tests) on `ConnectToGlobalUser`.
  - Sends `hello` with `SteamAppId` (falling back to `SteamGameId` or `steam_appid.txt`), `getpid()`, and version string.
  - If `owned == false` or socket unavailable: `ConnectToGlobalUser` returns `0` (honest failure).
  - Caches snapshot in memory (`steam_id`, `persona_name`, `country`, `server_time_offset`, `owned_apps`, `installed_apps`, `language`, `build_id`, `install_dir`) so hot getters (`GetSteamID`, `BLoggedOn`, `BIsSubscribed`, `BIsSubscribedApp`, `GetAppID`, `GetServerRealTime`, `GetIPCountry`, `GetPersonaName`, `GetCurrentGameLanguage`) execute in nanoseconds with zero IPC.
  - Background reader thread dispatches host responses to waiting RPCs and pushes async callbacks into `callbacks.cpp`.
- **Callbacks (`callbacks.cpp`):**
  - Implements `Steam_BGetCallback`, `Steam_FreeLastCallback`, `Steam_GetAPICallResult`, `Steam_ReleaseThreadLocalMemory`, and `ISteamUtils::IsAPICallCompleted` / `GetAPICallResult` / `GetAPICallFailureReason`.
- **Packaging (`tools/package.py`):**
  - `compile_steamclient()` builds `build/steamclient.so` (cached via `build/objects/steamclient.cmd`), invoked by both `--check` and full `package()`.
  - Full `package()` copies `build/steamclient.so` into `Payload/MetalDeck.app/steamclient.so` (does not modify `NativeRoot.tar`).

- [ ] **Step 1:** Implement `SteamClient/src/*`.
- [ ] **Step 2:** Wire `compile_steamclient()` + GLIBC/soname check into `tools/package.py`.
- [ ] **Step 3:** Run `python3 tools/package.py --check` in WSL and confirm zero warnings and clean `build/steamclient.so`.

---

## Task 5: End-to-end PC verification on WSL (`SteamClient` ↔ `Stores` bridge)

**Files:**
- Local untracked test harness: `build/steamclient_tests/run.sh`, `build/steamclient_tests/abi_test.cpp` (plus a Rust test binary in `Stores/` or `cargo test --test` helper exposing the real `bridge.rs` server over a temp Unix socket).

**Test cases:**
1. **Owned game path:** `dlopen("build/steamclient.so")` → `CreateInterface("SteamClient021")` → `CreateSteamPipe` → `ConnectToGlobalUser` (non-zero handle) → verify `ISteamUser::BLoggedOn() == true`, `GetSteamID()` matches, `ISteamApps::BIsSubscribed() == true`, `BIsSubscribedApp(owned) == true`, `BIsSubscribedApp(unowned) == false`, `ISteamUtils::GetAppID()`, `GetIPCountry()`, `GetServerRealTime() > 0`, `IsOverlayEnabled() == false`, `ISteamFriends::GetPersonaName()`, `GetPersonaState() == Online`.
2. **Unowned game refusal:** set `SteamAppId` to an unowned app → `ConnectToGlobalUser` returns `0`.
3. **Callback delivery:** trigger an async host event (`GetAuthSessionTicketResponse_t`) → verify `Steam_BGetCallback` delivers exact callback ID + struct bytes, and `Steam_FreeLastCallback` releases cleanly.
4. **Unavailable stubs:** fetch `ISteamUserStats`, `ISteamRemoteStorage`, `ISteamUGC`, `ISteamHTTP`, `ISteamInput` → invoke methods → verify no crash, honest offline/unavailable return values, and single deduplicated log line per `(interface, method)`.
5. **Shipped `libsteam_api.so` smoke test (if cached locally on PC):** link/load People Playground's unmodified `libsteam_api.so` with `HOME` pointing to a temp dir whose `.steam/sdk64/steamclient.so` symlinks to `build/steamclient.so` and `.steam/steam.pid` holds the test runner's PID → verify `SteamAPI_Init()` returns `true` and `SteamAPI_RunCallbacks()` succeeds!

- [ ] **Step 1:** Build and run `build/steamclient_tests/run.sh` in WSL.
- [ ] **Step 2:** Fix any ABI, vtable slot, or protocol mismatch until 100% of assertions pass with zero warnings.

---

## Task 6: MetalDeck app integration, opt-in setting, risk notice & "another device playing" prompt (`App/` + `README.md`)

**Files:**
- Modify: `App/QuickAccess.swift` (or `EngineSettings`)
- Modify: `App/SettingsScreen.swift`
- Modify: `App/StoreBridge.swift`
- Modify: `App/SteamService.swift`
- Modify: `App/HomeScreen.swift` / `App/GamePage.swift` (for "Play here / Cancel" alert when another device is playing)
- Modify: `README.md`

**Behavior:**
- **Opt-in setting (`steamServiceEnabled`, default `false`):**
  - In **Settings → Steam**, add **"Steam for games"** toggle with subtitle *"Let games talk to Steam using your account (no web helper)"*.
  - Toggling from `false` → `true` opens a concise modal risk notice explaining: MetalDeck acts as Steam for games using your real account; not approved by Valve; carries account risk; never bypasses DRM or fakes ownership. User confirms **"Enable"** or **"Cancel"** (both touch and controller supported).
- **Staging `steamclient.so`:**
  - Before `startSteamGameSession`, copy `Bundle.main.url(forResource: "steamclient", withExtension: "so")` to `NativeRoot/opt/metaldeck/steam/linux64/steamclient.so` if missing or size/mtime differs (atomic replace, `0o755`).
- **Session wiring in `SteamService`:**
  - When `steamServiceEnabled` is `true`:
    - Set `engine.steamSDKDirectory = "/opt/metaldeck/steam/linux64"`.
    - Register `engine.listenGuestUnixPath("/tmp/metaldeck-steam.sock") { fd in StoreBridge.attachBridgeFD(fd) }`.
    - Changing the setting restarts the game session cleanly when no game is running (or takes effect on next launch if a game is running).
  - When `steamServiceEnabled` is `false`:
    - Set `engine.steamSDKDirectory = nil`, call `engine.stopGuestUnixPath("/tmp/metaldeck-steam.sock")`, `StoreBridge.stopBridge()`.
- **Pre-launch checks in `play(_ game:)` (when `steamServiceEnabled` is `true`):**
  - Call `StoreBridge.checkLaunchState(appId: game.id, steamRoot: steamRootPath)`:
    - If `!state.owned`: refuse with notice `"\(game.name) isn't owned by this Steam account."`.
    - If `state.playingBlocked`: present confirmation alert (*"Another device is already playing on your Steam account."*, actions: **Play here** / **Cancel**). Only proceed if the user chooses **Play here**.
  - Call `StoreBridge.configureBridge(appId: game.id, steamRoot: steamRootPath, language: "english")` and `StoreBridge.setPlaying(appId: game.id)`.
  - On `gameExited`: call `StoreBridge.setPlaying(appId: 0)` and `StoreBridge.stopBridge()`.
- **Documentation (`README.md`):** add a short, factual section describing **Steam for games**, its opt-in toggle, and the Valve ToS / account risk notice.

- [ ] **Step 1:** Add Swift host tests (`build/hometests/`) for launch-gating logic (unowned refusal, playing-elsewhere confirmation state, opt-out passthrough).
- [ ] **Step 2:** Implement the Swift UI & `SteamService` / `StoreBridge` wiring and update `README.md`.
- [ ] **Step 3:** Run Swift host tests + Rust tests.

---

## Task 7: Submodule bump, build & install on phone

- [ ] **Step 1:** Once Pinguin publishes Task 0 on `main`, run `git submodule update --remote external/pinguin`.
- [ ] **Step 2:** Bump `CFBundleVersion` in `App/Info.plist`.
- [ ] **Step 3:** Run full verification in WSL:
  - `RUSTFLAGS="-D warnings" cargo test` in `Stores/`
  - Swift host tests (`-warnings-as-errors`)
  - `build/steamclient_tests/run.sh` (x86-64 ABI + bridge E2E + GLIBC check)
  - `python3 tools/package.py` (zero compiler/linker warnings)
- [ ] **Step 4:** Commit cleanly on `metaldeck` (including `external/pinguin` pin, zero bot trailers).
- [ ] **Step 5:** Install on the phone with `uvx --offline --python 3.11 --from pymobiledevice3 python tools/device.py --host 10.1.8.44` (install only, never auto-start).
- [ ] **Step 6:** On the user's next normal play of People Playground (with **Steam for games** enabled in Settings) and a second game requiring `SteamAPI_Init`: verify "cannot communicate with Steam" is gone, the second game starts, and read `NativeSession.log` for the list of interfaces/methods called to feed Stage 2.
