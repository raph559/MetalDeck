//! Native Steam sign-in through `IAuthenticationService` over HTTPS (QR code or username +
//! password + Steam Guard), producing a SteamClient refresh token JWT without `steamwebhelper`.

use crate::steam::base64;
use crate::steam::http;
use crate::steam::proto_wire::{Reader, WireType, Writer};
use crate::steam::signin;
use rand::rngs::OsRng;
use rsa::{BigUint, Pkcs1v15Encrypt, RsaPublicKey};
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::Duration;
use zeroize::Zeroizing;

const API_BASE: &str = "https://api.steampowered.com/IAuthenticationService";
const AUTH_TIMEOUT: Duration = Duration::from_secs(15);
const PLATFORM_STEAM_CLIENT: u32 = 1;
const PERSISTENCE_PERSISTENT: u32 = 1;
const CLIENT_OS_LINUX: i32 = 16;
const DEVICE_NAME: &str = "MetalDeck";

pub const GUARD_NONE: u32 = 1;
pub const GUARD_EMAIL_CODE: u32 = 2;
pub const GUARD_DEVICE_CODE: u32 = 3;
pub const GUARD_DEVICE_CONFIRMATION: u32 = 4;
pub const GUARD_EMAIL_CONFIRMATION: u32 = 5;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AllowedConfirmation {
    pub confirmation_type: u32,
    pub message: String,
}

#[derive(Clone, Debug)]
pub struct AuthSession {
    pub id: u64,
    pub client_id: u64,
    pub request_id: Vec<u8>,
    pub steam_id: u64,
    pub challenge_url: String,
    pub interval_secs: f32,
    pub confirmations: Vec<AllowedConfirmation>,
    pub ca_bundle_path: String,
}

#[derive(Clone, Debug)]
pub enum PollOutcome {
    Pending {
        challenge_url: String,
        had_remote_interaction: bool,
    },
    Approved {
        account: String,
        steam_id: u64,
        refresh_token: Zeroizing<String>,
    },
    Expired(String),
}

static NEXT_SESSION_ID: AtomicU64 = AtomicU64::new(1);
static AUTH_SESSIONS: Mutex<Option<HashMap<u64, AuthSession>>> = Mutex::new(None);

fn store_session(session: AuthSession) -> AuthSession {
    let mut guard = AUTH_SESSIONS.lock().expect("auth sessions poisoned");
    let map = guard.get_or_insert_with(HashMap::new);
    map.insert(session.id, session.clone());
    session
}

pub fn get_session(id: u64) -> Option<AuthSession> {
    AUTH_SESSIONS
        .lock()
        .expect("auth sessions poisoned")
        .as_ref()
        .and_then(|m| m.get(&id).cloned())
}

fn update_session(id: u64, client_id: u64, challenge_url: &str) {
    if let Some(map) = AUTH_SESSIONS.lock().expect("auth sessions poisoned").as_mut() {
        if let Some(s) = map.get_mut(&id) {
            if client_id != 0 {
                s.client_id = client_id;
            }
            if !challenge_url.is_empty() {
                s.challenge_url = challenge_url.to_string();
            }
        }
    }
}

pub fn remove_session(id: u64) {
    if let Some(map) = AUTH_SESSIONS.lock().expect("auth sessions poisoned").as_mut() {
        map.remove(&id);
    }
}

fn url_encode_b64(bytes: &[u8]) -> String {
    let b64 = base64::encode(bytes);
    let mut out = String::with_capacity(b64.len() + 16);
    for ch in b64.chars() {
        match ch {
            '+' => out.push_str("%2B"),
            '/' => out.push_str("%2F"),
            '=' => out.push_str("%3D"),
            other => out.push(other),
        }
    }
    out
}

fn encode_device_details() -> Vec<u8> {
    let mut out = Vec::new();
    let mut w = Writer::new(&mut out);
    w.string_field(1, DEVICE_NAME);
    w.uint32_field(2, PLATFORM_STEAM_CLIENT);
    w.int32_field(3, CLIENT_OS_LINUX);
    w.uint32_field(4, 1);
    out
}

fn encode_get_rsa_key_request(account_name: &str) -> Vec<u8> {
    let mut out = Vec::new();
    Writer::new(&mut out).string_field(1, account_name);
    out
}

#[derive(Debug, Default, Eq, PartialEq)]
struct RsaKeyResponse {
    modulus_hex: String,
    exponent_hex: String,
    timestamp: u64,
}

