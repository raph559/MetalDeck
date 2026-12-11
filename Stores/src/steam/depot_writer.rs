//! Writes one depot's files in place under the target folder, the way the Steam client lays them
//! out: no temp files, no space reservation (`fallocate`/zero-fill are slow on Android's FUSE
//! storage), each file trimmed to its exact size with `set_len` once its last chunk lands.
//!
//! Chunk bodies come from the shared fetch core (`crate::fetch_core`), which owns the adaptive
//! request window, host rotation and retries; this module is the sink (decrypt, decompress,
//! Adler-32 check, positioned write). A chunk that appears several times in the manifest is
//! fetched once and written to every place it belongs. On resume, chunks already on disk are
//! read back and checked before anything is fetched. An update takes the chunks the installed
//! build already has at the same place as written, as the Steam client does, and reads the rest.

use crate::fetch_core::{run_fetch, FetchItem, FetchOptions, FetchSink, SinkError};
use crate::pause::Pause;
use crate::steam::cdn;
use crate::steam::content_manifest::{ChunkData, ContentManifest, FileMapping};
use crate::steam::depot_chunk::{process_depot_chunk, steam_adler_hash, ChunkFormat};
use crate::steam::pb::ccontentserverdirectory::CContentServerDirectoryServerInfo;
use crate::steam::update::same_name;
use sha1::{Digest, Sha1};
use std::collections::{HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub const DEPOT_FILE_FLAG_EXECUTABLE: u32 = 32;
pub const DEPOT_FILE_FLAG_DIRECTORY: u32 = 64;
/// Chunks per fetch-core run. Every chunk carries one URL per CDN host, so batches bound memory on
/// very large depots.
pub const FETCH_BATCH_ITEMS: usize = 8192;
/// Above this many open files a written file's handle is closed and reopened on its next chunk.
pub const MAX_OPEN_FILES: usize = 256;
pub const CHUNK_TIMEOUT: Duration = Duration::from_secs(60);
const FREE_SPACE_MARGIN_BYTES: u64 = 64 * 1024 * 1024;

pub struct DepotWriteRequest<'a> {
    /// Filenames already decrypted (see `ContentManifest::decrypt_filenames`).
    pub manifest: &'a ContentManifest,
    pub depot_key: &'a [u8],
    pub servers: &'a [CContentServerDirectoryServerInfo],
    pub target_dir: &'a Path,
    pub ca_bundle_path: &'a str,
    pub max_workers: usize,
    pub process_workers: usize,
    /// The free space the platform gives the install, checked instead of statvfs. iOS frees purgeable space as
    /// an app writes, which statvfs doesn't count, so it can report far less than the install will get.
    pub free_bytes: Option<u64>,
    /// Where the bytes read and written count: the game's downloads.
    pub traffic: &'static crate::traffic::Traffic,
    /// For an update, the build on disk; None reads back every chunk a file on disk should have.
    pub installed: Option<Installed<'a>>,
    /// While it holds, nothing is read back or fetched.
    pub pause: &'static Pause,
}

/// What an update knows of the build on disk for one depot.
#[derive(Clone, Copy, Debug)]
pub struct Installed<'a> {
    /// The installed build's manifest of this depot, filenames decrypted.
    pub manifest: &'a ContentManifest,
    /// Paths, as `same_name` gives them, that another depot of the game lists too, before or now: which depot's
    /// bytes are on disk is not known, so they are read.
    pub contested: &'a HashSet<String>,
    /// An earlier run of this update stopped part way. It wrote only chunks the update changes, so a file with one is
    /// read whole and a file without one is left as it is.
    pub resumed: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DepotWriteOutcome {
    /// Bytes of the depot that are complete on disk (verified + written).
    pub bytes_done: u64,
    /// Of those, bytes that were already correct on disk.
    pub bytes_verified: u64,
    pub error: Option<String>,
    pub cancelled: bool,
}

impl DepotWriteOutcome {
    pub fn ok(&self) -> bool {
        self.error.is_none() && !self.cancelled
    }

    fn fail(error: impl Into<String>) -> Self {
        Self {
            error: Some(error.into()),
            ..Default::default()
        }
    }
}

pub fn path_is_safe(rel: &str) -> bool {
    if rel.is_empty() || rel.starts_with('/') || rel.starts_with('\\') {
        return false;
    }
    let path = Path::new(rel);
    !path.is_absolute()
        && path
            .components()
            .all(|c| matches!(c, Component::Normal(_) | Component::CurDir))
}

pub fn depot_total_bytes(manifest: &ContentManifest) -> u64 {
    manifest
        .files
        .iter()
        .filter(|f| is_regular(f.flags, &f.linktarget))
        .map(|f| f.size)
        .sum()
}

fn is_regular(flags: u32, linktarget: &str) -> bool {
    linktarget.is_empty() && (flags & DEPOT_FILE_FLAG_DIRECTORY) == 0
}

/// Per file and chunk of `new`: `old` has the file under the same name and with the same size, and the same chunk
/// (SHA-1 and length) at the same offset. A name either manifest lists twice, case aside, is never matched.
pub fn unchanged_chunks(old: &ContentManifest, new: &ContentManifest) -> Vec<Vec<bool>> {
    fn once(manifest: &ContentManifest) -> HashMap<String, usize> {
        let mut count = HashMap::new();
        for file in &manifest.files {
            *count.entry(same_name(&file.filename)).or_insert(0) += 1;
        }
        count
    }
    let (old_count, new_count) = (once(old), once(new));
    let before: HashMap<&str, &FileMapping> = old
        .files
        .iter()
        .filter(|f| old_count.get(&same_name(&f.filename)) == Some(&1))
        .map(|f| (f.filename.as_str(), f))
        .collect();
    new.files
        .iter()
        .map(|file| {
            let unmatched = vec![false; file.chunks.len()];
            if new_count.get(&same_name(&file.filename)) != Some(&1) || !is_regular(file.flags, &file.linktarget) {
                return unmatched;
            }
            let Some(old_file) = before.get(file.filename.as_str()) else {
                return unmatched;
            };
            if old_file.size != file.size || !is_regular(old_file.flags, &old_file.linktarget) {
                return unmatched;
            }
            let at: HashMap<u64, &ChunkData> = old_file.chunks.iter().map(|c| (c.offset, c)).collect();
            file.chunks
                .iter()
                .map(|chunk| {
                    chunk.cb_original > 0
                        && at
                            .get(&chunk.offset)
                            .is_some_and(|was| was.sha == chunk.sha && was.cb_original == chunk.cb_original)
                })
                .collect()
        })
        .collect()
}

