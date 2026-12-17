use crate::enrollment::{digest, digest_equal};
use axum::http::StatusCode;
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use std::{
    collections::HashMap,
    time::{SystemTime, UNIX_EPOCH},
};

pub const SCHEME: &str = "RelayAdmissionHMAC1";
const WINDOW: u64 = 30;
const MAX_NONCES: usize = 256;

unsafe extern "C" {
    fn CCHmac(
        algorithm: u32,
        key: *const u8,
        key_len: usize,
        data: *const u8,
        data_len: usize,
        output: *mut u8,
    );
    fn arc4random_buf(buffer: *mut u8, length: usize);
}
pub fn mac(key: &[u8; 32], message: &str) -> String {
    let mut output = [0u8; 32];
    unsafe {
        CCHmac(
            2,
            key.as_ptr(),
            key.len(),
            message.as_ptr(),
            message.len(),
            output.as_mut_ptr(),
        );
    }
    URL_SAFE_NO_PAD.encode(output)
}
pub fn random_nonce() -> String {
    let mut bytes = [0u8; 32];
    unsafe {
        arc4random_buf(bytes.as_mut_ptr(), bytes.len());
    }
    URL_SAFE_NO_PAD.encode(bytes)
}
pub fn decode(value: &str) -> Option<[u8; 32]> {
    if value.len() != 43 {
        return None;
    }
    let bytes: [u8; 32] = URL_SAFE_NO_PAD.decode(value).ok()?.try_into().ok()?;
    (URL_SAFE_NO_PAD.encode(bytes) == value).then_some(bytes)
}
pub fn hash(bytes: &[u8]) -> String {
    digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}
pub fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
pub fn server_input(nonce: &str, boot: &str) -> String {
    format!("ARAdmission1 server\nGET\n/v2/admission\n{nonce}\n{boot}\n")
}
pub fn request_input(
    method: &str,
    path: &str,
    body: &[u8],
    time: &str,
    nonce: &str,
    boot: &str,
) -> String {
    format!(
        "ARAdmission1 request\n{method}\n{path}\n{}\n{time}\n{nonce}\n{boot}\n",
        hash(body)
    )
}
pub fn response_input(request_mac: &str, status: u16, body: &[u8]) -> String {
    format!(
        "ARAdmission1 response\n{request_mac}\n{status}\n{}\n",
        hash(body)
    )
}