fn decode_rsa_key_response(bytes: &[u8]) -> Option<RsaKeyResponse> {
    let mut r = Reader::new(bytes);
    let mut out = RsaKeyResponse::default();
    while let Some(tag) = r.next_tag() {
        match (tag.field_number, tag.wire_type) {
            (1, WireType::LengthDelimited) => out.modulus_hex = r.string()?,
            (2, WireType::LengthDelimited) => out.exponent_hex = r.string()?,
            (3, WireType::Varint) => out.timestamp = r.u64()?,
            _ => {
                if !r.skip(tag.wire_type) {
                    return None;
                }
            }
        }
    }
    r.ok().then_some(out)
}

fn decode_confirmation(bytes: &[u8]) -> Option<AllowedConfirmation> {
    let mut r = Reader::new(bytes);
    let mut confirmation_type = 0u32;
    let mut message = String::new();
    while let Some(tag) = r.next_tag() {
        match (tag.field_number, tag.wire_type) {
            (1, WireType::Varint) => confirmation_type = r.u32()?,
            (2, WireType::LengthDelimited) => message = r.string()?,
            _ => {
                if !r.skip(tag.wire_type) {
                    return None;
                }
            }
        }
    }
    r.ok().then_some(AllowedConfirmation {
        confirmation_type,
        message,
    })
}

fn encode_begin_qr_request() -> Vec<u8> {
    let details = encode_device_details();
    let mut out = Vec::new();
    let mut w = Writer::new(&mut out);
    w.string_field(1, DEVICE_NAME);
    w.uint32_field(2, PLATFORM_STEAM_CLIENT);
    w.submessage_field(3, &details);
    w.string_field(4, "Client");
    out
}

#[derive(Debug, Default)]
struct BeginQrResponse {
    client_id: u64,
    challenge_url: String,
    request_id: Vec<u8>,
    interval: f32,
    confirmations: Vec<AllowedConfirmation>,
}

fn decode_begin_qr_response(bytes: &[u8]) -> Option<BeginQrResponse> {
    let mut r = Reader::new(bytes);
    let mut out = BeginQrResponse::default();
    while let Some(tag) = r.next_tag() {
        match (tag.field_number, tag.wire_type) {
            (1, WireType::Varint) => out.client_id = r.u64()?,
            (2, WireType::LengthDelimited) => out.challenge_url = r.string()?,
            (3, WireType::LengthDelimited) => out.request_id = r.bytes()?.to_vec(),
            (4, WireType::Fixed32) => out.interval = f32::from_bits(r.fixed32()?),
            (5, WireType::LengthDelimited) => {
                if let Some(c) = decode_confirmation(r.bytes()?) {
                    out.confirmations.push(c);
                }
            }
            _ => {
                if !r.skip(tag.wire_type) {
                    return None;
                }
            }
        }
    }
    r.ok().then_some(out)
}

fn encode_begin_credentials_request(
    account_name: &str,
    encrypted_password: &str,
    timestamp: u64,
) -> Vec<u8> {
    let details = encode_device_details();
    let mut out = Vec::new();
    let mut w = Writer::new(&mut out);
    w.string_field(1, DEVICE_NAME);
    w.string_field(2, account_name);
    w.string_field(3, encrypted_password);
    w.uint64_field(4, timestamp);
    w.bool_field(5, true);
    w.uint32_field(6, PLATFORM_STEAM_CLIENT);
    w.uint32_field(7, PERSISTENCE_PERSISTENT);
    w.string_field(8, "Client");
    w.submessage_field(9, &details);
    out
}

#[derive(Debug, Default)]
struct BeginCredentialsResponse {
    client_id: u64,
    request_id: Vec<u8>,
    interval: f32,
    confirmations: Vec<AllowedConfirmation>,
    steam_id: u64,
    extended_error: String,
}

fn decode_begin_credentials_response(bytes: &[u8]) -> Option<BeginCredentialsResponse> {
    let mut r = Reader::new(bytes);
    let mut out = BeginCredentialsResponse::default();
    while let Some(tag) = r.next_tag() {
        match (tag.field_number, tag.wire_type) {
            (1, WireType::Varint) => out.client_id = r.u64()?,
            (2, WireType::LengthDelimited) => out.request_id = r.bytes()?.to_vec(),
            (3, WireType::Fixed32) => out.interval = f32::from_bits(r.fixed32()?),
            (4, WireType::LengthDelimited) => {
                if let Some(c) = decode_confirmation(r.bytes()?) {
                    out.confirmations.push(c);
                }
            }
            (5, WireType::Varint) => out.steam_id = r.u64()?,
            (8, WireType::LengthDelimited) => out.extended_error = r.string()?,
            _ => {
                if !r.skip(tag.wire_type) {
                    return None;
                }
            }
        }
    }
    r.ok().then_some(out)
}