/// The chunks taken as on disk without reading them: unchanged since the installed build, in a file whose length on
/// disk is its size and that no other depot lists. After a stop part way, a file with any changed chunk is read whole.
fn trusted_chunks(manifest: &ContentManifest, installed: &Installed<'_>, on_disk: &[u64]) -> Vec<Vec<bool>> {
    manifest
        .files
        .iter()
        .zip(unchanged_chunks(installed.manifest, manifest))
        .zip(on_disk)
        .map(|((file, unchanged), &len)| {
            let whole = unchanged.iter().all(|&same| same);
            if len != file.size
                || installed.contested.contains(&same_name(&file.filename))
                || (installed.resumed && !whole)
            {
                vec![false; unchanged.len()]
            } else {
                unchanged
            }
        })
        .collect()
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
struct Target {
    file_idx: u32,
    offset: u64,
}

#[derive(Clone, Debug)]
struct UniqueChunk {
    sha: Vec<u8>,
    crc: u32,
    cb_original: u32,
    cb_compressed: u32,
    targets: Vec<Target>,
}

struct FileSlot {
    handle: Mutex<Option<Arc<File>>>,
    remaining: AtomicUsize,
    size: u64,
    path: PathBuf,
    mode: u32,
}

struct DepotFiles {
    slots: Vec<FileSlot>,
    open_count: AtomicUsize,
    /// The canonical target folder; every write must resolve beneath it.
    root: PathBuf,
    /// Folders made and found inside `root` during this write. Symlinks and folders the manifest lists are all made
    /// before any chunk is written, and no game runs during a download, so one stays inside once checked.
    dirs: Mutex<HashSet<PathBuf>>,
}

impl DepotFiles {
    fn acquire(&self, file_idx: usize) -> Result<Arc<File>, String> {
        let slot = &self.slots[file_idx];
        let mut handle = slot.handle.lock().expect("file slot poisoned");
        if let Some(file) = handle.as_ref() {
            return Ok(Arc::clone(file));
        }
        self.prepare_path(&slot.path)?;
        let file = OpenOptions::new()
            .create(true)
            .write(true)
            .read(true)
            .truncate(false)
            .open(&slot.path)
            .map_err(|err| format!("open '{}': {err}", slot.path.display()))?;
        set_file_mode(&file, &slot.path, slot.mode)?;
        let file = Arc::new(file);
        *handle = Some(Arc::clone(&file));
        self.open_count.fetch_add(1, Ordering::Relaxed);
        Ok(file)
    }

    /// The file's folder made and inside `root`, once per folder; a symlink in the file's place must resolve inside
    /// too, as a dangling one would create its target wherever it points.
    fn prepare_path(&self, path: &Path) -> Result<(), String> {
        if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
            let known = self.dirs.lock().expect("dirs poisoned").contains(parent);
            if !known {
                make_dirs(&self.root, parent)?;
                self.dirs.lock().expect("dirs poisoned").insert(parent.to_path_buf());
            }
        }
        match fs::symlink_metadata(path) {
            Ok(meta) if meta.file_type().is_symlink() => check_inside(&self.root, path),
            _ => Ok(()),
        }
    }

    fn release(&self, file_idx: usize) {
        let slot = &self.slots[file_idx];
        if slot
            .handle
            .lock()
            .expect("file slot poisoned")
            .take()
            .is_some()
        {
            self.open_count.fetch_sub(1, Ordering::Relaxed);
        }
    }

    fn write(&self, file_idx: usize, offset: u64, data: &[u8]) -> Result<(), String> {
        let file = self.acquire(file_idx)?;
        pwrite_all_at(&file, offset, data).map_err(|err| {
            format!(
                "write '{}' at {offset}: {err}",
                self.slots[file_idx].path.display()
            )
        })?;
        let slot = &self.slots[file_idx];
        if slot.remaining.fetch_sub(1, Ordering::AcqRel) == 1 {
            finalize(&file, slot)?;
            drop(file);
            self.release(file_idx);
        } else if self.open_count.load(Ordering::Relaxed) > MAX_OPEN_FILES {
            drop(file);
            self.release(file_idx);
        }
        Ok(())
    }

    /// Files with nothing left to fetch (zero chunks, or every chunk already correct on disk).
    fn finalize_untouched(&self, idx: usize) -> Result<(), String> {
        let slot = &self.slots[idx];
        self.prepare_path(&slot.path)?;
        let file = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(false)
            .open(&slot.path)
            .map_err(|err| format!("open '{}': {err}", slot.path.display()))?;
        set_file_mode(&file, &slot.path, slot.mode)?;
        let current = file.metadata().map(|m| m.len()).unwrap_or(u64::MAX);
        if current != slot.size {
            file.set_len(slot.size)
                .map_err(|err| format!("set_len '{}': {err}", slot.path.display()))?;
        }
        Ok(())
    }
}

/// No fsync per file: a depot of thousands of small files spent most of its CPU in them. The whole depot is flushed
/// once its last chunk is written (`flush_written`).
fn finalize(file: &File, slot: &FileSlot) -> Result<(), String> {
    file.set_len(slot.size)
        .map_err(|err| format!("set_len '{}': {err}", slot.path.display()))
}

/// Asks the system to write everything the depot left in memory before the depot counts as done. An install cut
/// short before that is read back chunk by chunk on its next run.
fn flush_written() {
    #[cfg(unix)]
    // SAFETY: sync takes no arguments and cannot fail.
    unsafe {
        libc::sync()
    };
}

struct ChunkSink<'a> {
    chunks: &'a [UniqueChunk],
    files: &'a DepotFiles,
    depot_key: &'a [u8],
    stats: ChunkStats,
    log: &'a (dyn Fn(&str) + Sync),
    depot_id: u32,
}

/// What turning chunks into files costs, for the log: the chunks of each format, the processing
/// threads' CPU time, and the whole app's, every `ChunkStats::EVERY` chunks and at the end.
struct ChunkStats {
    lzma: AtomicU64,
    lzma_fallback: AtomicU64,
    zstd: AtomicU64,
    zip: AtomicU64,
    cpu_ns: AtomicU64,
    write_ns: AtomicU64,
    bytes: AtomicU64,
    started: Instant,
    app_cpu_at_start: u64,
}

impl ChunkStats {
    const EVERY: u64 = 1024;

