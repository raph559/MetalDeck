//! Downloads wait while a game runs, as Steam's do with "Allow downloads during gameplay" off: from the game's launch to
//! its end nothing is read back from disk, fetched or started, and then each download goes on where it was. Readers
//! look at the pause between chunks and requests; a request it stops goes back to the queue without costing an
//! attempt, and the time it holds them counts in no timeout or stall check.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Condvar, Mutex};
use std::time::Duration;

/// Held by MetalDeck while a game runs.
pub static GAMEPLAY: Pause = Pause::new();

/// How often a held reader looks at its stop flag.
pub const POLL: Duration = Duration::from_millis(250);

#[derive(Debug)]
pub struct Pause {
    held: AtomicBool,
    lock: Mutex<()>,
    changed: Condvar,
}

impl Default for Pause {
    fn default() -> Self {
        Self::new()
    }
}

impl Pause {
    pub const fn new() -> Self {
        Self {
            held: AtomicBool::new(false),
            lock: Mutex::new(()),
            changed: Condvar::new(),
        }
    }

    /// Holds the downloads, or lets them go on; true when that changed anything.
    pub fn set(&self, held: bool) -> bool {
        let _guard = self.lock.lock().expect("pause poisoned");
        let changed = self.held.swap(held, Ordering::SeqCst) != held;
        if changed {
            self.changed.notify_all();
        }
        changed
    }

    pub fn held(&self) -> bool {
        self.held.load(Ordering::SeqCst)
    }

    /// Blocks while held, until let go or `cancel` is set; true when it waited.
    pub fn wait(&self, cancel: &AtomicBool) -> bool {
        if !self.held() {
            return false;
        }
        let mut guard = self.lock.lock().expect("pause poisoned");
        while self.held() && !cancel.load(Ordering::Relaxed) {
            guard = self.changed.wait_timeout(guard, POLL).expect("pause poisoned").0;
        }
        true
    }

    /// Waits up to `limit` for the pause to be other than `seen`; whether it is held then.
    pub fn wait_change(&self, seen: bool, limit: Duration) -> bool {
        let guard = self.lock.lock().expect("pause poisoned");
        if self.held() == seen {
            let _ = self.changed.wait_timeout(guard, limit).expect("pause poisoned");
        }
        self.held()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::thread;
    use std::time::Instant;

    #[test]
    fn a_wait_lasts_until_the_game_ends() {
        let pause: &'static Pause = Box::leak(Box::new(Pause::new()));
        assert!(!pause.wait(&AtomicBool::new(false)), "nothing to wait for while no game runs");
        assert!(pause.set(true));
        assert!(!pause.set(true), "a second launch changes nothing");
        let ender = thread::spawn(move || {
            thread::sleep(Duration::from_millis(300));
            pause.set(false);
        });
        let started = Instant::now();
        assert!(pause.wait(&AtomicBool::new(false)));
        let waited = started.elapsed();
        ender.join().unwrap();
        assert!(waited >= Duration::from_millis(250) && waited < Duration::from_secs(2), "{waited:?}");
    }

    #[test]
    fn a_stop_ends_a_wait() {
        let pause = Pause::new();
        pause.set(true);
        let cancel: &'static AtomicBool = Box::leak(Box::new(AtomicBool::new(false)));
        let stopper = thread::spawn(move || {
            thread::sleep(Duration::from_millis(100));
            cancel.store(true, Ordering::Relaxed);
        });
        let started = Instant::now();
        assert!(pause.wait(cancel));
        stopper.join().unwrap();
        assert!(started.elapsed() < POLL * 3, "{:?}", started.elapsed());
        assert!(pause.held(), "the stop ends the wait, not the game");
    }

    #[test]
    fn a_change_is_seen_as_it_happens() {
        let pause: &'static Pause = Box::leak(Box::new(Pause::new()));
        assert!(!pause.wait_change(false, Duration::from_millis(20)), "no change before the limit");
        let starter = thread::spawn(move || {
            thread::sleep(Duration::from_millis(100));
            pause.set(true);
        });
        let started = Instant::now();
        assert!(pause.wait_change(false, Duration::from_secs(5)));
        starter.join().unwrap();
        assert!(started.elapsed() < Duration::from_secs(2), "{:?}", started.elapsed());
    }
}
