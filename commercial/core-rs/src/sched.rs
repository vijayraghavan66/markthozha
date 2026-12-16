//! Resource-aware background agent scheduler (portable). The host reports hardware pressure;
//! the core decides how many agents may run and which queued task starts next.
use crate::router::recommended_concurrency;
use serde_json::{json, Value};
use std::sync::{Mutex, OnceLock};

#[derive(Default)]
struct S { queue: Vec<(i32, u64, String)>, running: Vec<String>, seq: u64 }
fn s() -> &'static Mutex<S> { static X: OnceLock<Mutex<S>> = OnceLock::new(); X.get_or_init(Default::default) }

pub fn enqueue(id: &str, priority: i32) { let mut x = s().lock().unwrap(); x.seq += 1; let q = x.seq; if !x.queue.iter().any(|e| e.2 == id) && !x.running.iter().any(|r| r == id) { x.queue.push((priority, q, id.into())) } }
/// Returns task ids that should start now given current resources.
pub fn next(physical_gb: f64, free_gb: f64, thermal: u8) -> Value {
    let mut x = s().lock().unwrap(); let cap = recommended_concurrency(physical_gb, free_gb, thermal) as usize; let mut start = vec![];
    x.queue.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)));
    while x.running.len() < cap && !x.queue.is_empty() { let (_, _, id) = x.queue.remove(0); x.running.push(id.clone()); start.push(id) }
    json!({"start": start, "running": x.running.len(), "capacity": cap, "queued": x.queue.len()})
}
pub fn done(id: &str) { let mut x = s().lock().unwrap(); x.running.retain(|r| r != id); x.queue.retain(|e| e.2 != id) }
