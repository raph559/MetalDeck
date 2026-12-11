//! One `nativeStart` run: plan, take over a half-finished client download, download the game's
//! depots into its library folder, install missing shared depots into their app's folder, then
//! register everything the way the Steam client does. The resume journal lives in the
//! caller-given journal directory and is removed once the game is registered.

use crate::steam::content_manifest::ContentManifest;
use crate::steam::depot_config::{app_journal_dir, DepotConfigStore};
use crate::steam::depot_downloader::{download_prepared, prepare_depot, DepotError, PreparedDepot};
use crate::pause::{Pause, GAMEPLAY};
use crate::steam::depot_writer::Installed;
use crate::steam::pb::ccontentserverdirectory::CContentServerDirectoryServerInfo;
use crate::steam::plan::{AppPlan, TargetOs};
use crate::steam::register::{self, InstalledDepot, LibraryRoot, SharedInstall, Takeover};
use crate::steam::session::Session;
use crate::steam::update;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub const PHASE_PREPARING: &str = "preparing";
pub const PHASE_RESUMING: &str = "resuming";
pub const PHASE_DOWNLOADING: &str = "downloading";
pub const PHASE_SHARED: &str = "shared";
pub const PHASE_REGISTERING: &str = "registering";
/// Between two reports of the phase in progress: a resumed depot's bytes found correct on disk, so the speed the app
/// measures over the phase starts again after them instead of counting them as fetched at once.
pub const PHASE_VERIFYING: &str = "verifying";
/// While a game runs (`pause::GAMEPLAY`): nothing is read or fetched until it ends, then the phase goes on.
pub const PHASE_WAITING: &str = "waiting";
pub const DEFAULT_MAX_WORKERS: usize = 16;
const PROGRESS_INTERVAL: Duration = Duration::from_millis(250);
const SAVE_INTERVAL: Duration = Duration::from_secs(2);
/// How long a run's end can wait on the thread that reports the pause.
const PAUSE_FOLLOW: Duration = Duration::from_millis(100);

pub struct StartRequest {
    pub app_id: u32,
    pub language: String,
    pub target_os: TargetOs,
    pub steam_root: PathBuf,
    pub game_library: LibraryRoot,
    pub libraries: Vec<LibraryRoot>,
    pub journal_dir: PathBuf,
    pub ca_bundle_path: String,
    pub max_workers: usize,
    pub process_workers: usize,
    /// The space the install may take, as the phone counts it (purgeable caches included); None skips the check.
    pub free_bytes: Option<u64>,
}

/// The bytes an install still has to write when they are more than the free space; files already in the game's
/// folder (a resumed or updated install) are written over in place.
pub fn space_shortfall(total: u64, present: u64, free: u64) -> Option<u64> {
    let to_write = total.saturating_sub(present);
    (to_write > free).then_some(to_write)
}

fn folder_bytes(path: &Path) -> u64 {
    let Ok(entries) = std::fs::read_dir(path) else { return 0 };
    entries
        .flatten()
        .map(|entry| match entry.file_type() {
            Ok(kind) if kind.is_dir() => folder_bytes(&entry.path()),
            Ok(kind) if kind.is_file() => entry.metadata().map(|m| m.len()).unwrap_or(0),
            _ => 0,
        })
        .sum()
}

/// Decode/write threads when the caller passes 0: half the cores, between 2 and 6.
pub fn default_process_workers() -> usize {
    std::thread::available_parallelism()
        .map(|n| n.get() / 2)
        .unwrap_or(2)
        .clamp(2, 6)
}

pub trait Events: Sync {
    fn progress(&self, done: u64, total: u64, phase: &str);
}

/// The resume journal of one app in one library: depots finished in another library are not on this one.
fn journal_for(root: &std::path::Path, app_id: u32, library_guest: &str) -> PathBuf {
    app_journal_dir(root, app_id).join(format!("{:08x}", crc32fast::hash(library_guest.trim_end_matches('/').as_bytes())))
}

fn fail(error: impl Into<String>) -> Value {
    json!({"ok": false, "error": error.into()})
}

fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// The app's plan with shared depots resolved. An app the account does not own is refused,
/// except a free one: `request_free_license` asks Steam for its license first (an install), else
/// it is planned as is (sizes for the UI).
pub fn build_plan(
    session: &Session,
    app_id: u32,
    language: &str,
    request_free_license: bool,
) -> Result<AppPlan, String> {
    build_plan_for_os(
        session,
        app_id,
        language,
        request_free_license,
        TargetOs::Windows,
    )
}

