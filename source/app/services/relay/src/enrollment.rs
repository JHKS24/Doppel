use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
};

pub const MAX_ENROLLMENTS: usize = 256;
const MAX_DATABASE_BYTES: u64 = 128 * 1024;

unsafe extern "C" {
    fn timingsafe_bcmp(a: *const u8, b: *const u8, length: usize) -> i32;
}
pub fn digest_equal(a: &[u8; 32], b: &[u8; 32]) -> bool {
    unsafe { timingsafe_bcmp(a.as_ptr(), b.as_ptr(), 32) == 0 }
}
pub fn digest(bytes: &[u8]) -> [u8; 32] {
    Sha256::digest(bytes).into()
}
pub fn parse_digest(s: &str) -> Option<[u8; 32]> {
    if s.len() != 64
        || !s
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return None;
    }
    let mut result = [0; 32];
    for (i, value) in result.iter_mut().enumerate() {
        *value = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(result)
}
pub fn valid_channel_id(value: &str) -> bool {
    (16..=128).contains(&value.len())
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct Enrollment {
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(rename = "channelID")]
    pub channel_id: String,
    #[serde(rename = "bearerSHA256")]
    pub bearer_sha256: String,
    pub generation: u64,
    pub operation: Operation,
}
#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Operation {
    Create,
    Rotate,
    Revoke,
}
impl Enrollment {
    pub fn valid(&self) -> bool {
        self.kind == "enrollment"
            && valid_channel_id(&self.channel_id)
            && parse_digest(&self.bearer_sha256).is_some()
            && (1..=9_007_199_254_740_991).contains(&self.generation)
    }
    pub fn result(&self) -> serde_json::Value {
        serde_json::json!({"type":"enrollmentResult", "channelID":self.channel_id, "generation":self.generation, "state": if self.operation == Operation::Revoke {"revoked"} else {"enrolled"}})
    }
}

#[derive(Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Database {
    pub version: u32,
    pub enrollments: BTreeMap<String, Enrollment>,
}
#[derive(Clone)]
pub struct Store {
    pub path: PathBuf,
    pub database: Database,
    pub fenced: BTreeSet<String>,
}
#[derive(Debug)]
pub struct PersistenceFailure {
    pub error: io::Error,
    pub replaced: bool,
}
impl Store {
    pub fn open(path: PathBuf) -> io::Result<Self> {
        let bytes = read_private(&path, MAX_DATABASE_BYTES)?;
        let database: Database = serde_json::from_slice(&bytes)
            .map_err(|_| io::Error::other("invalid enrollment database"))?;
        if database.version != 1
            || database.enrollments.len() > MAX_ENROLLMENTS
            || database
                .enrollments
                .iter()
                .any(|(key, record)| key != &record.channel_id || !record.valid())
        {
            return Err(io::Error::other("invalid enrollment database"));
        }
        Ok(Self { path, database, fenced: BTreeSet::new() })
    }
    pub fn authorized(&self, channel: &str, bearer: &[u8; 32]) -> bool {
        !self.fenced.contains(channel) && self.database
            .enrollments
            .get(channel)
            .is_some_and(|record| {
                record.operation != Operation::Revoke
                    && digest_equal(&parse_digest(&record.bearer_sha256).unwrap(), bearer)
            })
    }
    pub fn update(&self, request: &Enrollment) -> Result<Self, u16> {
        if !request.valid() {
            return Err(400);
        }
        if let Some(old) = self.database.enrollments.get(&request.channel_id) {
            if old == request {
                return Ok(self.clone());
            }
            if request.operation == Operation::Create
                || old.operation == Operation::Revoke
                || request.generation != old.generation + 1
            {
                return Err(409);
            }
        } else {
            if request.operation == Operation::Revoke {
                return Ok(self.clone());
            }
            if request.operation != Operation::Create {
                return Err(404);
            }
            if request.generation != 1 {
                return Err(409);
            }
            let occupied = self.database.enrollments.values().filter(|record| {
                record.operation != Operation::Revoke || self.fenced.contains(&record.channel_id)
            }).count();
            if occupied >= MAX_ENROLLMENTS {
                return Err(429);
            }
        }
        let mut next = self.clone();
        if !next.database.enrollments.contains_key(&request.channel_id)
            && next.database.enrollments.len() >= MAX_ENROLLMENTS
        {
            next.database.enrollments.retain(|id, record| {
                record.operation != Operation::Revoke || self.fenced.contains(id)
            });
        }
        next.database
            .enrollments
            .insert(request.channel_id.clone(), request.clone());
        Ok(next)
    }
    pub fn persist(&self) -> io::Result<()> {
        self.persist_transaction().map_err(|failure| failure.error)
    }
    pub fn persist_transaction(&self) -> Result<(), PersistenceFailure> {
        self.persist_with_directory_sync(|parent| File::open(parent)?.sync_all())
    }
    fn persist_with_directory_sync(&self, sync: impl FnOnce(&Path) -> io::Result<()>) -> Result<(), PersistenceFailure> {
        let mut replaced = false;
        let result = (|| -> io::Result<()> {
            let bytes = serde_json::to_vec(&self.database)?;
            let temp = self.path.with_extension("pending");
            let mut file = OpenOptions::new()
                .write(true)
                .create(true)
                .truncate(true)
                .mode(0o600)
                .custom_flags(libc::O_NOFOLLOW)
                .open(&temp)?;
            check_private(&file)?;
            file.write_all(&bytes)?;
            file.sync_all()?;
            fs::rename(temp, &self.path)?;
            replaced = true;
            sync(self.path.parent().ok_or_else(|| io::Error::other("missing parent"))?)
        })();
        result.map_err(|error| PersistenceFailure { error, replaced })
    }
}

