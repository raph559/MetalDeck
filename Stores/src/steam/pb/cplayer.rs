//! `Player.ClientGetLastPlayedTimes`, as SteamDatabase's public `steammessages_player.steamclient.proto`
//! declares it. Only what the library's last played dates and play times need.

use crate::steam::proto_wire::{Reader, WireType, Writer};

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CPlayerGetLastPlayedTimesRequest {
    /// Games last played before this time are left out; 0 asks for all of them.
    pub min_last_played: u32,
}

impl CPlayerGetLastPlayedTimesRequest {
    pub fn serialize(&self) -> Vec<u8> {
        let mut out = Vec::new();
        Writer::new(&mut out).uint32_field_force(1, self.min_last_played);
        out
    }
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct PlayedGame {
    pub appid: u32,
    /// Unix time the game was last played, on any of the account's devices; 0 when Steam has none.
    pub last_playtime: u32,
    /// Minutes the account has played it, on all its devices.
    pub playtime_forever: u32,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CPlayerGetLastPlayedTimesResponse {
    pub games: Vec<PlayedGame>,
}

impl CPlayerGetLastPlayedTimesResponse {
    pub fn deserialize(body: &[u8]) -> Option<Self> {
        let mut reader = Reader::new(body);
        let mut response = Self::default();
        while !reader.eof() {
            let tag = reader.next_tag()?;
            if tag.field_number == 1 && tag.wire_type == WireType::LengthDelimited {
                let game = game_from(reader.bytes()?)?;
                if game.appid != 0 {
                    response.games.push(game);
                }
            } else if !reader.skip(tag.wire_type) {
                return None;
            }
        }
        Some(response)
    }
}

fn game_from(body: &[u8]) -> Option<PlayedGame> {
    let mut reader = Reader::new(body);
    let mut game = PlayedGame::default();
    while !reader.eof() {
        let tag = reader.next_tag()?;
        match (tag.field_number, tag.wire_type) {
            (1, WireType::Varint) => game.appid = u32::try_from(reader.i32()?).unwrap_or(0),
            (2, WireType::Varint) => game.last_playtime = reader.u32()?,
            (4, WireType::Varint) => game.playtime_forever = u32::try_from(reader.i32()?).unwrap_or(0),
            _ => {
                if !reader.skip(tag.wire_type) {
                    return None;
                }
            }
        }
    }
    Some(game)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn asks_for_every_game_with_a_zero_minimum_sent() {
        assert_eq!(
            CPlayerGetLastPlayedTimesRequest { min_last_played: 0 }.serialize(),
            [0x08, 0x00]
        );
        assert_eq!(
            CPlayerGetLastPlayedTimesRequest { min_last_played: 300 }.serialize(),
            [0x08, 0xac, 0x02]
        );
    }

    #[test]
    fn reads_each_games_minutes_and_last_played_time_and_skips_the_rest() {
        let mut first = Vec::new();
        let mut writer = Writer::new(&mut first);
        writer.int32_field(1, 291550);
        writer.uint32_field(2, 1_794_027_736);
        writer.int32_field(3, 12);
        writer.int32_field(4, 4321);
        writer.uint32_field(5, 1_700_000_000);
        writer.int32_field(8, 100);
        writer.uint32_field(18, 5);
        let mut never = Vec::new();
        Writer::new(&mut never).int32_field(1, 620);
        let mut nameless = Vec::new();
        Writer::new(&mut nameless).int32_field(4, 9);

        let mut body = Vec::new();
        let mut writer = Writer::new(&mut body);
        writer.submessage_field(1, &first);
        writer.submessage_field(1, &never);
        writer.submessage_field(1, &nameless);

        assert_eq!(
            CPlayerGetLastPlayedTimesResponse::deserialize(&body).unwrap().games,
            [
                PlayedGame { appid: 291550, last_playtime: 1_794_027_736, playtime_forever: 4321 },
                PlayedGame { appid: 620, last_playtime: 0, playtime_forever: 0 },
            ]
        );
    }

    #[test]
    fn an_empty_answer_has_no_games_and_a_cut_one_is_refused() {
        assert!(CPlayerGetLastPlayedTimesResponse::deserialize(&[])
            .unwrap()
            .games
            .is_empty());
        assert!(CPlayerGetLastPlayedTimesResponse::deserialize(&[0x0a, 0x05, 0x08]).is_none());
    }
}
