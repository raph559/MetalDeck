//! MetalDeck's end of the Steam service that games reach through `steamclient.so`: before a launch
//! the shell prepares what the game may ask (who plays, what the account owns, the game's install),
//! then every connection from the guest is served from that snapshot. Frames are a little-endian
//! u32 length and a text body: the operation on the first line, then `key=value` lines.

use crate::steam::offline::{self, OfflineLicenses};
use crate::steam::session::{self, Session};
use crate::steam::signin;
use crate::steam::vdf::KVNode;
use std::collections::HashSet;
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

const MAX_FRAME: usize = 1 << 20;
const STATE_FULLY_INSTALLED: u64 = 4;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Snapshot {
    pub app_id: u32,
    pub online: bool,
    pub steam_id: u64,
    pub name: String,
    pub country: String,
    pub language: String,
    /// Steam's clock minus this device's, in seconds.
    pub time_offset: i64,
    pub build_id: u32,
    pub install_dir: String,
    pub apps: Vec<u32>,
    pub depots: Vec<u32>,
    pub installed: Vec<(u32, String)>,
    pub dlc: Vec<(u32, bool, String)>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Prepared {
    pub owned: bool,
    pub online: bool,
    pub playing_blocked: bool,
    pub playing_app: u32,
}

static CURRENT: Mutex<Option<Arc<Snapshot>>> = Mutex::new(None);
/// Steam was told a game plays, so the end tells it none does.
static PLAYING: AtomicBool = AtomicBool::new(false);

pub fn current() -> Option<Arc<Snapshot>> {
    CURRENT.lock().ok().and_then(|slot| slot.clone())
}

fn publish(snapshot: Option<Snapshot>) {
    if let Ok(mut slot) = CURRENT.lock() {
        *slot = snapshot.map(Arc::new);
    }
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn one_line(text: &str) -> String {
    text.replace(['\n', '\r', '\0'], " ")
}

/// Who plays and what the account owns: from the live session (saved for offline mode), else from
/// the last saved licenses of the saved login.
fn account(steam_root: &Path, registry_vdf: Option<&Path>) -> Result<(OfflineLicenses, bool, Option<Arc<Session>>), String> {
    if let Some(live) = session::current() {
        match live.library() {
            Ok(library) => {
                let info = live.core().account_info();
                let licenses = OfflineLicenses {
                    steam_id: live.steam_id,
                    account: live.account.clone(),
                    persona_name: if info.persona_name.is_empty() {
                        live.account.clone()
                    } else {
                        info.persona_name
                    },
                    country: info.ip_country,
                    apps: library.owned_apps.iter().copied().collect(),
                };
                if let Err(err) = offline::save(steam_root, &licenses) {
                    crate::steam::log(&format!("steam service: offline licenses not saved: {err}"));
                }
                return Ok((licenses, true, Some(live)));
            }
            Err(err) => crate::steam::log(&format!("steam service: library unavailable ({err}), using offline licenses")),
        }
    }
    let login = signin::load_saved_login(&[steam_root.to_path_buf()], registry_vdf).map_err(|err| err.code().to_string())?;
    let licenses = offline::load(steam_root, &login.account, login.steam_id).ok_or("no_offline_licenses")?;
    Ok((licenses, false, None))
}

struct GameInstall {
    build_id: u32,
    install_dir: String,
    depots: Vec<u32>,
    language: String,
}

fn ids_of(node: Option<&KVNode>) -> Vec<u32> {
    let mut ids: Vec<u32> = node
        .map(|n| n.children.iter().filter_map(|c| c.name.parse().ok()).collect())
        .unwrap_or_default();
    ids.sort_unstable();
    ids
}

fn guest_dir(library_guest: &str, install_dir: &str) -> String {
    format!("{}/steamapps/common/{install_dir}", library_guest.trim_end_matches('/'))
}

fn game_install(acf: &KVNode, library_guest: &str) -> GameInstall {
    let dir = acf.child("installdir").map(|n| n.as_string("")).unwrap_or_default();
    GameInstall {
        build_id: acf.child("buildid").map(|n| n.as_uint(0) as u32).unwrap_or(0),
        install_dir: if dir.is_empty() { String::new() } else { guest_dir(library_guest, &dir) },
        depots: ids_of(acf.child("InstalledDepots")),
        language: acf
            .child("UserConfig")
            .and_then(|c| c.child("language"))
            .map(|n| n.as_string(""))
            .unwrap_or_default(),
    }
}

/// Every fully installed app of the library, with its folder as the guest sees it.
fn installed_apps(steam_root: &Path, library_guest: &str) -> Vec<(u32, String)> {
    let mut out = Vec::new();
    let Ok(entries) = std::fs::read_dir(steam_root.join("steamapps")) else {
        return out;
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        if !name.starts_with("appmanifest_") || !name.ends_with(".acf") {
            continue;
        }
        let Some(acf) = crate::steam::kv::parse_file(&entry.path()) else {
            continue;
        };
        let app_id = acf.child("appid").map(|n| n.as_uint(0) as u32).unwrap_or(0);
        let flags = acf.child("StateFlags").map(|n| n.as_uint(0)).unwrap_or(0);
        let dir = acf.child("installdir").map(|n| n.as_string("")).unwrap_or_default();
        if app_id != 0 && flags & STATE_FULLY_INSTALLED != 0 && !dir.is_empty() {
            out.push((app_id, guest_dir(library_guest, &dir)));
        }
    }
    out.sort();
    out
}

/// Builds the snapshot for `app_id` and serves it from now on.
pub fn prepare(
    app_id: u32,
    steam_root: &Path,
    registry_vdf: Option<&Path>,
    library_guest: &str,
    language: &str,
) -> Result<Prepared, String> {
    let (licenses, online, live) = account(steam_root, registry_vdf)?;
    let acf = crate::steam::kv::parse_file(&steam_root.join("steamapps").join(format!("appmanifest_{app_id}.acf")));
    let game = acf.as_ref().map(|acf| game_install(acf, library_guest));
    let mut apps = licenses.apps.clone();
    apps.sort_unstable();
    apps.dedup();
    let owned = apps.binary_search(&app_id).is_ok();
    let time_offset = live
        .as_ref()
        .map(|l| l.core().server_time() as i64 - now())
        .unwrap_or(0);
    let playing = live.as_ref().map(|l| l.core().playing_session()).unwrap_or_default();
    let game_language = game.as_ref().map(|g| g.language.clone()).unwrap_or_default();
    publish(Some(Snapshot {
        app_id,
        online,
        steam_id: licenses.steam_id,
        name: licenses.persona_name.clone(),
        country: licenses.country.clone(),
        language: if game_language.is_empty() { language.to_string() } else { game_language },
        time_offset,
        build_id: game.as_ref().map(|g| g.build_id).unwrap_or(0),
        install_dir: game.as_ref().map(|g| g.install_dir.clone()).unwrap_or_default(),
        apps,
        depots: game.map(|g| g.depots).unwrap_or_default(),
        installed: installed_apps(steam_root, library_guest),
        dlc: Vec::new(),
    }));
    crate::steam::log(&format!(
        "steam service: prepared app {app_id} (owned {owned}, online {online}, playing elsewhere {})",
        playing.playing_blocked
    ));
    Ok(Prepared {
        owned,
        online,
        playing_blocked: playing.playing_blocked,
        playing_app: playing.playing_app,
    })
}

/// Tells Steam which game this account plays now (none for 0); `take_over` first stops the game
/// another device of the account plays.
pub fn set_playing(app_id: u32, take_over: bool) -> bool {
    let Some(live) = session::current() else {
        return false;
    };
    let sent = live.set_playing(app_id, take_over);
    PLAYING.store(sent && app_id != 0, Ordering::SeqCst);
    crate::steam::log(&format!("steam service: Steam told the account plays {app_id} (sent {sent})"));
    sent
}

/// The game ended or never started: Steam hears it if it heard the game start, and the snapshot is no
/// longer served.
pub fn end() {
    if PLAYING.swap(false, Ordering::SeqCst) {
        if let Some(live) = session::current() {
            live.set_playing(0, false);
        }
    }
    publish(None);
}

pub fn account_text(snapshot: Option<&Snapshot>, app_id: u32) -> String {
    let Some(s) = snapshot.filter(|s| s.apps.binary_search(&app_id).is_ok()) else {
        return "account\nowned=0\n".to_string();
    };
    let same_game = s.app_id == app_id;
    let join = |ids: &[u32]| ids.iter().map(u32::to_string).collect::<Vec<_>>().join(",");
    let install_dir = if same_game {
        s.install_dir.clone()
    } else {
        s.installed
            .iter()
            .find(|(id, _)| *id == app_id)
            .map(|(_, dir)| dir.clone())
            .unwrap_or_default()
    };
    let mut text = format!(
        "account\nowned=1\nonline={}\nsteam_id={}\napp={app_id}\nbuild={}\ntime={}\nname={}\ncountry={}\nlanguage={}\ninstall_dir={}\napps={}\ndepots={}\n",
        u8::from(s.online),
        s.steam_id,
        if same_game { s.build_id } else { 0 },
        now() + s.time_offset,
        one_line(&s.name),
        one_line(&s.country),
        one_line(&s.language),
        one_line(&install_dir),
        join(&s.apps),
        if same_game { join(&s.depots) } else { String::new() },
    );
    for (id, dir) in &s.installed {
        text.push_str(&format!("installed={id} {}\n", one_line(dir)));
    }
    for (id, have, name) in &s.dlc {
        text.push_str(&format!("dlc={id} {} {}\n", u8::from(*have), one_line(name)));
    }
    text
}

fn read_frame(stream: &mut impl Read) -> Option<String> {
    let mut head = [0u8; 4];
    stream.read_exact(&mut head).ok()?;
    let size = u32::from_le_bytes(head) as usize;
    if size > MAX_FRAME {
        return None;
    }
    let mut body = vec![0u8; size];
    stream.read_exact(&mut body).ok()?;
    Some(String::from_utf8_lossy(&body).into_owned())
}

fn write_frame(stream: &mut impl Write, text: &str) -> bool {
    let mut out = Vec::with_capacity(text.len() + 4);
    out.extend_from_slice(&(text.len() as u32).to_le_bytes());
    out.extend_from_slice(text.as_bytes());
    stream.write_all(&out).is_ok()
}

fn field<'a>(lines: &[&'a str], key: &str) -> Option<&'a str> {
    lines.iter().find_map(|line| line.strip_prefix(key)?.strip_prefix('='))
}

