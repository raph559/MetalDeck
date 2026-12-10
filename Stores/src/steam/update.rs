//! Game updates: which installed games Steam has a newer public build for, and what an update does to the files a
//! new build no longer lists. The install itself is `install::run` on the existing folder: the depot writer takes the
//! chunks the installed build has at the same place as written, checks the others on disk and fetches what differs.

use crate::steam::content_manifest::ContentManifest;
use crate::steam::depot_downloader::{prepare_depot, DepotError, PreparedDepot};
use crate::steam::depot_config::DepotConfigStore;
use crate::steam::depot_writer::path_is_safe;
use crate::steam::kv;
use crate::steam::pb::ccontentserverdirectory::CContentServerDirectoryServerInfo;
use crate::steam::pb::cmsg_client_pics::{CMsgClientPICSProductInfoResponse, PicsAppInfoReq};
use crate::steam::plan;
use crate::steam::register::LibraryRoot;
use crate::steam::session::Session;
use crate::steam::vdf;
use serde_json::{json, Value};
use std::collections::hash_map::Entry;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::sync::atomic::AtomicBool;

const APP_BATCH: usize = 100;
const DEPOT_FILE_FLAG_DIRECTORY: u32 = 64;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AvailableUpdate {
    pub app_id: u32,
    pub installed_build: u64,
    pub public_build: u64,
}

/// An update is on offer when Steam gave a public build, the install records a build, and they differ. The same
/// rule as `register::takeover`, so an update shown is one `install::run` takes the update path for.
pub fn is_update(installed_build: u64, public_build: u64) -> bool {
    installed_build != 0 && public_build != 0 && installed_build != public_build
}

/// The installed games `public` (the builds Steam answered with) shows out of date, by app id. An app Steam did not
/// answer for is not in `public` and is never reported.
pub fn find_updates(installed: &[(u32, u64)], public: &HashMap<u32, u64>) -> Vec<AvailableUpdate> {
    let mut seen = HashSet::new();
    let mut found: Vec<AvailableUpdate> = installed
        .iter()
        .filter(|(app_id, _)| seen.insert(*app_id))
        .filter_map(|&(app_id, installed_build)| {
            let public_build = public.get(&app_id).copied()?;
            is_update(installed_build, public_build).then_some(AvailableUpdate {
                app_id,
                installed_build,
                public_build,
            })
        })
        .collect();
    found.sort_by_key(|update| update.app_id);
    found
}

/// The public build of each app a PICS answer carries appinfo for; an app it left out, or gave no public build, is
/// not in the map.
pub fn public_builds(response: &CMsgClientPICSProductInfoResponse) -> HashMap<u32, u64> {
    response
        .apps
        .iter()
        .filter(|app| !app.buffer.is_empty())
        .filter_map(|app| {
            let root = vdf::parse_auto(&app.buffer)?;
            let build = plan::public_build_id(plan::appinfo_root(&root));
            (build != 0).then_some((app.appid, build))
        })
        .collect()
}

/// One batched ask for the installed games: their access tokens in one request, their appinfo in one per
/// `APP_BATCH`. `installed` is (app id, build recorded in its manifest).
pub fn check(session: &Session, installed: &[(u32, u64)]) -> Result<Value, String> {
    let mut ids: Vec<u32> = installed
        .iter()
        .filter(|(_, build)| *build != 0)
        .map(|(app_id, _)| *app_id)
        .collect();
    ids.sort_unstable();
    ids.dedup();
    if ids.is_empty() {
        return Ok(json!({"ok": true, "updates": [], "answered": 0}));
    }
    let tokens: HashMap<u32, u64> = session
        .pics_access_tokens(Vec::new(), ids.clone())
        .or_else(|| session.pics_access_tokens(Vec::new(), ids.clone()))
        .ok_or_else(|| "access token request failed".to_string())?
        .app_access_tokens
        .iter()
        .map(|token| (token.appid, token.access_token))
        .collect();
    let mut public = HashMap::new();
    for batch in ids.chunks(APP_BATCH) {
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
        public.extend(public_builds(&response));
    }
    let updates = find_updates(installed, &public);
    crate::steam::log(&format!(
        "updates: checked={} answered={} outdated={}",
        ids.len(),
        public.len(),
        updates.len()
    ));
    Ok(json!({
        "ok": true,
        "answered": public.len(),
        "updates": updates.iter().map(|u| json!({
            "appId": u.app_id,
            "installed": u.installed_build,
            "public": u.public_build,
        })).collect::<Vec<_>>(),
    }))
}