pub fn build_plan_for_os(
    session: &Session,
    app_id: u32,
    language: &str,
    request_free_license: bool,
    target_os: TargetOs,
) -> Result<AppPlan, String> {
    let appinfo = session
        .app_info(app_id)
        .ok_or_else(|| "appinfo unavailable".to_string())?;
    let mut library = session.library()?;
    if library.install_grant(app_id).is_none() {
        if !crate::steam::plan::is_free(&appinfo) {
            return Err("not_owned".to_string());
        }
        if request_free_license {
            if !session.request_free_license(app_id) {
                return Err("free_license_refused".to_string());
            }
            library = session.library()?;
            if !library.owns(app_id) {
                return Err("not_owned".to_string());
            }
        }
    }
    // An app planned without its license (a free one, for sizes) has no granted depots to go by.
    let owned_depots = library.install_grant(app_id);
    let mut plan = crate::steam::plan::plan_app_for_os(
        app_id,
        &appinfo,
        &library.owned_apps,
        owned_depots,
        language,
        target_os,
    )?;
    crate::steam::plan::resolve_shared(&mut plan, &|from| session.app_info(from))?;
    Ok(plan)
}

struct Progress<'a> {
    events: &'a dyn Events,
    total: AtomicU64,
    base: AtomicU64,
    phase: Mutex<&'static str>,
    last: Mutex<Instant>,
    /// Records the bytes done in the app manifest, for a download stopped before it finishes.
    save: OnceLock<Box<dyn Fn(u64) + Send + Sync + 'a>>,
    saved: Mutex<Instant>,
    latest: AtomicU64,
    /// The bytes done as last reported, which a report of the pause repeats.
    shown: AtomicU64,
    /// Held while a game runs: the download waits and says so.
    pause: &'a Pause,
}

impl<'a> Progress<'a> {
    fn new(events: &'a dyn Events) -> Self {
        Self {
            events,
            total: AtomicU64::new(0),
            base: AtomicU64::new(0),
            phase: Mutex::new(PHASE_PREPARING),
            last: Mutex::new(Instant::now() - PROGRESS_INTERVAL),
            save: OnceLock::new(),
            saved: Mutex::new(Instant::now() - SAVE_INTERVAL),
            latest: AtomicU64::new(0),
            shown: AtomicU64::new(0),
            pause: &GAMEPLAY,
        }
    }

    fn save(&self, done: u64, force: bool) {
        self.latest.store(done, Ordering::Relaxed);
        let Some(save) = self.save.get() else { return };
        {
            let mut saved = self.saved.lock().expect("progress poisoned");
            if !force && saved.elapsed() < SAVE_INTERVAL {
                return;
            }
            *saved = Instant::now();
        }
        save(done);
    }

    fn phase(&self, phase: &'static str) {
        *self.phase.lock().expect("phase poisoned") = phase;
        self.emit(self.base.load(Ordering::Relaxed), true);
    }

    fn resume(&self, done: u64, total: u64) {
        self.total.store(total, Ordering::Relaxed);
        *self.phase.lock().expect("phase poisoned") = PHASE_RESUMING;
        self.emit(done, true);
    }

    fn is_resuming(&self) -> bool {
        *self.phase.lock().expect("phase poisoned") == PHASE_RESUMING
    }

    /// One report at a time, so the last one says whether a game holds the download.
    fn emit(&self, done: u64, force: bool) {
        let mut last = self.last.lock().expect("progress poisoned");
        if !force && last.elapsed() < PROGRESS_INTERVAL {
            return;
        }
        *last = Instant::now();
        let phase = *self.phase.lock().expect("phase poisoned");
        // Registering goes on while a game runs: it only writes the app's manifests.
        let phase = if phase != PHASE_REGISTERING && self.pause.held() { PHASE_WAITING } else { phase };
        let total = self.total.load(Ordering::Relaxed);
        self.shown.store(done, Ordering::Relaxed);
        self.events.progress(done, total, phase);
    }

    /// Reports the pause as a game starts and as it ends, until `finished`.
    fn follow_pause(&self, finished: &AtomicBool) {
        let mut held = false;
        while !finished.load(Ordering::Relaxed) {
            let now = self.pause.wait_change(held, PAUSE_FOLLOW);
            if now != held && !finished.load(Ordering::Relaxed) {
                held = now;
                self.emit(self.shown.load(Ordering::Relaxed), true);
            }
        }
    }



    /// Progress inside one depot: `done` bytes of it on top of what earlier depots finished.
    fn depot(&self, done: u64) {
        let done = self.base.load(Ordering::Relaxed) + done;
        self.emit(done, false);
        self.save(done, false);
    }

