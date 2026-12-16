//! Persisted settings + activity log (portable). Secrets are never stored here (platform credential stores own them).
use crate::redact;
use serde_json::{json, Value};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Default)]
struct St { path: String, vals: serde_json::Map<String, Value>, log: Vec<Value>, log_path: String }
fn st() -> &'static Mutex<St> { static X: OnceLock<Mutex<St>> = OnceLock::new(); X.get_or_init(Default::default) }
const SECRET_HINTS: &[&str] = &["key", "token", "secret", "password"];

pub fn load(path: &str, log_path: &str) {
    let mut x = st().lock().unwrap(); x.path = path.into(); x.log_path = log_path.into();
    if let Ok(t) = std::fs::read_to_string(path) { if let Ok(Value::Object(m)) = serde_json::from_str(&t) { x.vals = m } }
    if let Ok(t) = std::fs::read_to_string(log_path) { x.log = t.lines().filter_map(|l| serde_json::from_str(l).ok()).collect(); let n = x.log.len(); if n > 1000 { x.log.drain(..n - 1000); } }
}
pub fn set(k: &str, v: Value) -> Result<(), String> {
    if SECRET_HINTS.iter().any(|h| k.to_lowercase().contains(h)) { return Err("secrets belong in the platform credential store, not settings".into()) }
    if k == "mode" && !matches!(v.as_str(), Some("cloud" | "hybrid" | "offline")) { return Err("mode must be cloud, hybrid or offline".into()) }
    let mut x = st().lock().unwrap(); x.vals.insert(k.into(), v);
    if !x.path.is_empty() { let _ = std::fs::write(&x.path, serde_json::to_string(&x.vals).unwrap_or_default()); } Ok(())
}
pub fn all() -> Value { Value::Object(st().lock().unwrap().vals.clone()) }
pub fn log(kind: &str, text: &str) {
    let mut x = st().lock().unwrap();
    let ts = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let e = json!({"ts": ts, "kind": kind, "text": redact::scrub(text).chars().take(300).collect::<String>()});
    if !x.log_path.is_empty() { use std::io::Write; if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(&x.log_path) { let _ = writeln!(f, "{e}"); } }
    x.log.push(e); let n = x.log.len(); if n > 1000 { x.log.drain(..n - 1000); }
}
pub fn log_list(limit: usize) -> Value { let x = st().lock().unwrap(); let n = x.log.len(); json!(x.log[n.saturating_sub(limit.min(500))..]) }