/// The depot → manifest pairs the app's manifest records as installed, read before an update rewrites it.
pub fn installed_manifests(library: &LibraryRoot, app_id: u32) -> Vec<(u32, u64)> {
    let Some(acf) = kv::parse_file(&library.acf_path(app_id)) else {
        return Vec::new();
    };
    let Some(depots) = acf.child("InstalledDepots") else {
        return Vec::new();
    };
    depots
        .children
        .iter()
        .filter_map(|depot| {
            let depot_id = depot.name.parse::<u32>().ok()?;
            let manifest = kv::get_str(depot, "manifest")?.parse::<u64>().ok()?;
            Some((depot_id, manifest))
        })
        .collect()
}

/// The depots an update leaves as they are: the manifest the build now lists is the one the game has installed, so
/// nothing in them changed and they are neither read nor fetched again, as the client does. Only when the files hold
/// the installed build (`installed_on_disk`).
pub fn unchanged_depots(before: &[(u32, u64)], now: &[(u32, u64)], installed_on_disk: bool) -> Vec<(u32, u64)> {
    if !installed_on_disk {
        return Vec::new();
    }
    now.iter().copied().filter(|pair| before.contains(pair)).collect()
}

/// The files on disk hold the installed build `before` lists wherever this update leaves it as it is: the install was
/// finished as the update began, or the run that began this same update found it finished and recorded these same
/// manifests in the journal (`DepotConfigStore::set_update_from`) before it wrote anything. Runs of one update write
/// only the chunks it changes. Without that record (a stop part way through an update toward another build, a journal
/// iOS purged) any file may hold other bytes, so everything is read.
pub fn installed_on_disk(finished_at_start: bool, recorded: Option<&BTreeMap<u32, u64>>, before: &[(u32, u64)]) -> bool {
    if finished_at_start {
        return true;
    }
    let before: BTreeMap<u32, u64> = before.iter().copied().collect();
    !before.is_empty() && recorded == Some(&before)
}

/// The app's manifest reads as a finished install, as the update begins.
pub fn finished_install(library: &LibraryRoot, app_id: u32) -> bool {
    kv::parse_file(&library.acf_path(app_id))
        .is_some_and(|acf| crate::steam::register::state_is_finished(kv::get_u64(&acf, "StateFlags")))
}

/// A path as the phone's volume tells paths apart: without case, either slash.
pub fn same_name(name: &str) -> String {
    name.replace('\\', "/").to_lowercase()
}

/// The paths the manifests the game had list and the ones it has now do not: what an update takes off the disk.
/// Directories are left; names compare without case, since the phone's volume does not tell `Data/A.dll` from
/// `data/a.dll`, and a file the new build renamed that way is still there.
pub fn dropped_files(old: &[&ContentManifest], new: &[&ContentManifest]) -> Vec<String> {
    let kept: HashSet<String> = new
        .iter()
        .flat_map(|manifest| manifest.files.iter())
        .map(|file| same_name(&file.filename))
        .collect();
    let mut dropped = BTreeMap::new();
    for file in old.iter().flat_map(|manifest| manifest.files.iter()) {
        if file.flags & DEPOT_FILE_FLAG_DIRECTORY != 0 || !path_is_safe(&file.filename) {
            continue;
        }
        let key = same_name(&file.filename);
        if !kept.contains(&key) {
            dropped.insert(key, file.filename.clone());
        }
    }
    dropped.into_values().collect()
}

/// Removes `names` from the install folder, then the folders they leave empty. Only a path whose folder really is
/// inside `root` is touched, so a link the game made inside its folder can't lead a removal outside it.
pub fn remove_files(root: &Path, names: &[String]) -> usize {
    let Ok(root) = fs::canonicalize(root) else {
        return 0;
    };
    let mut removed = 0;
    for name in names {
        let path = root.join(name);
        let Some(parent) = path.parent() else { continue };
        let Ok(real) = fs::canonicalize(parent) else { continue };
        if !real.starts_with(&root) {
            continue;
        }
        let Ok(meta) = fs::symlink_metadata(&path) else { continue };
        if (meta.is_file() || meta.file_type().is_symlink()) && fs::remove_file(&path).is_ok() {
            removed += 1;
            let mut folder = real;
            while folder != root && fs::remove_dir(&folder).is_ok() {
                if !folder.pop() {
                    break;
                }
            }
        }
    }
    removed
}

