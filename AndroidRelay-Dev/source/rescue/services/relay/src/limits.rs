use axum::{
    extract::ws::Message,
    http::{HeaderMap, StatusCode},
};
use std::{
    collections::HashMap,
    net::IpAddr,
    sync::{Arc, Mutex},
};
use tokio::{
    sync::{OwnedSemaphorePermit, Semaphore},
    time::Instant,
};

pub const QUEUE_BYTES: usize = 4 * 1024 * 1024;
pub const GLOBAL_QUEUE_BYTES: usize = 64 * 1024 * 1024;
pub const CONTROL_BYTES: usize = 4096;

#[derive(Default)]
struct Usage {
    sockets: usize,
    pending: usize,
    channels: HashMap<String, usize>,
}
#[derive(Default)]
pub struct Limits {
    usage: Usage,
    owners: HashMap<String, Usage>,
    remote_admission: AdmissionRate,
    direct_admission: AdmissionRate,
}
#[derive(Default)]
struct AdmissionRate {
    requests: HashMap<IpAddr, (Instant, usize)>,
    global_requests: Option<(Instant, usize)>,
}
impl Limits {
    pub fn admission(&mut self, source: IpAddr) -> Result<(), StatusCode> {
        self.remote_admission.admit(source)
    }
    pub fn direct_admission(&mut self, source: IpAddr) -> Result<(), StatusCode> {
        self.direct_admission.admit(source)
    }
}
impl AdmissionRate {
    fn admit(&mut self, source: IpAddr) -> Result<(), StatusCode> {
        let now = Instant::now();
        self.requests
            .retain(|_, (start, _)| now.duration_since(*start).as_secs() < 60);
        if self
            .requests
            .get(&source)
            .is_some_and(|(_, count)| *count >= 16)
        {
            return Err(StatusCode::TOO_MANY_REQUESTS);
        }
        let global = self.global_requests.get_or_insert((now, 0));
        if now.duration_since(global.0).as_secs() >= 60 {
            *global = (now, 0);
        }
        if global.1 >= 64 {
            return Err(StatusCode::SERVICE_UNAVAILABLE);
        }
        global.1 += 1;
        let local = self.requests.entry(source).or_insert((now, 0));
        local.1 += 1;
        Ok(())
    }
}

pub struct Reservation {
    limits: Arc<Mutex<Limits>>,
    channel: String,
    pending: bool,
}
impl Reservation {
    pub fn acquire(limits: Arc<Mutex<Limits>>, channel: &str) -> Result<Self, StatusCode> {
        {
            let mut l = limits.lock().unwrap();
            let g = &l.usage;
            if g.sockets >= 128
                || g.pending >= 16
                || (!g.channels.contains_key(channel) && g.channels.len() >= 64)
            {
                return Err(StatusCode::SERVICE_UNAVAILABLE);
            }
            if let Some(s) = l.owners.get(channel)
                && (s.sockets >= 16 || s.pending >= 4)
            {
                return Err(StatusCode::TOO_MANY_REQUESTS);
            }
            add(&mut l.usage, channel);
            add(l.owners.entry(channel.to_owned()).or_default(), channel);
        }
        Ok(Self {
            limits,
            channel: channel.to_owned(),
            pending: true,
        })
    }
    pub fn upgraded(&mut self) {
        let mut l = self.limits.lock().unwrap();
        if self.pending {
            l.usage.pending -= 1;
            l.owners.get_mut(&self.channel).unwrap().pending -= 1;
            self.pending = false;
        }
    }
}
fn add(usage: &mut Usage, channel: &str) {
    usage.sockets += 1;
    usage.pending += 1;
    *usage.channels.entry(channel.to_owned()).or_default() += 1;
}
fn remove(usage: &mut Usage, channel: &str, pending: bool) {
    usage.sockets -= 1;
    if pending {
        usage.pending -= 1;
    }
    let count = usage.channels.get_mut(channel).unwrap();
    *count -= 1;
    if *count == 0 {
        usage.channels.remove(channel);
    }
}
impl Drop for Reservation {
    fn drop(&mut self) {
        let mut l = self.limits.lock().unwrap();
        remove(&mut l.usage, &self.channel, self.pending);
        let s = l.owners.get_mut(&self.channel).unwrap();
        remove(s, &self.channel, self.pending);
        if s.sockets == 0 {
            l.owners.remove(&self.channel);
        }
    }
}

pub fn source(
    peer: IpAddr,
    trusted_proxy: Option<IpAddr>,
    headers: &HeaderMap,
) -> Result<IpAddr, StatusCode> {
    if Some(peer) != trusted_proxy {
        return Ok(peer);
    }
    let values: Vec<_> = headers.get_all("cf-connecting-ip").iter().collect();
    match values.as_slice() {
        [] => Ok(peer),
        [value] => value
            .to_str()
            .ok()
            .and_then(|s| s.parse().ok())
            .ok_or(StatusCode::BAD_REQUEST),
        _ => Err(StatusCode::BAD_REQUEST),
    }
}

pub struct Queued {
    pub message: Message,
    _local: OwnedSemaphorePermit,
    _global: Option<OwnedSemaphorePermit>,
}
impl Queued {
    pub fn new(
        message: Message,
        local: &Arc<Semaphore>,
        global: Option<&Arc<Semaphore>>,
    ) -> Option<Self> {
        let bytes = message_size(&message).max(1) as u32;
        let local = local.clone().try_acquire_many_owned(bytes).ok()?;
        let global = match global {
            Some(g) => Some(g.clone().try_acquire_many_owned(bytes).ok()?),
            None => None,
        };
        Some(Self {
            message,
            _local: local,
            _global: global,
        })
    }

    pub async fn acquire(
        message: Message,
        local: &Arc<Semaphore>,
        global: &Arc<Semaphore>,
    ) -> Option<Self> {
        let bytes = message_size(&message).max(1) as u32;
        let local = local.clone().acquire_many_owned(bytes).await.ok()?;
        let global = global.clone().acquire_many_owned(bytes).await.ok()?;
        Some(Self {
            message,
            _local: local,
            _global: Some(global),
        })
    }
}

pub fn message_size(message: &Message) -> usize {
    match message {
        Message::Binary(b) | Message::Ping(b) | Message::Pong(b) => b.len(),
        Message::Text(s) => s.len(),
        Message::Close(c) => c.as_ref().map_or(0, |c| c.reason.len() + 2),
    }
}