fn encode_update_guard_request(client_id: u64, steam_id: u64, code: &str, code_type: u32) -> Vec<u8> {
    let mut out = Vec::new();
    let mut w = Writer::new(&mut out);
    w.uint64_field(1, client_id);
    w.fixed64_field(2, steam_id);
    w.string_field(3, code);
    w.uint32_field(4, code_type);
    out
}

fn encode_poll_request(client_id: u64, request_id: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut w = Writer::new(&mut out);
    w.uint64_field(1, client_id);
    w.bytes_field(2, request_id);
    out
}

#[derive(Debug, Default)]
struct PollResponse {
    new_client_id: u64,
    new_challenge_url: String,
    refresh_token: String,
    had_remote_interaction: bool,
    account_name: String,
}

fn decode_poll_response(bytes: &[u8]) -> Option<PollResponse> {
    let mut r = Reader::new(bytes);
    let mut out = PollResponse::default();
    while let Some(tag) = r.next_tag() {
        match (tag.field_number, tag.wire_type) {
            (1, WireType::Varint) => out.new_client_id = r.u64()?,
            (2, WireType::LengthDelimited) => out.new_challenge_url = r.string()?,
            (3, WireType::LengthDelimited) => out.refresh_token = r.string()?,
            (5, WireType::Varint) => out.had_remote_interaction = r.boolean()?,
            (6, WireType::LengthDelimited) => out.account_name = r.string()?,
            _ => {
                if !r.skip(tag.wire_type) {
                    return None;
                }
            }
        }
    }
    r.ok().then_some(out)
}

fn decode_hex_bytes(hex: &str) -> Option<Vec<u8>> {
    let trimmed = hex.trim();
    if trimmed.is_empty() {
        return None;
    }
    let padded = if trimmed.len() % 2 == 1 {
        format!("0{trimmed}")
    } else {
        trimmed.to_string()
    };
    let digit = |c: u8| -> Option<u8> {
        match c {
            b'0'..=b'9' => Some(c - b'0'),
            b'a'..=b'f' => Some(c - b'a' + 10),
            b'A'..=b'F' => Some(c - b'A' + 10),
            _ => None,
        }
    };
    padded
        .as_bytes()
        .chunks(2)
        .map(|p| Some((digit(p[0])? << 4) | digit(p[1])?))
        .collect()
}

fn encrypt_password(password: &str, modulus_hex: &str, exponent_hex: &str) -> Result<String, String> {
    let mod_bytes = decode_hex_bytes(modulus_hex).ok_or_else(|| "bad RSA modulus".to_string())?;
    let exp_bytes = decode_hex_bytes(exponent_hex).ok_or_else(|| "bad RSA exponent".to_string())?;
    let key = RsaPublicKey::new(
        BigUint::from_bytes_be(&mod_bytes),
        BigUint::from_bytes_be(&exp_bytes),
    )
    .map_err(|err| format!("RSA key: {err}"))?;
    let encrypted = key
        .encrypt(&mut OsRng, Pkcs1v15Encrypt, password.as_bytes())
        .map_err(|err| format!("RSA encrypt: {err}"))?;
    Ok(base64::encode(&encrypted))
}

fn describe_eresult(eresult: i32) -> String {
    match eresult {
        5 => "Invalid account name or password".to_string(),
        18 => "Steam account not found".to_string(),
        27 => "Sign-in session expired".to_string(),
        65 | 88 => "Invalid Steam Guard code".to_string(),
        84 | 87 => "Too many sign-in attempts; try again later".to_string(),
        other => format!("Steam auth error ({other})"),
    }
}

fn post_proto(method: &str, req_pb: &[u8], ca_bundle_path: &str) -> Result<(i32, Vec<u8>), String> {
    let url = format!("{API_BASE}/{method}/v1/?format=protobuf_raw");
    let form = format!("input_protobuf_encoded={}", url_encode_b64(req_pb));
    let resp = http::post_form(&url, &form, AUTH_TIMEOUT, ca_bundle_path)?;
    if resp.status != 200 {
        return Err(format!("Steam auth HTTP {}", resp.status));
    }
    Ok((resp.eresult.unwrap_or(1), resp.body))
}