#[cfg(test)]
mod persistence_tests {
    use super::*;
    #[test]
    fn fresh_private_host_stays_closed_until_authenticated_enrollment_is_persisted() {
        let directory = std::env::temp_dir().join(format!("doppel-empty-host-{}-{}", std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        fs::create_dir(&directory).unwrap();
        let path = directory.join("channels.json");
        let empty = Store { path: path.clone(), database: Database { version: 1, enrollments: BTreeMap::new() },
            fenced: BTreeSet::new() };
        empty.persist().unwrap();
        let reopened = Store::open(path.clone()).unwrap();
        assert!(!reopened.authorized("fixture-channel-first", &[7; 32]));
        let record = Enrollment { kind: "enrollment".into(), channel_id: "fixture-channel-first".into(),
            bearer_sha256: "07".repeat(32), generation: 1, operation: Operation::Create };
        reopened.update(&record).unwrap().persist().unwrap();
        let enrolled = Store::open(path.clone()).unwrap();
        assert!(enrolled.authorized(&record.channel_id, &[7; 32]));
        assert!(!enrolled.authorized(&record.channel_id, &[8; 32]));
        fs::remove_file(path).unwrap();
        fs::remove_dir(directory).unwrap();
    }
    #[test]
    fn revoked_records_make_room_without_reviving_bearers_or_evicting_active_pairings() {
        let record = |id: usize, operation| Enrollment { kind: "enrollment".into(), channel_id: format!("fixture-channel-{id:04}"),
            bearer_sha256: "00".repeat(32), generation: 1, operation };
        let mut store = Store { path: PathBuf::from("unused"), database: Database { version: 1,
            enrollments: (0..MAX_ENROLLMENTS).map(|id| { let value = record(id, if id == 0 { Operation::Create } else { Operation::Revoke });
                (value.channel_id.clone(), value) }).collect() }, fenced: BTreeSet::new() };
        assert!(store.authorized(&record(0, Operation::Create).channel_id, &[0; 32]));
        let mut uncertain = store.clone();
        uncertain.fenced.insert(record(1, Operation::Revoke).channel_id.clone());
        let recovered = uncertain.update(&record(MAX_ENROLLMENTS, Operation::Create)).unwrap();
        assert_eq!(recovered.database.enrollments.len(), 3);
        assert!(recovered.database.enrollments.contains_key(&record(1, Operation::Revoke).channel_id));
        assert!(!recovered.authorized(&record(1, Operation::Revoke).channel_id, &[0; 32]));
        store = store.update(&record(MAX_ENROLLMENTS, Operation::Create)).unwrap();
        assert_eq!(store.database.enrollments.len(), 2);
        assert!(!store.authorized(&record(1, Operation::Revoke).channel_id, &[0; 32]));
        assert!(store.authorized(&record(0, Operation::Create).channel_id, &[0; 32]));
        for id in 1..MAX_ENROLLMENTS-1 { store = store.update(&record(id, Operation::Create)).unwrap(); }
        assert!(matches!(store.update(&record(MAX_ENROLLMENTS+1, Operation::Create)), Err(429)));
    }
    #[test]
    fn directory_sync_failure_is_distinguished_from_precommit_failure() {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("target/audit-enrollment-stage.json");
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let store = Store { path: path.clone(), database: Database { version: 1, enrollments: BTreeMap::new() }, fenced: BTreeSet::new() };
        let failure = store.persist_with_directory_sync(|_| Err(io::Error::other("injected sync failure"))).unwrap_err();
        assert!(failure.replaced);
        assert!(path.is_file());
        fs::remove_file(&path).unwrap();
        fs::create_dir(path.with_extension("pending")).unwrap();
        let failure = store.persist_transaction().unwrap_err();
        assert!(!failure.replaced);
        assert!(!path.exists());
        fs::remove_dir(path.with_extension("pending")).unwrap();
    }
}
fn check_private(file: &File) -> io::Result<()> {
    let m = file.metadata()?;
    if !m.is_file() || m.uid() != unsafe { libc::getuid() } || m.mode() & 0o077 != 0 {
        return Err(io::Error::other("expected owned private file"));
    }
    Ok(())
}
pub fn read_private(path: &Path, limit: u64) -> io::Result<Vec<u8>> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)?;
    check_private(&file)?;
    if file.metadata()?.len() > limit {
        return Err(io::Error::other("file exceeds limit"));
    }
    let mut bytes = Vec::new();
    file.take(limit + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > limit {
        return Err(io::Error::other("file exceeds limit"));
    }
    Ok(bytes)
}
pub fn admission_key(path: &Path) -> io::Result<[u8; 32]> {
    let raw = read_private(path, 64)?;
    let token = std::str::from_utf8(&raw)
        .map_err(|_| io::Error::other("invalid admission file"))?
        .trim_end_matches('\n');
    let decoded = URL_SAFE_NO_PAD
        .decode(token)
        .map_err(|_| io::Error::other("invalid admission file"))?;
    if decoded.len() != 32 || URL_SAFE_NO_PAD.encode(&decoded) != token {
        return Err(io::Error::other("invalid admission file"));
    }
    Ok(decoded.try_into().unwrap())
}

pub fn lock_database(path: &Path) -> io::Result<File> {
    let parent = path
        .parent()
        .ok_or_else(|| io::Error::other("missing database directory"))?;
    let m = fs::symlink_metadata(parent)?;
    if !m.is_dir() || m.uid() != unsafe { libc::getuid() } || m.mode() & 0o077 != 0 {
        return Err(io::Error::other(
            "database directory must be owned and mode 0700",
        ));
    }
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(path.with_extension("lock"))?;
    check_private(&file)?;
    if unsafe {
        libc::flock(
            std::os::fd::AsRawFd::as_raw_fd(&file),
            libc::LOCK_EX | libc::LOCK_NB,
        )
    } != 0
    {
        return Err(io::Error::other("enrollment database already in use"));
    }
    Ok(file)
}
