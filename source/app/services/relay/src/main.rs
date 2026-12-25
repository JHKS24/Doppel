mod admission;
mod enrollment;
mod limits;

use axum::{
    Json, Router,
    body::{Bytes, to_bytes},
    extract::{
        ConnectInfo, Path, Request, State, WebSocketUpgrade,
        ws::{CloseFrame, Message, WebSocket},
    },
    http::{HeaderMap, StatusCode, header},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use enrollment::{
    Enrollment, Operation, Store, admission_key, digest, digest_equal, valid_channel_id,
};
use futures_util::{SinkExt, StreamExt};
use limits::{CONTROL_BYTES, GLOBAL_QUEUE_BYTES, Limits, QUEUE_BYTES, Queued, Reservation};
use std::{
    collections::HashMap,
    env,
    net::{IpAddr, SocketAddr},
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    sync::{Semaphore, mpsc, watch},
    time::{Instant, timeout, timeout_at},
};
use tracing::{info, warn};

const UPGRADE_TIME: Duration = Duration::from_secs(10);
const WRITE_TIME: Duration = Duration::from_secs(10);
const FORWARD_TIME: Duration = WRITE_TIME;
const CLOSE_TIME: Duration = Duration::from_secs(1);
const SHUTDOWN_TIME: Duration = Duration::from_secs(12);
const V1_FRAME_BYTES: usize = 2 * 1024 * 1024;
const V2_FRAME_BYTES: usize = 1024 * 1024;

#[derive(Clone)]
struct AppState {
    store: Arc<Mutex<Store>>,
    enrollment_gate: Arc<tokio::sync::Mutex<()>>,
    enrollment_slots: Arc<Semaphore>,
    admission: Arc<Mutex<admission::Admission>>,
    limits: Arc<Mutex<Limits>>,
    channels: Arc<Mutex<HashMap<String, Channel>>>,
    bytes: Arc<Semaphore>,
    sockets: Arc<Semaphore>,
    stopping: Arc<AtomicBool>,
    next_id: Arc<AtomicU64>,
    trusted_proxy: Option<IpAddr>,
}
impl AppState {
    fn new(store: Store, admission: [u8; 32], trusted_proxy: Option<IpAddr>) -> Self {
        Self {
            store: Arc::new(Mutex::new(store)),
            enrollment_gate: Arc::new(tokio::sync::Mutex::new(())),
            enrollment_slots: Arc::new(Semaphore::new(16)),
            admission: Arc::new(Mutex::new(admission::Admission::new(admission))),
            limits: Arc::new(Mutex::new(Limits::default())),
            channels: Arc::new(Mutex::new(HashMap::new())),
            bytes: Arc::new(Semaphore::new(GLOBAL_QUEUE_BYTES)),
            sockets: Arc::new(Semaphore::new(128)),
            stopping: Arc::new(AtomicBool::new(false)),
            next_id: Arc::new(AtomicU64::new(1)),
            trusted_proxy,
        }
    }
    fn shutdown(&self, signal: &'static str) {
        self.stopping.store(true, Ordering::SeqCst);
        let channels = self.channels.lock().unwrap();
        let sockets: usize = channels.values().map(|channel| channel.len()).sum();
        info!(
            event = "shutdown",
            reason = signal,
            sockets,
            channels = channels.len()
        );
        for roles in channels.values() {
            for lease in roles.values() {
                lease.stop.send_replace(Some(Reason::ServerShutdown));
            }
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
enum PeerRole {
    Mac,
    Android,
    MacControl,
    AndroidControl,
}
impl PeerRole {
    fn parse(s: &str) -> Option<Self> {
        match s {
            "mac" => Some(Self::Mac),
            "android" => Some(Self::Android),
            "mac-control" => Some(Self::MacControl),
            "android-control" => Some(Self::AndroidControl),
            _ => None,
        }
    }
    fn other(self) -> Self {
        match self {
            Self::Mac => Self::Android,
            Self::Android => Self::Mac,
            Self::MacControl => Self::AndroidControl,
            Self::AndroidControl => Self::MacControl,
        }
    }
    fn primary(self) -> Option<Self> {
        match self {
            Self::MacControl => Some(Self::Mac),
            Self::AndroidControl => Some(Self::Android),
            _ => None,
        }
    }
    fn wire(self) -> &'static str {
        match self {
            Self::Mac | Self::MacControl => "mac",
            Self::Android | Self::AndroidControl => "phone",
        }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Reason {
    Closed,
    Replaced,
    Idle,
    Overloaded,
    Revoked,
    ServerShutdown,
    ReadError,
    WriteError,
    Invalid,
    PolicyTimeout,
    FrameTooLarge,
}
impl Reason {
    fn name(self) -> &'static str {
        match self {
            Self::Closed => "closed",
            Self::Replaced => "replaced",
            Self::Idle => "idle",
            Self::Overloaded => "overloaded",
            Self::Revoked => "revoked",
            Self::ServerShutdown => "server_shutdown",
            Self::ReadError => "read_error",
            Self::WriteError => "write_error",
            Self::Invalid => "invalid",
            Self::PolicyTimeout => "policy_timeout",
            Self::FrameTooLarge => "frame_too_large",
        }
    }
    fn presence(self) -> &'static str {
        match self {
            Self::ReadError
            | Self::WriteError
            | Self::Invalid
            | Self::PolicyTimeout
            | Self::FrameTooLarge => "closed",
            _ => self.name(),
        }
    }
    fn code(self) -> u16 {
        match self {
            Self::Overloaded => 1013,
            Self::FrameTooLarge => 1009,
            Self::ServerShutdown => 1001,
            Self::Invalid | Self::PolicyTimeout | Self::Revoked => 1008,
            Self::ReadError | Self::WriteError => 1011,
            _ => 1000,
        }
    }
}

struct Channel {
    alias: u64,
    roles: HashMap<PeerRole, Lease>,
}
impl Channel {
    fn retire_control(&mut self, primary: PeerRole, reason: Reason) {
        let role = match primary {
            PeerRole::Mac => PeerRole::MacControl,
            PeerRole::Android => PeerRole::AndroidControl,
            _ => return,
        };
        if let Some(lease) = self.remove(&role) {
            lease.stop.send_replace(Some(reason));
            if let Some(peer) = self.get_mut(&role.other()) {
                peer.presence(role, false, reason.presence());
            }
        }
    }
}
impl std::ops::Deref for Channel {
    type Target = HashMap<PeerRole, Lease>;
    fn deref(&self) -> &Self::Target {
        &self.roles
    }
}
impl std::ops::DerefMut for Channel {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.roles
    }
}

struct Lease {
    id: u64,
    version: u8,
    ready: bool,
    sequence: u64,
    data: mpsc::Sender<Queued>,
    control: mpsc::Sender<Queued>,
    byte_budget: Arc<Semaphore>,
    control_budget: Arc<Semaphore>,
    stop: watch::Sender<Option<Reason>>,
}
impl Lease {
    fn control(&self, message: Message) -> bool {
        if let Some(item) = Queued::new(message, &self.control_budget, None)
            && self.control.try_send(item).is_ok()
        {
            return true;
        }
        self.stop.send_replace(Some(Reason::Overloaded));
        false
    }
    fn presence(&mut self, role: PeerRole, present: bool, reason: &str) {
        if self.version != 2 {
            return;
        }
        self.sequence += 1;
        if self.ready {
            self.control(text(serde_json::json!({"type":"relayPresence","sequence":self.sequence.to_string(),"role":role.wire(),"state":presence(present),"reason":reason})));
        }
    }
}
fn presence(present: bool) -> &'static str {
    if present { "present" } else { "absent" }
}
fn text(value: serde_json::Value) -> Message {
    Message::Text(value.to_string().into())
}
fn hello(heartbeat: u64, peer: bool, sequence: u64) -> Message {
    text(
        serde_json::json!({"type":"relayHello","version":2,"heartbeatSeconds":heartbeat,"idleSeconds":heartbeat * 3 + 30,"presenceSequence":sequence.to_string(),"peer":presence(peer)}),
    )
}
fn error(status: StatusCode) -> Response {
    let code = match status.as_u16() {
        401 | 403 => "authentication",
        404 => "not_found",
        429 | 503 => "busy",
        _ => "invalid",
    };
    let mut response = (
        status,
        Json(serde_json::json!({"type":"error","code":code})),
    )
        .into_response();
    if status == StatusCode::TOO_MANY_REQUESTS || status == StatusCode::SERVICE_UNAVAILABLE {
        response
            .headers_mut()
            .insert(header::RETRY_AFTER, "30".parse().unwrap());
    }
    response
}
fn bearer_token(headers: &HeaderMap) -> Option<&str> {
    let value = headers
        .get(header::AUTHORIZATION)?
        .to_str()
        .ok()?
        .strip_prefix("Bearer ")?;
    ((32..=512).contains(&value.len()) && value.bytes().all(|b| (0x21..=0x7e).contains(&b)))
        .then_some(value)
}
fn app(state: AppState) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/v2/admission", get(admission_challenge))
        .route("/v2/channels", post(enroll))
        .route("/v1/relay/{channel}/{role}", get(upgrade_v1))
        .route("/v2/relay/{channel}/{role}", get(upgrade_v2))
        .with_state(state)
        .layer(axum::middleware::map_response(|mut response: Response| async {
            if response.status().is_client_error() || response.status().is_server_error() {
                response = error(response.status());
            }
            if response.status() != StatusCode::SWITCHING_PROTOCOLS {
                response.headers_mut().insert(header::CONNECTION, "close".parse().unwrap());
            }
            response
        }))
}
async fn health(State(state): State<AppState>) -> Response {
    if state.stopping.load(Ordering::SeqCst) {
        return error(StatusCode::SERVICE_UNAVAILABLE);
    }
    Json(serde_json::json!({"status":"ok","relayTransportVersions":[1,2],"admissionAuthentication":"hmac-sha256-v1","enrollments":state.store.lock().unwrap().database.enrollments.len()})).into_response()
}
fn admission_source(
    state: &AppState,
    peer: SocketAddr,
    headers: &HeaderMap,
) -> Result<(), StatusCode> {
    let forwarded = headers.contains_key("cf-connecting-ip")
        || headers.contains_key("x-forwarded-proto")
        || headers.contains_key("x-forwarded-for");
    if !peer.ip().is_loopback()
        || (forwarded
            && (state.trusted_proxy != Some(peer.ip())
                || headers
                    .get("x-forwarded-proto")
                    .and_then(|s| s.to_str().ok())
                    != Some("https")))
    {
        return Err(StatusCode::FORBIDDEN);
    }
    let source = limits::source(peer.ip(), state.trusted_proxy, headers)?;
    let mut limits = state.limits.lock().unwrap();
    if forwarded { limits.admission(source) } else { limits.direct_admission(source) }
}
async fn admission_challenge(
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    request: Request,
) -> Response {
    if state.stopping.load(Ordering::SeqCst) {
        return error(StatusCode::SERVICE_UNAVAILABLE);
    }
    if let Err(s) = admission_source(&state, peer, request.headers()) {
        return error(s);
    }
    if request.uri().query().is_some() {
        return error(StatusCode::BAD_REQUEST);
    }
    let proof = request
        .headers()
        .get("x-relay-admission-nonce")
        .and_then(|v| v.to_str().ok())
        .and_then(|nonce| state.admission.lock().unwrap().challenge(nonce));
    match proof {
        Some(proof) => Json(proof).into_response(),
        None => error(StatusCode::UNAUTHORIZED),
    }
}
async fn enroll(
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    request: Request,
) -> Response {
    if state.stopping.load(Ordering::SeqCst) {
        return error(StatusCode::SERVICE_UNAVAILABLE);
    }
    if let Err(s) = admission_source(&state, peer, request.headers()) {
        return error(s);
    }
    let auth = request
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("")
        .to_owned();
    let method = request.method().as_str().to_owned();
    let path = request.uri().to_string();
    let bytes = match timeout(UPGRADE_TIME, to_bytes(request.into_body(), 2048)).await {
        Ok(Ok(b)) => b,
        _ => return error(StatusCode::BAD_REQUEST),
    };
    let proof = match state.admission.lock().unwrap().authorize(
        &auth,
        &method,
        &path,
        &bytes,
        admission::now(),
    ) {
        Ok(proof) => proof,
        Err(s) => return error(s),
    };
    let request: Enrollment = match serde_json::from_slice(&bytes) {
        Ok(r) => r,
        Err(_) => return error(StatusCode::BAD_REQUEST),
    };
    let Ok(slot) = state.enrollment_slots.clone().try_acquire_owned() else {
        return error(StatusCode::SERVICE_UNAVAILABLE);
    };
    tokio::spawn(async move {
        let _slot = slot;
        let response = commit_enrollment(state.clone(), request).await;
        if !response.status().is_success() {
            return response;
        }
        let status = response.status();
        let Ok(body) = to_bytes(response.into_body(), 1024).await else {
            return error(StatusCode::SERVICE_UNAVAILABLE);
        };
        let signed = state
            .admission
            .lock()
            .unwrap()
            .receipt(&proof, status.as_u16(), &body);
        (status, Json(signed)).into_response()
    })
    .await
    .unwrap_or_else(|_| error(StatusCode::SERVICE_UNAVAILABLE))
}
async fn commit_enrollment(state: AppState, request: Enrollment) -> Response {
    let _serial = state.enrollment_gate.lock().await;
    if state.stopping.load(Ordering::SeqCst) {
        return error(StatusCode::SERVICE_UNAVAILABLE);
    }
    let mut next = match state.store.lock().unwrap().update(&request) {
        Ok(next) => next,
        Err(s) => return error(StatusCode::from_u16(s).unwrap()),
    };
    if !next.fenced.contains(&request.channel_id)
        && state.store.lock().unwrap().database == next.database
    {
        return Json(request.result()).into_response();
    }
    let persisted = next.clone();
    match tokio::task::spawn_blocking(move || {
        let result = persisted.persist_transaction();
        let reconciled = match &result {
            Err(failure) if failure.replaced => Store::open(persisted.path.clone()).ok(),
            _ => None,
        };
        (result, reconciled)
    }).await {
        Ok((Ok(()), _)) => { next.fenced.remove(&request.channel_id); }
        Ok((Err(failure), _)) if !failure.replaced => {
            return error(StatusCode::SERVICE_UNAVAILABLE);
        }
        Ok((Err(_), Some(reconciled))) if reconciled.database == next.database => {
            next.fenced.insert(request.channel_id.clone());
            let mut store = state.store.lock().unwrap();
            *store = next;
            if let Some(roles) = state.channels.lock().unwrap().remove(&request.channel_id) {
                for lease in roles.values() { lease.stop.send_replace(Some(Reason::Revoked)); }
            }
            return error(StatusCode::SERVICE_UNAVAILABLE);
        }
        _ => {
            state.shutdown("enrollment_storage_failure");
            return error(StatusCode::SERVICE_UNAVAILABLE);
        }
    }
    let mut store = state.store.lock().unwrap();
    *store = next;
    if request.operation != Operation::Create
        && let Some(roles) = state.channels.lock().unwrap().remove(&request.channel_id)
    {
        for lease in roles.values() {
            lease.stop.send_replace(Some(Reason::Revoked));
        }
    }
    info!(event = "enrollment", operation = ?request.operation, generation = request.generation);
    Json(request.result()).into_response()
}
async fn upgrade_v1(
    Path(path): Path<(String, String)>,
    headers: HeaderMap,
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    upgrade: WebSocketUpgrade,
) -> Response {
    relay_upgrade(path, headers, state, peer, upgrade, 1).await
}
async fn upgrade_v2(
    Path(path): Path<(String, String)>,
    headers: HeaderMap,
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    upgrade: WebSocketUpgrade,
) -> Response {
    relay_upgrade(path, headers, state, peer, upgrade, 2).await
}
async fn relay_upgrade(
    (channel, role): (String, String),
    headers: HeaderMap,
    state: AppState,
    peer: SocketAddr,
    upgrade: WebSocketUpgrade,
    version: u8,
) -> Response {
    if state.stopping.load(Ordering::SeqCst) {
        return error(StatusCode::SERVICE_UNAVAILABLE);
    }
    if !valid_channel_id(&channel) {
        return error(StatusCode::BAD_REQUEST);
    }
    let Some(role) = PeerRole::parse(&role) else {
        return error(StatusCode::BAD_REQUEST);
    };
    let Some(token) = bearer_token(&headers) else {
        return error(StatusCode::UNAUTHORIZED);
    };
    let digest = digest(token.as_bytes());
    if !state.store.lock().unwrap().authorized(&channel, &digest) {
        return error(StatusCode::UNAUTHORIZED);
    }
    if let Err(s) = limits::source(peer.ip(), state.trusted_proxy, &headers) { return error(s); }
    let owner = if let Some(primary) = role.primary() {
        let channels = state.channels.lock().unwrap();
        let Some(lease) = channels.get(&channel).and_then(|roles| roles.get(&primary)) else {
            return error(StatusCode::CONFLICT);
        };
        Some((primary, lease.id))
    } else {
        None
    };
    let reservation = match Reservation::acquire(state.limits.clone(), &channel) {
        Ok(p) => p,
        Err(s) => return error(s),
    };
    let pending = Arc::new(Mutex::new(Some(reservation)));
    let (finished, mut finished_rx) = watch::channel(false);
    let expiry = pending.clone();
    tokio::spawn(async move {
        tokio::select! { _ = tokio::time::sleep(UPGRADE_TIME) => {
            if expiry.lock().unwrap().take().is_some() {
                info!(event="upgrade_failed", reason="upgrade_timeout", role=role.wire());
            }
        }, _ = finished_rx.changed() => {} }
    });
    let failed = pending.clone();
    let failed_done = finished.clone();
    upgrade
        .max_message_size(if version == 1 {
            V1_FRAME_BYTES
        } else {
            V2_FRAME_BYTES
        })
        .max_frame_size(if version == 1 {
            V1_FRAME_BYTES
        } else {
            V2_FRAME_BYTES
        })
        .read_buffer_size(8192)
        .write_buffer_size(0)
        .max_write_buffer_size(V1_FRAME_BYTES + 1024)
        .on_failed_upgrade(move |_| {
            failed.lock().unwrap().take();
            failed_done.send_replace(true);
            info!(
                event = "upgrade_failed",
                reason = "upgrade_aborted",
                role = role.wire()
            );
        })
        .on_upgrade(move |socket| async move {
            let reservation = pending.lock().unwrap().take();
            finished.send_replace(true);
            if let Some(mut reservation) = reservation {
                reservation.upgraded();
                relay_socket(socket, state, channel, role, owner, digest, version, reservation).await;
            }
        })
}