fn get_proto(method: &str, req_pb: &[u8], ca_bundle_path: &str) -> Result<(i32, Vec<u8>), String> {
    let url = format!(
        "{API_BASE}/{method}/v1/?format=protobuf_raw&input_protobuf_encoded={}",
        url_encode_b64(req_pb)
    );
    let resp = http::get(&url, AUTH_TIMEOUT, ca_bundle_path)?;
    if resp.status != 200 {
        return Err(format!("Steam auth HTTP {}", resp.status));
    }
    Ok((resp.eresult.unwrap_or(1), resp.body))
}

pub fn begin_qr(ca_bundle_path: &str) -> Result<AuthSession, String> {
    let req = encode_begin_qr_request();
    let (eresult, body) = post_proto("BeginAuthSessionViaQR", &req, ca_bundle_path)?;
    if eresult != 1 {
        return Err(describe_eresult(eresult));
    }
    let resp =
        decode_begin_qr_response(&body).ok_or_else(|| "could not parse QR response".to_string())?;
    if resp.client_id == 0 || resp.challenge_url.is_empty() || resp.request_id.is_empty() {
        return Err("incomplete QR response from Steam".to_string());
    }
    let session = AuthSession {
        id: NEXT_SESSION_ID.fetch_add(1, Ordering::Relaxed),
        client_id: resp.client_id,
        request_id: resp.request_id,
        steam_id: 0,
        challenge_url: resp.challenge_url,
        interval_secs: if resp.interval >= 1.0 {
            resp.interval
        } else {
            5.0
        },
        confirmations: resp.confirmations,
        ca_bundle_path: ca_bundle_path.to_string(),
    };
    crate::steam::log("auth: QR sign-in session started");
    Ok(store_session(session))
}

pub fn begin_credentials(
    account_name: &str,
    password: &str,
    ca_bundle_path: &str,
) -> Result<AuthSession, String> {
    let account = account_name.trim();
    if account.is_empty() || password.is_empty() {
        return Err("Enter your Steam account name and password".to_string());
    }
    let key_req = encode_get_rsa_key_request(account);
    let (eresult, key_body) = get_proto("GetPasswordRSAPublicKey", &key_req, ca_bundle_path)?;
    if eresult != 1 {
        return Err(describe_eresult(eresult));
    }
    let rsa_key =
        decode_rsa_key_response(&key_body).ok_or_else(|| "bad RSA key response".to_string())?;
    let encrypted = encrypt_password(password, &rsa_key.modulus_hex, &rsa_key.exponent_hex)?;
    let req = encode_begin_credentials_request(account, &encrypted, rsa_key.timestamp);
    let (eresult, body) = post_proto("BeginAuthSessionViaCredentials", &req, ca_bundle_path)?;
    let resp = decode_begin_credentials_response(&body);
    if eresult != 1 {
        let extra = resp
            .as_ref()
            .map(|r| r.extended_error.as_str())
            .unwrap_or("");
        return Err(if extra.is_empty() {
            describe_eresult(eresult)
        } else {
            extra.to_string()
        });
    }
    let resp = resp.ok_or_else(|| "could not parse sign-in response".to_string())?;
    if resp.client_id == 0 || resp.request_id.is_empty() {
        return Err("incomplete sign-in response from Steam".to_string());
    }
    let session = AuthSession {
        id: NEXT_SESSION_ID.fetch_add(1, Ordering::Relaxed),
        client_id: resp.client_id,
        request_id: resp.request_id,
        steam_id: resp.steam_id,
        challenge_url: String::new(),
        interval_secs: if resp.interval >= 1.0 {
            resp.interval
        } else {
            5.0
        },
        confirmations: resp.confirmations,
        ca_bundle_path: ca_bundle_path.to_string(),
    };
    crate::steam::log("auth: credentials sign-in session started");
    Ok(store_session(session))
}