/// Answers one game's connection until it closes.
pub fn serve(mut stream: UnixStream) {
    let mut noted: HashSet<String> = HashSet::new();
    while let Some(text) = read_frame(&mut stream) {
        let lines: Vec<&str> = text.split('\n').collect();
        match lines[0] {
            "hello" => {
                let app_id = field(&lines, "app").and_then(|v| v.parse().ok()).unwrap_or(0);
                let snapshot = current();
                let answer = account_text(snapshot.as_deref(), app_id);
                crate::steam::log(&format!(
                    "steam service: game {app_id} connected (pid {}, owned {})",
                    field(&lines, "pid").unwrap_or("?"),
                    answer.contains("owned=1")
                ));
                if !write_frame(&mut stream, &answer) {
                    return;
                }
            }
            "note" => {
                let what = field(&lines, "what").unwrap_or_default();
                if noted.len() < 512 && noted.insert(what.to_string()) {
                    crate::steam::log(&format!("steam service: {what}"));
                }
            }
            other => crate::steam::log(&format!("steam service: unknown request {:?}", one_line(other))),
        }
    }
}

pub fn spawn_serve(stream: UnixStream) -> bool {
    std::thread::Builder::new()
        .name("steam-service".into())
        .spawn(move || serve(stream))
        .is_ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "metaldeck_bridge_{name}_{}",
            SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()
        ));
        std::fs::create_dir_all(dir.join("steamapps")).unwrap();
        dir
    }

    fn snapshot() -> Snapshot {
        Snapshot {
            app_id: 1118200,
            online: true,
            steam_id: 76561197960287930,
            name: "Ada\nLovelace".into(),
            country: "FR".into(),
            language: "french".into(),
            time_offset: 0,
            build_id: 4242,
            install_dir: "/home/deck/.local/share/Steam/steamapps/common/People Playground".into(),
            apps: vec![480, 1118200],
            depots: vec![1118201],
            installed: vec![(480, "/g/steamapps/common/Spacewar".into())],
            dlc: vec![(1118299, false, "Extra".into())],
        }
    }

    fn ask(client: &mut UnixStream, text: &str) -> String {
        assert!(write_frame(client, text));
        read_frame(client).unwrap()
    }

    #[test]
    fn an_owned_game_hears_the_account_and_its_install() {
        let text = account_text(Some(&snapshot()), 1118200);
        assert!(text.starts_with("account\nowned=1\nonline=1\nsteam_id=76561197960287930\napp=1118200\nbuild=4242\n"));
        assert!(text.contains("\nname=Ada Lovelace\n"), "a name cannot break a line");
        assert!(text.contains("\napps=480,1118200\ndepots=1118201\n"));
        assert!(text.contains("\ninstalled=480 /g/steamapps/common/Spacewar\n"));
        assert!(text.contains("\ndlc=1118299 0 Extra\n"));
        let other = account_text(Some(&snapshot()), 480);
        assert!(other.contains("\nbuild=0\n") && other.contains("\ninstall_dir=/g/steamapps/common/Spacewar\n"));
        assert!(other.contains("\ndepots=\n"));
    }

    #[test]
    fn an_unowned_game_or_no_launch_hears_nothing_about_the_account() {
        assert_eq!(account_text(Some(&snapshot()), 440), "account\nowned=0\n");
        assert_eq!(account_text(None, 1118200), "account\nowned=0\n");
    }

    #[test]
    fn a_connection_is_answered_until_it_closes() {
        publish(Some(snapshot()));
        let (mut client, server) = UnixStream::pair().unwrap();
        let worker = std::thread::spawn(move || serve(server));
        assert!(write_frame(&mut client, "note\nwhat=ISteamUser::GetAuthSessionTicket answered as unavailable\n"));
        let answer = ask(&mut client, "hello\napp=1118200\npid=42\n");
        assert!(answer.contains("owned=1"));
        assert_eq!(ask(&mut client, "hello\napp=440\npid=42\n"), "account\nowned=0\n");
        drop(client);
        worker.join().unwrap();
    }

    #[test]
    fn an_oversized_frame_closes_the_connection() {
        let (mut client, server) = UnixStream::pair().unwrap();
        let worker = std::thread::spawn(move || serve(server));
        client.write_all(&((MAX_FRAME as u32) + 1).to_le_bytes()).unwrap();
        worker.join().unwrap();
        let mut rest = Vec::new();
        assert_eq!(client.read_to_end(&mut rest).unwrap(), 0);
    }

    #[test]
    fn the_game_install_comes_from_its_manifest() {
        let root = scratch("acf");
        std::fs::write(
            root.join("steamapps/appmanifest_1118200.acf"),
            "\"AppState\"\n{\n\t\"appid\"\t\t\"1118200\"\n\t\"StateFlags\"\t\t\"4\"\n\t\"installdir\"\t\t\"People Playground\"\n\t\"buildid\"\t\t\"4242\"\n\t\"InstalledDepots\"\n\t{\n\t\t\"1118202\"\n\t\t{\n\t\t\t\"manifest\"\t\t\"1\"\n\t\t}\n\t\t\"1118201\"\n\t\t{\n\t\t\t\"manifest\"\t\t\"2\"\n\t\t}\n\t}\n\t\"UserConfig\"\n\t{\n\t\t\"language\"\t\t\"english\"\n\t}\n}\n",
        )
        .unwrap();
        std::fs::write(
            root.join("steamapps/appmanifest_480.acf"),
            "\"AppState\"\n{\n\t\"appid\"\t\t\"480\"\n\t\"StateFlags\"\t\t\"1026\"\n\t\"installdir\"\t\t\"Spacewar\"\n}\n",
        )
        .unwrap();
        let acf = crate::steam::kv::parse_file(&root.join("steamapps/appmanifest_1118200.acf")).unwrap();
        let game = game_install(&acf, "/home/deck/.local/share/Steam/");
        assert_eq!(game.build_id, 4242);
        assert_eq!(game.install_dir, "/home/deck/.local/share/Steam/steamapps/common/People Playground");
        assert_eq!(game.depots, vec![1118201, 1118202]);
        assert_eq!(game.language, "english");
        assert_eq!(
            installed_apps(&root, "/home/deck/.local/share/Steam"),
            vec![(1118200, "/home/deck/.local/share/Steam/steamapps/common/People Playground".to_string())],
            "an app still updating is not installed"
        );
        let _ = std::fs::remove_dir_all(root);
    }
}