pub struct Admission {
    key: [u8; 32],
    pub boot: String,
    nonces: HashMap<String, u64>,
    last_time: u64,
}
impl Admission {
    pub fn new(key: [u8; 32]) -> Self {
        Self {
            key,
            boot: random_nonce(),
            nonces: HashMap::new(),
            last_time: 0,
        }
    }
    pub fn challenge(&self, nonce: &str) -> Option<serde_json::Value> {
        decode(nonce)?;
        Some(
            serde_json::json!({"serverNonce":self.boot,"mac":mac(&self.key, &server_input(nonce, &self.boot))}),
        )
    }
    pub fn authorize(
        &mut self,
        auth: &str,
        method: &str,
        path: &str,
        body: &[u8],
        now: u64,
    ) -> Result<String, StatusCode> {
        let invalid = StatusCode::UNAUTHORIZED;
        if now < self.last_time {
            self.boot = random_nonce();
            self.nonces.clear();
            self.last_time = now;
            return Err(invalid);
        }
        let fields: Vec<_> = auth
            .strip_prefix(&format!("{SCHEME} "))
            .ok_or(invalid)?
            .split(':')
            .collect();
        if fields.len() != 4 {
            return Err(invalid);
        }
        let (time, nonce, boot, proof) = (fields[0], fields[1], fields[2], fields[3]);
        let timestamp: u64 = time.parse().map_err(|_| invalid)?;
        if time != timestamp.to_string()
            || now.abs_diff(timestamp) > WINDOW
            || boot != self.boot
        {
            return Err(invalid);
        }
        decode(nonce).ok_or(invalid)?;
        let proof_bytes = decode(proof).ok_or(invalid)?;
        let expected = mac(
            &self.key,
            &request_input(method, path, body, time, nonce, boot),
        );
        if !digest_equal(&proof_bytes, &decode(&expected).unwrap()) {
            return Err(invalid);
        }
        self.last_time = now;
        self.nonces.retain(|_, t| now.saturating_sub(*t) <= WINDOW);
        if self.nonces.contains_key(nonce) {
            return Err(invalid);
        }
        if self.nonces.len() >= MAX_NONCES {
            return Err(StatusCode::SERVICE_UNAVAILABLE);
        }
        self.nonces.insert(nonce.to_owned(), timestamp);
        Ok(proof.to_owned())
    }
    pub fn receipt(&self, request_mac: &str, status: u16, body: &[u8]) -> serde_json::Value {
        serde_json::json!({"payload":URL_SAFE_NO_PAD.encode(body),"mac":mac(&self.key, &response_input(request_mac, status, body))})
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rollback_requires_a_new_challenge_but_does_not_park_administration() {
        let mut auth = Admission::new([0; 32]);
        let sign = |boot: &str, time: u64| {
            let nonce = random_nonce();
            let proof = mac(&[0; 32], &request_input("POST", "/v2/channels", b"{}", &time.to_string(), &nonce, boot));
            format!("{SCHEME} {time}:{nonce}:{boot}:{proof}")
        };
        let before = sign(&auth.boot, 1000);
        assert!(auth.authorize(&before, "POST", "/v2/channels", b"{}", 1000).is_ok());
        let old_boot = auth.boot.clone();
        let rolled_back = sign(&old_boot, 100);
        assert_eq!(auth.authorize(&rolled_back, "POST", "/v2/channels", b"{}", 100), Err(StatusCode::UNAUTHORIZED));
        assert_ne!(auth.boot, old_boot);
        let fresh = sign(&auth.boot, 100);
        assert!(auth.authorize(&fresh, "POST", "/v2/channels", b"{}", 100).is_ok());
        assert_eq!(auth.authorize(&fresh, "POST", "/v2/channels", b"{}", 100), Err(StatusCode::UNAUTHORIZED));
        assert_eq!(auth.authorize(&before, "POST", "/v2/channels", b"{}", 1000), Err(StatusCode::UNAUTHORIZED));
    }
    #[test]
    fn cache_is_bounded_and_never_releases_live_replays_or_allows_clock_rollback() {
        let mut auth = Admission::new([0; 32]);
        let sign = |boot: &str, nonce: &str, time: u64| {
            let time = time.to_string();
            let proof = mac(
                &[0; 32],
                &request_input("POST", "/v2/channels", b"{}", &time, nonce, boot),
            );
            format!("{SCHEME} {time}:{nonce}:{boot}:{proof}")
        };
        let first = sign(&auth.boot, &random_nonce(), 1030);
        assert!(
            auth.authorize(&first, "POST", "/v2/channels", b"{}", 1000)
                .is_ok()
        );
        for _ in 1..MAX_NONCES {
            let value = sign(&auth.boot, &random_nonce(), 1030);
            assert!(
                auth.authorize(&value, "POST", "/v2/channels", b"{}", 1000)
                    .is_ok()
            );
        }
        let next = sign(&auth.boot, &random_nonce(), 1030);
        assert_eq!(
            auth.authorize(&next, "POST", "/v2/channels", b"{}", 1000),
            Err(StatusCode::SERVICE_UNAVAILABLE)
        );
        assert_eq!(
            auth.authorize(&first, "POST", "/v2/channels", b"{}", 1060),
            Err(StatusCode::UNAUTHORIZED)
        );
        let later = sign(&auth.boot, &random_nonce(), 1061);
        assert!(
            auth.authorize(&later, "POST", "/v2/channels", b"{}", 1061)
                .is_ok()
        );
        assert_eq!(auth.nonces.len(), 1);
        assert_eq!(
            auth.authorize(&first, "POST", "/v2/channels", b"{}", 1030),
            Err(StatusCode::UNAUTHORIZED)
        );
        let fresh = sign(&auth.boot, &random_nonce(), 1061);
        assert_eq!(
            auth.authorize(&fresh, "GET", "/v2/channels", b"{}", 1061),
            Err(StatusCode::UNAUTHORIZED)
        );
    }
}
