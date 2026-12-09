//! `CloudConfigStore.Download`, the client settings Steam syncs for an account, as SteamDatabase's
//! public `webui/service_cloudconfigstore.proto` declares it. Only what reading them needs.

use crate::steam::proto_wire::{Reader, WireType, Writer};

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CCloudConfigStoreDownloadRequest {
    pub enamespace: u32,
}

impl CCloudConfigStoreDownloadRequest {
    /// One `versions` entry naming the namespace, from version 0, so every entry comes.
    pub fn serialize(&self) -> Vec<u8> {
        let mut namespace = Vec::new();
        Writer::new(&mut namespace).uint32_field(1, self.enamespace);
        let mut out = Vec::new();
        Writer::new(&mut out).submessage_field(1, &namespace);
        out
    }
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CCloudConfigStoreEntry {
    pub key: String,
    pub is_deleted: bool,
    pub value: String,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CCloudConfigStoreDownloadResponse {
    pub entries: Vec<CCloudConfigStoreEntry>,
}

impl CCloudConfigStoreDownloadResponse {
    /// `data` (field 1) holds a namespace each, whose `entries` are its field 3.
    pub fn deserialize(body: &[u8]) -> Option<Self> {
        let mut msg = Self::default();
        for namespace in submessages(body, 1)? {
            for entry in submessages(namespace, 3)? {
                msg.entries.push(entry_from(entry)?);
            }
        }
        Some(msg)
    }
}

/// The bodies of every length-delimited `field` of a message; none of a message cut short.
fn submessages(body: &[u8], field: i32) -> Option<Vec<&[u8]>> {
    let mut reader = Reader::new(body);
    let mut found = Vec::new();
    while !reader.eof() {
        let tag = reader.next_tag()?;
        if tag.field_number == field && tag.wire_type == WireType::LengthDelimited {
            found.push(reader.bytes()?);
        } else if !reader.skip(tag.wire_type) {
            return None;
        }
    }
    Some(found)
}

fn entry_from(body: &[u8]) -> Option<CCloudConfigStoreEntry> {
    let mut reader = Reader::new(body);
    let mut entry = CCloudConfigStoreEntry::default();
    while !reader.eof() {
        let tag = reader.next_tag()?;
        match (tag.field_number, tag.wire_type) {
            (1, WireType::LengthDelimited) => entry.key = reader.string()?,
            (2, WireType::Varint) => entry.is_deleted = reader.boolean()?,
            (3, WireType::LengthDelimited) => entry.value = reader.string()?,
            _ => {
                if !reader.skip(tag.wire_type) {
                    return None;
                }
            }
        }
    }
    Some(entry)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn asks_for_a_whole_namespace() {
        assert_eq!(
            CCloudConfigStoreDownloadRequest { enamespace: 1 }.serialize(),
            [0x0a, 0x02, 0x08, 0x01]
        );
    }

    #[test]
    fn reads_the_entries_of_every_namespace_answered() {
        let mut kept = Vec::new();
        let mut writer = Writer::new(&mut kept);
        writer.string_field(1, "user-collections.uc-a");
        writer.string_field(3, "{}");
        writer.fixed32_field(4, 1_700_000_000);
        writer.uint64_field(5, 9);
        let mut deleted = Vec::new();
        let mut writer = Writer::new(&mut deleted);
        writer.string_field(1, "user-collections.uc-b");
        writer.bool_field(2, true);

        let mut namespace = Vec::new();
        let mut writer = Writer::new(&mut namespace);
        writer.uint32_field(1, 1);
        writer.uint64_field(2, 12);
        writer.submessage_field(3, &kept);
        writer.submessage_field(3, &deleted);
        writer.uint64_field(4, 3);

        let mut body = Vec::new();
        Writer::new(&mut body).submessage_field(1, &namespace);

        let entries = CCloudConfigStoreDownloadResponse::deserialize(&body)
            .unwrap()
            .entries;
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0].key, "user-collections.uc-a");
        assert_eq!(entries[0].value, "{}");
        assert!(!entries[0].is_deleted);
        assert!(entries[1].is_deleted);
    }

    #[test]
    fn an_empty_answer_has_no_entries_and_a_cut_one_is_refused() {
        assert!(CCloudConfigStoreDownloadResponse::deserialize(&[])
            .unwrap()
            .entries
            .is_empty());
        assert!(CCloudConfigStoreDownloadResponse::deserialize(&[0x0a, 0x05, 0x01]).is_none());
    }
}
