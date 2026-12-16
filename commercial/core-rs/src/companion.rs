//! Android companion: expiring QR invites, device pairing, AEAD-encrypted RPC over a local
//! TCP/HTTP listener, replay protection, approvals, task status/cancel, revocation.
//! Portable (std only + RustCrypto). Keys are per-device 256-bit; invite secret travels only in the QR.
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use chacha20poly1305::{aead::{Aead, KeyInit}, ChaCha20Poly1305, Key, Nonce};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

const INVITE_TTL_MS: u64 = 5 * 60_000;
const CLOCK_SKEW_MS: u64 = 60_000;

#[derive(Serialize, Deserialize, Clone)]
struct Device { id: String, name: String, key: String, last_ctr: u64, paired_ms: u64 }
struct Invite { id: String, secret: [u8; 32], expires: u64, used: bool }
#[derive(Clone, Serialize)]
pub struct Approval { pub id: String, pub summary: String, pub expires: u64, pub decision: Option<bool>, pub by: Option<String> }
#[derive(Default)]
struct State {
    dir: String, port: u16, devices: Vec<Device>, invites: Vec<Invite>, approvals: Vec<Approval>,
    tasks: Value, cancels: Vec<String>, started: bool,
}
fn st() -> &'static Mutex<State> { static S: OnceLock<Mutex<State>> = OnceLock::new(); S.get_or_init(|| Mutex::new(State { tasks: json!([]), ..Default::default() })) }
fn now() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0) }
fn rnd(n: usize) -> Vec<u8> { let mut b = vec![0u8; n]; getrandom::getrandom(&mut b).expect("os rng"); b }
fn hex(b: &[u8]) -> String { b.iter().map(|x| format!("{x:02x}")).collect() }

fn seal(key: &[u8], plain: &[u8]) -> Result<String, String> {
    let n = rnd(12);
    let c = ChaCha20Poly1305::new(Key::from_slice(key)).encrypt(Nonce::from_slice(&n), plain).map_err(|_| "seal")?;
    Ok(B64.encode([n, c].concat()))
}
fn open(key: &[u8], blob: &str) -> Result<Vec<u8>, String> {
    let raw = B64.decode(blob).map_err(|_| "b64")?;
    if raw.len() < 13 { return Err("short".into()) }
    ChaCha20Poly1305::new(Key::from_slice(key)).decrypt(Nonce::from_slice(&raw[..12]), &raw[12..]).map_err(|_| "auth".into())
}
fn persist(s: &State) {
    if s.dir.is_empty() { return }
    let _ = std::fs::create_dir_all(&s.dir);
    let p = std::path::Path::new(&s.dir).join("companion_devices.json");
    if let Ok(t) = serde_json::to_string(&s.devices) {
        let _ = std::fs::write(&p, t);
        #[cfg(unix)] { use std::os::unix::fs::PermissionsExt; let _ = std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o600)); }
    }
}

pub fn start(dir: &str, port: u16) -> Result<Value, String> {
    let mut s = st().lock().unwrap();
    if s.started { return Ok(json!({ "port": s.port })) }
    let l = TcpListener::bind(("0.0.0.0", port)).map_err(|e| e.to_string())?;
    s.port = l.local_addr().map_err(|e| e.to_string())?.port();
    s.dir = dir.into();
    if let Ok(t) = std::fs::read_to_string(std::path::Path::new(dir).join("companion_devices.json")) {
        s.devices = serde_json::from_str(&t).unwrap_or_default();
    }
    s.started = true;
    let port = s.port;
    std::thread::spawn(move || for c in l.incoming().flatten() { std::thread::spawn(|| { let _ = serve(c); }); });
    Ok(json!({ "port": port }))
}

pub fn invite(host: &str) -> Result<Value, String> {
    let mut s = st().lock().unwrap();
    if !s.started { return Err("companion not started".into()) }
    let t = now();
    s.invites.retain(|i| !i.used && i.expires > t);
    let id = hex(&rnd(8));
    let mut secret = [0u8; 32]; secret.copy_from_slice(&rnd(32));
    let payload = json!({ "t": "thozha-pair", "v": 1, "h": host, "p": s.port, "i": id, "s": B64.encode(secret), "e": t + INVITE_TTL_MS });
    s.invites.push(Invite { id, secret, expires: t + INVITE_TTL_MS, used: false });
    Ok(json!({ "qr": payload.to_string(), "expiresMs": t + INVITE_TTL_MS }))
}

pub fn request_approval(summary: &str, ttl_ms: u64) -> String {
    let mut s = st().lock().unwrap();
    let id = hex(&rnd(8));
    s.approvals.push(Approval { id: id.clone(), summary: summary.chars().take(300).collect(), expires: now() + ttl_ms.min(600_000), decision: None, by: None });
    id
}
/// `pending` while undecided; `expired` fails closed (never approves).
pub fn approval_state(id: &str) -> &'static str {
    let s = st().lock().unwrap();
    match s.approvals.iter().find(|a| a.id == id) {
        None => "unknown",
        Some(a) => match a.decision { Some(true) => "approved", Some(false) => "rejected", None if a.expires <= now() => "expired", None => "pending" },
    }
}
pub fn devices() -> Value { let s = st().lock().unwrap(); json!(s.devices.iter().map(|d| json!({"id": d.id, "name": d.name, "pairedMs": d.paired_ms})).collect::<Vec<_>>()) }
pub fn revoke(id: &str) -> bool { let mut s = st().lock().unwrap(); let n = s.devices.len(); s.devices.retain(|d| d.id != id); persist(&s); n != s.devices.len() }
pub fn publish_tasks(t: Value) { st().lock().unwrap().tasks = t }
pub fn drain_cancels() -> Vec<String> { std::mem::take(&mut st().lock().unwrap().cancels) }
pub fn has_devices() -> bool { !st().lock().unwrap().devices.is_empty() }

