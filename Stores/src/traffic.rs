//! What the downloads move, since MetalDeck opened: the bytes read from Steam's servers, failed and retried requests
//! included, and the bytes written to games' files, a chunk written to several places counting each time. Counted for
//! all downloads together and for each game, for the app to read how fast they go.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

/// Every download together.
pub static DOWNLOADS: Traffic = Traffic::new(None);

static GAMES: Mutex<Option<HashMap<u32, &'static Traffic>>> = Mutex::new(None);

#[derive(Debug)]
pub struct Traffic {
    network: AtomicU64,
    disk: AtomicU64,
    /// Where these bytes count too: a game's count for all downloads.
    whole: Option<&'static Traffic>,
}

impl Traffic {
    pub const fn new(whole: Option<&'static Traffic>) -> Self {
        Self {
            network: AtomicU64::new(0),
            disk: AtomicU64::new(0),
            whole,
        }
    }

    pub fn read(&self, bytes: u64) {
        self.network.fetch_add(bytes, Ordering::Relaxed);
        if let Some(whole) = self.whole {
            whole.read(bytes);
        }
    }

    pub fn wrote(&self, bytes: u64) {
        self.disk.fetch_add(bytes, Ordering::Relaxed);
        if let Some(whole) = self.whole {
            whole.wrote(bytes);
        }
    }

    pub fn network(&self) -> u64 {
        self.network.load(Ordering::Relaxed)
    }

    pub fn disk(&self) -> u64 {
        self.disk.load(Ordering::Relaxed)
    }
}

/// A game's downloads, made the first time it downloads and kept while MetalDeck runs.
pub fn game(app_id: u32) -> &'static Traffic {
    let mut games = GAMES.lock().expect("traffic poisoned");
    games
        .get_or_insert_with(HashMap::new)
        .entry(app_id)
        .or_insert_with(|| Box::leak(Box::new(Traffic::new(Some(&DOWNLOADS)))))
}

/// A game's downloads, if it has downloaded since MetalDeck opened.
pub fn find(app_id: u32) -> Option<&'static Traffic> {
    GAMES
        .lock()
        .expect("traffic poisoned")
        .as_ref()
        .and_then(|games| games.get(&app_id).copied())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_game_counts_for_all_downloads_too() {
        static WHOLE: Traffic = Traffic::new(None);
        let game = Traffic::new(Some(&WHOLE));
        game.read(300);
        game.wrote(500);
        game.wrote(500);
        assert_eq!((game.network(), game.disk()), (300, 1_000));
        assert_eq!((WHOLE.network(), WHOLE.disk()), (300, 1_000));
    }

    #[test]
    fn a_game_is_found_once_it_has_downloaded() {
        assert!(find(4_000_000_001).is_none());
        let made = game(4_000_000_001);
        assert!(std::ptr::eq(made, game(4_000_000_001)));
        assert!(find(4_000_000_001).is_some_and(|found| std::ptr::eq(found, made)));
    }
}