    fn new() -> Self {
        Self {
            lzma: AtomicU64::new(0),
            lzma_fallback: AtomicU64::new(0),
            zstd: AtomicU64::new(0),
            zip: AtomicU64::new(0),
            cpu_ns: AtomicU64::new(0),
            write_ns: AtomicU64::new(0),
            bytes: AtomicU64::new(0),
            started: Instant::now(),
            app_cpu_at_start: app_cpu_ns(),
        }
    }

    /// The chunks counted so far.
    fn add(&self, format: ChunkFormat, cpu_ns: u64, write_ns: u64, bytes: u64) -> u64 {
        self.write_ns.fetch_add(write_ns, Ordering::Relaxed);
        let counter = match format {
            ChunkFormat::Lzma => &self.lzma,
            ChunkFormat::LzmaFallback => &self.lzma_fallback,
            ChunkFormat::Zstd => &self.zstd,
            ChunkFormat::Zip | ChunkFormat::Unknown => &self.zip,
        };
        counter.fetch_add(1, Ordering::Relaxed);
        self.cpu_ns.fetch_add(cpu_ns, Ordering::Relaxed);
        self.bytes.fetch_add(bytes, Ordering::Relaxed);
        self.lzma.load(Ordering::Relaxed)
            + self.lzma_fallback.load(Ordering::Relaxed)
            + self.zstd.load(Ordering::Relaxed)
            + self.zip.load(Ordering::Relaxed)
    }

    fn line(&self, depot_id: u32) -> String {
        let cpu = self.cpu_ns.load(Ordering::Relaxed) as f64 / 1e9;
        let writing = self.write_ns.load(Ordering::Relaxed) as f64 / 1e9;
        let mb = self.bytes.load(Ordering::Relaxed) as f64 / 1e6;
        let wall = self.started.elapsed().as_secs_f64().max(0.001);
        let app = app_cpu_ns().saturating_sub(self.app_cpu_at_start) as f64 / 1e9;
        format!(
            "depot={depot_id} chunks: lzma={} lzma_fallback={} zstd={} zip={}; processing {cpu:.1} s of CPU ({writing:.1} s writing) for {mb:.0} MB ({:.0} MB/s a core), {:.0}% of a core over {wall:.0} s; the app {:.0}% of a core",
            self.lzma.load(Ordering::Relaxed),
            self.lzma_fallback.load(Ordering::Relaxed),
            self.zstd.load(Ordering::Relaxed),
            self.zip.load(Ordering::Relaxed),
            if cpu > 0.0 { mb / cpu } else { 0.0 },
            cpu / wall * 100.0,
            app / wall * 100.0,
        )
    }
}

fn thread_cpu_ns() -> u64 {
    let mut ts = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: `ts` is a valid timespec for the call to fill.
    if unsafe { libc::clock_gettime(libc::CLOCK_THREAD_CPUTIME_ID, &mut ts) } != 0 {
        return 0;
    }
    ts.tv_sec as u64 * 1_000_000_000 + ts.tv_nsec as u64
}

fn app_cpu_ns() -> u64 {
    // SAFETY: an all-zero rusage is a valid value for getrusage to overwrite.
    let mut usage: libc::rusage = unsafe { std::mem::zeroed() };
    // SAFETY: `usage` is a valid rusage for the call to fill.
    if unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut usage) } != 0 {
        return 0;
    }
    let ns = |t: libc::timeval| t.tv_sec as u64 * 1_000_000_000 + t.tv_usec as u64 * 1_000;
    ns(usage.ru_utime) + ns(usage.ru_stime)
}

impl FetchSink for ChunkSink<'_> {
    fn process(&self, item: &FetchItem, body: Vec<u8>) -> Result<u64, SinkError> {
        let Some(chunk) = self.chunks.get(item.id as usize) else {
            return Err(SinkError::Fatal("bad chunk index".to_string()));
        };
        let cpu_start = thread_cpu_ns();
        let processed = process_depot_chunk(&body, self.depot_key, chunk.crc, chunk.cb_original);
        if !processed.ok() {
            return Err(SinkError::Retry(processed.error));
        }
        // A chunk's id is the SHA-1 of its decompressed bytes.
        if Sha1::digest(&processed.data).as_slice() != chunk.sha.as_slice() {
            return Err(SinkError::Retry("chunk: SHA-1 mismatch".to_string()));
        }
        let mut credited = 0u64;
        let write_start = thread_cpu_ns();
        for target in &chunk.targets {
            self.files
                .write(target.file_idx as usize, target.offset, &processed.data)
                .map_err(SinkError::Fatal)?;
            credited += processed.data.len() as u64;
        }
        let now = thread_cpu_ns();
        let counted = self.stats.add(
            processed.format,
            now.saturating_sub(cpu_start),
            now.saturating_sub(write_start),
            processed.data.len() as u64,
        );
        if counted % ChunkStats::EVERY == 0 {
            (self.log)(&self.stats.line(self.depot_id));
        }
        Ok(credited)
    }
}

struct Prepared {
    files: DepotFiles,
    chunks: Vec<UniqueChunk>,
    bytes_verified: u64,
    /// Of those, bytes an update took as on disk without reading them.
    bytes_trusted: u64,
    total: u64,
}

