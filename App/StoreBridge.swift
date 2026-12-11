import Foundation

struct StoreAccount: Equatable, Sendable {
    let account: String
    let steamId: String
}

struct StoreAuthConfirmation: Equatable, Sendable {
    let type: UInt32
    let message: String
}

struct StoreQRSession: Equatable, Sendable {
    let sessionId: UInt64
    let challengeUrl: String
    let interval: Double
}

struct StoreCredentialsSession: Equatable, Sendable {
    let sessionId: UInt64
    let steamId: String
    let interval: Double
    let confirmations: [StoreAuthConfirmation]
}

enum StorePollResult: Equatable, Sendable {
    case pending(challengeUrl: String, hadInteraction: Bool)
    case approved(StoreAccount)
    case expired(String)
}

enum StoreInstallResult: Equatable, Sendable {
    case ok(alreadyInstalled: Bool)
    case cancelled
    case failed(String)
}

struct SteamServicePrepared: Equatable, Sendable {
    let owned: Bool
    let online: Bool
    let playingBlocked: Bool
}

enum StoreError: LocalizedError, Equatable {
    case noSavedLogin
    case rememberMeOff
    case message(String)

    var errorDescription: String? {
        switch self {
        case .noSavedLogin: return "Not signed in to Steam"
        case .rememberMeOff: return "Sign in to Steam"
        case .message(let text): return text
        }
    }
}

private final class ProgressBox: @unchecked Sendable {
    let handler: (Int64, Int64, String) -> Void
    init(_ handler: @escaping (Int64, Int64, String) -> Void) { self.handler = handler }
}

private func storeProgressTrampoline(_ done: UInt64, _ total: UInt64, _ phase: UnsafePointer<CChar>?,
                                     _ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let box = Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue()
    let name = phase.map { String(cString: $0) } ?? ""
    box.handler(Int64(clamping: done), Int64(clamping: total), name)
}

private func storeLogTrampoline(_ line: UnsafePointer<CChar>?) {
    guard let line else { return }
    let text = String(cString: line)
    DispatchQueue.main.async { StoreBridge.logSink?(text) }
}

// Thin async Swift wrapper over `libmetaldeckstores.a` (native Steam CM, auth and CDN downloader).
enum StoreBridge {
    @MainActor static var logSink: ((String) -> Void)?

    @MainActor static func installLogger(_ sink: @escaping (String) -> Void) {
        logSink = sink
        md_stores_set_logger(storeLogTrampoline)
    }

    private static func takeJSON(_ ptr: UnsafeMutablePointer<CChar>?) -> [String: Any] {
        guard let ptr else { return ["ok": false, "error": "null_response"] }
        defer { md_stores_free_string(ptr) }
        let data = Data(bytes: ptr, count: strlen(ptr))
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            ?? ["ok": false, "error": "invalid_json"]
    }

    static func signInSaved(steamRoot: String, registryVdf: String) async -> Result<StoreAccount, StoreError> {
        await Task.detached(priority: .userInitiated) {
            let obj = takeJSON(md_stores_sign_in_saved(steamRoot, registryVdf))
            if obj["ok"] as? Bool == true, let account = obj["account"] as? String {
                return .success(StoreAccount(account: account, steamId: obj["steamId"] as? String ?? ""))
            }
            let code = obj["code"] as? String ?? obj["error"] as? String ?? "sign_in_failed"
            switch code {
            case "no_saved_login": return .failure(.noSavedLogin)
            case "remember_me_off": return .failure(.rememberMeOff)
            default: return .failure(.message(code))
            }
        }.value
    }

    static func beginQR() async -> Result<StoreQRSession, StoreError> {
        await Task.detached(priority: .userInitiated) {
            let obj = takeJSON(md_stores_auth_begin_qr())
            if obj["ok"] as? Bool == true,
               let id = (obj["sessionId"] as? NSNumber)?.uint64Value,
               let url = obj["challengeUrl"] as? String {
                let interval = (obj["interval"] as? NSNumber)?.doubleValue ?? 5.0
                return .success(StoreQRSession(sessionId: id, challengeUrl: url, interval: max(interval, 2.0)))
            }
            return .failure(.message(obj["error"] as? String ?? "Could not start QR sign-in"))
        }.value
    }

    static func beginCredentials(account: String, password: String) async -> Result<StoreCredentialsSession, StoreError> {
        await Task.detached(priority: .userInitiated) {
            let obj = takeJSON(md_stores_auth_begin_credentials(account, password))
            if obj["ok"] as? Bool == true,
               let id = (obj["sessionId"] as? NSNumber)?.uint64Value {
                let steamId = obj["steamId"] as? String ?? ""
                let interval = (obj["interval"] as? NSNumber)?.doubleValue ?? 5.0
                let rawConfs = obj["confirmations"] as? [[String: Any]] ?? []
                let confs = rawConfs.compactMap { item -> StoreAuthConfirmation? in
                    guard let type = (item["type"] as? NSNumber)?.uint32Value else { return nil }
                    return StoreAuthConfirmation(type: type, message: item["message"] as? String ?? "")
                }
                return .success(StoreCredentialsSession(sessionId: id, steamId: steamId,
                                                        interval: max(interval, 2.0), confirmations: confs))
            }
            return .failure(.message(obj["error"] as? String ?? "Sign-in failed"))
        }.value
    }

