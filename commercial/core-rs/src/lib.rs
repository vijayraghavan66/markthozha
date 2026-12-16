//! Thozha shared core (protocol v1). Portable: no OS-specific dependencies; compiles for
//! macOS, Windows (MSVC) and Linux. Platform adapters call `thozha_core_call` with a JSON
//! envelope `{"v":1,"op":"…", …}` and receive `{"ok":true,…}` or `{"ok":false,"error":"…"}`.
pub mod paths;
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
