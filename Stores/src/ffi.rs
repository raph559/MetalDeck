//! C ABI for MetalDeck's iOS shell: native Steam sign-in, owned library sync, parallel CDN depot
//! installs and uninstalls without `steamwebhelper`.

use crate::steam::auth::{self, PollOutcome};
use crate::steam::bridge;
use crate::steam::collections;
use crate::steam::offline;
use crate::steam::install::{self, Events, StartRequest};
use crate::steam::library;
use crate::steam::plan::TargetOs;
use crate::steam::register::{self, LibraryRoot};
use crate::steam::session;
use crate::steam::signin;
use crate::steam::update;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::ffi::{c_char, c_void, CStr, CString};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

pub type LogCallback = extern "C" fn(*const c_char);
pub type ProgressCallback = extern "C" fn(u64, u64, *const c_char, *mut c_void);

static ACTIVE_INSTALLS: Mutex<Option<HashMap<u32, Arc<AtomicBool>>>> = Mutex::new(None);

fn to_c_json(value: Value) -> *mut c_char {
    let text = value.to_string();
    CString::new(text)
        .unwrap_or_else(|_| CString::new(r#"{"ok":false,"error":"nul_in_json"}"#).expect("static"))
        .into_raw()
}

fn c_str_opt(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    let s = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned();
    (!s.is_empty()).then_some(s)
}

fn c_str_or_empty(ptr: *const c_char) -> String {
    c_str_opt(ptr).unwrap_or_default()
}

struct InstallGuard {
    app_id: u32,
}

impl Drop for InstallGuard {
    fn drop(&mut self) {
        if let Ok(mut guard) = ACTIVE_INSTALLS.lock() {
            if let Some(map) = guard.as_mut() {
                map.remove(&self.app_id);
            }
        }
    }
}

struct CallbackEvents {
    cb: Option<ProgressCallback>,
    ctx: usize,
    /// When progress was last passed on, and in which phase.
    last: std::sync::Mutex<Option<(std::time::Instant, String)>>,
}

/// Progress goes to the app at most every `PROGRESS_EVERY`, and at once for a new phase or the end: each call redraws
/// the screens that show the download, and a depot of tiny files reports a few hundred chunks a second.
const PROGRESS_EVERY: std::time::Duration = std::time::Duration::from_millis(200);

fn passes_progress(
    last: Option<&(std::time::Instant, String)>,
    now: std::time::Instant,
    phase: &str,
    done: u64,
    total: u64,
) -> bool {
    match last {
        None => true,
        Some((at, was)) => was != phase || done >= total || now.duration_since(*at) >= PROGRESS_EVERY,
    }
}

impl Events for CallbackEvents {
    fn progress(&self, done: u64, total: u64, phase: &str) {
        let Some(cb) = self.cb else { return };
        {
            let now = std::time::Instant::now();
            let mut last = self.last.lock().unwrap_or_else(|e| e.into_inner());
            if !passes_progress(last.as_ref(), now, phase, done, total) {
                return;
            }
            *last = Some((now, phase.to_string()));
        }
        if let Ok(c_phase) = CString::new(phase) {
            cb(done, total, c_phase.as_ptr(), self.ctx as *mut c_void);
        }
    }
}

#[no_mangle]
pub extern "C" fn md_stores_set_logger(cb: Option<LogCallback>) {
    match cb {
        Some(f) => crate::steam::set_logger(Some(Arc::new(move |line: &str| {
            let clean = line.replace('\0', " ");
            if let Ok(c_line) = CString::new(clean) {
                f(c_line.as_ptr());
            }
        }))),
        None => crate::steam::set_logger(None),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[no_mangle]
pub extern "C" fn md_stores_status() -> *mut c_char {
    match session::current() {
        Some(live) => to_c_json(json!({
            "ok": true,
            "signedIn": true,
            "account": live.account,
            "steamId": live.steam_id.to_string(),
        })),
        None => to_c_json(json!({
            "ok": true,
            "signedIn": false,
        })),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_sign_in_saved(
    steam_root: *const c_char,
    registry_vdf: *const c_char,
) -> *mut c_char {
    let Some(root_str) = c_str_opt(steam_root) else {
        return to_c_json(json!({"ok": false, "error": "missing_steam_root"}));
    };
    let root = PathBuf::from(root_str);
    let reg = c_str_opt(registry_vdf).map(PathBuf::from);
    let login = match signin::load_saved_login(std::slice::from_ref(&root), reg.as_deref()) {
        Ok(login) => login,
        Err(err) => {
            return to_c_json(json!({
                "ok": false,
                "code": err.code(),
                "error": err.code(),
            }));
        }
    };
    match session::sign_in(&login, "") {
        Ok(live) => to_c_json(json!({
            "ok": true,
            "account": live.account,
            "steamId": live.steam_id.to_string(),
        })),
        Err(err) => to_c_json(json!({
            "ok": false,
            "error": err,
        })),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_auth_begin_qr() -> *mut c_char {
    match auth::begin_qr("") {
        Ok(s) => to_c_json(json!({
            "ok": true,
            "sessionId": s.id,
            "challengeUrl": s.challenge_url,
            "interval": s.interval_secs,
        })),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_auth_begin_credentials(
    account: *const c_char,
    password: *const c_char,
) -> *mut c_char {
    let account = c_str_or_empty(account);
    let password = c_str_or_empty(password);
    match auth::begin_credentials(&account, &password, "") {
        Ok(s) => to_c_json(json!({
            "ok": true,
            "sessionId": s.id,
            "steamId": s.steam_id.to_string(),
            "interval": s.interval_secs,
            "confirmations": s.confirmations.iter().map(|c| json!({
                "type": c.confirmation_type,
                "message": c.message,
            })).collect::<Vec<_>>(),
        })),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_auth_submit_code(
    session_id: u64,
    code: *const c_char,
    code_type: u32,
) -> *mut c_char {
    let code = c_str_or_empty(code);
    match auth::submit_guard_code(session_id, &code, code_type) {
        Ok(()) => to_c_json(json!({"ok": true})),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_auth_poll(
    session_id: u64,
    steam_root: *const c_char,
    registry_vdf: *const c_char,
) -> *mut c_char {
    let Some(root_str) = c_str_opt(steam_root) else {
        return to_c_json(json!({"ok": false, "error": "missing_steam_root"}));
    };
    let root = PathBuf::from(root_str);
    let reg = c_str_opt(registry_vdf).map(PathBuf::from);
    match auth::poll_status(session_id) {
        Ok(PollOutcome::Pending {
            challenge_url,
            had_remote_interaction,
        }) => to_c_json(json!({
            "ok": true,
            "state": "pending",
            "challengeUrl": challenge_url,
            "hadInteraction": had_remote_interaction,
        })),
        Ok(PollOutcome::Expired(msg)) => to_c_json(json!({
            "ok": true,
            "state": "expired",
            "error": msg,
        })),
        Ok(PollOutcome::Approved {
            account,
            steam_id,
            refresh_token,
        }) => {
            let saved = match signin::save_login(&root, reg.as_deref(), &account, steam_id, &refresh_token)
            {
                Ok(saved) => saved,
                Err(err) => return to_c_json(json!({"ok": false, "error": err})),
            };
            match session::sign_in(&saved, "") {
                Ok(live) => to_c_json(json!({
                    "ok": true,
                    "state": "approved",
                    "account": live.account,
                    "steamId": live.steam_id.to_string(),
                })),
                Err(err) => to_c_json(json!({"ok": false, "error": err})),
            }
        }
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_auth_cancel(session_id: u64) {
    auth::remove_session(session_id);
}

#[no_mangle]
pub extern "C" fn md_stores_sign_out(
    steam_root: *const c_char,
    registry_vdf: *const c_char,
    clear_saved: bool,
) {
    session::sign_out();
    if clear_saved {
        if let Some(root_str) = c_str_opt(steam_root) {
            let reg = c_str_opt(registry_vdf).map(PathBuf::from);
            let _ = signin::clear_saved_login(Path::new(&root_str), reg.as_deref());
            offline::clear(Path::new(&root_str));
        }
    }
}

#[no_mangle]
pub extern "C" fn md_stores_load_library() -> *mut c_char {
    let Some(live) = session::current() else {
        return to_c_json(json!({"ok": false, "error": "not_signed_in"}));
    };
    match live.games() {
        Ok(games) => to_c_json(library::games_json(&games)),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_load_play_times() -> *mut c_char {
    let Some(live) = session::current() else {
        return to_c_json(json!({"ok": false, "error": "not_signed_in"}));
    };
    match live.play_times() {
        Ok(games) => to_c_json(json!({
            "ok": true,
            "games": games.iter().map(|g| json!({
                "appId": g.appid,
                "minutes": g.playtime_forever,
                "lastPlayed": g.last_playtime,
            })).collect::<Vec<_>>(),
        })),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_load_collections() -> *mut c_char {
    let Some(live) = session::current() else {
        return to_c_json(json!({"ok": false, "error": "not_signed_in"}));
    };
    match live.collections() {
        Ok(read) => to_c_json(collections::to_json(&read)),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

/// One batched ask for the installed games' public builds. `installed_json` is `[[app id, build in its manifest], ...]`.
#[no_mangle]
pub extern "C" fn md_stores_check_updates(installed_json: *const c_char) -> *mut c_char {
    let Some(live) = session::current() else {
        return to_c_json(json!({"ok": false, "error": "not_signed_in"}));
    };
    let Some(installed) = c_str_opt(installed_json)
        .and_then(|text| serde_json::from_str::<Vec<(u32, u64)>>(&text).ok())
    else {
        return to_c_json(json!({"ok": false, "error": "bad_request"}));
    };
    match update::check(&live, &installed) {
        Ok(found) => to_c_json(found),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_cdn_check() -> *mut c_char {
    let Some(live) = session::current() else {
        return to_c_json(json!({"ok": false, "error": "not_signed_in"}));
    };
    match live.cdn_latency() {
        Ok((host, ms)) => to_c_json(json!({"ok": true, "host": host, "ms": ms})),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn md_stores_install_app(
    app_id: u32,
    target_os: *const c_char,
    language: *const c_char,
    steam_root: *const c_char,
    library_host: *const c_char,
    library_guest: *const c_char,
    journal_dir: *const c_char,
    free_bytes: i64,
    progress_cb: Option<ProgressCallback>,
    progress_ctx: *mut c_void,
) -> *mut c_char {
    if session::current().is_none() {
        return to_c_json(json!({"ok": false, "error": "not_signed_in"}));
    }
    let (Some(steam_root), Some(library_host), Some(library_guest), Some(journal_dir)) = (
        c_str_opt(steam_root),
        c_str_opt(library_host),
        c_str_opt(library_guest),
        c_str_opt(journal_dir),
    ) else {
        return to_c_json(json!({"ok": false, "error": "missing_paths"}));
    };
    let os = match c_str_or_empty(target_os).to_ascii_lowercase().as_str() {
        "windows" => TargetOs::Windows,
        _ => TargetOs::Linux,
    };
    let language = c_str_opt(language).unwrap_or_else(|| "english".to_string());

    let cancel = Arc::new(AtomicBool::new(false));
    {
        let mut guard = ACTIVE_INSTALLS.lock().expect("active installs poisoned");
        let map = guard.get_or_insert_with(HashMap::new);
        if map.contains_key(&app_id) {
            return to_c_json(json!({"ok": false, "error": "already_installing"}));
        }
        map.insert(app_id, Arc::clone(&cancel));
    }
    let _guard = InstallGuard { app_id };

    let lib = LibraryRoot {
        host: PathBuf::from(&library_host),
        guest: library_guest,
    };
    let req = StartRequest {
        app_id,
        language,
        target_os: os,
        steam_root: PathBuf::from(&steam_root),
        game_library: lib.clone(),
        libraries: vec![lib],
        journal_dir: PathBuf::from(&journal_dir),
        ca_bundle_path: String::new(),
        max_workers: 12,
        process_workers: 4,
        free_bytes: u64::try_from(free_bytes).ok(),
    };
    let events = CallbackEvents {
        cb: progress_cb,
        ctx: progress_ctx as usize,
        last: std::sync::Mutex::new(None),
    };
    let saved = crate::steam::register::saved_progress(&req.game_library, req.app_id).unwrap_or((0, 0));
    if !install::wait_for_game(&crate::pause::GAMEPLAY, &cancel, &events, saved) {
        return to_c_json(json!({"ok": false, "error": "cancelled"}));
    }
    let Some(live) = session::current() else {
        return to_c_json(json!({"ok": false, "error": "not_signed_in"}));
    };
    to_c_json(install::run(&live, &req, &cancel, &events))
}

#[no_mangle]
pub extern "C" fn md_stores_cancel_install(app_id: u32) {
    if let Ok(guard) = ACTIVE_INSTALLS.lock() {
        if let Some(flag) = guard.as_ref().and_then(|m| m.get(&app_id)) {
            flag.store(true, Ordering::Relaxed);
        }
    }
}

/// Bytes a second every download shares, 0 for none; the downloads already running follow it too.
#[no_mangle]
pub extern "C" fn md_stores_set_download_limit(bytes_per_second: u64) {
    crate::rate_limit::DOWNLOAD_LIMIT.set(bytes_per_second);
}

/// From a game's launch to its end every download and update waits, as Steam's do with downloads during gameplay
/// off, and then goes on where it was.
#[no_mangle]
pub extern "C" fn md_stores_set_game_running(running: bool) {
    if crate::pause::GAMEPLAY.set(running) {
        crate::steam::log(if running {
            "downloads: paused while a game runs"
        } else {
            "downloads: the game ended, going on"
        });
    }
}

/// What the downloads moved since MetalDeck opened, all of them for app 0 or one game's: the bytes read from Steam's
/// servers and the bytes written to games' files. Either pointer may be null.
#[no_mangle]
pub extern "C" fn md_stores_traffic(app_id: u32, network: *mut u64, disk: *mut u64) {
    let traffic = if app_id == 0 {
        Some(&crate::traffic::DOWNLOADS)
    } else {
        crate::traffic::find(app_id)
    };
    let (read, wrote) = traffic.map_or((0, 0), |traffic| (traffic.network(), traffic.disk()));
    if !network.is_null() {
        unsafe { network.write(read) };
    }
    if !disk.is_null() {
        unsafe { disk.write(wrote) };
    }
}

#[no_mangle]
pub extern "C" fn md_stores_uninstall_app(
    app_id: u32,
    steam_root: *const c_char,
    library_host: *const c_char,
    library_guest: *const c_char,
) -> *mut c_char {
    let (Some(steam_root), Some(library_host), Some(library_guest)) = (
        c_str_opt(steam_root),
        c_str_opt(library_host),
        c_str_opt(library_guest),
    ) else {
        return to_c_json(json!({"ok": false, "error": "missing_paths"}));
    };
    let lib = LibraryRoot {
        host: PathBuf::from(&library_host),
        guest: library_guest,
    };
    match register::uninstall(
        app_id,
        Path::new(&steam_root),
        &lib,
        std::slice::from_ref(&lib),
        &|_, _, _| None,
    ) {
        Ok(report) => to_c_json(json!({
            "ok": true,
            "removedShared": report.removed_shared,
            "keptShared": report.kept_shared,
        })),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

#[no_mangle]
pub extern "C" fn md_stores_steam_prepare(
    app_id: u32,
    steam_root: *const c_char,
    registry_vdf: *const c_char,
    library_guest: *const c_char,
    language: *const c_char,
) -> *mut c_char {
    let (Some(steam_root), Some(library_guest)) = (c_str_opt(steam_root), c_str_opt(library_guest)) else {
        return to_c_json(json!({"ok": false, "error": "missing_paths"}));
    };
    let reg = c_str_opt(registry_vdf).map(PathBuf::from);
    let language = c_str_opt(language).unwrap_or_else(|| "english".to_string());
    match bridge::prepare(app_id, Path::new(&steam_root), reg.as_deref(), &library_guest, &language) {
        Ok(prepared) => to_c_json(json!({
            "ok": true,
            "owned": prepared.owned,
            "online": prepared.online,
            "playingBlocked": prepared.playing_blocked,
            "playingApp": prepared.playing_app,
        })),
        Err(err) => to_c_json(json!({"ok": false, "error": err})),
    }
}

/// Takes ownership of `fd`, one connection from a game, and answers it on its own thread.
#[no_mangle]
pub extern "C" fn md_stores_steam_serve(fd: i32) -> bool {
    use std::os::fd::FromRawFd;
    if fd < 0 {
        return false;
    }
    let stream = unsafe { std::os::unix::net::UnixStream::from_raw_fd(fd) };
    bridge::spawn_serve(stream)
}

#[no_mangle]
pub extern "C" fn md_stores_steam_set_playing(app_id: u32, take_over: bool) -> bool {
    bridge::set_playing(app_id, take_over)
}

#[no_mangle]
pub extern "C" fn md_stores_steam_end() {
    bridge::end();
}

#[cfg(test)]
mod progress_tests {
    use super::passes_progress;
    use std::time::{Duration, Instant};

    #[test]
    fn progress_passes_at_most_five_times_a_second_but_never_hides_a_new_phase_or_the_end() {
        let start = Instant::now();
        let last = (start, "downloading".to_string());
        assert!(passes_progress(None, start, "downloading", 1, 10));
        assert!(!passes_progress(Some(&last), start + Duration::from_millis(50), "downloading", 2, 10));
        assert!(passes_progress(Some(&last), start + Duration::from_millis(200), "downloading", 3, 10));
        assert!(passes_progress(Some(&last), start + Duration::from_millis(50), "verifying", 3, 10));
        assert!(passes_progress(Some(&last), start + Duration::from_millis(50), "downloading", 10, 10));
    }
}
