//! The account's library collections, read from the client settings Steam syncs between its devices.
//! Read only: MetalDeck never writes them.

use crate::steam::pb::ccloudconfigstore::CCloudConfigStoreEntry;
use serde_json::{json, Value};
use std::collections::BTreeSet;

/// The cloud config namespace the client keeps its `user-collections.*` entries in.
pub const NAMESPACE: u32 = 1;
const PREFIX: &str = "user-collections.";

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Collection {
    pub id: String,
    pub name: String,
    pub apps: Vec<u32>,
}

/// The collections to browse, and how many entries were left out for each reason, for the log.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct Collections {
    pub list: Vec<Collection>,
    /// Collections Steam fills from a filter rather than a list.
    pub dynamic: usize,
    pub deleted: usize,
    pub hidden: usize,
    pub unreadable: usize,
    pub unnamed: usize,
    /// Keys of the namespace that are not collections.
    pub other: usize,
}

fn app_ids(value: &Value, key: &str) -> BTreeSet<u32> {
    value[key]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|id| id.as_u64().and_then(|id| u32::try_from(id).ok()))
        .collect()
}

/// The collections the entries describe, by name. Steam's list of hidden games is not one to browse.
pub fn parse(entries: &[CCloudConfigStoreEntry]) -> Collections {
    let mut read = Collections::default();
    for entry in entries {
        let Some(suffix) = entry.key.strip_prefix(PREFIX) else {
            read.other += 1;
            continue;
        };
        if entry.is_deleted {
            read.deleted += 1;
            continue;
        }
        let Ok(value) = serde_json::from_str::<Value>(&entry.value) else {
            read.unreadable += 1;
            continue;
        };
        let id = value["id"].as_str().unwrap_or(suffix);
        if id == "hidden" {
            read.hidden += 1;
            continue;
        }
        let Some(name) = value["name"].as_str().filter(|name| !name.is_empty()) else {
            read.unnamed += 1;
            continue;
        };
        if value.get("filterSpec").is_some_and(|spec| !spec.is_null()) {
            read.dynamic += 1;
            continue;
        }
        let removed = app_ids(&value, "removed");
        read.list.push(Collection {
            id: id.to_string(),
            name: name.to_string(),
            apps: app_ids(&value, "added").difference(&removed).copied().collect(),
        });
    }
    read.list
        .sort_by_cached_key(|collection| (collection.name.to_lowercase(), collection.id.clone()));
    read
}

pub fn summary(read: &Collections, entries: usize) -> String {
    format!(
        "{entries} entries, {} listed, left out: {} other keys, {} deleted, {} hidden, {} filtered, {} unnamed, {} unreadable",
        read.list.len(),
        read.other,
        read.deleted,
        read.hidden,
        read.dynamic,
        read.unnamed,
        read.unreadable
    )
}

pub fn to_json(read: &Collections) -> Value {
    let list: Vec<Value> = read
        .list
        .iter()
        .map(|c| json!({"id": c.id, "name": c.name, "apps": c.apps}))
        .collect();
    json!({"ok": true, "collections": list})
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(key: &str, is_deleted: bool, value: &str) -> CCloudConfigStoreEntry {
        CCloudConfigStoreEntry {
            key: key.to_string(),
            is_deleted,
            value: value.to_string(),
        }
    }

    #[test]
    fn a_collection_is_its_added_apps_less_the_removed_ones_listed_by_name() {
        let read = parse(&[
            entry(
                "user-collections.uc-b",
                false,
                r#"{"id":"uc-b","name":"zen","added":[30,10,30],"removed":[]}"#,
            ),
            entry(
                "user-collections.uc-a",
                false,
                r#"{"id":"uc-a","name":"Action","added":[1,2,3,4294967296],"removed":[2]}"#,
            ),
        ]);
        let names: Vec<&str> = read.list.iter().map(|c| c.name.as_str()).collect();
        assert_eq!(names, ["Action", "zen"]);
        assert_eq!(read.list[0].id, "uc-a");
        assert_eq!(read.list[0].apps, [1, 3]);
        assert_eq!(read.list[1].apps, [10, 30]);
        assert_eq!(read.dynamic, 0);
    }

    #[test]
    fn deleted_hidden_dynamic_unreadable_and_other_entries_are_left_out() {
        let read = parse(&[
            entry(
                "user-collections.uc-gone",
                true,
                r#"{"id":"uc-gone","name":"Gone","added":[1]}"#,
            ),
            entry(
                "user-collections.hidden",
                false,
                r#"{"id":"hidden","name":"Hidden","added":[1]}"#,
            ),
            entry(
                "user-collections.uc-d",
                false,
                r#"{"id":"uc-d","name":"Smart","added":[],"filterSpec":{"nFormatVersion":2}}"#,
            ),
            entry("user-collections.uc-x", false, "not json"),
            entry(
                "user-collections.uc-noname",
                false,
                r#"{"id":"uc-noname","added":[1]}"#,
            ),
            entry("showcases", false, r#"{"name":"Not a collection","added":[1]}"#),
            entry(
                "user-collections.favorite",
                false,
                r#"{"id":"favorite","name":"Favorites","added":[7]}"#,
            ),
        ]);
        assert_eq!(read.list.len(), 1);
        assert_eq!(read.list[0].id, "favorite");
        assert_eq!(read.dynamic, 1);
        assert_eq!(
            (read.deleted, read.hidden, read.unreadable, read.unnamed, read.other),
            (1, 1, 1, 1, 1)
        );
    }

    #[test]
    fn the_log_line_says_what_was_left_out_and_why() {
        let read = Collections {
            list: Vec::new(),
            dynamic: 2,
            deleted: 30,
            hidden: 1,
            unreadable: 0,
            unnamed: 3,
            other: 60,
        };
        assert_eq!(
            summary(&read, 96),
            "96 entries, 0 listed, left out: 60 other keys, 30 deleted, 1 hidden, 2 filtered, 3 unnamed, 0 unreadable"
        );
    }

    #[test]
    fn the_answer_for_the_app_lists_ids_names_and_apps() {
        let read = parse(&[entry(
            "user-collections.uc-a",
            false,
            r#"{"id":"uc-a","name":"Sims","added":[5]}"#,
        )]);
        assert_eq!(
            to_json(&read).to_string(),
            r#"{"ok":true,"collections":[{"id":"uc-a","name":"Sims","apps":[5]}]}"#
        );
    }
}