    static func submitGuardCode(sessionId: UInt64, code: String, codeType: UInt32) async -> Result<Void, StoreError> {
        await Task.detached(priority: .userInitiated) {
            let obj = takeJSON(md_stores_auth_submit_code(sessionId, code, codeType))
            if obj["ok"] as? Bool == true { return .success(()) }
            return .failure(.message(obj["error"] as? String ?? "Invalid Steam Guard code"))
        }.value
    }

    static func pollAuth(sessionId: UInt64, steamRoot: String,
                         registryVdf: String) async -> Result<StorePollResult, StoreError> {
        await Task.detached(priority: .userInitiated) {
            let obj = takeJSON(md_stores_auth_poll(sessionId, steamRoot, registryVdf))
            guard obj["ok"] as? Bool == true else {
                return .failure(.message(obj["error"] as? String ?? "Auth poll failed"))
            }
            switch obj["state"] as? String ?? "" {
            case "approved":
                let account = obj["account"] as? String ?? ""
                let steamId = obj["steamId"] as? String ?? ""
                return .success(.approved(StoreAccount(account: account, steamId: steamId)))
            case "expired":
                return .success(.expired(obj["error"] as? String ?? "Sign-in session expired"))
            default:
                return .success(.pending(challengeUrl: obj["challengeUrl"] as? String ?? "",
                                         hadInteraction: obj["hadInteraction"] as? Bool ?? false))
            }
        }.value
    }

    static func cancelAuth(sessionId: UInt64) {
        md_stores_auth_cancel(sessionId)
    }

    static func signOut(steamRoot: String, registryVdf: String, clearSaved: Bool) async {
        await Task.detached(priority: .userInitiated) {
            md_stores_sign_out(steamRoot, registryVdf, clearSaved)
        }.value
    }

    static func loadLibrary() async -> [StoreLibraryGame]? {
        await Task.detached(priority: .utility) {
            let obj = takeJSON(md_stores_load_library())
            guard obj["ok"] as? Bool == true, let list = obj["games"] as? [[String: Any]] else { return nil }
            return list.compactMap { item in
                guard let appId = (item["appId"] as? NSNumber)?.uint32Value,
                      let name = item["name"] as? String else { return nil }
                let launches = (item["launches"] as? [[String: Any]] ?? []).compactMap { l -> StoreLibraryLaunch? in
                    guard let exe = l["executable"] as? String, !exe.isEmpty else { return nil }
                    return StoreLibraryLaunch(executable: exe, arguments: l["arguments"] as? String ?? "",
                                              workingDir: l["workingDir"] as? String ?? "",
                                              description: l["description"] as? String ?? "")
                }
                var launch: StoreLibraryLaunch?
                if let l = item["launch"] as? [String: Any], let exe = l["executable"] as? String, !exe.isEmpty {
                    launch = StoreLibraryLaunch(executable: exe,
                                                arguments: l["arguments"] as? String ?? "",
                                                workingDir: l["workingDir"] as? String ?? "")
                }
                return StoreLibraryGame(
                    appId: appId,
                    name: name,
                    installDir: item["installDir"] as? String ?? "",
                    launch: launch,
                    linuxDownload: (item["linuxDownload"] as? NSNumber)?.int64Value ?? 0,
                    linuxDisk: (item["linuxDisk"] as? NSNumber)?.int64Value ?? 0,
                    developer: item["developer"] as? String ?? "",
                    publisher: item["publisher"] as? String ?? "",
                    released: (item["released"] as? NSNumber)?.doubleValue ?? 0,
                    reviewScore: (item["reviewScore"] as? NSNumber)?.intValue ?? 0,
                    reviewPercent: (item["reviewPercent"] as? NSNumber)?.intValue ?? 0,
                    metacritic: (item["metacritic"] as? NSNumber)?.intValue ?? 0,
                    controllerSupport: item["controllerSupport"] as? String ?? "",
                    launches: launches,
                    coverPath: item["coverPath"] as? String ?? "",
                    heroPath: item["heroPath"] as? String ?? "",
                    logoPath: item["logoPath"] as? String ?? ""
                )
            }
        }.value
    }

    // What the account has played on all its devices; nil when Steam did not say.
    static func playTimes() async -> [UInt32: SteamPlayed]? {
        await Task.detached(priority: .utility) {
            parsePlayTimes(takeJSON(md_stores_load_play_times()))
        }.value
    }

    // nil when Steam did not give them.
    static func loadCollections() async -> [SteamCollection]? {
        await Task.detached(priority: .utility) {
            let obj = takeJSON(md_stores_load_collections())
            guard obj["ok"] as? Bool == true, let list = obj["collections"] as? [[String: Any]] else { return nil }
            return list.compactMap { item in
                guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
                return SteamCollection(id: id, name: name,
                                       apps: (item["apps"] as? [NSNumber] ?? []).map(\.uint32Value))
            }
        }.value
    }