fn serve(mut c: TcpStream) -> Result<(), String> {
    c.set_read_timeout(Some(std::time::Duration::from_secs(5))).ok();
    let mut buf = Vec::new(); let mut tmp = [0u8; 4096];
    let (head_end, len) = loop {
        let n = c.read(&mut tmp).map_err(|e| e.to_string())?;
        if n == 0 { return Err("eof".into()) }
        buf.extend_from_slice(&tmp[..n]);
        if buf.len() > 65536 { return Err("too large".into()) }
        if let Some(p) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
            let head = String::from_utf8_lossy(&buf[..p]).to_lowercase();
            let len = head.lines().find_map(|l| l.strip_prefix("content-length:").and_then(|v| v.trim().parse::<usize>().ok())).unwrap_or(0);
            break (p + 4, len);
        }
    };
    while buf.len() < head_end + len { let n = c.read(&mut tmp).map_err(|e| e.to_string())?; if n == 0 { break } buf.extend_from_slice(&tmp[..n]) }
    let head = String::from_utf8_lossy(&buf[..head_end]).to_string();
    let path = head.split_whitespace().nth(1).unwrap_or("").to_string();
    let body: Value = serde_json::from_slice(&buf[head_end..buf.len().min(head_end + len)]).unwrap_or(Value::Null);
    let (code, out) = match path.as_str() {
        "/pair" => pair(&body), "/rpc" => rpc(&body), _ => (404, json!({"error":"not found"})),
    };
    let text = out.to_string();
    let _ = write!(c, "HTTP/1.1 {code} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{text}", text.len());
    Ok(())
}

fn pair(b: &Value) -> (u16, Value) {
    let (Some(iid), Some(blob)) = (b["i"].as_str(), b["c"].as_str()) else { return (400, json!({"error":"bad request"})) };
    let mut s = st().lock().unwrap();
    let t = now();
    let Some(inv) = s.invites.iter_mut().find(|i| i.id == iid) else { return (403, json!({"error":"invalid invite"})) };
    if inv.used || inv.expires <= t { return (403, json!({"error":"invite expired"})) }
    let k = Sha256::digest(inv.secret);
    let Ok(plain) = open(&k, blob) else { return (403, json!({"error":"auth"})) };
    inv.used = true;
    let Ok(v) = serde_json::from_slice::<Value>(&plain) else { return (400, json!({"error":"bad payload"})) };
    let (Some(name), Some(key)) = (v["name"].as_str(), v["key"].as_str()) else { return (400, json!({"error":"bad payload"})) };
    if B64.decode(key).map(|k| k.len()).unwrap_or(0) != 32 { return (400, json!({"error":"bad key"})) }
    let id = hex(&rnd(8));
    s.devices.push(Device { id: id.clone(), name: name.chars().take(40).collect(), key: key.into(), last_ctr: 0, paired_ms: t });
    persist(&s);
    let reply = seal(&k, json!({"deviceId": id}).to_string().as_bytes()).unwrap_or_default();
    (200, json!({ "c": reply }))
}

fn rpc(b: &Value) -> (u16, Value) {
    let (Some(did), Some(blob)) = (b["d"].as_str(), b["c"].as_str()) else { return (400, json!({"error":"bad request"})) };
    let mut s = st().lock().unwrap();
    let Some(idx) = s.devices.iter().position(|d| d.id == did) else { return (403, json!({"error":"unknown device"})) };
    let key = B64.decode(&s.devices[idx].key).unwrap_or_default();
    let Ok(plain) = open(&key, blob) else { return (403, json!({"error":"auth"})) };
    let Ok(v) = serde_json::from_slice::<Value>(&plain) else { return (400, json!({"error":"bad payload"})) };
    let (ts, ctr) = (v["ts"].as_u64().unwrap_or(0), v["ctr"].as_u64().unwrap_or(0));
    let t = now();
    if ts.abs_diff(t) > CLOCK_SKEW_MS { return (403, json!({"error":"stale"})) }
    if ctr <= s.devices[idx].last_ctr { return (403, json!({"error":"replay"})) }
    s.devices[idx].last_ctr = ctr;
    persist(&s);
    let name = s.devices[idx].name.clone();
    let reply = match v["op"].as_str().unwrap_or("") {
        "poll" => {
            let pend: Vec<Value> = s.approvals.iter().filter(|a| a.decision.is_none() && a.expires > t).map(|a| json!({"id": a.id, "summary": a.summary, "expires": a.expires})).collect();
            json!({ "approvals": pend, "tasks": s.tasks })
        }
        "decide" => {
            let (id, ok) = (v["id"].as_str().unwrap_or(""), v["approve"].as_bool().unwrap_or(false));
            match s.approvals.iter_mut().find(|a| a.id == id && a.decision.is_none() && a.expires > t) {
                Some(a) => { a.decision = Some(ok); a.by = Some(name); json!({"ok": true}) }
                None => json!({"ok": false, "error": "not pending"}),
            }
        }
        "cancel" => { if let Some(id) = v["taskId"].as_str() { s.cancels.push(id.chars().take(64).collect()) } json!({"ok": true}) }
        _ => json!({"ok": false, "error": "unknown op"}),
    };
    let sealed = seal(&key, reply.to_string().as_bytes()).unwrap_or_default();
    (200, json!({ "c": sealed }))
}