/// The installed build's manifests of the depots whose manifest the update changes (`now`), fetched like the new
/// ones before anything is written: what they share with the new ones at the same place is not read again, and what
/// they list and the new ones don't comes off the disk at the end. A depot whose manifest can't be had is left out, and
/// the update goes on: its files are all read and none of them is removed. The journal keeps them, so a resumed run
/// does not fetch them again.
#[allow(clippy::too_many_arguments)]
pub fn fetch_installed(
    session: &Session,
    servers: &[CContentServerDirectoryServerInfo],
    journal: &DepotConfigStore,
    ca_bundle_path: &str,
    app_id: u32,
    before: &[(u32, u64)],
    now: &[(u32, u64)],
    cancel: &AtomicBool,
    log: &dyn Fn(&str),
) -> Result<Vec<PreparedDepot>, DepotError> {
    let mut old = Vec::new();
    for &(depot_id, manifest_id) in now {
        let Some(&(_, installed)) = before.iter().find(|(id, _)| *id == depot_id) else {
            continue;
        };
        if installed == manifest_id {
            continue;
        }
        match prepare_depot(session, servers, Some(journal), ca_bundle_path, app_id, depot_id, installed, cancel) {
            Ok(prepared) => old.push(prepared),
            Err(DepotError::Cancelled) => return Err(DepotError::Cancelled),
            Err(err) => log(&format!(
                "update: the files depot {depot_id} had before are not known ({}), so all of them are read and none \
is removed",
                err.message()
            )),
        }
    }
    Ok(old)
}

/// Paths, as `same_name` gives them, that more than one depot lists, in the manifest it has now or the one it had
/// (`manifests` holds both, by depot id): the file on disk may be either depot's, so neither is taken as written.
pub fn contested_paths(manifests: &[(u32, &ContentManifest)]) -> HashSet<String> {
    let mut owner: HashMap<String, u32> = HashMap::new();
    let mut contested = HashSet::new();
    for &(depot, manifest) in manifests {
        for file in &manifest.files {
            let name = same_name(&file.filename);
            match owner.entry(name) {
                Entry::Vacant(slot) => {
                    slot.insert(depot);
                }
                Entry::Occupied(slot) if *slot.get() != depot => {
                    contested.insert(slot.key().clone());
                }
                Entry::Occupied(_) => {}
            }
        }
    }
    contested
}

