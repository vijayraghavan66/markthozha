//! Thozha shared core (protocol v1). Portable: no OS-specific dependencies; compiles for
//! macOS, Windows (MSVC) and Linux. Platform adapters call `thozha_core_call` with a JSON
//! envelope `{"v":1,"op":"…", …}` and receive `{"ok":true,…}` or `{"ok":false,"error":"…"}`.
pub mod agent;
pub mod companion;
pub mod engine;
pub mod sched;
pub mod settings;
pub mod voice;
pub mod memory;
pub mod paths;
pub mod tasks;
pub mod policy;
pub mod redact;
pub mod router;
pub mod shell;

use serde_json::{json, Value};
use std::collections::HashMap;
use std::ffi::{c_char, CStr, CString};

pub const PROTOCOL_VERSION: u32 = 1;

fn field<T: serde::de::DeserializeOwned>(v: &Value, k: &str) -> Result<T, String> {
    serde_json::from_value(v.get(k).cloned().ok_or_else(|| format!("missing field {k}"))?).map_err(|e| format!("{k}: {e}"))
}

/// Pure dispatcher, also used directly by Rust tests and a future IPC server.
pub fn handle(req: &Value) -> Result<Value, String> {
    let v = req.get("v").and_then(Value::as_u64).unwrap_or(0);
    if v != PROTOCOL_VERSION as u64 { return Err(format!("unsupported protocol version {v}")) }
    let op = req.get("op").and_then(Value::as_str).ok_or("missing op")?;
    Ok(match op {
        "version" => json!({ "protocol": PROTOCOL_VERSION, "core": env!("CARGO_PKG_VERSION") }),
        "gate" => {
            let a: policy::Action = field(req, "action")?;
            let mode: policy::Mode = field(req, "mode")?;
            let dest: policy::Destination = field(req, "destination")?;
            let payload: policy::Payload = field(req, "payload")?;
            let stopped = req.get("stopped").and_then(Value::as_bool).unwrap_or(false);
            let approved = req.get("approvedOnce").and_then(Value::as_bool).unwrap_or(false);
            serde_json::to_value(policy::gate(&a, mode, dest, payload, stopped, approved)).unwrap()
        }
        "permits" => json!({ "permits": policy::permits(field(req, "mode")?, field(req, "destination")?, field(req, "payload")?) }),
        "route" => {
            let i: router::Intent = field(req, "intent")?;
            let env: router::Env = field(req, "env")?;
            let history: HashMap<router::Engine, router::Track> = req.get("history").cloned().map(serde_json::from_value).transpose().map_err(|e| e.to_string())?.unwrap_or_default();
            let exclude: Vec<router::Engine> = req.get("exclude").cloned().map(serde_json::from_value).transpose().map_err(|e| e.to_string())?.unwrap_or_default();
            serde_json::to_value(router::route(&i, &env, &history, &exclude)).unwrap()
        }
        "confine" => {
            let p: String = field(req, "path")?;
            let roots: Vec<String> = field(req, "roots")?;
            match paths::confine(&p, &roots) { Ok(r) => json!({ "allowed": true, "path": r.to_string_lossy() }), Err(e) => json!({ "allowed": false, "why": e }) }
        }
        "redact" => json!({ "text": redact::redact(&field::<String>(req, "text")?, req.get("forUser").and_then(Value::as_bool).unwrap_or(false)) }),
        "scrub" => json!({ "text": redact::scrub(&field::<String>(req, "text")?) }),
        "injection" => json!({ "suspicious": policy::looks_like_injection(&field::<String>(req, "text")?) }),
        "fence" => json!({ "text": policy::fence(&field::<String>(req, "text")?, &field::<String>(req, "source")?) }),
        "concurrency" => json!({ "workers": router::recommended_concurrency(field(req, "physicalGB")?, field(req, "freeGB")?, field(req, "thermal")?) }),
        "classifyShell" => serde_json::to_value(shell::classify(&field::<String>(req, "command")?)).unwrap(),
        "compStart" => companion::start(&field::<String>(req, "dir")?, req.get("port").and_then(Value::as_u64).unwrap_or(0) as u16)?,
        "compInvite" => companion::invite(&field::<String>(req, "host")?)?,
        "compRequest" => json!({ "id": companion::request_approval(&field::<String>(req, "summary")?, req.get("ttlMs").and_then(Value::as_u64).unwrap_or(120_000)) }),
        "compState" => json!({ "state": companion::approval_state(&field::<String>(req, "id")?) }),
        "compDevices" => json!({ "devices": companion::devices(), "any": companion::has_devices() }),
        "compRevoke" => json!({ "revoked": companion::revoke(&field::<String>(req, "id")?) }),
        "compPublish" => { companion::publish_tasks(req.get("tasks").cloned().unwrap_or(json!([]))); json!({}) }
        "compCancels" => json!({ "ids": companion::drain_cancels() }),
        "taskLoad" => { tasks::load(&field::<String>(req, "path")?); json!({}) }
        "taskCreate" => { tasks::create(&field::<String>(req, "id")?, req.get("parent").and_then(Value::as_str), &field::<String>(req, "title")?)?; json!({}) }
        "taskUpdate" => {
            let st: Option<tasks::Status> = req.get("status").cloned().map(serde_json::from_value).transpose().map_err(|e| e.to_string())?;
            tasks::update(&field::<String>(req, "id")?, st, req.get("progress").and_then(Value::as_f64).map(|x| x as f32), req.get("detail").and_then(Value::as_str), req.get("checkpoint").and_then(Value::as_str))?; json!({})
        }
        "taskCancel" => json!({ "cancelled": tasks::cancel(&field::<String>(req, "id")?) }),
        "taskList" => json!({ "tasks": tasks::list() }),
        "taskEvents" => json!({ "events": tasks::events_since(req.get("since").and_then(Value::as_u64).unwrap_or(0)) }),
        "memLoad" => { memory::load(&field::<String>(req, "path")?, req.get("days").and_then(Value::as_u64).unwrap_or(90)); json!({}) }
        "memRemember" => json!({ "id": memory::remember(&field::<String>(req, "kind")?, &field::<String>(req, "text")?) }),
        "memForget" => json!({ "removed": memory::forget(req.get("id").and_then(Value::as_u64)) }),
        "memList" => json!({ "entries": memory::list() }),
        "memRecall" => json!({ "entries": memory::recall(&field::<String>(req, "query")?, req.get("limit").and_then(Value::as_u64).unwrap_or(5) as usize) }),
        "agentPlan" => agent::plan(field(req, "mode")?, &req.get("config").cloned().unwrap_or(json!({})), &field::<String>(req, "objective")?, &field::<String>(req, "observation")?, req.get("history").and_then(Value::as_str).unwrap_or(""), req.get("heavy").and_then(Value::as_bool).unwrap_or(false))?,
        "agentVerify" => agent::verify(field(req, "mode")?, &req.get("config").cloned().unwrap_or(json!({})), &field::<String>(req, "expect")?, &field::<String>(req, "observation")?)?,
        "agentComplete" => json!({ "text": agent::complete(field(req, "mode")?, &req.get("config").cloned().unwrap_or(json!({})), req.get("heavy").and_then(Value::as_bool).unwrap_or(false), &field::<String>(req, "system")?, &field::<String>(req, "user")?)? }),
        "engineStart" => {
            let file_proof = req.get("fileProof").map(|v| serde_json::from_value(v.clone()).map_err(|_| "invalid file-proof request".to_string())).transpose()?;
            engine::start(&field::<String>(req, "id")?, &field::<String>(req, "objective")?, field(req, "mode")?,
                req.get("config").cloned().unwrap_or(json!({})), field(req, "env")?,
                req.get("heavy").and_then(Value::as_bool).unwrap_or(false), req.get("hints").and_then(Value::as_str),
                file_proof, req.get("clarification").and_then(Value::as_str), req.get("resume").and_then(Value::as_str),
                req.get("approved").and_then(Value::as_bool).unwrap_or(false))?
        }
        "engineAdvance" => engine::advance(&field::<String>(req, "id")?, &req.get("input").cloned().unwrap_or(json!({})))?,
        "engineCheckpoint" => json!({ "checkpoint": engine::checkpoint_of(&field::<String>(req, "id")?) }),
        "enginePause" => { engine::pause(&field::<String>(req, "id")?, req.get("on").and_then(Value::as_bool).unwrap_or(true)); json!({}) }
        "engineCorrect" => { engine::correct(&field::<String>(req, "id")?, &field::<String>(req, "text")?); json!({}) }
        "engineDiscard" => { engine::discard(&field::<String>(req, "id")?); json!({}) }
        "stop" => { engine::set_stopped(req.get("on").and_then(Value::as_bool).unwrap_or(true)); if req.get("on").and_then(Value::as_bool).unwrap_or(true) { for t in tasks::list().as_array().cloned().unwrap_or_default() { if let Some(id) = t["id"].as_str() { tasks::cancel(id); } } } json!({"stopped": engine::stopped()}) }
        "voiceClassify" => voice::classify(&field::<String>(req, "text")?, req.get("taskRunning").and_then(Value::as_bool).unwrap_or(false)),
        "voiceEvent" => voice::event(&field::<String>(req, "kind")?, req.get("owner").and_then(Value::as_str)),
        "schedEnqueue" => { sched::enqueue(&field::<String>(req, "id")?, req.get("priority").and_then(Value::as_i64).unwrap_or(0) as i32); json!({}) }
        "schedNext" => sched::next(field(req, "physicalGB")?, field(req, "freeGB")?, field(req, "thermal")?),
        "schedDone" => { sched::done(&field::<String>(req, "id")?); json!({}) }
        "settingsLoad" => { settings::load(&field::<String>(req, "path")?, &field::<String>(req, "logPath")?); json!({}) }
        "settingsSet" => { settings::set(&field::<String>(req, "key")?, req.get("value").cloned().unwrap_or(Value::Null))?; json!({}) }
        "settingsGet" => json!({ "settings": settings::all() }),
        "logAppend" => { settings::log(&field::<String>(req, "kind")?, &field::<String>(req, "text")?); json!({}) }
        "logList" => json!({ "entries": settings::log_list(req.get("limit").and_then(Value::as_u64).unwrap_or(100) as usize) }),
        "ground" => agent::ground(field(req, "mode")?, &req.get("config").cloned().unwrap_or(json!({})), &field::<String>(req, "png")?, &field::<String>(req, "target")?)?,
        "localModels" => agent::local_models(req.get("host").and_then(Value::as_str).unwrap_or("http://127.0.0.1:11434"))?,
        other => return Err(format!("unknown op {other}")),
    })
}

