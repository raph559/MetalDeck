//! What the account plays, and who it is: `CMsgClientGamesPlayed` (sent as EMsg 5410),
//! `CMsgClientPlayingSessionState` (9600), `CMsgClientKickPlayingSession` (9601) and
//! `CMsgClientAccountInfo` (768). Field numbers from SteamDatabase's published protobufs
//! (`steammessages_clientserver.proto`, `_2.proto`, `_login.proto`).

use crate::steam::proto_wire::{Reader, WireType, Writer};

/// `CMsgClientGamesPlayed`: `games_played = 1` (each `GamePlayed` with `game_id = 2`, fixed64),
/// `client_os_type = 2`. No game is an empty list.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CMsgClientGamesPlayed {
    pub game_ids: Vec<u64>,
    pub client_os_type: u32,
}

impl CMsgClientGamesPlayed {
    pub fn serialize(&self) -> Vec<u8> {
        let mut out = Vec::new();
        let mut w = Writer::new(&mut out);
        for id in &self.game_ids {
            let mut game = Vec::new();
            Writer::new(&mut game).fixed64_field(2, *id);
            w.submessage_field(1, &game);
        }
        w.uint32_field(2, self.client_os_type);
        out
    }
}

/// `CMsgClientPlayingSessionState`: `playing_blocked = 2`, `playing_app = 3`. Blocked means another
/// session of the account plays a game.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CMsgClientPlayingSessionState {
    pub playing_blocked: bool,
    pub playing_app: u32,
}

impl CMsgClientPlayingSessionState {
    pub fn deserialize(body: &[u8]) -> Option<Self> {
        let mut reader = Reader::new(body);
        let mut msg = Self::default();
        while !reader.eof() {
            let Some(tag) = reader.next_tag() else {
                return reader.ok().then_some(msg);
            };
            match (tag.field_number, tag.wire_type) {
                (2, WireType::Varint) => msg.playing_blocked = reader.boolean()?,
                (3, WireType::Varint) => msg.playing_app = reader.u32()?,
                _ => {
                    if !reader.skip(tag.wire_type) {
                        return None;
                    }
                }
            }
        }
        Some(msg)
    }
}

/// `CMsgClientKickPlayingSession`: `only_stop_game = 1`.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CMsgClientKickPlayingSession {
    pub only_stop_game: bool,
}

impl CMsgClientKickPlayingSession {
    pub fn serialize(&self) -> Vec<u8> {
        let mut out = Vec::new();
        Writer::new(&mut out).bool_field_force(1, self.only_stop_game);
        out
    }
}

/// `CMsgClientChangeStatus`: `persona_state = 1`. Friends see a game played only while the account
/// is online.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CMsgClientChangeStatus {
    pub persona_state: u32,
}

impl CMsgClientChangeStatus {
    pub fn serialize(&self) -> Vec<u8> {
        let mut out = Vec::new();
        Writer::new(&mut out).uint32_field_force(1, self.persona_state);
        out
    }
}

/// `CMsgClientAccountInfo`: `persona_name = 1`, `ip_country = 2`.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CMsgClientAccountInfo {
    pub persona_name: String,
    pub ip_country: String,
}

impl CMsgClientAccountInfo {
    pub fn deserialize(body: &[u8]) -> Option<Self> {
        let mut reader = Reader::new(body);
        let mut msg = Self::default();
        while !reader.eof() {
            let Some(tag) = reader.next_tag() else {
                return reader.ok().then_some(msg);
            };
            match (tag.field_number, tag.wire_type) {
                (1, WireType::LengthDelimited) => msg.persona_name = reader.string()?,
                (2, WireType::LengthDelimited) => msg.ip_country = reader.string()?,
                _ => {
                    if !reader.skip(tag.wire_type) {
                        return None;
                    }
                }
            }
        }
        Some(msg)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn games_played_nests_each_game_id_as_fixed64() {
        let body = CMsgClientGamesPlayed {
            game_ids: vec![1118200],
            client_os_type: 16,
        }
        .serialize();
        // field 1, length 9: field 2 fixed64 = 1118200; then field 2 varint 16.
        let mut expected = vec![0x0a, 0x09, 0x11];
        expected.extend(1118200u64.to_le_bytes());
        expected.extend([0x10, 16]);
        assert_eq!(body, expected);
        assert_eq!(
            CMsgClientGamesPlayed {
                game_ids: vec![],
                client_os_type: 16
            }
            .serialize(),
            vec![0x10, 16]
        );
    }

    #[test]
    fn playing_session_state_reads_blocked_and_app() {
        let mut body = Vec::new();
        let mut w = Writer::new(&mut body);
        w.bool_field(2, true);
        w.uint32_field(3, 570);
        w.uint32_field(9, 1);
        assert_eq!(
            CMsgClientPlayingSessionState::deserialize(&body),
            Some(CMsgClientPlayingSessionState {
                playing_blocked: true,
                playing_app: 570
            })
        );
        assert_eq!(
            CMsgClientPlayingSessionState::deserialize(&[]),
            Some(CMsgClientPlayingSessionState::default())
        );
    }

    #[test]
    fn kick_writes_only_stop_game_even_when_false() {
        assert_eq!(
            CMsgClientKickPlayingSession {
                only_stop_game: true
            }
            .serialize(),
            vec![0x08, 1]
        );
        assert_eq!(CMsgClientKickPlayingSession::default().serialize(), vec![0x08, 0]);
    }

    #[test]
    fn change_status_writes_the_persona_state() {
        assert_eq!(CMsgClientChangeStatus { persona_state: 1 }.serialize(), vec![0x08, 1]);
    }

    #[test]
    fn account_info_reads_name_and_country() {
        let mut body = Vec::new();
        let mut w = Writer::new(&mut body);
        w.string_field(1, "Ada");
        w.string_field(2, "FR");
        w.uint32_field(7, 3);
        let info = CMsgClientAccountInfo::deserialize(&body).unwrap();
        assert_eq!(info.persona_name, "Ada");
        assert_eq!(info.ip_country, "FR");
    }
}