/// After an update's files are written: the files the old build had (`old`, from `fetch_installed`) and the new one
/// dropped come off the disk.
pub fn remove_dropped(old: &[PreparedDepot], now: &[(PreparedDepot, u32)], game_dir: &Path) -> usize {
    let old_manifests: Vec<&ContentManifest> = old.iter().map(|p| &p.manifest).collect();
    let new_manifests: Vec<&ContentManifest> = now.iter().map(|(p, _)| &p.manifest).collect();
    remove_files(game_dir, &dropped_files(&old_manifests, &new_manifests))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::steam::content_manifest::FileMapping;
    use crate::steam::pb::cmsg_client_pics::PicsAppInfoResp;

    fn builds(pairs: &[(u32, u64)]) -> HashMap<u32, u64> {
        pairs.iter().copied().collect()
    }

    #[test]
    fn a_different_public_build_is_an_update_either_way() {
        assert!(is_update(100, 101));
        assert!(is_update(101, 100));
        assert!(!is_update(100, 100));
    }

    #[test]
    fn without_a_build_on_either_side_nothing_is_said() {
        assert!(!is_update(0, 100));
        assert!(!is_update(100, 0));
        assert!(!is_update(0, 0));
    }

    #[test]
    fn only_the_games_steam_answered_for_are_reported() {
        let installed = [(10, 100), (20, 200), (30, 300), (40, 400), (50, 0)];
        let public = builds(&[(10, 101), (20, 200), (40, 0), (50, 500)]);
        assert_eq!(
            find_updates(&installed, &public),
            vec![AvailableUpdate { app_id: 10, installed_build: 100, public_build: 101 }]
        );
    }

    #[test]
    fn a_lower_public_build_counts_and_an_app_is_reported_once() {
        let installed = [(20, 300), (10, 100), (20, 300)];
        let public = builds(&[(10, 100), (20, 250)]);
        assert_eq!(
            find_updates(&installed, &public),
            vec![AvailableUpdate { app_id: 20, installed_build: 300, public_build: 250 }]
        );
    }

    #[test]
    fn the_public_build_comes_out_of_the_appinfo_steam_sent() {
        let answer = |app_id: u32, buffer: &[u8], missing_token: bool| PicsAppInfoResp {
            appid: app_id,
            buffer: buffer.to_vec(),
            missing_token,
            ..Default::default()
        };
        let response = CMsgClientPICSProductInfoResponse {
            apps: vec![
                answer(291550, plan::tests::BRAWLHALLA.as_bytes(), false),
                answer(7, b"", true),
                answer(8, b"\"appinfo\"\n{\n\t\"appid\"\t\t\"8\"\n}\n", false),
            ],
            unknown_appids: vec![9],
            ..Default::default()
        };
        assert_eq!(public_builds(&response), builds(&[(291550, 26465982)]));
    }

    fn manifest(names: &[&str]) -> ContentManifest {
        ContentManifest {
            files: names
                .iter()
                .map(|name| FileMapping {
                    filename: name.to_string(),
                    flags: if name.ends_with('/') { DEPOT_FILE_FLAG_DIRECTORY } else { 0 },
                    ..Default::default()
                })
                .collect(),
            ..Default::default()
        }
    }

    #[test]
    fn a_depot_whose_manifest_did_not_change_is_left_alone() {
        let before = [(10, 100), (11, 110), (12, 120)];
        let now = [(10, 100), (11, 111), (13, 130)];
        assert_eq!(unchanged_depots(&before, &now, true), vec![(10, 100)]);
        assert!(unchanged_depots(&[], &now, true).is_empty());
    }

    #[test]
    fn an_update_stopped_part_way_checks_every_depot_again() {
        let before = [(10, 100), (11, 110)];
        assert!(unchanged_depots(&before, &before, false).is_empty());
    }

    #[test]
    fn the_files_hold_the_installed_build_only_when_the_update_began_on_a_finished_install() {
        let before = [(10, 100), (11, 110)];
        let recorded: BTreeMap<u32, u64> = before.iter().copied().collect();
        assert!(installed_on_disk(true, None, &before), "first run of an update on a finished install");
        assert!(installed_on_disk(false, Some(&recorded), &before), "the same update resumed");
        let other: BTreeMap<u32, u64> = [(10, 100), (11, 111)].into_iter().collect();
        assert!(!installed_on_disk(false, Some(&other), &before), "an update that began from another build");
        assert!(!installed_on_disk(false, None, &before), "no record: a journal iOS purged, or an update stopped under an earlier MetalDeck");
        assert!(!installed_on_disk(false, Some(&BTreeMap::new()), &[]));
    }

    #[test]
    fn a_path_two_depots_list_before_or_now_is_contested() {
        let base_now = manifest(&["bin/game", "data/lang.pak", "data/base.pak"]);
        let base_before = manifest(&["bin/game", "data/base.pak", "data/old.pak"]);
        let french_now = manifest(&["data/french.pak"]);
        let french_before = manifest(&["Data/Lang.pak", "data/french.pak"]);
        let dlc_now = manifest(&["dlc/maps.pak", "data/old.pak"]);
        let all = [(10, &base_now), (11, &french_now), (12, &dlc_now), (10, &base_before), (11, &french_before)];
        let mut contested: Vec<String> = contested_paths(&all).into_iter().collect();
        contested.sort();
        assert_eq!(contested, vec!["data/lang.pak".to_string(), "data/old.pak".to_string()]);
    }

    #[test]
    fn the_install_is_finished_only_when_its_manifest_says_so() {
        let root = scratch("finished");
        let library = LibraryRoot { host: root.clone(), guest: "/lib".to_string() };
        fs::create_dir_all(library.steamapps()).unwrap();
        let write = |flags: &str| {
            fs::write(library.acf_path(42), format!("\"AppState\"
{{
	\"StateFlags\"		\"{flags}\"
}}
")).unwrap();
        };
        write("4");
        assert!(finished_install(&library, 42));
        write("1030");
        assert!(!finished_install(&library, 42));
        assert!(!finished_install(&library, 7));
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn a_file_the_new_build_dropped_is_listed_and_one_it_moved_to_another_depot_is_not() {
        let old = manifest(&["bin/game", "data/a.pak", "data/old.pak", "data/"]);
        let kept_in_depot_one = manifest(&["bin/game"]);
        let moved_to_depot_two = manifest(&["data/a.pak", "data/new.pak"]);
        assert_eq!(
            dropped_files(&[&old], &[&kept_in_depot_one, &moved_to_depot_two]),
            vec!["data/old.pak".to_string()]
        );
    }

    #[test]
    fn a_rename_that_only_changes_case_is_not_a_drop() {
        let old = manifest(&["Data/Textures.PAK", "Data\\Sound.bin"]);
        let new = manifest(&["data/textures.pak", "data/sound.bin"]);
        assert!(dropped_files(&[&old], &[&new]).is_empty());
    }

    #[test]
    fn a_path_leaving_the_game_folder_is_never_listed() {
        let old = manifest(&["../outside", "/etc/passwd", "ok/file"]);
        assert_eq!(dropped_files(&[&old], &[&manifest(&[])]), vec!["ok/file".to_string()]);
    }

    fn scratch(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("metaldeck_update_{name}_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn only_the_listed_files_go_and_the_saves_beside_them_stay() {
        let root = scratch("remove");
        fs::create_dir_all(root.join("data/sub")).unwrap();
        fs::create_dir_all(root.join("saves")).unwrap();
        fs::write(root.join("data/old.pak"), b"old").unwrap();
        fs::write(root.join("data/sub/gone.pak"), b"gone").unwrap();
        fs::write(root.join("data/keep.pak"), b"keep").unwrap();
        fs::write(root.join("saves/slot1.sav"), b"save").unwrap();
        let removed = remove_files(
            &root,
            &["data/old.pak".to_string(), "data/sub/gone.pak".to_string(), "missing/file".to_string()],
        );
        assert_eq!(removed, 2);
        assert!(!root.join("data/old.pak").exists());
        assert!(!root.join("data/sub").exists(), "a folder the removal emptied goes too");
        assert!(root.join("data/keep.pak").exists());
        assert!(root.join("saves/slot1.sav").exists());
        let _ = fs::remove_dir_all(&root);
    }

    #[cfg(unix)]
    #[test]
    fn a_link_inside_the_folder_does_not_lead_a_removal_outside_it() {
        let root = scratch("link");
        let outside = scratch("link_outside");
        fs::write(outside.join("precious"), b"mine").unwrap();
        std::os::unix::fs::symlink(&outside, root.join("loop")).unwrap();
        let removed = remove_files(&root, &["loop/precious".to_string()]);
        assert_eq!(removed, 0);
        assert!(outside.join("precious").exists());
        let _ = fs::remove_dir_all(&root);
        let _ = fs::remove_dir_all(&outside);
    }

    #[test]
    fn the_installed_depots_are_read_from_the_manifest_before_an_update_rewrites_it() {
        let root = scratch("installed");
        let library = LibraryRoot { host: root.clone(), guest: "/lib".to_string() };
        fs::create_dir_all(library.steamapps()).unwrap();
        fs::write(
            library.acf_path(42),
            "\"AppState\"\n{\n\t\"StateFlags\"\t\t\"4\"\n\t\"InstalledDepots\"\n\t{\n\t\t\"43\"\n\t\t{\n\t\t\t\"manifest\"\t\t\"900\"\n\t\t\t\"size\"\t\t\"5\"\n\t\t}\n\t\t\"44\"\n\t\t{\n\t\t\t\"manifest\"\t\t\"901\"\n\t\t}\n\t}\n}\n",
        )
        .unwrap();
        assert_eq!(installed_manifests(&library, 42), vec![(43, 900), (44, 901)]);
        assert!(installed_manifests(&library, 7).is_empty());
        let _ = fs::remove_dir_all(&root);
    }
}
