//! Task lifecycle: parent/child, cancellation propagation, checkpoints, persistence and a
//! live event stream. Portable single source of truth for both desktop apps.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Eq, Debug)]
#[serde(rename_all = "camelCase")]
pub enum Status { Queued, Running, Paused, Done, Failed, Cancelled }
#[derive(Serialize, Deserialize, Clone)]
pub struct Task { pub id: String, pub parent: Option<String>, pub title: String, pub status: Status, pub progress: f32, pub detail: String, pub checkpoint: Option<String>, pub updated: u64 }
#[derive(Default)]
struct Store { tasks: Vec<Task>, events: Vec<Value>, seq: u64, path: String }
fn s() -> &'static Mutex<Store> { static S: OnceLock<Mutex<Store>> = OnceLock::new(); S.get_or_init(|| Mutex::new(Store::default())) }
fn now() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0) }
fn save(st: &Store) { if !st.path.is_empty() { if let Ok(t) = serde_json::to_string(&st.tasks) { let _ = std::fs::write(&st.path, t); } } }
fn emit(st: &mut Store, kind: &str, id: &str) {
    st.seq += 1; let seq = st.seq;
    st.events.push(json!({"seq": seq, "kind": kind, "task": id, "ts": now()}));
    if st.events.len() > 500 { st.events.drain(..100); }
}

/// Load persisted tasks; anything that was running is recovered as `paused` (resume from checkpoint).
pub fn load(path: &str) {
    let mut st = s().lock().unwrap(); st.path = path.into();
    if let Ok(t) = std::fs::read_to_string(path) { st.tasks = serde_json::from_str(&t).unwrap_or_default(); }
    for t in st.tasks.iter_mut() { if t.status == Status::Running || t.status == Status::Queued { t.status = Status::Paused; t.detail = "Recovered after restart — resume from checkpoint".into(); } }
    save(&st);
}
pub fn create(id: &str, parent: Option<&str>, title: &str) -> Result<(), String> {
    let mut st = s().lock().unwrap();
    if st.tasks.iter().any(|t| t.id == id) { return Err("duplicate id".into()) }
    if let Some(p) = parent { if !st.tasks.iter().any(|t| t.id == p) { return Err("unknown parent".into()) } }
    st.tasks.push(Task { id: id.into(), parent: parent.map(Into::into), title: title.chars().take(200).collect(), status: Status::Queued, progress: 0.0, detail: String::new(), checkpoint: None, updated: now() });
    emit(&mut st, "created", id); save(&st); Ok(())
}
pub fn update(id: &str, status: Option<Status>, progress: Option<f32>, detail: Option<&str>, checkpoint: Option<&str>) -> Result<(), String> {
    let mut st = s().lock().unwrap();
    let t = st.tasks.iter_mut().find(|t| t.id == id).ok_or("unknown task")?;
    // Terminal states are final: a cancelled task cannot be revived by a late update.
    if matches!(t.status, Status::Done | Status::Failed | Status::Cancelled) { return Err("task already finished".into()) }
    if let Some(x) = status { t.status = x }
    if let Some(p) = progress { t.progress = p.clamp(0.0, 1.0) }
    if let Some(d) = detail { t.detail = d.chars().take(300).collect() }
    if let Some(c) = checkpoint { t.checkpoint = Some(c.chars().take(4000).collect()) }
    t.updated = now();
    emit(&mut st, "updated", id); save(&st); Ok(())
}
/// Cancels the task and every descendant.
pub fn cancel(id: &str) -> Vec<String> {
    let mut st = s().lock().unwrap();
    let mut hit = vec![id.to_string()]; let mut i = 0;
    while i < hit.len() { let cur = hit[i].clone(); for t in st.tasks.iter() { if t.parent.as_deref() == Some(&cur) && !hit.contains(&t.id) { hit.push(t.id.clone()) } } i += 1; }
    let mut done = vec![];
    for t in st.tasks.iter_mut() { if hit.contains(&t.id) && !matches!(t.status, Status::Done | Status::Failed | Status::Cancelled) { t.status = Status::Cancelled; t.updated = now(); done.push(t.id.clone()); } }
    for d in &done { emit(&mut st, "cancelled", d) }
    save(&st); done
}
pub fn list() -> Value { json!(s().lock().unwrap().tasks) }
pub fn get(id: &str) -> Option<Task> { s().lock().unwrap().tasks.iter().find(|t| t.id == id).cloned() }
pub fn events_since(seq: u64) -> Value { json!(s().lock().unwrap().events.iter().filter(|e| e["seq"].as_u64().unwrap_or(0) > seq).collect::<Vec<_>>()) }