    fn finish_depot(&self, bytes: u64) {
        self.base.fetch_add(bytes, Ordering::Relaxed);
        let done = self.base.load(Ordering::Relaxed);
        self.emit(done, true);
        self.save(done, true);
    }

    /// A stopped download keeps its unfinished manifest with how far it got, so the library lists it as paused
    /// and the files already written stay counted; removing the download is an uninstall.
    fn stopped(&self) {
        self.save(self.latest.load(Ordering::Relaxed), true);
    }

    /// Bytes complete before the phase starts (depots the journal has as finished), reported with its first line.
    fn credit(&self, bytes: u64) {
        self.base.fetch_add(bytes, Ordering::Relaxed);
    }

    fn on_disk(&self, bytes: u64, next: &'static str) {
        let was_resuming = self.is_resuming();
        if !was_resuming && bytes == 0 {
            return;
        }
        let done = self.base.load(Ordering::Relaxed) + bytes;
        if was_resuming {
            *self.phase.lock().expect("phase poisoned") = next;
            self.emit(done, true);
        } else {
            let phase = std::mem::replace(&mut *self.phase.lock().expect("phase poisoned"), PHASE_VERIFYING);
            self.emit(done, true);
            *self.phase.lock().expect("phase poisoned") = phase;
            self.emit(done, true);
        }
        self.save(done, true);
    }
}

/// `done` of `total` as the same share of `of`.
fn share(done: u64, total: u64, of: u64) -> u64 {
    if total == 0 {
        return 0;
    }
    (u128::from(done.min(total)) * u128::from(of) / u128::from(total)) as u64
}

/// A depot's progress: `write_depot` first reports the bytes it found correct on disk, then the bytes it fetches.
fn depot_reporter<'p, 'a>(progress: &'p Progress<'a>, phase: &'static str) -> impl Fn(u64) + Sync + use<'p, 'a> {
    let first = AtomicBool::new(true);
    move |done| {
        if first.swap(false, Ordering::Relaxed) {
            progress.on_disk(done, phase);
        } else {
            progress.depot(done);
        }
    }
}

fn servers_for(
    servers: &[CContentServerDirectoryServerInfo],
    app_id: u32,
) -> Vec<CContentServerDirectoryServerInfo> {
    servers
        .iter()
        .filter(|s| s.allowed_app_ids.is_empty() || s.allowed_app_ids.contains(&app_id))
        .cloned()
        .collect()
}

/// A download asked for while a game runs waits for the game's end before anything else, the Steam session it would
/// use included: the end of the game may reopen the session. False when it was stopped meanwhile. Once a download has
/// its depots prepared it needs only the CDN, so it waits between depots and inside the writer (`pause`).
pub fn wait_for_game(pause: &Pause, cancel: &AtomicBool, events: &dyn Events, saved: (u64, u64)) -> bool {
    if pause.held() {
        events.progress(saved.0, saved.1, PHASE_WAITING);
        pause.wait(cancel);
    }
    !cancel.load(Ordering::Relaxed)
}

pub fn run(
    session: &Session,
    req: &StartRequest,
    cancel: &AtomicBool,
    events: &dyn Events,
) -> Value {
    let progress = Progress::new(events);
    let finished = AtomicBool::new(false);
    std::thread::scope(|scope| {
        scope.spawn(|| progress.follow_pause(&finished));
        let result = run_with(session, req, cancel, &progress);
        finished.store(true, Ordering::Relaxed);
        result
    })
}