async fn relay_socket(
    socket: WebSocket,
    state: AppState,
    channel: String,
    role: PeerRole,
    owner: Option<(PeerRole, u64)>,
    bearer: [u8; 32],
    version: u8,
    _reservation: Reservation,
) {
    let Ok(_socket_lifetime) = state.sockets.clone().try_acquire_owned() else {
        return;
    };
    let id = state.next_id.fetch_add(1, Ordering::Relaxed);
    let (data_tx, data_rx) = mpsc::channel(64);
    let (control_tx, control_rx) = mpsc::channel(16);
    let (stop, mut cancelled) = watch::channel(None);
    let lease = Lease {
        id,
        version,
        ready: version == 1,
        sequence: 0,
        data: data_tx,
        control: control_tx,
        byte_budget: Arc::new(Semaphore::new(QUEUE_BYTES)),
        control_budget: Arc::new(Semaphore::new(CONTROL_BYTES)),
        stop: stop.clone(),
    };
    let alias;
    {
        let store = state.store.lock().unwrap();
        if state.stopping.load(Ordering::SeqCst) || !store.authorized(&channel, &bearer) {
            return;
        }
        let mut channels = state.channels.lock().unwrap();
        if let Some((primary, owner_id)) = owner
            && channels.get(&channel).and_then(|roles| roles.get(&primary))
                .is_none_or(|lease| lease.id != owner_id)
        {
            return;
        }
        let roles = channels.entry(channel.clone()).or_insert_with(|| Channel {
            alias: state.next_id.fetch_add(1, Ordering::Relaxed),
            roles: HashMap::new(),
        });
        alias = roles.alias;
        let peer_present = roles.contains_key(&role.other());
        if version == 2 {
            lease.control(hello(600, peer_present, 0));
        }
        let previous = roles.insert(role, lease);
        if let Some(peer) = roles.get_mut(&role.other()) {
            peer.presence(
                role,
                true,
                if previous.is_some() {
                    "replaced"
                } else {
                    "none"
                },
            );
        }
        if let Some(old) = previous {
            roles.retire_control(role, Reason::Replaced);
            old.stop.send_replace(Some(Reason::Replaced));
        }
    }
    let started = Instant::now();
    let (sender, mut receiver) = socket.split();
    let (policy_ready, policy_receiver) = watch::channel(version == 1);
    let mut writer = tokio::spawn(write_socket(
        sender,
        data_rx,
        control_rx,
        cancelled.clone(),
        policy_receiver,
        id,
    ));
    info!(
        event = "socket_open",
        channel_alias = alias,
        connection = id,
        role = role.wire(),
        version
    );
    let mut ready = version == 1;
    let mut idle_seconds = if ready { 90 } else { 1830 };
    let mut last = Instant::now();
    let mut ping_sent = false;
    let mut bytes_in = 0u64;
    let mut peer_close = None;
    let mut writer_finished = false;
    let reason = loop {
        let deadline = if !ready {
            started + UPGRADE_TIME
        } else if version == 1 && !ping_sent {
            last + Duration::from_secs(60)
        } else {
            last + Duration::from_secs(idle_seconds)
        };
        tokio::select! {
            biased;
            _ = cancelled.changed() => { break (*cancelled.borrow()).unwrap_or(Reason::Closed); }
            result = &mut writer => { writer_finished = true; break result.unwrap_or(Reason::WriteError); }
            _ = tokio::time::sleep_until(deadline) => {
                if !ready { break Reason::PolicyTimeout; }
                if version == 1 && !ping_sent {
                    if !send_control(&state, &channel, role, id, Message::Ping(Bytes::new())) { break Reason::Overloaded; }
                    ping_sent = true;
                } else { break Reason::Idle; }
            }
            incoming = receiver.next() => {
                match incoming {
                    Some(Ok(Message::Binary(bytes))) if ready => {
                        bytes_in += bytes.len() as u64;
                        let result = tokio::select! {
                            biased;
                            _ = cancelled.changed() => Err((*cancelled.borrow()).unwrap_or(Reason::Closed)),
                            result = &mut writer => { writer_finished = true; Err(result.unwrap_or(Reason::WriteError)) }
                            result = forward(&state, &channel, role, id, bytes) => result,
                        };
                        if let Err(reason) = result { break reason; }
                    }
                    Some(Ok(Message::Text(value))) if version == 2 && value.len() <= 1024 => {
                        let Ok(value) = serde_json::from_str::<serde_json::Value>(&value) else { break Reason::Invalid; };
                        if !ready && value["type"] == "relayPolicy" {
                            let Some(heartbeat) = value["heartbeatSeconds"].as_u64().filter(|n| (300..=600).contains(n)) else { break Reason::Invalid; };
                            idle_seconds = heartbeat * 3 + 30;
                            if let Err(reason) = confirm_policy(&state, &channel, role, id, heartbeat) { break reason; }
                            ready = true;
                            policy_ready.send_replace(true);
                        } else if ready && value["type"] == "relayKeepalive" {
                            let Some(sequence) = value["sequence"].as_str().filter(|s| valid_sequence(s)) else { break Reason::Invalid; };
                            if !send_control(&state, &channel, role, id, text(serde_json::json!({"type":"relayKeepaliveAck","sequence":sequence}))) { break Reason::Overloaded; }
                        } else { break Reason::Invalid; }
                    }
                    Some(Ok(Message::Ping(bytes))) => {
                        if !send_control(&state, &channel, role, id, Message::Pong(bytes)) { break Reason::Overloaded; }
                    }
                    Some(Ok(Message::Pong(_))) => {}
                    Some(Ok(Message::Close(frame))) => { peer_close = frame.map(|f| f.code); break Reason::Closed; }
                    None => break Reason::Closed,
                    Some(Err(_)) => break Reason::ReadError,
                    _ => break Reason::Invalid,
                }
                last = Instant::now();
                ping_sent = false;
            }
        }
    };
    stop.send_replace(Some(reason));
    let queued_bytes = {
        let mut channels = state.channels.lock().unwrap();
        let mut queued = 0;
        if let Some(roles) = channels.get_mut(&channel) {
            if roles.get(&role).is_some_and(|l| l.id == id) {
                let own = roles.remove(&role).unwrap();
                queued = QUEUE_BYTES - own.byte_budget.available_permits();
                if let Some(peer) = roles.get_mut(&role.other()) {
                    peer.presence(role, false, reason.presence());
                }
                roles.retire_control(role, reason);
            }
            if roles.is_empty() {
                channels.remove(&channel);
            }
        }
        queued
    };
    if !writer_finished
        && timeout(CLOSE_TIME + Duration::from_secs(1), &mut writer)
            .await
            .is_err()
    {
        writer.abort();
        let _ = writer.await;
    }
    info!(
        event = "socket_close",
        channel_alias = alias,
        connection = id,
        role = role.wire(),
        reason = reason.name(),
        lifetime_ms = started.elapsed().as_millis() as u64,
        bytes_in,
        queued_bytes,
        close_code = reason.code(),
        peer_close_code = peer_close
    );
}
fn valid_sequence(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 19
        && (s == "0" || !s.starts_with('0'))
        && s.bytes().all(|b| b.is_ascii_digit())
        && s.parse::<u64>().is_ok_and(|v| v <= i64::MAX as u64)
}
fn send_control(
    state: &AppState,
    channel: &str,
    role: PeerRole,
    id: u64,
    message: Message,
) -> bool {
    state
        .channels
        .lock()
        .unwrap()
        .get(channel)
        .and_then(|r| r.get(&role))
        .is_some_and(|l| l.id == id && l.control(message))
}
fn confirm_policy(
    state: &AppState,
    channel: &str,
    role: PeerRole,
    id: u64,
    heartbeat: u64,
) -> Result<(), Reason> {
    let mut channels = state.channels.lock().unwrap();
    let Some(roles) = channels.get_mut(channel) else {
        return Err(Reason::Revoked);
    };
    let present = roles.contains_key(&role.other());
    let Some(own) = roles.get_mut(&role).filter(|l| l.id == id) else {
        return Err(Reason::Replaced);
    };
    own.ready = true;
    if own.control(hello(heartbeat, present, own.sequence)) { Ok(()) }
    else { Err(Reason::Overloaded) }
}
#[derive(Debug, PartialEq, Eq)]
enum ForwardOutcome { Delivered, PeerUnavailable }
fn stop_once(stop: &watch::Sender<Option<Reason>>, reason: Reason) -> Reason {
    let mut first = reason;
    stop.send_if_modified(|current| {
        if let Some(earlier) = *current {
            first = earlier;
            return false;
        }
        *current = Some(reason);
        true
    });
    first
}
async fn forward(
    state: &AppState,
    channel: &str,
    role: PeerRole,
    id: u64,
    bytes: Bytes,
) -> Result<ForwardOutcome, Reason> {
    let (peer_id, data, byte_budget, stop) = {
        let channels = state.channels.lock().unwrap();
        let Some(roles) = channels.get(channel) else {
            return Err(Reason::Revoked);
        };
        if roles.get(&role).is_none_or(|l| l.id != id) {
            return Err(Reason::Replaced);
        }
        let Some(peer) = roles.get(&role.other()) else {
            return Ok(ForwardOutcome::PeerUnavailable);
        };
        if peer.version == 2 && bytes.len() > V2_FRAME_BYTES {
            return Err(Reason::FrameTooLarge);
        }
        (
            peer.id,
            peer.data.clone(),
            peer.byte_budget.clone(),
            peer.stop.clone(),
        )
    };
    let mut cancelled = stop.subscribe();
    let deadline = Instant::now() + FORWARD_TIME;
    let admission = async {
        let slot = data.reserve().await.map_err(|_| Reason::Overloaded)?;
        let packet = Queued::acquire(Message::Binary(bytes), &byte_budget, &state.bytes)
            .await
            .ok_or(Reason::Overloaded)?;

        let channels = state.channels.lock().unwrap();
        let roles = channels.get(channel).ok_or(Reason::Revoked)?;
        let own = roles
            .get(&role)
            .filter(|l| l.id == id)
            .ok_or(Reason::Replaced)?;
        let Some(peer) = roles.get(&role.other()).filter(|l| l.id == peer_id) else {
            return Ok(ForwardOutcome::PeerUnavailable);
        };
        if let Some(reason) = (*own.stop.borrow()).or(*peer.stop.borrow()) {
            return Err(reason);
        }
        if Instant::now() >= deadline {
            return Err(Reason::Overloaded);
        }
        if data.is_closed() {
            return Err(Reason::Closed);
        }
        slot.send(packet);
        Ok(ForwardOutcome::Delivered)
    };
    let result = tokio::select! {
        biased;
        reason = cancelled.wait_for(Option::is_some) => {
            Err(reason.ok().and_then(|reason| *reason).unwrap_or(Reason::Closed))
        }
        result = timeout_at(deadline, admission) => result.unwrap_or(Err(Reason::Overloaded)),
    };
    if result == Err(Reason::Overloaded) {
        stop_once(&stop, Reason::Overloaded);
    }
    if let Err(reason) = result {
        if reason != Reason::Revoked {
            let mut channels = state.channels.lock().unwrap();
            if let Some(roles) = channels.get_mut(channel) {
                if let Some(own) = roles.get(&role).filter(|l| l.id == id) {
                    if let Some(own_reason) = *own.stop.borrow() { return Err(own_reason); }
                    if roles.get(&role.other()).is_some_and(|l| l.id != peer_id) {
                        return Ok(ForwardOutcome::PeerUnavailable);
                    }
                    if let Some(peer) = roles.remove(&role.other()) {
                        let reason = stop_once(&peer.stop, reason);
                        roles.retire_control(role.other(), reason);
                        if let Some(own) = roles.get_mut(&role) {
                            own.presence(role.other(), false, reason.presence());
                        }
                    }
                    return Ok(ForwardOutcome::PeerUnavailable);
                }
            }
        }
    }
    result
}
async fn write_socket(
    mut sink: futures_util::stream::SplitSink<WebSocket, Message>,
    mut data: mpsc::Receiver<Queued>,
    mut controls: mpsc::Receiver<Queued>,
    mut cancelled: watch::Receiver<Option<Reason>>,
    mut ready: watch::Receiver<bool>,
    id: u64,
) -> Reason {
    let mut bytes_out = 0u64;
    let reason = loop {
        if let Some(reason) = *cancelled.borrow() {
            break reason;
        }
        let packet = tokio::select! {
            biased;
            _ = cancelled.changed() => { break (*cancelled.borrow()).unwrap_or(Reason::Closed); }
            p = controls.recv() => p,
            _ = ready.changed(), if !*ready.borrow() => continue,
            p = data.recv(), if *ready.borrow() => p,
        };
        let Some(packet) = packet else {
            break Reason::Closed;
        };
        let length = limits::message_size(&packet.message) as u64;
        let outcome = tokio::select! {
            biased;
            _ = cancelled.changed() => { break (*cancelled.borrow()).unwrap_or(Reason::Closed); }
            result = timeout(WRITE_TIME, sink.send(packet.message.clone())) => result,
        };
        match outcome {
            Ok(Ok(())) => bytes_out += length,
            Ok(Err(_)) => break Reason::WriteError,
            Err(_) => break Reason::Overloaded,
        }
    };
    let _ = timeout(
        CLOSE_TIME,
        sink.send(Message::Close(Some(CloseFrame {
            code: reason.code(),
            reason: reason.name().into(),
        }))),
    )
    .await;
    info!(
        event = "writer_stop",
        connection = id,
        reason = reason.name(),
        bytes_out
    );
    reason
}

