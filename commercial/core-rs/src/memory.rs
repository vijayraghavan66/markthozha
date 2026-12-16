//! Persistent memory store: scrubbed, retention-bounded, user-inspectable and deletable.
//! Retrieved entries are always returned fenced as untrusted data.
use crate::{policy, redact};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Serialize, Deserialize, Clone)]
pub struct Entry { pub id: u64, pub kind: String, pub text: String, pub created: u64 }
#[derive(Default)]
struct M { entries: Vec<Entry>, path: String, next: u64 }
fn m() -> &'static Mutex<M> { static S: OnceLock<Mutex<M>> = OnceLock::new(); S.get_or_init(|| Mutex::new(M::default())) }
fn now() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0) }
fn save(x: &M) { if !x.path.is_empty() { if let Ok(t) = serde_json::to_string(&x.entries) { let _ = std::fs::write(&x.path, t); } } }

pub fn load(path: &str, retention_days: u64) {
    let mut x = m().lock().unwrap(); x.path = path.into();
    if let Ok(t) = std::fs::read_to_string(path) { x.entries = serde_json::from_str(&t).unwrap_or_default(); }
    let cutoff = now().saturating_sub(retention_days * 86400);
    x.entries.retain(|e| e.created >= cutoff);
    x.next = x.entries.iter().map(|e| e.id).max().unwrap_or(0) + 1; save(&x);
}
pub fn remember(kind: &str, text: &str) -> u64 {
    let clean = redact::scrub(text);
    let mut x = m().lock().unwrap(); let id = x.next; x.next += 1;
    x.entries.push(Entry { id, kind: kind.chars().take(24).collect(), text: clean.chars().take(1000).collect(), created: now() });
    save(&x); id
}
pub fn forget(id: Option<u64>) -> usize { let mut x = m().lock().unwrap(); let n = x.entries.len(); match id { Some(i) => x.entries.retain(|e| e.id != i), None => x.entries.clear() } save(&x); n - x.entries.len() }
pub fn list() -> Value { json!(m().lock().unwrap().entries) }
pub fn recall(query: &str, limit: usize) -> Value {
    let q: Vec<String> = query.to_lowercase().split_whitespace().map(String::from).collect();
    let x = m().lock().unwrap();
    let mut scored: Vec<(usize, &Entry)> = x.entries.iter().map(|e| (q.iter().filter(|w| e.text.to_lowercase().contains(w.as_str())).count(), e)).filter(|(s, _)| *s > 0).collect();
    scored.sort_by(|a, b| b.0.cmp(&a.0).then(b.1.created.cmp(&a.1.created)));
    json!(scored.into_iter().take(limit.min(20)).map(|(_, e)| json!({"id": e.id, "kind": e.kind, "text": policy::fence(&e.text, "memory")})).collect::<Vec<_>>())
}