fn run_with(session: &Session, req: &StartRequest, cancel: &AtomicBool, progress: &Progress<'_>) -> Value {
    if let Some((done, total)) = register::saved_progress(&req.game_library, req.app_id) {
        progress.resume(done, total);
    } else {
        progress.phase(PHASE_PREPARING);
    }
    let log = |line: &str| crate::steam::log(line);
    let cancelled = || cancel.load(Ordering::Relaxed);

    let plan = match build_plan_for_os(session, req.app_id, &req.language, true, req.target_os) {
        Ok(plan) => plan,
        Err(err) => return fail(err),
    };
    if cancelled() {
        return fail("cancelled");
    }
    if req.game_library.host == req.steam_root {
        if let Err(err) = register::ensure_default_library(&req.steam_root, &req.game_library.guest)
        {
            return fail(format!("libraryfolders: {err}"));
        }
    }
    // Checked before takeover, which removes a half-finished client download's staging.
    if !register::library_registered(&req.steam_root, &req.game_library.guest) {
        return fail("library_not_in_libraryfolders");
    }
    let adopted = register::adopt_staged(&req.game_library, req.app_id, &plan.install_dir);
    if adopted > 0 {
        log(&format!("adopted {adopted} file(s) the client had staged"));
    }
    let takeover = match register::takeover(&req.game_library, req.app_id, plan.build_id) {
        Ok(t) => t,
        Err(err) => return fail(format!("takeover: {err}")),
    };
    log(&format!(
        "start app={} build={} depots={} shared={} takeover={takeover:?}",
        req.app_id,
        plan.build_id,
        plan.depots.len(),
        plan.shared.len()
    ));
    let mut journal =
        DepotConfigStore::load(journal_for(&req.journal_dir, req.app_id, &req.game_library.guest), plan.build_id);
    if takeover == Takeover::AlreadyInstalled {
        // A run that wrote the app manifest may have stopped before the library index: finish it.
        match register::update_libraryfolders(
            &req.steam_root,
            &req.game_library.guest,
            req.app_id,
            true,
        ) {
            Ok(0) => return fail("library_not_in_libraryfolders"),
            Ok(_) => {}
            Err(err) => return fail(format!("libraryfolders: {err}")),
        }
        journal.discard();
        return json!({"ok": true, "alreadyInstalled": true});
    }
    let updating = takeover == Takeover::Update;
    // Read before the update rewrites the manifest: the files these builds listed are what a new build may drop.
    let before = if updating {
        update::installed_manifests(&req.game_library, req.app_id)
    } else {
        Vec::new()
    };
    let finished_at_start = updating && update::finished_install(&req.game_library, req.app_id);
    if takeover == Takeover::TookOver {
        journal.discard();
    }

    let Some(all_servers) = session.cdn_servers() else {
        return fail("CDN server request failed");
    };
    let game_servers = servers_for(&all_servers, req.app_id);

    let mut game_depots: Vec<(PreparedDepot, u32)> = Vec::new();
    for depot in &plan.depots {
        match prepare_depot(
            session,
            &game_servers,
            Some(&journal),
            &req.ca_bundle_path,
            req.app_id,
            depot.depot_id,
            depot.manifest_id,
            cancel,
        ) {
            Ok(prepared) => game_depots.push((prepared, depot.dlc_app_id)),
            Err(DepotError::AccessDenied(id)) if depot.dlc_app_id != 0 => {
                log(&format!("skipping DLC depot {id}: access denied"));
            }
            Err(err) => return fail(err.message()),
        }
    }
    let now: Vec<(u32, u64)> = game_depots.iter().map(|(p, _)| (p.depot_id, p.manifest_id)).collect();
    let installed_before = if updating {
        let fetched = update::fetch_installed(
            session, &game_servers, &journal, &req.ca_bundle_path, req.app_id, &before, &now, cancel, &log,
        );
        match fetched {
            Ok(old) => old,
            Err(err) => return fail(err.message()),
        }
    } else {
        Vec::new()
    };

    let mut shared_jobs: Vec<(PreparedDepot, SharedInstall)> = Vec::new();
    let mut shared_present: Vec<(u32, u32)> = Vec::new();
    let mut shared_present_libraries: Vec<(u32, register::LibraryRoot)> = Vec::new();
    for shared in &plan.shared {
        let library =
            register::shared_app_library(shared.from_app_id, &req.steam_root, &req.libraries);
        let installed = crate::steam::kv::parse_file(&library.acf_path(shared.from_app_id))
            .and_then(|acf| register::installed_manifest(&acf, shared.depot_id));
        if installed == Some(shared.manifest_id) {
            shared_present.push((shared.depot_id, shared.from_app_id));
            shared_present_libraries.push((shared.from_app_id, library));
            continue;
        }
        let servers = servers_for(&all_servers, shared.from_app_id);
        let prepared = match prepare_depot(
            session,
            &servers,
            Some(&journal),
            &req.ca_bundle_path,
            shared.from_app_id,
            shared.depot_id,
            shared.manifest_id,
            cancel,
        ) {
            Ok(p) => p,
            Err(DepotError::AccessDenied(id)) => {
                log(&format!("skipping shared depot {id}: access denied"));
                continue;
            }
            Err(err) => return fail(err.message()),
        };
        let install = SharedInstall {
            depot_id: shared.depot_id,
            from_app_id: shared.from_app_id,
            from_name: shared.from_name.clone(),
            from_install_dir: shared.from_install_dir.clone(),
            from_build_id: shared.from_build_id,
            manifest_id: shared.manifest_id,
            size: prepared.manifest.metadata.cb_disk_original.max(shared.size),
            install_script: register::install_script_path(&prepared.manifest),
            library,
        };
        shared_jobs.push((prepared, install));
    }

    let depot_bytes =
        |p: &PreparedDepot| crate::steam::depot_writer::depot_total_bytes(&p.manifest);
    let total: u64 = game_depots.iter().map(|(p, _)| depot_bytes(p)).sum::<u64>()
        + shared_jobs.iter().map(|(p, _)| depot_bytes(p)).sum::<u64>();
    if let Some(free) = req.free_bytes {
        let present = folder_bytes(&req.game_library.common_dir(&plan.install_dir));
        if let Some(needed) = space_shortfall(total, present, free) {
            log(&format!("not enough space: {needed} bytes to write, {free} free"));
            return fail(format!("not_enough_space:{needed}:{free}"));
        }
    }

    let max_workers = if req.max_workers == 0 {
        DEFAULT_MAX_WORKERS
    } else {
        req.max_workers
    };
    let process_workers = if req.process_workers == 0 {
        default_process_workers()
    } else {
        req.process_workers
    };
    let ca = req.ca_bundle_path.as_str();

    let started = if updating {
        register::begin_update_acf(&req.game_library, &plan)
    } else {
        register::write_started_acf(&req.game_library, &plan, session.steam_id, now_unix())
    };
    if let Err(err) = started {
        return fail(format!("app manifest: {err}"));
    }
    let (library, app_id, to_download) = (req.game_library.clone(), req.app_id, plan.download_bytes());
    let _ = progress.save.set(Box::new(move |done| {
        let _ = register::record_downloaded(&library, app_id, share(done, total, to_download));
    }));
    let holds_installed = updating && update::installed_on_disk(finished_at_start, journal.update_from(), &before);
    if updating && finished_at_start && !journal.set_update_from(&before) {
        log("update: the build it starts from is not recorded, so a stopped run reads every file again");
    }
    let contested = if holds_installed {
        let lists: Vec<(u32, &ContentManifest)> = game_depots
            .iter()
            .map(|(p, _)| p)
            .chain(&installed_before)
            .map(|p| (p.depot_id, &p.manifest))
            .collect();
        update::contested_paths(&lists)
    } else {
        Default::default()
    };
    if updating {
        log(&format!(
            "update: installed build on disk={holds_installed} finished_at_start={finished_at_start} \
installed_manifests={} contested_paths={}",
            installed_before.len(),
            contested.len()
        ));
    }
    // A depot the update leaves as it was counts as done, as one a stopped run finished does.
    for (depot, manifest) in update::unchanged_depots(&before, &now, holds_installed) {
        journal.finish_depot(depot, manifest);
    }
    for (prepared, _) in &game_depots {
        if journal.is_installed(prepared.depot_id, prepared.manifest_id) {
            progress.credit(depot_bytes(prepared));
        }
    }
    let saved_bytes = register::saved_progress(&req.game_library, req.app_id)
        .map(|(done, of)| share(done, of, total))
        .unwrap_or(0);
    let credited = progress.base.load(Ordering::Relaxed);
    if saved_bytes > 0 || (!updating && credited > 0) {
        let resumed = saved_bytes.max(credited);
        progress.latest.store(resumed, Ordering::Relaxed);
        progress.resume(resumed, total);
    } else {
        progress.total.store(total, Ordering::Relaxed);
        progress.phase(PHASE_DOWNLOADING);
    }
    let game_dir = req.game_library.common_dir(&plan.install_dir);
    for (prepared, _) in &game_depots {
        if journal.is_installed(prepared.depot_id, prepared.manifest_id) {
            continue;
        }
        progress.pause.wait(cancel);
        if cancelled() {
            progress.stopped();
            return fail("cancelled");
        }
        journal.begin_depot(prepared.depot_id);
        let report = depot_reporter(progress, PHASE_DOWNLOADING);
        let installed = installed_before
            .iter()
            .find(|old| holds_installed && old.depot_id == prepared.depot_id)
            .map(|old| Installed {
                manifest: &old.manifest,
                contested: &contested,
                resumed: !finished_at_start,
            });
        let outcome = download_prepared(
            prepared,
            &game_servers,
            &game_dir,
            ca,
            max_workers,
            process_workers,
            req.free_bytes,
            crate::traffic::game(req.app_id),
            installed,
            cancel,
            &report,
            &log,
        );
        if outcome.cancelled {
            progress.stopped();
            return fail("cancelled");
        }
        if let Some(err) = outcome.error {
            return fail(format!("depot {}: {err}", prepared.depot_id));
        }
        journal.finish_depot(prepared.depot_id, prepared.manifest_id);
        progress.finish_depot(depot_bytes(prepared));
    }

    // The journal belongs to the game's library; a shared depot written to another library is
    // checked on disk instead (only missing or wrong chunks are fetched).
    let recorded: Vec<bool> = shared_jobs
        .iter()
        .map(|(prepared, install)| {
            install.library.guest.trim_end_matches('/') == req.game_library.guest.trim_end_matches('/')
                && journal.is_installed(prepared.depot_id, prepared.manifest_id)
        })
        .collect();
    for ((prepared, _), &done) in shared_jobs.iter().zip(&recorded) {
        if done {
            progress.credit(depot_bytes(prepared));
        }
    }
    if recorded.iter().any(|&done| !done) && !progress.is_resuming() {
        progress.phase(PHASE_SHARED);
    }
    for ((prepared, install), &done) in shared_jobs.iter().zip(&recorded) {
        if !done {
            progress.pause.wait(cancel);
        }
        if cancelled() {
            progress.stopped();
            return fail("cancelled");
        }
        if done {
            continue;
        }
        let servers = servers_for(&all_servers, install.from_app_id);
        let target = install.library.common_dir(&install.from_install_dir);
        journal.begin_depot(prepared.depot_id);
        let report = depot_reporter(progress, PHASE_SHARED);
        let outcome = download_prepared(
            prepared,
            &servers,
            &target,
            ca,
            max_workers,
            process_workers,
            req.free_bytes,
            crate::traffic::game(req.app_id),
            None,
            cancel,
            &report,
            &log,
        );
        if outcome.cancelled {
            progress.stopped();
            return fail("cancelled");
        }
        if let Some(err) = outcome.error {
            return fail(format!("shared depot {}: {err}", prepared.depot_id));
        }
        journal.finish_depot(prepared.depot_id, prepared.manifest_id);
        progress.finish_depot(depot_bytes(prepared));
    }

    progress.phase(PHASE_REGISTERING);
    if updating {
        let removed = update::remove_dropped(&installed_before, &game_depots, &game_dir);
        log(&format!("update: {removed} file(s) the new build dropped removed"));
        if cancelled() {
            progress.stopped();
            return fail("cancelled");
        }
    }
    let now = now_unix();
    let owner = session.steam_id;
    for (_, install) in &shared_jobs {
        if let Err(err) = register::register_shared_depot(install, owner, now) {
            return fail(format!("register shared depot: {err}"));
        }
        if let Err(err) = register::update_libraryfolders(
            &req.steam_root,
            &install.library.guest,
            install.from_app_id,
            true,
        ) {
            return fail(format!("libraryfolders: {err}"));
        }
    }
    // A shared app already installed may still be missing from its library's index (an earlier
    // run stopped between its manifest and the index); the update is idempotent.
    for (from_app_id, library) in &shared_present_libraries {
        if let Err(err) =
            register::update_libraryfolders(&req.steam_root, &library.guest, *from_app_id, true)
        {
            return fail(format!("libraryfolders: {err}"));
        }
    }
    let installed: Vec<InstalledDepot> = game_depots
        .iter()
        .map(|(p, dlc)| InstalledDepot {
            depot_id: p.depot_id,
            manifest_id: p.manifest_id,
            size: p.manifest.metadata.cb_disk_original,
            dlc_app_id: *dlc,
        })
        .collect();
    let scripts: Vec<(u32, String)> = game_depots
        .iter()
        .filter_map(|(p, _)| register::install_script_path(&p.manifest).map(|s| (p.depot_id, s)))
        .collect();
    let mut shared_list: Vec<(u32, u32)> = shared_jobs
        .iter()
        .map(|(_, s)| (s.depot_id, s.from_app_id))
        .collect();
    shared_list.extend(shared_present);
    shared_list.sort_unstable();
    let downloaded = game_depots
        .iter()
        .map(|(p, _)| p.manifest.metadata.cb_disk_compressed)
        .sum::<u64>()
        + shared_jobs
            .iter()
            .map(|(p, _)| p.manifest.metadata.cb_disk_compressed)
            .sum::<u64>();
    let staged = installed.iter().map(|d| d.size).sum::<u64>()
        + shared_jobs.iter().map(|(_, s)| s.size).sum::<u64>();
    let registration = register::GameRegistration {
        plan: &plan,
        owner_steam_id: owner,
        depots: &installed,
        shared: &shared_list,
        install_scripts: &scripts,
        bytes_downloaded: downloaded,
        bytes_staged: staged,
        now,
    };
    if let Err(err) = register::write_game_acf(&req.game_library, &registration) {
        return fail(format!("app manifest: {err}"));
    }
    match register::update_libraryfolders(&req.steam_root, &req.game_library.guest, req.app_id, true)
    {
        Ok(0) => return fail("library_not_in_libraryfolders"),
        Ok(_) => {}
        Err(err) => return fail(format!("libraryfolders: {err}")),
    }
    journal.discard();
    progress.emit(total, true);
    log(&format!(
        "installed app={} build={} bytes={total} downloaded={downloaded}",
        req.app_id, plan.build_id
    ));
    json!({"ok": true, "alreadyInstalled": false})
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Recorder(Mutex<Vec<(u64, u64, String)>>);

    impl Events for Recorder {
        fn progress(&self, done: u64, total: u64, phase: &str) {
            self.0.lock().unwrap().push((done, total, phase.to_string()));
        }
    }

    fn seen(recorder: &Recorder) -> Vec<(u64, u64, String)> {
        recorder.0.lock().unwrap().clone()
    }

    #[test]
    fn an_install_that_does_not_fit_is_refused_with_what_it_still_writes() {
        assert_eq!(space_shortfall(1000, 0, 999), Some(1000));
        assert_eq!(space_shortfall(1000, 0, 1000), None);
        assert_eq!(space_shortfall(1000, 400, 599), Some(600));
        assert_eq!(space_shortfall(1000, 1500, 0), None);
    }

    #[test]
    fn finished_depots_count_before_the_phase_starts() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let progress = Progress::new(&recorder);
        progress.total.store(1000, Ordering::Relaxed);
        progress.credit(400);
        assert!(seen(&recorder).is_empty());
        progress.phase(PHASE_DOWNLOADING);
        assert_eq!(seen(&recorder), vec![(400, 1000, PHASE_DOWNLOADING.to_string())]);
    }

    #[test]
    fn bytes_found_on_disk_come_in_a_phase_of_their_own() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let progress = Progress::new(&recorder);
        progress.total.store(1000, Ordering::Relaxed);
        progress.credit(400);
        progress.phase(PHASE_DOWNLOADING);
        progress.on_disk(100, PHASE_DOWNLOADING);
        assert_eq!(
            seen(&recorder),
            vec![
                (400, 1000, PHASE_DOWNLOADING.to_string()),
                (500, 1000, PHASE_VERIFYING.to_string()),
                (500, 1000, PHASE_DOWNLOADING.to_string()),
            ]
        );
    }

    #[test]
    fn resuming_holds_saved_progress_until_files_on_disk_are_verified() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let saved = Mutex::new(Vec::new());
        let progress = Progress::new(&recorder);
        let _ = progress.save.set(Box::new(|done| saved.lock().unwrap().push(done)));
        progress.resume(830, 1000);
        progress.latest.store(830, Ordering::Relaxed);
        progress.on_disk(830, PHASE_DOWNLOADING);
        assert_eq!(
            seen(&recorder),
            vec![
                (830, 1000, PHASE_RESUMING.to_string()),
                (830, 1000, PHASE_DOWNLOADING.to_string()),
            ]
        );
        assert_eq!(*saved.lock().unwrap(), vec![830]);
    }

    #[test]
    fn resuming_leaves_resuming_even_when_nothing_verifies_on_disk() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let progress = Progress::new(&recorder);
        progress.resume(500, 1000);
        progress.on_disk(0, PHASE_DOWNLOADING);
        assert_eq!(
            seen(&recorder),
            vec![
                (500, 1000, PHASE_RESUMING.to_string()),
                (0, 1000, PHASE_DOWNLOADING.to_string()),
            ]
        );
    }

    #[test]
    fn stopping_while_resuming_keeps_the_saved_progress() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let saved = Mutex::new(Vec::new());
        let progress = Progress::new(&recorder);
        let _ = progress.save.set(Box::new(|done| saved.lock().unwrap().push(done)));
        progress.latest.store(830, Ordering::Relaxed);
        progress.resume(830, 1000);
        progress.stopped();
        assert_eq!(*saved.lock().unwrap(), vec![830]);
    }

    #[test]
    fn progress_is_saved_now_and_then_and_at_each_finished_depot() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let saved = Mutex::new(Vec::new());
        let progress = Progress::new(&recorder);
        let _ = progress.save.set(Box::new(|done| saved.lock().unwrap().push(done)));
        progress.total.store(1000, Ordering::Relaxed);
        progress.phase(PHASE_DOWNLOADING);
        progress.depot(100);
        progress.depot(200);
        progress.finish_depot(300);
        progress.depot(50);
        assert_eq!(*saved.lock().unwrap(), vec![100, 300]);
    }

    #[test]
    fn a_stop_saves_how_far_the_download_got() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let saved = Mutex::new(Vec::new());
        let progress = Progress::new(&recorder);
        let _ = progress.save.set(Box::new(|done| saved.lock().unwrap().push(done)));
        progress.total.store(1000, Ordering::Relaxed);
        progress.phase(PHASE_DOWNLOADING);
        progress.depot(100);
        progress.depot(250);
        progress.stopped();
        assert_eq!(*saved.lock().unwrap(), vec![100, 250]);
    }

    #[test]
    fn a_share_of_the_bytes_scales_without_overflow() {
        assert_eq!(share(250, 1000, 400), 100);
        assert_eq!(share(5, 0, 400), 0);
        assert_eq!(share(u64::MAX / 2, u64::MAX, 1000), 499);
    }

    fn own_pause() -> &'static Pause {
        Box::leak(Box::new(Pause::new()))
    }

    fn wait_until(what: impl Fn() -> bool) {
        let started = Instant::now();
        while !what() {
            assert!(started.elapsed() < Duration::from_secs(5), "timed out");
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    #[test]
    fn a_game_holds_the_download_and_its_end_lets_it_go_on() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let mut progress = Progress::new(&recorder);
        let pause = own_pause();
        progress.pause = pause;
        progress.total.store(1000, Ordering::Relaxed);
        progress.phase(PHASE_DOWNLOADING);
        progress.finish_depot(400);
        let finished = AtomicBool::new(false);
        let cancel = AtomicBool::new(false);
        std::thread::scope(|scope| {
            scope.spawn(|| progress.follow_pause(&finished));
            pause.set(true);
            wait_until(|| seen(&recorder).len() == 3);
            // The depot's next step waits for the game, as the writer's readers do.
            let step = scope.spawn(|| {
                let started = Instant::now();
                progress.pause.wait(&cancel);
                (!cancel.load(Ordering::Relaxed), started.elapsed())
            });
            std::thread::sleep(Duration::from_millis(300));
            pause.set(false);
            let (goes_on, waited) = step.join().unwrap();
            assert!(goes_on);
            assert!(waited >= Duration::from_millis(250), "{waited:?}");
            wait_until(|| seen(&recorder).len() == 4);
            finished.store(true, Ordering::Relaxed);
        });
        assert_eq!(
            seen(&recorder),
            vec![
                (0, 1000, PHASE_DOWNLOADING.to_string()),
                (400, 1000, PHASE_DOWNLOADING.to_string()),
                (400, 1000, PHASE_WAITING.to_string()),
                (400, 1000, PHASE_DOWNLOADING.to_string()),
            ]
        );
    }

    #[test]
    fn a_download_that_starts_during_a_game_waits_from_its_first_report() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let mut progress = Progress::new(&recorder);
        progress.pause = own_pause();
        progress.pause.set(true);
        progress.phase(PHASE_PREPARING);
        progress.phase(PHASE_REGISTERING);
        assert_eq!(
            seen(&recorder),
            vec![(0, 0, PHASE_WAITING.to_string()), (0, 0, PHASE_REGISTERING.to_string())],
            "registering goes on: it only writes the app's manifests"
        );
    }

    #[test]
    fn a_download_asked_for_during_a_game_says_so_and_starts_when_it_ends() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let pause = own_pause();
        assert!(wait_for_game(pause, &AtomicBool::new(false), &recorder, (0, 0)));
        assert!(seen(&recorder).is_empty(), "no game: nothing to say");
        pause.set(true);
        let ender = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(300));
            pause.set(false);
        });
        let started = Instant::now();
        assert!(wait_for_game(pause, &AtomicBool::new(false), &recorder, (400, 1000)));
        ender.join().unwrap();
        assert!(started.elapsed() >= Duration::from_millis(250), "{:?}", started.elapsed());
        assert_eq!(seen(&recorder), vec![(400, 1000, PHASE_WAITING.to_string())]);
    }

    #[test]
    fn a_stop_reaches_a_download_waiting_for_a_game() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let pause = own_pause();
        pause.set(true);
        let cancel: &'static AtomicBool = Box::leak(Box::new(AtomicBool::new(false)));
        let stopper = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(100));
            cancel.store(true, Ordering::Relaxed);
        });
        let started = Instant::now();
        assert!(!wait_for_game(pause, cancel, &recorder, (0, 0)));
        stopper.join().unwrap();
        assert!(started.elapsed() < Duration::from_secs(2), "{:?}", started.elapsed());
    }

    #[test]
    fn nothing_on_disk_keeps_the_phase() {
        let recorder = Recorder(Mutex::new(Vec::new()));
        let progress = Progress::new(&recorder);
        progress.total.store(1000, Ordering::Relaxed);
        progress.phase(PHASE_SHARED);
        progress.on_disk(0, PHASE_SHARED);
        assert!(seen(&recorder).iter().all(|(_, _, phase)| phase == PHASE_SHARED));
    }
}