fn respond(r: Result<Value, String>) -> String {
    let mut v = match r { Ok(Value::Object(m)) => Value::Object(m), Ok(x) => json!({ "value": x }), Err(e) => json!({ "ok": false, "error": e }) };
    if v.get("ok").is_none() { v["ok"] = json!(true) }
    v.to_string()
}

#[no_mangle]
pub extern "C" fn thozha_core_protocol_version() -> u32 { PROTOCOL_VERSION }

/// # Safety
/// `request` must be a valid NUL-terminated UTF-8 string or NULL.
#[no_mangle]
pub unsafe extern "C" fn thozha_core_call(request: *const c_char) -> *mut c_char {
    let out = if request.is_null() { respond(Err("null request".into())) } else {
        match CStr::from_ptr(request).to_str().map_err(|e| e.to_string()).and_then(|s| serde_json::from_str::<Value>(s).map_err(|e| e.to_string())) {
            Ok(v) => respond(handle(&v)),
            Err(e) => respond(Err(format!("invalid request: {e}"))),
        }
    };
    CString::new(out).unwrap_or_else(|_| CString::new("{\"ok\":false,\"error\":\"nul in response\"}").unwrap()).into_raw()
}

/// # Safety
/// `p` must come from `thozha_core_call` and be freed once.
#[no_mangle]
pub unsafe extern "C" fn thozha_core_free(p: *mut c_char) { if !p.is_null() { drop(CString::from_raw(p)) } }

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn envelope() {
        assert!(handle(&json!({"v":2,"op":"version"})).is_err());
        let r = handle(&json!({"v":1,"op":"gate","mode":"hybrid","destination":"cloudProvider","payload":"screenshot",
            "action":{"verb":"observe","targetLabel":"x","app":"Notes","origin":"user"}})).unwrap();
        assert_eq!(r["verdict"], "deny");
        let s = unsafe { let c = CString::new("{\"v\":1,\"op\":\"version\"}").unwrap(); let p = thozha_core_call(c.as_ptr()); let s = CStr::from_ptr(p).to_str().unwrap().to_string(); thozha_core_free(p); s };
        assert!(s.contains("\"ok\":true"));
    }
}
