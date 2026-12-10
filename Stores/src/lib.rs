//! MetalDeck's Steam client: sign-in, the owned-games library and depot downloads into Steam's library folder.
//! Derived from DroidDeck's store crate; the Steam client and the shared fetch core come from WinNative's
//! wn-steam-client (GPL-3.0-or-later, https://github.com/WinNative-Emu/WinNative). See `steam/NOTICE.md`.

#![allow(clippy::missing_safety_doc, clippy::result_large_err)]

pub mod fetch_core;
pub mod fetch_tuning;
pub mod ffi;
pub mod pause;
pub mod priority;
pub mod rate_limit;
pub mod steam;
pub mod traffic;
