//! One-shot HTTPS GET for the few non-chunk requests (CM directory, manifests, HTTP-delivered
//! appinfo). Chunk downloads go through the shared fetch core instead.

use crate::rate_limit::{pace, RateLimiter};
use std::fs;
use std::sync::atomic::AtomicBool;
use std::time::Duration;

pub const USER_AGENT: &str = crate::fetch_tuning::USER_AGENT;
/// Largest body kept from a successful response (the biggest depot manifests are tens of MB).
pub const MAX_BODY_BYTES: usize = 256 << 20;
/// Largest body kept from any other status; callers only use it for diagnostics.
const MAX_ERROR_BODY_BYTES: usize = 64 << 10;

pub struct Response {
    pub status: u16,
    pub content_length: Option<u64>,
    pub eresult: Option<i32>,
    pub body: Vec<u8>,
}

pub fn get(url: &str, timeout: Duration, ca_bundle_path: &str) -> Result<Response, String> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|err| format!("runtime: {err}"))?;
    runtime.block_on(send_async(url, None, timeout, ca_bundle_path, None))
}

/// A body that is part of a download, as a manifest is: read at the download limit and counted by `read`.
pub struct Paced<'a> {
    pub limit: &'a RateLimiter,
    pub cancel: &'a AtomicBool,
    pub read: &'a (dyn Fn(u64) + Sync),
}

/// A GET whose body is read at the download limit. Its timeout applies to the answer and to each read, not to the time
/// spent waiting on the limit.
pub fn get_paced(url: &str, timeout: Duration, ca_bundle_path: &str, paced: &Paced) -> Result<Response, String> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|err| format!("runtime: {err}"))?;
    runtime.block_on(send_async(url, None, timeout, ca_bundle_path, Some(paced)))
}

pub fn post_form(
    url: &str,
    form_body: &str,
    timeout: Duration,
    ca_bundle_path: &str,
) -> Result<Response, String> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|err| format!("runtime: {err}"))?;
    runtime.block_on(send_async(url, Some(form_body), timeout, ca_bundle_path, None))
}

async fn send_async(
    url: &str,
    form_body: Option<&str>,
    timeout: Duration,
    ca_bundle_path: &str,
    paced: Option<&Paced<'_>>,
) -> Result<Response, String> {
    let mut builder = reqwest::Client::builder()
        .user_agent(USER_AGENT)
        .connect_timeout(crate::fetch_tuning::connect_timeout());
    if paced.is_none() {
        builder = builder.timeout(timeout);
    }
    if !ca_bundle_path.is_empty() {
        let pem = fs::read(ca_bundle_path).map_err(|err| format!("read CA bundle: {err}"))?;
        let certs = reqwest::Certificate::from_pem_bundle(&pem)
            .map_err(|err| format!("parse CA bundle: {err}"))?;
        for cert in certs {
            builder = builder.add_root_certificate(cert);
        }
    }
    let client = builder
        .build()
        .map_err(|err| format!("http client: {err}"))?;
    let request = match form_body {
        Some(body) => client
            .post(url)
            .header(
                reqwest::header::CONTENT_TYPE,
                "application/x-www-form-urlencoded",
            )
            .body(body.to_string()),
        None => client.get(url),
    };
    let response = tokio::time::timeout(timeout, request.send())
        .await
        .map_err(|_| "http request: timed out".to_string())?
        .map_err(|err| format!("http request: {}", err.without_url()))?;
    let status = response.status().as_u16();
    let content_length = response.content_length();
    let eresult = response
        .headers()
        .get("x-eresult")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.trim().parse::<i32>().ok());
    let limit = if status == 200 {
        MAX_BODY_BYTES
    } else {
        MAX_ERROR_BODY_BYTES
    };
    if status == 200 && content_length.is_some_and(|len| len > limit as u64) {
        return Err(format!("http body: larger than {limit} bytes"));
    }
    let mut response = response;
    let mut body = Vec::new();
    while let Some(chunk) = tokio::time::timeout(timeout, response.chunk())
        .await
        .map_err(|_| "http body: timed out".to_string())?
        .map_err(|err| format!("http body: {}", err.without_url()))?
    {
        if let Some(paced) = paced {
            pace(paced.limit, chunk.len() as u64, Some(paced.cancel), |bytes| (paced.read)(bytes))
                .await
                .ok_or_else(|| "cancelled".to_string())?;
        }
        if body.len() + chunk.len() > limit {
            if status == 200 {
                return Err(format!("http body: larger than {limit} bytes"));
            }
            body.extend_from_slice(&chunk[..limit - body.len()]);
            break;
        }
        body.extend_from_slice(&chunk);
    }
    Ok(Response {
        status,
        content_length,
        eresult,
        body,
    })
}
