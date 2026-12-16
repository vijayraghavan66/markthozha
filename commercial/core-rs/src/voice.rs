//! Voice conversation state + control-phrase classification (portable). One mic owner, one live
//! session, barge-in interruption, no overlapping speech.
use serde_json::{json, Value};
use std::sync::{Mutex, OnceLock};

#[derive(Default)]
struct V { session_open: bool, speaking: bool, mic_owner: Option<String>, epoch: u64 }
fn v() -> &'static Mutex<V> { static S: OnceLock<Mutex<V>> = OnceLock::new(); S.get_or_init(Default::default) }

/// Classifies an utterance into a control intent. Corrections are free text routed to the running task.
pub fn classify(t: &str, task_running: bool) -> Value {
    let l = t.to_lowercase(); let l = l.trim().trim_end_matches(['.', '!', '?']);
    let has = |ws: &[&str]| ws.iter().any(|w| l == *w || l.starts_with(&format!("{w} ")) || l.ends_with(&format!(" {w}")));
    if has(&["stop everything", "emergency stop", "abort everything"]) { return json!({"intent":"stopAll"}) }
    if has(&["cancel", "cancel that", "cancel the task", "stop the task", "abort", "never mind", "forget it"]) && task_running { return json!({"intent":"cancel"}) }
    if has(&["pause", "hold on", "wait", "pause the task"]) && task_running { return json!({"intent":"pause"}) }
    if has(&["resume", "continue", "carry on", "go ahead", "continue the task"]) && task_running { return json!({"intent":"resume"}) }
    for p in ["actually ", "no, ", "instead ", "wait, ", "correction: ", "i meant "] { if task_running && l.starts_with(p) { return json!({"intent":"correct","text": t.trim()}) } }
    json!({"intent":"chat"})
}

/// Events: sessionOpen, sessionClose, userSpeech, assistantStart, assistantEnd, micAcquire{owner}, micRelease{owner}.
pub fn event(kind: &str, owner: Option<&str>) -> Value {
    let mut x = v().lock().unwrap();
    match kind {
        "sessionOpen" => if x.session_open { json!({"allow":false,"why":"A live voice session is already open."}) } else { x.session_open = true; json!({"allow":true}) },
        "sessionClose" => { x.session_open = false; x.speaking = false; x.mic_owner = None; json!({"allow":true}) }
        "userSpeech" => if x.speaking { x.speaking = false; x.epoch += 1; json!({"stopPlayback":true,"epoch":x.epoch}) } else { json!({"stopPlayback":false,"epoch":x.epoch}) },
        "assistantStart" => if x.speaking { json!({"allow":false,"why":"already speaking"}) } else { x.speaking = true; json!({"allow":true,"epoch":x.epoch}) },
        "assistantEnd" => { x.speaking = false; json!({"allow":true}) }
        "micAcquire" => { let o = owner.unwrap_or("").to_string();
            match &x.mic_owner { Some(c) if *c != o => json!({"allow":false,"why":format!("Microphone is owned by {c}")}), _ => { x.mic_owner = Some(o); json!({"allow":true}) } } }
        "micRelease" => { if x.mic_owner.as_deref() == owner { x.mic_owner = None } json!({"allow":true}) }
        "isStale" => json!({"epoch": x.epoch}),
        _ => json!({"allow":false,"why":"unknown voice event"}),
    }
}