/// Layout, free-space check, resume verify pass, and the de-duplicated chunk list still to fetch.
fn prepare(
    request: &DepotWriteRequest<'_>,
    cancel: &AtomicBool,
) -> Result<Prepared, DepotWriteOutcome> {
    let manifest = request.manifest;
    if manifest.metadata.filenames_encrypted {
        return Err(DepotWriteOutcome::fail(
            "manifest filenames are still encrypted",
        ));
    }
    if request.depot_key.len() != 32 {
        return Err(DepotWriteOutcome::fail("bad depot key length"));
    }
    if let Some(bad) = manifest.files.iter().find(|f| !path_is_safe(&f.filename)) {
        return Err(DepotWriteOutcome::fail(format!(
            "unsafe path '{}'",
            bad.filename
        )));
    }
    if let Err(err) = fs::create_dir_all(request.target_dir) {
        return Err(DepotWriteOutcome::fail(format!(
            "mkdir '{}': {err}",
            request.target_dir.display()
        )));
    }
    let root = match fs::canonicalize(request.target_dir) {
        Ok(root) => root,
        Err(err) => {
            return Err(DepotWriteOutcome::fail(format!(
                "resolve '{}': {err}",
                request.target_dir.display()
            )))
        }
    };

    let mut slots = Vec::with_capacity(manifest.files.len());
    let mut existing = Vec::with_capacity(manifest.files.len());
    for file in &manifest.files {
        let path = request.target_dir.join(&file.filename);
        let regular = is_regular(file.flags, &file.linktarget);
        let len = if regular {
            fs::metadata(&path).map(|m| m.len()).unwrap_or(0)
        } else {
            0
        };
        existing.push(len);
        slots.push(FileSlot {
            handle: Mutex::new(None),
            remaining: AtomicUsize::new(0),
            size: file.size,
            path,
            mode: if (file.flags & DEPOT_FILE_FLAG_EXECUTABLE) != 0 {
                0o755
            } else {
                0o644
            },
        });
    }

    let total = depot_total_bytes(manifest);
    let present: u64 = manifest
        .files
        .iter()
        .zip(&existing)
        .map(|(f, len)| (*len).min(f.size))
        .sum();
    let needed = total.saturating_sub(present);
    let available = request
        .free_bytes
        .or_else(|| available_space_bytes(request.target_dir));
    if let Some(available) = available {
        if available > 0 && available.saturating_add(FREE_SPACE_MARGIN_BYTES) < needed {
            return Err(DepotWriteOutcome::fail(format!(
                "not_enough_space: need {} MiB, have {} MiB",
                needed / (1024 * 1024),
                available / (1024 * 1024)
            )));
        }
    }

    for file in &manifest.files {
        let path = request.target_dir.join(&file.filename);
        let result = if !file.linktarget.is_empty() {
            create_symlink(&root, &path, &file.linktarget)
        } else if (file.flags & DEPOT_FILE_FLAG_DIRECTORY) != 0 {
            make_dirs(&root, &path)
        } else {
            Ok(())
        };
        if let Err(err) = result {
            return Err(DepotWriteOutcome::fail(err));
        }
    }

    let trusted = match &request.installed {
        Some(installed) => trusted_chunks(manifest, installed, &existing),
        None => manifest.files.iter().map(|f| vec![false; f.chunks.len()]).collect(),
    };
    let verified = verify_existing(
        manifest,
        &slots,
        &existing,
        &trusted,
        &root,
        request.process_workers,
        request.pause,
        cancel,
    );
    if cancel.load(Ordering::Relaxed) {
        return Err(DepotWriteOutcome {
            cancelled: true,
            ..Default::default()
        });
    }
    let mut bytes_verified = 0u64;
    let mut bytes_trusted = 0u64;
    let mut chunks: Vec<UniqueChunk> = Vec::new();
    let mut by_sha: HashMap<Vec<u8>, usize> = HashMap::new();
    for (file_idx, file) in manifest.files.iter().enumerate() {
        if !is_regular(file.flags, &file.linktarget) {
            continue;
        }
        let mut remaining = 0usize;
        for (chunk_idx, chunk) in file.chunks.iter().enumerate() {
            if verified[file_idx].get(chunk_idx).copied().unwrap_or(false) {
                bytes_verified += chunk.cb_original as u64;
                if trusted[file_idx][chunk_idx] {
                    bytes_trusted += chunk.cb_original as u64;
                }
                continue;
            }
            remaining += 1;
            let target = Target {
                file_idx: file_idx as u32,
                offset: chunk.offset,
            };
            match by_sha.get(&chunk.sha) {
                Some(&idx) => chunks[idx].targets.push(target),
                None => {
                    by_sha.insert(chunk.sha.clone(), chunks.len());
                    chunks.push(UniqueChunk {
                        sha: chunk.sha.clone(),
                        crc: chunk.crc,
                        cb_original: chunk.cb_original,
                        cb_compressed: chunk.cb_compressed,
                        targets: vec![target],
                    });
                }
            }
        }
        slots[file_idx]
            .remaining
            .store(remaining, Ordering::Relaxed);
    }
    drop(by_sha);

    let files = DepotFiles {
        slots,
        open_count: AtomicUsize::new(0),
        root,
        dirs: Mutex::new(HashSet::new()),
    };
    for (idx, file) in manifest.files.iter().enumerate() {
        if is_regular(file.flags, &file.linktarget)
            && files.slots[idx].remaining.load(Ordering::Relaxed) == 0
        {
            if let Err(err) = files.finalize_untouched(idx) {
                return Err(DepotWriteOutcome::fail(err));
            }
        }
    }
    Ok(Prepared {
        files,
        chunks,
        bytes_verified,
        bytes_trusted,
        total,
    })
}

/// Writes (or resumes) one depot. `progress` gets the depot's completed bytes; `log` gets the
/// fetch core's lines.
pub fn write_depot(
    request: &DepotWriteRequest<'_>,
    cancel: &AtomicBool,
    progress: &(dyn Fn(u64) + Sync),
    log: &(dyn Fn(&str) + Sync),
) -> DepotWriteOutcome {
    let manifest = request.manifest;
    let servers = cdn::usable_servers(request.servers);
    let Prepared {
        files,
        chunks,
        bytes_verified,
        bytes_trusted,
        total,
    } = match prepare(request, cancel) {
        Ok(prepared) => prepared,
        Err(outcome) => return outcome,
    };
    if servers.is_empty() && !chunks.is_empty() {
        return DepotWriteOutcome::fail("no usable CDN server");
    }
    progress(bytes_verified);
    log(&format!(
        "depot={} files={} unique_chunks={} verified_bytes={bytes_verified} trusted_bytes={bytes_trusted} \
total_bytes={total}",
        manifest.metadata.depot_id,
        manifest.files.len(),
        chunks.len()
    ));

    let hosts: Vec<String> = servers.iter().map(cdn::host_key).collect();
    let opts = FetchOptions {
        max_workers: request.max_workers.max(1),
        timeout: CHUNK_TIMEOUT,
        ca_bundle_path: request.ca_bundle_path.to_string(),
        process_workers: request.process_workers.max(1),
        label: format!("steam depot={}", manifest.metadata.depot_id),
        traffic: request.traffic,
        pause: request.pause,
        ..Default::default()
    };
    let sink = ChunkSink {
        chunks: &chunks,
        files: &files,
        depot_key: request.depot_key,
        stats: ChunkStats::new(),
        log,
        depot_id: manifest.metadata.depot_id,
    };
    let depot_id = manifest.metadata.depot_id;
    let done_before = AtomicU64::new(bytes_verified);
    let mut start = 0usize;
    while start < chunks.len() {
        if cancel.load(Ordering::Relaxed) {
            return DepotWriteOutcome {
                bytes_done: done_before.load(Ordering::Relaxed),
                bytes_verified,
                cancelled: true,
                error: None,
            };
        }
        let end = (start + FETCH_BATCH_ITEMS).min(chunks.len());
        let mut items = Vec::with_capacity(end - start);
        for (idx, chunk) in chunks.iter().enumerate().take(end).skip(start) {
            let mut urls = Vec::with_capacity(servers.len());
            for server in &servers {
                match cdn::build_chunk_url(server, depot_id, &chunk.sha) {
                    Ok(url) => urls.push(url),
                    Err(err) => return DepotWriteOutcome::fail(err),
                }
            }
            items.push(FetchItem {
                id: idx as u64,
                urls,
                reserve: chunk.cb_compressed as u64,
                range: None,
            });
        }
        let base = done_before.load(Ordering::Relaxed);
        let batch_progress = |credited: u64, _items: u64| progress(base + credited);
        let outcome = run_fetch(items, &hosts, &opts, &sink, cancel, &batch_progress, log);
        done_before.fetch_add(outcome.bytes_credited, Ordering::Relaxed);
        if outcome.cancelled {
            return DepotWriteOutcome {
                bytes_done: done_before.load(Ordering::Relaxed),
                bytes_verified,
                cancelled: true,
                error: None,
            };
        }
        if let Some(error) = outcome.error {
            return DepotWriteOutcome {
                bytes_done: done_before.load(Ordering::Relaxed),
                bytes_verified,
                cancelled: false,
                error: Some(error),
            };
        }
        start = end;
    }
    if !chunks.is_empty() {
        flush_written();
        log(&sink.stats.line(depot_id));
    }

    if let Some((idx, _)) = files
        .slots
        .iter()
        .enumerate()
        .find(|(_, s)| s.remaining.load(Ordering::Relaxed) != 0)
    {
        return DepotWriteOutcome::fail(format!(
            "file '{}' incomplete after fetch",
            manifest.files[idx].filename
        ));
    }
    DepotWriteOutcome {
        bytes_done: done_before.load(Ordering::Relaxed),
        bytes_verified,
        error: None,
        cancelled: false,
    }
}