    // The installed games Steam has another public build of, in one request; nil when Steam gave no answer.
    static func checkUpdates(installed: [(UInt32, UInt64)]) async -> [StoreUpdate]? {
        guard let request = updateRequestJSON(installed) else { return [] }
        return await Task.detached(priority: .utility) {
            parseUpdates(takeJSON(md_stores_check_updates(request)))
        }.value
    }

    // One of the download servers Steam gives the account, and how long it took to answer: Diagnostics' CDN check.
    static func cdnCheck() async -> CheckOutcome {
        await Task.detached(priority: .userInitiated) { cdnCheckResult(takeJSON(md_stores_cdn_check())) }.value
    }

    static func installApp(appId: UInt32, targetOs: String = "linux", language: String = "english",
                           steamRoot: String, libraryHost: String, libraryGuest: String, journalDir: String,
                           freeBytes: Int64?,
                           onProgress: @escaping @Sendable (Int64, Int64, String) -> Void) async -> StoreInstallResult {
        await Task.detached(priority: .userInitiated) {
            let box = ProgressBox(onProgress)
            let opaque = Unmanaged.passRetained(box).toOpaque()
            defer { Unmanaged<ProgressBox>.fromOpaque(opaque).release() }
            let obj = takeJSON(md_stores_install_app(appId, targetOs, language, steamRoot, libraryHost,
                                                     libraryGuest, journalDir, freeBytes ?? -1,
                                                     storeProgressTrampoline, opaque))
            if obj["ok"] as? Bool == true {
                return .ok(alreadyInstalled: obj["alreadyInstalled"] as? Bool ?? false)
            }
            let error = obj["error"] as? String ?? "Install failed"
            if error == "cancelled" { return .cancelled }
            return .failed(error)
        }.value
    }

    static func cancelInstall(appId: UInt32) {
        md_stores_cancel_install(appId)
    }

    // Bytes a second every download shares, 0 for none; the downloads already running follow it too.
    static func setDownloadLimit(bytesPerSecond: UInt64) {
        md_stores_set_download_limit(bytesPerSecond)
    }

    // From a game's launch to its end every download and update waits, then goes on where it was.
    @MainActor static func setGameRunning(_ running: Bool) {
        gameRunning = running
        md_stores_set_game_running(running)
    }

    @MainActor static private(set) var gameRunning = false

    // What the downloads moved since MetalDeck opened, all of them for app 0 or one game's: the bytes read from
    // Steam's servers and the bytes written to games' files.
    static func traffic(appId: UInt32) -> (network: UInt64, disk: UInt64) {
        var network: UInt64 = 0, disk: UInt64 = 0
        md_stores_traffic(appId, &network, &disk)
        return (network, disk)
    }

    static func uninstallApp(appId: UInt32, steamRoot: String, libraryHost: String,
                             libraryGuest: String) async -> Result<Void, StoreError> {
        await Task.detached(priority: .userInitiated) {
            let obj = takeJSON(md_stores_uninstall_app(appId, steamRoot, libraryHost, libraryGuest))
            if obj["ok"] as? Bool == true { return .success(()) }
            return .failure(.message(obj["error"] as? String ?? "Uninstall failed"))
        }.value
    }

    // A Steam session is logged on. A lost connection ends it while MetalDeck still reads as signed in.
    static func loggedOn() -> Bool {
        takeJSON(md_stores_status())["signedIn"] as? Bool ?? false
    }

    // What a game may ask Steam about, before it starts; an error when no account or licenses are known.
    static func steamPrepare(appId: UInt32, steamRoot: String, registryVdf: String, libraryGuest: String,
                             language: String) async -> Result<SteamServicePrepared, StoreError> {
        await Task.detached(priority: .userInitiated) {
            let obj = takeJSON(md_stores_steam_prepare(appId, steamRoot, registryVdf, libraryGuest, language))
            guard obj["ok"] as? Bool == true else {
                return .failure(.message(obj["error"] as? String ?? "steam_prepare_failed"))
            }
            return .success(SteamServicePrepared(owned: obj["owned"] as? Bool ?? false,
                                                 online: obj["online"] as? Bool ?? false,
                                                 playingBlocked: obj["playingBlocked"] as? Bool ?? false))
        }.value
    }

    // One connection from a game; the store answers it on its own thread and closes it.
    static func steamServe(fd: Int32) -> Bool {
        md_stores_steam_serve(fd)
    }

    // True when Steam was told, and so counts the session in its play time.
    static func steamSetPlaying(appId: UInt32, takeOver: Bool) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            md_stores_steam_set_playing(appId, takeOver)
        }.value
    }

    static func steamEnd() async {
        await Task.detached(priority: .utility) {
            md_stores_steam_end()
        }.value
    }
}