async fn serve_connection<T: AsyncRead + AsyncWrite + Unpin + Send + 'static>(
    io: T,
    peer: SocketAddr,
    state: AppState,
) {
    let router = app(state).layer(axum::Extension(ConnectInfo(peer)));
    let service = hyper_util::service::TowerToHyperService::new(router);
    let mut builder = hyper::server::conn::http1::Builder::new();
    builder
        .keep_alive(true)
        .max_headers(32)
        .max_buf_size(8192)
        .timer(hyper_util::rt::TokioTimer::new())
        .header_read_timeout(UPGRADE_TIME);
    let _ = timeout(
        UPGRADE_TIME + Duration::from_secs(1),
        builder
            .serve_connection(hyper_util::rt::TokioIo::new(io), service)
            .with_upgrades(),
    )
    .await;
}
#[tokio::main]
async fn main() {
    tracing_subscriber::fmt()
        .with_ansi(false)
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .init();
    if let Err(error) = run().await {
        warn!(event="startup_failed", reason=%error);
        std::process::exit(1);
    }
}
async fn run() -> Result<(), Box<dyn std::error::Error>> {
    let address: SocketAddr = env::var("ANDROID_RELAY_BIND")
        .unwrap_or_else(|_| "127.0.0.1:8787".into())
        .parse()
        .map_err(|_| "invalid bind address")?;
    if !address.ip().is_loopback() {
        return Err("origin must bind loopback; use the trusted TLS proxy".into());
    }
    let path =
        PathBuf::from(env::var("ANDROID_RELAY_ENROLLMENT_FILE").map_err(
            |_| "enrollment migration required: configure ANDROID_RELAY_ENROLLMENT_FILE",
        )?);
    let _lock =
        enrollment::lock_database(&path).map_err(|_| "cannot lock private enrollment database")?;
    let store = Store::open(path)
        .map_err(|_| "enrollment migration required: database absent, invalid or not private")?;
    let credential = PathBuf::from(
        env::var("ANDROID_RELAY_ADMISSION_FILE")
            .map_err(|_| "admission credential file required")?,
    );
    let admission = admission_key(&credential)
        .map_err(|_| "admission credential file invalid or not private")?;
    let trusted = env::var("ANDROID_RELAY_TRUSTED_PROXY")
        .ok()
        .map(|v| v.parse::<IpAddr>())
        .transpose()
        .map_err(|_| "invalid trusted proxy")?;
    let state = AppState::new(store, admission, trusted);
    let listener = tokio::net::TcpListener::bind(address)
        .await
        .map_err(|_| "relay bind failed")?;
    let raw_slots = Arc::new(Semaphore::new(128));
    let mut connections = tokio::task::JoinSet::new();
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    let mut interrupt = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::interrupt())?;
    info!(event = "listening", version = 2);
    let reason = loop {
        tokio::select! {
            _ = term.recv() => break "sigterm",
            _ = interrupt.recv() => break "sigint",
            _ = connections.join_next(), if !connections.is_empty() => {},
            accepted = async {
                let slot = raw_slots.clone().acquire_owned().await.unwrap();
                listener.accept().await.map(|value| (value, slot))
            } => {
                let ((socket, peer), slot) = match accepted {
                    Ok(connection) => connection,
                    Err(error) => {
                        warn!(event = "accept_failed", reason = %error);
                        if matches!(error.raw_os_error(), Some(libc::EMFILE | libc::ENFILE)) {
                            tokio::time::sleep(Duration::from_millis(100)).await;
                        }
                        continue;
                    }
                };
                if socket.set_nodelay(true).is_err() {
                    warn!(event = "tcp_nodelay_failed");
                }
                let state = state.clone();
                connections.spawn(async move { let _slot = slot; serve_connection(socket, peer, state).await; });
            }
        }
    };
    drop(listener);
    state.shutdown(reason);
    let drained = timeout(SHUTDOWN_TIME, async {
        let _all = state.sockets.clone().acquire_many_owned(128).await;
        while connections.join_next().await.is_some() {}
    })
    .await
    .is_ok();
    connections.abort_all();
    info!(event = "shutdown_complete", drained);
    Ok(())
}