/// Per file, per chunk: is the chunk already correct on disk? A `trusted` chunk is taken as it is;
/// only files that already have bytes and a chunk left to check are read, so a fresh install skips
/// this entirely.
fn verify_existing(
    manifest: &ContentManifest,
    slots: &[FileSlot],
    existing: &[u64],
    trusted: &[Vec<bool>],
    root: &Path,
    workers: usize,
    pause: &Pause,
    cancel: &AtomicBool,
) -> Vec<Vec<bool>> {
    let mut out: Vec<Vec<bool>> = trusted.to_vec();
    let todo: Vec<usize> = (0..manifest.files.len())
        .filter(|&i| existing[i] > 0 && trusted[i].iter().any(|&taken| !taken))
        .collect();
    if todo.is_empty() {
        return out;
    }
    let queue = Mutex::new(todo.into_iter());
    let results: Mutex<Vec<(usize, Vec<bool>)>> = Mutex::new(Vec::new());
    std::thread::scope(|scope| {
        for _ in 0..workers.clamp(1, 8) {
            scope.spawn(|| {
                crate::priority::background();
                loop {
                    if cancel.load(Ordering::Relaxed) {
                        return;
                    }
                    let next = queue.lock().expect("verify queue poisoned").next();
                    let Some(idx) = next else {
                        return;
                    };
                    if check_file_target(root, &slots[idx].path).is_err() {
                        continue;
                    }
                    let Ok(file) = File::open(&slots[idx].path) else {
                        continue;
                    };
                    let chunks = &manifest.files[idx].chunks;
                    let mut flags = trusted[idx].clone();
                    for (flag, chunk) in flags.iter_mut().zip(chunks) {
                        if *flag {
                            continue;
                        }
                        pause.wait(cancel);
                        if cancel.load(Ordering::Relaxed) {
                            break;
                        }
                        *flag = existing_chunk_matches(&file, existing[idx], chunk);
                    }
                    results
                        .lock()
                        .expect("verify results poisoned")
                        .push((idx, flags));
                }
            });
        }
    });
    for (idx, flags) in results.into_inner().expect("verify results poisoned") {
        out[idx] = flags;
    }
    out
}

pub fn existing_chunk_matches(file: &File, file_len: u64, chunk: &ChunkData) -> bool {
    if chunk.cb_original == 0 {
        return false;
    }
    let end = chunk.offset.saturating_add(chunk.cb_original as u64);
    if file_len < end {
        return false;
    }
    let mut buf = vec![0u8; chunk.cb_original as usize];
    if pread_exact_at(file, chunk.offset, &mut buf).is_err() {
        return false;
    }
    steam_adler_hash(&buf) == chunk.crc
}

/// Fails unless `path` (which must exist) resolves beneath `root`, so a symlink in the game folder
/// cannot carry a write outside it.
fn check_inside(root: &Path, path: &Path) -> Result<(), String> {
    match fs::canonicalize(path) {
        Ok(real) if real.starts_with(root) => Ok(()),
        Ok(real) => Err(format!(
            "'{}' resolves outside the install folder ({})",
            path.display(),
            real.display()
        )),
        Err(err) => Err(format!("resolve '{}': {err}", path.display())),
    }
}

/// Creates `dir` and its missing parents, refusing when an existing ancestor or the result
/// resolves outside `root`.
fn make_dirs(root: &Path, dir: &Path) -> Result<(), String> {
    let mut existing = dir;
    while fs::symlink_metadata(existing).is_err() {
        match existing.parent() {
            Some(parent) if !parent.as_os_str().is_empty() => existing = parent,
            _ => break,
        }
    }
    check_inside(root, existing)?;
    fs::create_dir_all(dir).map_err(|err| format!("mkdir '{}': {err}", dir.display()))?;
    check_inside(root, dir)
}

fn make_parent_dirs(root: &Path, path: &Path) -> Result<(), String> {
    match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => make_dirs(root, parent),
        _ => Ok(()),
    }
}

/// A file about to be opened: its folder must be inside `root`, and if the path itself is a symlink
/// it must resolve inside `root` too (a dangling one would create its target wherever it points).
fn check_file_target(root: &Path, path: &Path) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        check_inside(root, parent)?;
    }
    match fs::symlink_metadata(path) {
        Ok(meta) if meta.file_type().is_symlink() => check_inside(root, path),
        _ => Ok(()),
    }
}

fn create_symlink(root: &Path, path: &Path, target: &str) -> Result<(), String> {
    make_parent_dirs(root, path)?;
    if fs::symlink_metadata(path).is_ok() {
        fs::remove_file(path).map_err(|err| format!("unlink '{}': {err}", path.display()))?;
    }
    #[cfg(unix)]
    {
        std::os::unix::fs::symlink(target, path)
            .map_err(|err| format!("symlink '{}': {err}", path.display()))
    }
    #[cfg(not(unix))]
    {
        let _ = target;
        Err(format!("symlink '{}': unsupported", path.display()))
    }
}

