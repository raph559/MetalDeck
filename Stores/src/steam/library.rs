//! The signed-in account's library: licenses → packages (PICS) → apps (PICS, with access
//! tokens). Only apps of type `game` are listed.

use crate::steam::pb::cmsg_client_pics::{PicsAppInfoReq, PicsPackageInfoReq};
use crate::steam::session::Session;
use crate::steam::vdf::{self, KVNode};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};

const PACKAGE_BATCH: usize = 200;
const APP_BATCH: usize = 100;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct LaunchEntry {
    pub executable: String,
    pub arguments: String,
    pub working_dir: String,
    // Steam's label for the entry; empty for the plain Play one.
    pub description: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Game {
    pub app_id: u32,
    pub name: String,
    pub install_dir: String,
    pub app_type: String,
    pub free: bool,
    pub linux_launch: Option<LaunchEntry>,
    pub linux_launches: Vec<LaunchEntry>,
    pub linux_download: u64,
    pub linux_disk: u64,
    pub developer: String,
    pub publisher: String,
    pub released: u64,
    pub review_score: u32,
    pub review_percent: u32,
    pub metacritic: u32,
    pub controller_support: String,
    pub cover_path: String,
    pub hero_path: String,
    pub logo_path: String,
}

#[derive(Clone, Debug, Default)]
pub struct Library {
    /// Every app id the account's licenses grant (games, DLC, tools …).
    pub owned_apps: HashSet<u32>,
    /// Every depot id the account's licenses grant; the client installs no other depot of an app.
    pub owned_depots: HashSet<u32>,
    /// The apps and depots of package 0, the basic Steam license every account has: tools such as
    /// Steam's Linux runtime, installed as games need them, never listed as the account's games.
    pub basic_apps: HashSet<u32>,
    pub basic_depots: HashSet<u32>,
    games: Option<Vec<Game>>,
}

fn package_ids(buffer: &[u8], key: &str) -> Vec<u32> {
    let Some((_id, root)) = vdf::parse_binary_package(buffer) else {
        return Vec::new();
    };
    root.child(key)
        .map(|node| {
            node.children
                .iter()
                .map(|c| c.as_uint(0) as u32)
                .filter(|id| *id != 0)
                .collect()
        })
        .unwrap_or_default()
}

pub fn package_app_ids(buffer: &[u8]) -> Vec<u32> {
    package_ids(buffer, "appids")
}

pub fn package_depot_ids(buffer: &[u8]) -> Vec<u32> {
    package_ids(buffer, "depotids")
}

fn str_at(node: &KVNode, path: &[&str]) -> String {
    let mut cur = node;
    for key in path {
        match cur.child(key) {
            Some(next) => cur = next,
            None => return String::new(),
        }
    }
    if cur.is_object() {
        String::new()
    } else {
        cur.as_string("")
    }
}

// The Linux entries Steam's Play offers for the public branch, default ones first, in Steam's order. Servers,
// editors, VR, safe mode and the like are never Play; an entry tied to other branches is left out.
fn linux_launch_entries(info: &KVNode) -> Vec<LaunchEntry> {
    let Some(launch) = info.child("config").and_then(|c| c.child("launch")) else {
        return Vec::new();
    };
    let mut ranked: Vec<(u8, u32, LaunchEntry)> = Vec::new();
    for entry in launch.children.iter().filter(|c| c.is_object()) {
        let kind = str_at(entry, &["type"]).to_ascii_lowercase();
        let rank = match kind.as_str() {
            "" | "default" => 0,
            "none" => 1,
            k if k.starts_with("option") => 2,
            _ => continue,
        };
        let executable = str_at(entry, &["executable"]).replace('\\', "/");
        if executable.is_empty() {
            continue;
        }
        let oslist = str_at(entry, &["config", "oslist"]).to_ascii_lowercase();
        let systems: Vec<&str> = oslist
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        let lower = executable.to_ascii_lowercase();
        let is_linux = systems.contains(&"linux")
            || (systems.is_empty() && !lower.ends_with(".exe") && !lower.ends_with(".bat"));
        if !is_linux {
            continue;
        }
        let branches = str_at(entry, &["config", "BetaKey"]);
        if !branches.trim().is_empty() && !branches.split_whitespace().any(|b| b == "public") {
            continue;
        }
        let candidate = LaunchEntry {
            executable,
            arguments: str_at(entry, &["arguments"]),
            working_dir: str_at(entry, &["workingdir"]).replace('\\', "/"),
            description: str_at(entry, &["description"]),
        };
        if ranked.iter().any(|(_, _, e)| {
            e.executable == candidate.executable && e.arguments.trim() == candidate.arguments.trim()
        }) {
            continue;
        }
        let key = entry.name.parse::<u32>().unwrap_or(u32::MAX);
        ranked.push((rank, key, candidate));
    }
    ranked.sort_by_key(|(rank, key, _)| (*rank, *key));
    ranked.into_iter().map(|(_, _, e)| e).collect()
}

/// Each depot of an app as the size count saw it, for the log when a Linux game's size comes out at 0.
fn depot_summary(info: &KVNode) -> String {
    let Some(depots) = info.child("depots") else {
        return "no depots".to_string();
    };
    let mut parts = Vec::new();
    for depot in &depots.children {
        if depot.name.parse::<u32>().is_err() || !depot.is_object() {
            continue;
        }
        let os = depot.child("config").map(|c| str_at(c, &["oslist"])).unwrap_or_default();
        let flags: Vec<&str> = ["dlcappid", "sharedinstall", "depotfromapp", "optional"]
            .into_iter()
            .filter(|key| depot.child(key).is_some())
            .collect();
        let public = match depot.child("manifests").and_then(|m| m.child("public")) {
            None => "no public manifest".to_string(),
            Some(p) if p.is_object() => format!("size {:?}", str_at(p, &["size"])),
            Some(_) => format!("gid only, maxsize {:?}", str_at(depot, &["maxsize"])),
        };
        let mut fields = vec![depot.name.clone(), format!("os={}", if os.is_empty() { "-" } else { &os })];
        if !flags.is_empty() {
            fields.push(flags.join("+"));
        }
        fields.push(public);
        parts.push(fields.join(" "));
    }
    if parts.is_empty() {
        "no depots".to_string()
    } else {
        parts.join("; ")
    }
}

fn asset_path(common: &KVNode, key: &str) -> String {
    let Some(asset) = common.child("library_assets_full").and_then(|a| a.child(key)) else {
        return String::new();
    };
    for size in ["image2x", "image"] {
        if let Some(images) = asset.child(size) {
            if let Some(en) = images.child("english") {
                let s = en.as_string("");
                if !s.is_empty() {
                    return s;
                }
            }
            if let Some(first) = images.children.first() {
                let s = first.as_string("");
                if !s.is_empty() {
                    return s;
                }
            }
        }
    }
    String::new()
}

/// A library entry for an app, or `None` when it is not a game.
pub fn game_from_appinfo(app_id: u32, appinfo: &KVNode) -> Option<Game> {
    let info = crate::steam::plan::appinfo_root(appinfo);
    let app_type = crate::steam::plan::app_type(info);
    if !app_type.eq_ignore_ascii_case("game") {
        return None;
    }
    let name = crate::steam::plan::app_name(info);
    if name.is_empty() {
        return None;
    }
    // A Linux game is one MetalDeck can install for Linux: a Linux launch entry alone, without Linux content in the
    // public branch, is not. Its size is what that install writes.
    let linux_plan = crate::steam::plan::plan_app_for_os(
        app_id,
        info,
        &HashSet::new(),
        None,
        "english",
        crate::steam::plan::TargetOs::Linux,
    )
    .ok();
    let (linux_download, linux_disk) = linux_plan
        .as_ref()
        .map(|plan| (plan.download_bytes(), plan.install_bytes()))
        .unwrap_or((0, 0));
    let common = info.child("common");
    let mut developer = String::new();
    let mut publisher = String::new();
    if let Some(assocs) = common.and_then(|c| c.child("associations")) {
        for assoc in &assocs.children {
            let n = str_at(assoc, &["name"]);
            if n.is_empty() {
                continue;
            }
            match str_at(assoc, &["type"]).as_str() {
                "developer" if developer.is_empty() => developer = n,
                "publisher" if publisher.is_empty() => publisher = n,
                _ => {}
            }
        }
    }
    if developer.is_empty() {
        developer = str_at(info, &["extended", "developer"]);
    }
    if publisher.is_empty() {
        publisher = str_at(info, &["extended", "publisher"]);
    }
    let released = common
        .and_then(|c| {
            c.child("steam_release_date")
                .or_else(|| c.child("original_release_date"))
        })
        .map(|n| n.as_uint(0))
        .unwrap_or(0);
    let review_score = common
        .and_then(|c| c.child("review_score"))
        .map(|n| n.as_uint(0) as u32)
        .unwrap_or(0);
    let review_percent = common
        .and_then(|c| c.child("review_percentage"))
        .map(|n| n.as_uint(0) as u32)
        .unwrap_or(0);
    let metacritic = common
        .and_then(|c| c.child("metacritic_score"))
        .map(|n| n.as_uint(0) as u32)
        .unwrap_or(0);
    let controller_support = common
        .map(|c| str_at(c, &["controller_support"]).to_ascii_lowercase())
        .unwrap_or_default();
    let (cover_path, hero_path, logo_path) = common
        .map(|c| {
            (
                asset_path(c, "library_capsule"),
                asset_path(c, "library_hero"),
                asset_path(c, "library_logo"),
            )
        })
        .unwrap_or_default();
    let linux_launches = if linux_plan.is_some() {
        linux_launch_entries(info)
    } else {
        Vec::new()
    };
    Some(Game {
        app_id,
        name,
        install_dir: crate::steam::plan::app_install_dir(info),
        app_type: app_type.to_ascii_lowercase(),
        free: crate::steam::plan::is_free(info),
        linux_launch: linux_launches.first().cloned(),
        linux_launches,
        linux_download,
        linux_disk,
        developer,
        publisher,
        released,
        review_score,
        review_percent,
        metacritic,
        controller_support,
        cover_path,
        hero_path,
        logo_path,
    })
}

pub fn sort_games(games: &mut [Game]) {
    games.sort_by(|a, b| {
        a.name
            .to_lowercase()
            .cmp(&b.name.to_lowercase())
            .then(a.app_id.cmp(&b.app_id))
    });
}

pub fn games_json(games: &[Game]) -> Value {
    json!({
        "ok": true,
        "games": games.iter().map(|g| json!({
            "appId": g.app_id,
            "name": g.name,
            "installDir": g.install_dir,
            "type": g.app_type,
            "free": g.free,
            "launch": g.linux_launch.as_ref().map(|l| json!({
                "executable": l.executable,
                "arguments": l.arguments,
                "workingDir": l.working_dir,
            })),
            "launches": g.linux_launches.iter().map(|l| json!({
                "executable": l.executable,
                "arguments": l.arguments,
                "workingDir": l.working_dir,
                "description": l.description,
            })).collect::<Vec<_>>(),
            "linuxDownload": g.linux_download,
            "linuxDisk": g.linux_disk,
            "developer": g.developer,
            "publisher": g.publisher,
            "released": g.released,
            "reviewScore": g.review_score,
            "reviewPercent": g.review_percent,
            "metacritic": g.metacritic,
            "controllerSupport": g.controller_support,
            "coverPath": g.cover_path,
            "heroPath": g.hero_path,
            "logoPath": g.logo_path,
        })).collect::<Vec<_>>(),
    })
}

// ELicenseFlags bits where Steam no longer grants depot access: Expired, CancelledByUser,
// CancelledByAdmin, CancelledByFriendlyFraudLock, NotActivated, PendingRefund,
// CancelledByPartner. RegionRestrictionExpired (0x200) means the 90-day region lock ended,
// so the license is still active.
const INACTIVE_LICENSE_FLAGS: u32 =
    0x08 | 0x10 | 0x20 | 0x400 | 0x800 | 0x2000 | 0x40000;

fn license_is_active(flags: u32) -> bool {
    (flags & INACTIVE_LICENSE_FLAGS) == 0
}

impl Library {
    /// Licenses → package PICS → owned app ids. Package 0 (the basic Steam license every account
    /// has) is kept apart, in `basic_apps`.
    pub fn load(session: &Session) -> Result<Library, String> {
        let licenses = session
            .core()
            .license_list()
            .ok_or_else(|| "no license list from Steam".to_string())?;
        let mut tokens: HashMap<u32, u64> = HashMap::new();
        let mut inactive = 0usize;
        let mut inactive_bits = 0u32;
        for license in &licenses {
            if !license_is_active(license.flags) {
                inactive += 1;
                inactive_bits |= license.flags & INACTIVE_LICENSE_FLAGS;
                continue;
            }
            let entry = tokens.entry(license.package_id).or_insert(0);
            if license.access_token != 0 {
                *entry = license.access_token;
            }
        }
        let mut package_ids: Vec<u32> = tokens.keys().copied().collect();
        package_ids.sort_unstable();
        let mut owned_apps = HashSet::new();
        let mut owned_depots = HashSet::new();
        let mut basic_apps = HashSet::new();
        let mut basic_depots = HashSet::new();
        // A package the CM left out of its answer (neither info nor unknown) is asked once more;
        // ownership is not published while one is still unanswered.
        let mut pending = package_ids.clone();
        for attempt in 0..2 {
            let mut unanswered = Vec::new();
            for batch in pending.chunks(PACKAGE_BATCH) {
                let request = batch
                    .iter()
                    .map(|id| PicsPackageInfoReq {
                        packageid: *id,
                        access_token: tokens.get(id).copied().unwrap_or(0),
                    })
                    .collect();
                let response = session
                    .pics_product_info(request, Vec::new())
                    .ok_or_else(|| "package info request failed".to_string())?;
                let answered: HashSet<u32> = response
                    .packages
                    .iter()
                    .map(|p| p.packageid)
                    .chain(response.unknown_packageids.iter().copied())
                    .collect();
                for package in &response.packages {
                    let (apps, depots) = if package.packageid == 0 {
                        (&mut basic_apps, &mut basic_depots)
                    } else {
                        (&mut owned_apps, &mut owned_depots)
                    };
                    apps.extend(package_app_ids(&package.buffer));
                    depots.extend(package_depot_ids(&package.buffer));
                }
                unanswered.extend(batch.iter().copied().filter(|id| !answered.contains(id)));
            }
            pending = unanswered;
            if pending.is_empty() {
                break;
            }
            if attempt == 1 {
                return Err(format!("package info incomplete ({} unanswered)", pending.len()));
            }
        }
        crate::steam::log(&format!(
            "library: licenses={} inactive={} (mask=0x{:x}) packages={} apps={}",
            licenses.len(),
            inactive,
            inactive_bits,
            package_ids.len(),
            owned_apps.len()
        ));
        Ok(Library {
            owned_apps,
            owned_depots,
            basic_apps,
            basic_depots,
            games: None,
        })
    }

    pub fn cached_games(&self) -> Option<Vec<Game>> {
        self.games.clone()
    }

    pub fn owns(&self, app_id: u32) -> bool {
        self.owned_apps.contains(&app_id)
    }

    /// The depots an install of the app may fetch: the account's, or the basic license's for its
    /// tools. None when no license grants the app.
    pub fn install_grant(&self, app_id: u32) -> Option<&HashSet<u32>> {
        if self.owns(app_id) {
            Some(&self.owned_depots)
        } else if self.basic_apps.contains(&app_id) {
            Some(&self.basic_depots)
        } else {
            None
        }
    }

    /// App PICS for every owned app (access tokens first), filtered to games, sorted by name.
    pub fn load_games(&self, session: &Session) -> Result<Vec<Game>, String> {
        if let Some(games) = &self.games {
            return Ok(games.clone());
        }
        let mut app_ids: Vec<u32> = self.owned_apps.iter().copied().collect();
        app_ids.sort_unstable();
        let mut tokens: HashMap<u32, u64> = HashMap::new();
        // A failed token batch is asked once more, then fails the load: without its tokens the
        // apps would come back `missing_token` and be cached as non-games.
        for batch in app_ids.chunks(APP_BATCH * 5) {
            let response = session
                .pics_access_tokens(Vec::new(), batch.to_vec())
                .or_else(|| session.pics_access_tokens(Vec::new(), batch.to_vec()))
                .ok_or_else(|| "access token request failed".to_string())?;
            for token in response.app_access_tokens {
                tokens.insert(token.appid, token.access_token);
            }
        }
        let mut games = Vec::new();
        let mut sizeless = Vec::new();
        // An app whose appinfo did not arrive (left out, or its HTTP delivery failed) is asked
        // once more; it is not taken for a non-game while its metadata is missing.
        let mut pending = app_ids;
        for attempt in 0..2 {
            let mut unresolved = Vec::new();
            for batch in pending.chunks(APP_BATCH) {
                let request = batch
                    .iter()
                    .map(|id| PicsAppInfoReq {
                        appid: *id,
                        access_token: tokens.get(id).copied().unwrap_or(0),
                        only_public_obsolete: false,
                    })
                    .collect();
                let response = session
                    .pics_product_info(Vec::new(), request)
                    .ok_or_else(|| "app info request failed".to_string())?;
                let mut settled: HashSet<u32> = response.unknown_appids.iter().copied().collect();
                for app in &response.apps {
                    if app.buffer.is_empty() {
                        if app.missing_token {
                            settled.insert(app.appid);
                        }
                        continue;
                    }
                    settled.insert(app.appid);
                    let Some(root) = vdf::parse_auto(&app.buffer) else {
                        continue;
                    };
                    if let Some(game) = game_from_appinfo(app.appid, &root) {
                        if game.linux_launch.is_some() && game.linux_disk == 0 {
                            let info = crate::steam::plan::appinfo_root(&root);
                            sizeless.push(format!("{} ({}): {}", game.name, game.app_id, depot_summary(info)));
                        }
                        games.push(game);
                    }
                }
                unresolved.extend(batch.iter().copied().filter(|id| !settled.contains(id)));
            }
            pending = unresolved;
            if pending.is_empty() {
                break;
            }
            if attempt == 1 {
                return Err(format!("app info incomplete ({} unresolved)", pending.len()));
            }
        }
        sort_games(&mut games);
        if !sizeless.is_empty() {
            crate::steam::log(&format!(
                "library: {} Linux games without a size: {}",
                sizeless.len(),
                sizeless.iter().take(15).cloned().collect::<Vec<_>>().join(" | ")
            ));
        }
        Ok(games)
    }

    pub fn with_games(&self, games: Vec<Game>) -> Library {
        Library {
            owned_apps: self.owned_apps.clone(),
            owned_depots: self.owned_depots.clone(),
            basic_apps: self.basic_apps.clone(),
            basic_depots: self.basic_depots.clone(),
            games: Some(games),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_games_only_and_sorts_by_name() {
        let parse = |t: &str| vdf::parse_text(t.as_bytes()).unwrap();
        let game = parse(
            r#""appinfo" { "common" { "name" "brawlhalla" "type" "Game" "freetogame" "1" } "config" { "installdir" "Brawlhalla" } }"#,
        );
        let tool = parse(r#""appinfo" { "common" { "name" "Proton" "type" "Tool" } }"#);
        let other = parse(r#""appinfo" { "common" { "name" "Alpha" "type" "game" } }"#);
        assert!(game_from_appinfo(5, &tool).is_none());
        let mut games = vec![
            game_from_appinfo(291550, &game).unwrap(),
            game_from_appinfo(10, &other).unwrap(),
        ];
        sort_games(&mut games);
        assert_eq!(games[0].name, "Alpha");
        assert_eq!(games[1].install_dir, "Brawlhalla");
        assert!(games[1].free);
        let json = games_json(&games);
        assert_eq!(json["games"][1]["appId"], 291550);
        assert_eq!(json["games"][1]["type"], "game");
        assert_eq!(json["games"][0]["free"], false);
    }

    #[test]
    fn tools_of_the_basic_license_install_with_its_depots_and_stay_out_of_the_games() {
        let library = Library {
            owned_apps: HashSet::from([294100]),
            owned_depots: HashSet::from([294101]),
            basic_apps: HashSet::from([4183110]),
            basic_depots: HashSet::from([4183111]),
            games: None,
        };
        assert_eq!(library.install_grant(294100), Some(&HashSet::from([294101])));
        assert_eq!(library.install_grant(4183110), Some(&HashSet::from([4183111])));
        assert_eq!(library.install_grant(570), None);
        assert!(!library.owns(4183110));
    }

    #[test]
    fn play_offers_every_linux_entry_of_the_public_branch_default_first() {
        let info = vdf::parse_text(
            br#""appinfo" { "common" { "name" "Hearts of Iron IV" "type" "game" }
                "depots" { "394362" { "config" { "oslist" "linux" } "manifests" { "public" { "gid" "1" "size" "9" } } } }
                "config" { "installdir" "Hearts of Iron IV" "launch" {
                "0" { "executable" "dowser.exe" "arguments" "-- " "type" "default" "config" { "oslist" "windows" } }
                "2" { "executable" "dowser" "arguments" "-- " "type" "default" "config" { "oslist" "linux" } }
                "8" { "executable" "hoi4" "config" { "oslist" "linux" "BetaKey" "1.0.0 1.7.1" }
                      "description" "Launch game (1.7.1 and older)" }
                "11" { "executable" "run_hoi4" "config" { "oslist" "linux" "BetaKey" "public open_beta 1.19.5.0" }
                       "description" "Launch game (skip launcher)" }
                "12" { "executable" "tool" "type" "server" "config" { "oslist" "linux" } }
            } } }"#,
        )
        .unwrap();
        let game = game_from_appinfo(394360, &info).unwrap();
        let launches: Vec<(&str, &str)> = game
            .linux_launches
            .iter()
            .map(|l| (l.executable.as_str(), l.description.as_str()))
            .collect();
        assert_eq!(launches, vec![("dowser", ""), ("run_hoi4", "Launch game (skip launcher)")]);
        let json = games_json(&[game]);
        assert_eq!(json["games"][0]["launch"]["executable"], "dowser");
        assert_eq!(json["games"][0]["launches"][1]["description"], "Launch game (skip launcher)");
        assert_eq!(json["games"][0]["launches"][1]["executable"], "run_hoi4");
    }

    #[test]
    fn a_linux_launch_without_linux_content_in_the_public_branch_is_no_linux_game() {
        let info = vdf::parse_text(
            br#""appinfo" { "common" { "name" "Survival" "type" "game" } "config" { "installdir" "Survival"
                "launch" { "0" { "executable" "Game.exe" "config" { "oslist" "windows" } }
                           "1" { "executable" "game.sh" "config" { "oslist" "linux" } } } }
                "depots" {
                    "11" { "config" { "oslist" "windows" }
                           "manifests" { "public" { "gid" "5" "size" "100" "download" "40" } } }
                    "12" { "config" { "oslist" "linux" } } } }"#,
        )
        .unwrap();
        let game = game_from_appinfo(1, &info).unwrap();
        assert!(game.linux_launch.is_none() && game.linux_launches.is_empty());
        assert_eq!((game.linux_disk, game.linux_download), (0, 0));
    }

    #[test]
    fn a_linux_games_size_is_what_its_install_writes() {
        let info = vdf::parse_text(
            br#""appinfo" { "common" { "name" "Colony" "type" "game" } "config" { "installdir" "Colony"
                "launch" { "0" { "executable" "Colony.x86_64" "config" { "oslist" "linux" } } } }
                "depots" {
                    "21" { "config" { "oslist" "linux" "osarch" "64" }
                           "manifests" { "public" { "gid" "1" "size" "300" "download" "100" } } }
                    "22" { "config" { "oslist" "linux" "osarch" "32" }
                           "manifests" { "public" { "gid" "2" "size" "290" "download" "90" } } }
                    "23" { "manifests" { "public" { "gid" "3" "size" "50" "download" "20" } } }
                    "24" { "config" { "oslist" "windows" }
                           "manifests" { "public" { "gid" "4" "size" "999" "download" "999" } } } } }"#,
        )
        .unwrap();
        let game = game_from_appinfo(2, &info).unwrap();
        assert_eq!(game.linux_launch.as_ref().map(|l| l.executable.as_str()), Some("Colony.x86_64"));
        assert_eq!((game.linux_disk, game.linux_download), (350, 120));
    }

    #[test]
    fn the_depot_summary_says_why_no_size_was_counted() {
        let info = vdf::parse_text(
            br#""appinfo" { "depots" {
                "11" { "config" { "oslist" "windows" } "manifests" { "public" { "gid" "5" "size" "100" } } }
                "12" { "depotfromapp" "10" "sharedinstall" "1" }
                "13" { "maxsize" "300" "manifests" { "public" "7" } }
                "branches" { "public" { "buildid" "1" } }
            } }"#,
        )
        .unwrap();
        assert_eq!(
            depot_summary(crate::steam::plan::appinfo_root(&info)),
            r#"11 os=windows size "100"; 12 os=- sharedinstall+depotfromapp no public manifest; 13 os=- gid only, maxsize "300""#
        );
    }

    #[test]
    fn inactive_license_flags_are_filtered_while_active_flags_stay() {
        assert!(license_is_active(0));
        assert!(license_is_active(0x01)); // Renew
        assert!(license_is_active(0x80)); // ImportedFromSteam2
        assert!(license_is_active(0x200)); // RegionRestrictionExpired (90-day lock elapsed)
        assert!(license_is_active(0x4000)); // Borrowed
        assert!(license_is_active(0x100000)); // PreferredOwner
        for flag in [0x08, 0x10, 0x20, 0x400, 0x800, 0x2000, 0x40000] {
            assert!(!license_is_active(flag), "flag 0x{flag:x} should be inactive");
        }
    }
}