pub fn submit_guard_code(session_id: u64, code: &str, code_type: u32) -> Result<(), String> {
    let session = get_session(session_id).ok_or_else(|| "sign-in session not found".to_string())?;
    let trimmed = code.trim();
    if trimmed.is_empty() {
        return Err("Enter the Steam Guard code".to_string());
    }
    let req = encode_update_guard_request(session.client_id, session.steam_id, trimmed, code_type);
    let (eresult, _) = post_proto(
        "UpdateAuthSessionWithSteamGuardCode",
        &req,
        &session.ca_bundle_path,
    )?;
    if eresult != 1 {
        return Err(describe_eresult(eresult));
    }
    crate::steam::log("auth: Steam Guard code accepted");
    Ok(())
}

pub fn poll_status(session_id: u64) -> Result<PollOutcome, String> {
    let session = get_session(session_id).ok_or_else(|| "sign-in session not found".to_string())?;
    let req = encode_poll_request(session.client_id, &session.request_id);
    let (eresult, body) = post_proto("PollAuthSessionStatus", &req, &session.ca_bundle_path)?;
    if eresult == 27 || eresult == 15 {
        remove_session(session_id);
        return Ok(PollOutcome::Expired(describe_eresult(eresult)));
    }
    if eresult != 1 {
        return Err(describe_eresult(eresult));
    }
    let resp = decode_poll_response(&body).ok_or_else(|| "bad poll response".to_string())?;
    if !resp.refresh_token.is_empty() {
        let token = Zeroizing::new(resp.refresh_token);
        let steam_id = signin::jwt_steam_id(&token).unwrap_or(session.steam_id);
        let account = resp.account_name;
        remove_session(session_id);
        if steam_id == 0 || account.is_empty() {
            return Err("Steam returned an incomplete sign-in token".to_string());
        }
        return Ok(PollOutcome::Approved {
            account,
            steam_id,
            refresh_token: token,
        });
    }
    if resp.new_client_id != 0 || !resp.new_challenge_url.is_empty() {
        update_session(session_id, resp.new_client_id, &resp.new_challenge_url);
    }
    let url = if !resp.new_challenge_url.is_empty() {
        resp.new_challenge_url
    } else {
        session.challenge_url
    };
    Ok(PollOutcome::Pending {
        challenge_url: url,
        had_remote_interaction: resp.had_remote_interaction,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_and_decodes_auth_protobufs() {
        let mut buf = Vec::new();
        {
            let mut w = Writer::new(&mut buf);
            w.string_field(1, "deadbeef");
            w.string_field(2, "010001");
            w.uint64_field(3, 123456);
        }
        let key = decode_rsa_key_response(&buf).unwrap();
        assert_eq!(key.modulus_hex, "deadbeef");
        assert_eq!(key.exponent_hex, "010001");
        assert_eq!(key.timestamp, 123456);

        let mut qr = Vec::new();
        {
            let mut w = Writer::new(&mut qr);
            w.uint64_field(1, 99);
            w.string_field(2, "https://s.team/q/1/2");
            w.bytes_field(3, &[1, 2, 3]);
            w.fixed32_field(4, 5.0f32.to_bits());
        }
        let parsed = decode_begin_qr_response(&qr).unwrap();
        assert_eq!(parsed.client_id, 99);
        assert_eq!(parsed.challenge_url, "https://s.team/q/1/2");
        assert_eq!(parsed.request_id, vec![1, 2, 3]);
        assert!((parsed.interval - 5.0).abs() < 0.01);

        let mut poll = Vec::new();
        {
            let mut w = Writer::new(&mut poll);
            w.uint64_field(1, 100);
            w.string_field(2, "https://s.team/q/1/3");
            w.string_field(3, "tok");
            w.bool_field(5, true);
            w.string_field(6, "ada");
        }
        let p = decode_poll_response(&poll).unwrap();
        assert_eq!(p.new_client_id, 100);
        assert_eq!(p.new_challenge_url, "https://s.team/q/1/3");
        assert_eq!(p.refresh_token, "tok");
        assert!(p.had_remote_interaction);
        assert_eq!(p.account_name, "ada");
    }

    #[test]
    fn hex_decode_handles_odd_length_exponents() {
        assert_eq!(decode_hex_bytes("010001").unwrap(), vec![1, 0, 1]);
        assert_eq!(decode_hex_bytes("10001").unwrap(), vec![1, 0, 1]);
        assert!(decode_hex_bytes("").is_none());
    }

    #[test]
    fn url_encodes_base64_specials() {
        assert_eq!(url_encode_b64(&[0xfb, 0xff]), "%2B%2F8%3D");
    }
}