#[cfg(unix)]
fn set_file_mode(file: &File, path: &Path, mode: u32) -> Result<(), String> {
    use std::os::unix::fs::PermissionsExt;
    file.set_permissions(fs::Permissions::from_mode(mode))
        .map_err(|err| format!("chmod '{}': {err}", path.display()))
}

#[cfg(not(unix))]
fn set_file_mode(_file: &File, _path: &Path, _mode: u32) -> Result<(), String> {
    Ok(())
}

#[cfg(unix)]
fn pwrite_all_at(file: &File, offset: u64, data: &[u8]) -> std::io::Result<()> {
    use std::os::unix::fs::FileExt;
    file.write_all_at(data, offset)
}

#[cfg(unix)]
fn pread_exact_at(file: &File, offset: u64, buf: &mut [u8]) -> std::io::Result<()> {
    use std::os::unix::fs::FileExt;
    file.read_exact_at(buf, offset)
}

#[cfg(any(target_os = "linux", target_os = "android", target_os = "ios"))]
pub fn available_space_bytes(path: &Path) -> Option<u64> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;
    let c_path = CString::new(path.as_os_str().as_bytes()).ok()?;
    let mut st: libc::statvfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statvfs(c_path.as_ptr(), &mut st) } != 0 {
        return None;
    }
    Some((st.f_bavail as u64).saturating_mul(st.f_frsize as u64))
}

