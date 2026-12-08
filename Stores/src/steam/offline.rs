//! The account and licenses from the last sign-in, kept for Steam's offline mode: with no connection,
//! games ask who plays and what they own, and get what Valve's servers said last time. Encrypted
//! like the saved login (key from the account name), next to it in the Steam root's `config/`.

use crate::steam::signin::{decrypt_connect_cache, encrypt_connect_cache};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

const MAGIC: &str = "metaldeck-licenses-1";

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct OfflineLicenses {
    pub steam_id: u64,
    pub account: String,
    pub persona_name: String,
    pub country: String,
    pub apps: Vec<u32>,
}

fn path(steam_root: &Path) -> PathBuf {
    steam_root.join("config").join("metaldeck_licenses.bin")
}

pub fn save(steam_root: &Path, licenses: &OfflineLicenses) -> Result<(), String> {
    let mut apps = licenses.apps.clone();
    apps.sort_unstable();
    apps.dedup();
    let text = format!(
        "{MAGIC}\n{}",
        json!({
            "steam_id": licenses.steam_id.to_string(),
            "account": licenses.account,
            "persona_name": licenses.persona_name,
            "country": licenses.country,
            "apps": apps,
        })
    );
    let blob = encrypt_connect_cache(&text, &licenses.account).ok_or("encrypt failed")?;
    let target = path(steam_root);
    std::fs::create_dir_all(target.parent().ok_or("no config folder")?).map_err(|e| e.to_string())?;
    let partial = target.with_extension("part");
    std::fs::write(&partial, blob).map_err(|e| e.to_string())?;
    std::fs::rename(&partial, &target).map_err(|e| e.to_string())
}

/// The saved licenses of this account, or none when missing, unreadable or another account's.
pub fn load(steam_root: &Path, account: &str, steam_id: u64) -> Option<OfflineLicenses> {
    let blob = std::fs::read_to_string(path(steam_root)).ok()?;
    let text = decrypt_connect_cache(blob.trim(), account)?;
    let body = text.strip_prefix(MAGIC)?.strip_prefix('\n')?;
    let value: Value = serde_json::from_str(body).ok()?;
    let saved_id: u64 = value["steam_id"].as_str()?.parse().ok()?;
    if saved_id != steam_id || !value["account"].as_str()?.eq_ignore_ascii_case(account) {
        return None;
    }
    let apps = value["apps"]
        .as_array()?
        .iter()
        .map(|v| v.as_u64().and_then(|id| u32::try_from(id).ok()))
        .collect::<Option<Vec<u32>>>()?;
    Some(OfflineLicenses {
        steam_id: saved_id,
        account: value["account"].as_str()?.to_string(),
        persona_name: value["persona_name"].as_str().unwrap_or_default().to_string(),
        country: value["country"].as_str().unwrap_or_default().to_string(),
        apps,
    })
}

pub fn clear(steam_root: &Path) {
    let _ = std::fs::remove_file(path(steam_root));
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "metaldeck_offline_{name}_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn sample() -> OfflineLicenses {
        OfflineLicenses {
            steam_id: 76561197960287930,
            account: "AdaLovelace".into(),
            persona_name: "Ada".into(),
            country: "FR".into(),
            apps: vec![1118200, 480, 480],
        }
    }

    #[test]
    fn saved_licenses_come_back_for_the_same_account_only() {
        let root = scratch("same");
        save(&root, &sample()).unwrap();
        let back = load(&root, "adalovelace", 76561197960287930).unwrap();
        assert_eq!(back.apps, vec![480, 1118200]);
        assert_eq!(back.persona_name, "Ada");
        assert!(load(&root, "someone_else", 76561197960287930).is_none());
        assert!(load(&root, "AdaLovelace", 76561197960287931).is_none());
        let raw = std::fs::read_to_string(path(&root)).unwrap();
        assert!(!raw.contains("1118200"), "the file is not readable as is");
        clear(&root);
        assert!(load(&root, "AdaLovelace", 76561197960287930).is_none());
    }

    #[test]
    fn a_damaged_file_is_no_licenses() {
        let root = scratch("damaged");
        save(&root, &sample()).unwrap();
        let file = path(&root);
        let mut raw = std::fs::read_to_string(&file).unwrap();
        raw.replace_range(40..44, "0000");
        std::fs::write(&file, raw).unwrap();
        assert!(load(&root, "AdaLovelace", 76561197960287930).is_none());
        std::fs::write(&file, "zz").unwrap();
        assert!(load(&root, "AdaLovelace", 76561197960287930).is_none());
    }
}