#[cfg(not(any(target_os = "linux", target_os = "android", target_os = "ios")))]
pub fn available_space_bytes(_path: &Path) -> Option<u64> {
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::steam::content_manifest::FileMapping;

    #[test]
    fn rejects_unsafe_paths() {
        assert!(path_is_safe("bin/game.exe"));
        assert!(path_is_safe("./a"));
        assert!(!path_is_safe(""));
        assert!(!path_is_safe("/etc/passwd"));
        assert!(!path_is_safe("../x"));
        assert!(!path_is_safe("a/../../x"));
        assert!(!path_is_safe("\\x"));
    }

    #[test]
    fn existing_chunk_check_reads_back_and_compares_adler() {
        let dir = std::env::temp_dir().join(format!(
            "droiddeck_steam_verify_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("f.bin");
        fs::write(&path, b"helloworld").unwrap();
        let file = File::open(&path).unwrap();
        let good = ChunkData {
            crc: steam_adler_hash(b"world"),
            offset: 5,
            cb_original: 5,
            ..Default::default()
        };
        let bad = ChunkData {
            crc: steam_adler_hash(b"xxxxx"),
            ..good.clone()
        };
        let past_end = ChunkData {
            offset: 8,
            ..good.clone()
        };
        assert!(existing_chunk_matches(&file, 10, &good));
        assert!(!existing_chunk_matches(&file, 10, &bad));
        assert!(!existing_chunk_matches(&file, 10, &past_end));
        let manifest = ContentManifest {
            files: vec![FileMapping {
                filename: "f.bin".into(),
                size: 10,
                chunks: vec![good.clone(), bad.clone()],
                ..Default::default()
            }],
            ..Default::default()
        };
        let slots = vec![FileSlot {
            handle: Mutex::new(None),
            remaining: AtomicUsize::new(0),
            size: 10,
            path: path.clone(),
            mode: 0o644,
        }];
        let root = fs::canonicalize(&dir).unwrap();
        let none = [vec![false, false]];
        let pause = Pause::new();
        let flags = verify_existing(&manifest, &slots, &[10], &none, &root, 2, &pause, &AtomicBool::new(false));
        assert_eq!(flags, vec![vec![true, false]]);
        let cancelled = verify_existing(&manifest, &slots, &[10], &none, &root, 2, &pause, &AtomicBool::new(true));
        assert_eq!(cancelled, vec![vec![false, false]]);
        let _ = fs::remove_dir_all(&dir);
    }

    fn space_dir(name: &str) -> std::path::PathBuf {
        std::env::temp_dir().join(format!(
            "droiddeck_steam_space_{name}_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ))
    }

    fn one_file(size: u64) -> ContentManifest {
        ContentManifest {
            files: vec![FileMapping {
                filename: "game.bin".into(),
                size,
                chunks: vec![chunk(b"hello", 0)],
                ..Default::default()
            }],
            ..Default::default()
        }
    }

    #[test]
    fn space_check_takes_the_platform_free_space_over_statvfs() {
        let dir = space_dir("more");
        let manifest = one_file(1 << 50);
        let request = DepotWriteRequest {
            manifest: &manifest,
            depot_key: &[3u8; 32],
            servers: &[],
            target_dir: &dir,
            ca_bundle_path: "",
            max_workers: 1,
            process_workers: 1,
            free_bytes: Some(1 << 51),
            traffic: &crate::traffic::DOWNLOADS,
            installed: None,
            pause: &crate::pause::GAMEPLAY,
        };
        let refused = prepare(&request, &AtomicBool::new(false)).err().and_then(|o| o.error);
        let _ = fs::remove_dir_all(&dir);
        assert_eq!(refused, None);
    }

    #[test]
    fn space_check_refuses_past_the_platform_free_space() {
        let dir = space_dir("less");
        let manifest = one_file(300 << 20);
        let request = DepotWriteRequest {
            manifest: &manifest,
            depot_key: &[3u8; 32],
            servers: &[],
            target_dir: &dir,
            ca_bundle_path: "",
            max_workers: 1,
            process_workers: 1,
            free_bytes: Some(100 << 20),
            traffic: &crate::traffic::DOWNLOADS,
            installed: None,
            pause: &crate::pause::GAMEPLAY,
        };
        let refused = prepare(&request, &AtomicBool::new(false)).err().and_then(|o| o.error);
        let _ = fs::remove_dir_all(&dir);
        assert_eq!(
            refused.as_deref(),
            Some("not_enough_space: need 300 MiB, have 100 MiB")
        );
    }

    fn zip_stored(payload: &[u8]) -> Vec<u8> {
        let mut zip = Vec::new();
        zip.extend_from_slice(&0x0403_4b50u32.to_le_bytes());
        zip.extend_from_slice(&20u16.to_le_bytes());
        zip.extend_from_slice(&[0u8; 8]);
        zip.extend_from_slice(&0u32.to_le_bytes());
        zip.extend_from_slice(&(payload.len() as u32).to_le_bytes());
        zip.extend_from_slice(&(payload.len() as u32).to_le_bytes());
        zip.extend_from_slice(&1u16.to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.push(b'x');
        zip.extend_from_slice(payload);
        zip
    }

    fn encrypted_chunk(key: &[u8; 32], payload: &[u8]) -> Vec<u8> {
        use crate::steam::crypto::{aes256_cbc_encrypt, aes256_ecb_encrypt_block};
        let iv = [9u8; 16];
        let mut out = aes256_ecb_encrypt_block(key, &iv).unwrap().to_vec();
        out.extend(aes256_cbc_encrypt(key, &iv, &zip_stored(payload)).unwrap());
        out
    }

    fn chunk(data: &[u8], offset: u64) -> ChunkData {
        ChunkData {
            sha: Sha1::digest(data).to_vec(),
            crc: steam_adler_hash(data),
            offset,
            cb_original: data.len() as u32,
            cb_compressed: data.len() as u32 + 64,
        }
    }

    #[test]
    fn writes_in_place_dedupes_chunks_and_resumes_from_disk() {
        let dir = std::env::temp_dir().join(format!(
            "droiddeck_steam_write_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let key = [3u8; 32];
        let manifest = ContentManifest {
            files: vec![
                FileMapping {
                    filename: "bin".into(),
                    flags: DEPOT_FILE_FLAG_DIRECTORY,
                    ..Default::default()
                },
                FileMapping {
                    filename: "bin/game.exe".into(),
                    size: 10,
                    flags: DEPOT_FILE_FLAG_EXECUTABLE,
                    chunks: vec![chunk(b"hello", 0), chunk(b"world", 5)],
                    ..Default::default()
                },
                FileMapping {
                    filename: "data/copy.bin".into(),
                    size: 5,
                    chunks: vec![chunk(b"world", 0)],
                    ..Default::default()
                },
                FileMapping {
                    filename: "empty.txt".into(),
                    ..Default::default()
                },
            ],
            ..Default::default()
        };
        let request = DepotWriteRequest {
            manifest: &manifest,
            depot_key: &key,
            servers: &[],
            target_dir: &dir,
            ca_bundle_path: "",
            max_workers: 4,
            process_workers: 2,
            free_bytes: None,
            traffic: &crate::traffic::DOWNLOADS,
            installed: None,
            pause: &crate::pause::GAMEPLAY,
        };
        let cancel = AtomicBool::new(false);
        let prepared = prepare(&request, &cancel).unwrap();
        assert_eq!(prepared.total, 15);
        assert_eq!(prepared.bytes_verified, 0);
        assert_eq!(prepared.chunks.len(), 2);
        assert_eq!(prepared.chunks[1].targets.len(), 2);
        assert!(dir.join("bin").is_dir());
        assert_eq!(fs::metadata(dir.join("empty.txt")).unwrap().len(), 0);

        let sink = ChunkSink {
            chunks: &prepared.chunks,
            files: &prepared.files,
            depot_key: &key,
            stats: ChunkStats::new(),
            log: &|_: &str| {},
            depot_id: 1,
        };
        let item = |id: u64| FetchItem {
            id,
            urls: vec!["x".into()],
            reserve: 0,
            range: None,
        };
        assert!(matches!(
            sink.process(&item(0), b"garbage-garbage-garbage-garbage!".to_vec()),
            Err(SinkError::Retry(_))
        ));
        // Same size and Adler-32 as "hello" would need a collision; a different body of the right
        // size is enough to show the SHA-1 is checked after the Adler-32 one passes.
        let mut wrong = prepared.chunks.clone();
        wrong[0].crc = steam_adler_hash(b"HELLO");
        let wrong_sink = ChunkSink {
            chunks: &wrong,
            files: &prepared.files,
            depot_key: &key,
            stats: ChunkStats::new(),
            log: &|_: &str| {},
            depot_id: 1,
        };
        assert!(matches!(
            wrong_sink.process(&item(0), encrypted_chunk(&key, b"HELLO")),
            Err(SinkError::Retry(e)) if e.contains("SHA-1")
        ));
        assert_eq!(
            sink.process(&item(1), encrypted_chunk(&key, b"world"))
                .unwrap(),
            10
        );
        assert_eq!(fs::read(dir.join("data/copy.bin")).unwrap(), b"world");
        assert_eq!(
            sink.process(&item(0), encrypted_chunk(&key, b"hello"))
                .unwrap(),
            5
        );
        assert_eq!(fs::read(dir.join("bin/game.exe")).unwrap(), b"helloworld");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(dir.join("bin/game.exe"))
                .unwrap()
                .permissions()
                .mode();
            assert_eq!(mode & 0o777, 0o755);
        }
        drop(prepared);

        // A resumed run reads back what is on disk and fetches only what is wrong or missing.
        fs::write(dir.join("bin/game.exe"), b"helloWORLD").unwrap();
        let again = prepare(&request, &cancel).unwrap();
        assert_eq!(again.bytes_verified, 10);
        assert_eq!(again.chunks.len(), 1);
        assert_eq!(
            again.chunks[0].targets,
            vec![Target {
                file_idx: 1,
                offset: 5
            }]
        );
        let _ = fs::remove_dir_all(&dir);
    }

    fn file(name: &str, size: u64, chunks: Vec<ChunkData>) -> FileMapping {
        FileMapping {
            filename: name.into(),
            size,
            chunks,
            ..Default::default()
        }
    }

    fn files(list: Vec<FileMapping>) -> ContentManifest {
        ContentManifest {
            files: list,
            ..Default::default()
        }
    }

    #[test]
    fn a_chunk_is_unchanged_only_at_the_same_place_in_a_file_of_the_same_size() {
        let old = files(vec![
            file("bin/game", 10, vec![chunk(b"hello", 0), chunk(b"world", 5)]),
            file("data/grown.pak", 5, vec![chunk(b"aaaaa", 0)]),
            file("data/moved.pak", 10, vec![chunk(b"aaaaa", 0), chunk(b"bbbbb", 5)]),
            file("Twice.txt", 5, vec![chunk(b"twice", 0)]),
            file("twice.txt", 5, vec![chunk(b"twice", 0)]),
            file("dup.txt", 5, vec![chunk(b"dupes", 0)]),
        ]);
        let new = files(vec![
            file("bin/game", 10, vec![chunk(b"hello", 0), chunk(b"WORLD", 5)]),
            file("data/grown.pak", 10, vec![chunk(b"aaaaa", 0), chunk(b"ccccc", 5)]),
            file("data/moved.pak", 10, vec![chunk(b"bbbbb", 0), chunk(b"aaaaa", 5)]),
            file("data/new.pak", 5, vec![chunk(b"hello", 0)]),
            file("Twice.txt", 5, vec![chunk(b"twice", 0)]),
            file("dup.txt", 5, vec![chunk(b"dupes", 0)]),
            file("DUP.TXT", 5, vec![chunk(b"dupes", 0)]),
            FileMapping {
                filename: "bin".into(),
                flags: DEPOT_FILE_FLAG_DIRECTORY,
                ..Default::default()
            },
        ]);
        assert_eq!(
            unchanged_chunks(&old, &new),
            vec![
                vec![true, false],
                vec![false, false],
                vec![false, false],
                vec![false],
                vec![false],
                vec![false],
                vec![false],
                vec![],
            ]
        );
    }

    #[test]
    fn an_update_takes_unchanged_chunks_as_written_and_reads_the_rest() {
        let dir = space_dir("trust");
        fs::create_dir_all(&dir).unwrap();
        let installed = files(vec![
            file("keep.bin", 10, vec![chunk(b"hello", 0), chunk(b"world", 5)]),
            file("patch.bin", 10, vec![chunk(b"aaaaa", 0), chunk(b"bbbbb", 5)]),
            file("missing.bin", 5, vec![chunk(b"mmmmm", 0)]),
            file("other.bin", 5, vec![chunk(b"ooooo", 0)]),
        ]);
        let manifest = files(vec![
            file("keep.bin", 10, vec![chunk(b"hello", 0), chunk(b"world", 5)]),
            file("patch.bin", 10, vec![chunk(b"aaaaa", 0), chunk(b"ccccc", 5)]),
            file("missing.bin", 5, vec![chunk(b"mmmmm", 0)]),
            file("other.bin", 5, vec![chunk(b"ooooo", 0)]),
        ]);
        // Wrong bytes where the build on disk should have them show which chunks are read: a chunk taken as written
        // is neither read nor fetched again.
        fs::write(dir.join("keep.bin"), b"HELLOworld").unwrap();
        fs::write(dir.join("patch.bin"), b"AAAAAbbbbb").unwrap();
        fs::write(dir.join("other.bin"), b"OOOOO").unwrap();
        let contested: HashSet<String> = [same_name("Other.bin")].into_iter().collect();
        let request = |resumed: Option<bool>| DepotWriteRequest {
            manifest: &manifest,
            depot_key: &[3u8; 32],
            servers: &[],
            target_dir: &dir,
            ca_bundle_path: "",
            max_workers: 1,
            process_workers: 2,
            free_bytes: None,
            traffic: &crate::traffic::DOWNLOADS,
            installed: resumed.map(|resumed| Installed {
                manifest: &installed,
                contested: &contested,
                resumed,
            }),
            pause: &crate::pause::GAMEPLAY,
        };
        let fetched = |prepared: &Prepared| -> Vec<(String, u64)> {
            let mut list: Vec<(String, u64)> = prepared
                .chunks
                .iter()
                .flat_map(|c| c.targets.iter())
                .map(|t| (manifest.files[t.file_idx as usize].filename.clone(), t.offset))
                .collect();
            list.sort();
            list
        };
        let cancel = AtomicBool::new(false);

        let update = prepare(&request(Some(false)), &cancel).unwrap();
        assert_eq!((update.bytes_trusted, update.bytes_verified), (15, 15));
        assert_eq!(
            fetched(&update),
            vec![("missing.bin".into(), 0), ("other.bin".into(), 0), ("patch.bin".into(), 5)]
        );
        assert_eq!(fs::read(dir.join("keep.bin")).unwrap(), b"HELLOworld", "a file taken as written is left as it is");
        drop(update);

        // After a stop part way, a file the update changes may have been written anywhere it changes: read whole.
        let resumed = prepare(&request(Some(true)), &cancel).unwrap();
        assert_eq!((resumed.bytes_trusted, resumed.bytes_verified), (10, 10));
        assert_eq!(
            fetched(&resumed),
            vec![
                ("missing.bin".into(), 0),
                ("other.bin".into(), 0),
                ("patch.bin".into(), 0),
                ("patch.bin".into(), 5)
            ]
        );
        drop(resumed);

        let checked = prepare(&request(None), &cancel).unwrap();
        assert_eq!((checked.bytes_trusted, checked.bytes_verified), (0, 5));
        assert_eq!(fetched(&checked).len(), 5);
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn refuses_writes_through_a_symlink_out_of_the_install_folder() {
        let base = std::env::temp_dir().join(format!(
            "droiddeck_steam_escape_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let dir = base.join("game");
        let outside = base.join("outside");
        fs::create_dir_all(&dir).unwrap();
        fs::create_dir_all(&outside).unwrap();
        std::os::unix::fs::symlink(&outside, dir.join("link")).unwrap();
        std::os::unix::fs::symlink("../game", dir.join("inner")).unwrap();
        let root = fs::canonicalize(&dir).unwrap();
        assert!(make_parent_dirs(&root, &dir.join("link/sub/f.bin")).is_err());
        assert!(!outside.join("sub").exists());
        assert!(check_file_target(&root, &dir.join("link/f.bin")).is_err());
        assert!(make_parent_dirs(&root, &dir.join("inner/sub/f.bin")).is_ok());
        assert!(check_file_target(&root, &dir.join("inner/sub/f.bin")).is_ok());
        std::os::unix::fs::symlink(outside.join("x"), dir.join("dangling")).unwrap();
        assert!(check_file_target(&root, &dir.join("dangling")).is_err());

        // The writer's own check, which remembers the folders it made, refuses the same escapes.
        let files = DepotFiles {
            slots: Vec::new(),
            open_count: AtomicUsize::new(0),
            root: root.clone(),
            dirs: Mutex::new(HashSet::new()),
        };
        assert!(files.prepare_path(&dir.join("link/sub2/f.bin")).is_err());
        assert!(!outside.join("sub2").exists());
        assert!(files.prepare_path(&dir.join("link/f.bin")).is_err());
        assert!(files.prepare_path(&dir.join("dangling")).is_err());
        assert!(files.prepare_path(&dir.join("deep/a/b/f.bin")).is_ok());
        assert!(dir.join("deep/a/b").is_dir());
        assert!(files.prepare_path(&dir.join("deep/a/b/g.bin")).is_ok());
        // The install folder itself (the dangling link's) and deep/a/b, each checked once.
        assert_eq!(files.dirs.lock().unwrap().len(), 2);
        let _ = fs::remove_dir_all(&base);
    }
}
