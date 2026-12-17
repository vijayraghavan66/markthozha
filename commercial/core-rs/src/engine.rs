//! Autonomous task engine (sans-IO state machine). The host adapter performs the OS-specific work
//! (observe, execute a step with a named engine) and feeds results back through `advance`; this
//! module owns planning, gating, routing, fallback, verification, retries, checkpoints and memory.
//! The same code drives the macOS and Windows apps.
use crate::{agent, memory, policy, router, shell, tasks};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};

static STOPPED: AtomicBool = AtomicBool::new(false);
pub fn set_stopped(on: bool) { STOPPED.store(on, Ordering::SeqCst) }
pub fn stopped() -> bool { STOPPED.load(Ordering::SeqCst) }

const MAX_STEPS: u32 = 30;
const MAX_ATTEMPTS: u32 = 3;
const MAX_PLAN_FAILS: u32 = 3;

#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Debug)]
enum Phase { Plan, Executing, VerifyStep, FinalVerify, AwaitApproval, Finished }

#[derive(Serialize, Deserialize, Clone)]
struct Step { intent: String, target: String, app: String, text: String, expect: String }

#[derive(Serialize, Deserialize, Clone)]
pub struct FileProofRequest { pub path: String }

#[derive(Serialize, Deserialize, Clone)]
struct Session {
    id: String, objective: String, mode: policy::Mode,
    #[serde(skip)] config: Value, // never persisted: holds provider credentials
    #[serde(skip)] env: Value, phase: Phase,
    history: Vec<String>, step: Option<Step>, attempts: u32, excluded: Vec<router::Engine>, engine: Option<router::Engine>,
    #[serde(default)] file_proof: Option<FileProofRequest>,
    steps_done: u32, plan_fails: u32, paused: bool, approved: bool, heavy: bool,
    #[serde(skip)] tracks: HashMap<router::Engine, router::Track>,
}

fn sessions() -> &'static Mutex<HashMap<String, Session>> { static S: OnceLock<Mutex<HashMap<String, Session>>> = OnceLock::new(); S.get_or_init(Default::default) }

fn valid_file_proof_path(path: &str) -> bool {
    Path::new(path).is_absolute()
        && !path.is_empty()
        && path.len() <= 4096
        && !path.chars().any(char::is_control)
        && !path.split('/').any(|part| part == "." || part == "..")
}

pub fn start(id: &str, objective: &str, mode: policy::Mode, config: Value, env: Value, heavy: bool,
             hints: Option<&str>, file_proof: Option<FileProofRequest>, clarification: Option<&str>,
             resume: Option<&str>, approved: bool) -> Result<Value, String> {
    if stopped() { return Err("Emergency stop is engaged.".into()) }
    if let Some(proof) = &file_proof {
        if !valid_file_proof_path(&proof.path) { return Err("exact file-proof path must be normalized, absolute, and free of control characters".into()); }
    }
    if let Some(prev) = resume.and_then(|cp| serde_json::from_str::<Session>(cp).ok()) {
        // Restore the checkpointed session. Only an explicit approval resumes a pending action;
        // everything else re-observes from the last safe point.
        let mut s = prev; s.mode = mode; s.config = config; s.env = env; s.paused = false; s.heavy = heavy; s.engine = None;
        if s.file_proof.is_none() { s.file_proof = file_proof; }
        if let Some(text) = clarification { s.history.push(format!("USER CLARIFICATION (authoritative): {}", text.chars().take(1000).collect::<String>())); }
        let _ = tasks::update(id, Some(tasks::Status::Running), None, Some("Resumed"), None);
        let first = if s.phase == Phase::AwaitApproval && approved { s.approved = true; dispatch(&mut s) }
            else { s.phase = Phase::Plan; s.step = None; s.attempts = 0; s.excluded.clear(); json!({"cmd":"observe","purpose":"plan"}) };
        sessions().lock().unwrap().insert(id.into(), s);
        return Ok(first);
    }
    let mut history = vec![];
    // Prior successful strategies / user corrections are context, fenced as untrusted data.
    let recalled = memory::recall(objective, 3);
    if let Some(a) = recalled.as_array() { for e in a { if let Some(t) = e["text"].as_str() { history.push(format!("memory hint: {t}")) } } }
    if let Some(h) = hints.filter(|h| !h.trim().is_empty()) {
        history.push(format!("reviewed strategy hints: {}", policy::fence(h, "reviewed strategy memory")));
    }
    if let Some(text) = clarification { history.push(format!("USER CLARIFICATION (authoritative): {}", text.chars().take(1000).collect::<String>())); }
    if tasks::get(id).is_none() { tasks::create(id, None, objective)? }
    let _ = tasks::update(id, Some(tasks::Status::Running), Some(0.0), Some("Observing"), None);
    let s = Session { id: id.into(), objective: objective.chars().take(2000).collect(), mode, config, env, phase: Phase::Plan, history, step: None,
        attempts: 0, excluded: vec![], engine: None, file_proof, steps_done: 0, plan_fails: 0, paused: false, approved: false, heavy, tracks: HashMap::new() };
    sessions().lock().unwrap().insert(id.into(), s);
    Ok(json!({ "cmd": "observe", "purpose": "plan" }))
}

pub fn pause(id: &str, on: bool) { if let Some(s) = sessions().lock().unwrap().get_mut(id) { s.paused = on } let _ = tasks::update(id, Some(if on { tasks::Status::Paused } else { tasks::Status::Running }), None, None, None); }
pub fn correct(id: &str, text: &str) { if let Some(s) = sessions().lock().unwrap().get_mut(id) {
    s.history.push(format!("USER CORRECTION (authoritative): {}", text.chars().take(500).collect::<String>())); s.phase = Phase::Plan; s.step = None; s.attempts = 0; s.excluded.clear(); }
    memory::remember("correction", text); }
pub fn checkpoint_of(id: &str) -> Option<String> { sessions().lock().unwrap().get(id).and_then(|s| serde_json::to_string(s).ok()) }
pub fn discard(id: &str) { sessions().lock().unwrap().remove(id); }

fn kind_of(intent: &str) -> router::Kind {
    use router::Kind::*;
    match intent { "type" => EnterText, "key" => KeyboardShortcut, "scroll" => Scroll, "navigate" => NavigateWeb, "shell" | "mcp" => RunCommand,
        "file" => FileOperation, "wait" | "read" => ReadState, "drag" => Drag, "menu" => MenuCommand, "window" => WindowManagement, "code" => CodeChange, _ => LocateAndActivate }
}
fn mcp_read_only(target: &str) -> bool {
    let tool = target.trim_start_matches("mcp:").to_lowercase();
    let last = tool.rsplit('.').next().unwrap_or("");
    ["get", "list", "read", "search", "find", "fetch", "query", "describe"].iter().any(|p| last.starts_with(p))
}
fn verb_of(st: &Step) -> &'static str {
    match st.intent.as_str() { "type" => "type", "key" => "key", "scroll" => "scroll", "navigate" => "navigate", "shell" => "run", "code" => "code",
        "mcp" => if mcp_read_only(&st.target) { "observe" } else { "submit" },
        "file" => match st.target.split_whitespace().next().unwrap_or("") { "trash" => "trash", "move" => "move", "reveal" | "open" => "observe", _ => "press" },
        "wait" | "read" => "observe", _ => "click" }
}
fn shell_cmd(st: &Step) -> String { if st.text.is_empty() { st.target.clone() } else { st.text.clone() } }

fn finish(s: &mut Session, status: tasks::Status, detail: &str, cmd: &str) -> Value {
    s.phase = Phase::Finished;
    let _ = tasks::update(&s.id, Some(status), Some(if status == tasks::Status::Done { 1.0 } else { 0.0 }), Some(detail), None);
    let kind = if status == tasks::Status::Done { "strategy" } else { "failure" };
    memory::remember(kind, &format!("{}: {} — {}", kind, s.objective.chars().take(120).collect::<String>(), detail));
    json!({ "cmd": cmd, "summary": detail })
}

fn checkpoint(s: &Session) { if let Ok(c) = serde_json::to_string(s) { let _ = tasks::update(&s.id, None, Some((s.steps_done as f32 / MAX_STEPS as f32).min(0.95)), None, Some(&c)); } }

fn history_text(s: &Session) -> String { s.history.iter().rev().take(14).rev().cloned().collect::<Vec<_>>().join("\n") }

fn file_proof_matches(s: &Session, input: &Value) -> bool {
    let Some(expected) = &s.file_proof else { return true };
    let proof = &input["fileProof"];
    proof["path"].as_str() == Some(expected.path.as_str())
        && proof["pathMatches"].as_bool() == Some(true)
        && proof["contentMatches"].as_bool() == Some(true)
}

fn dispatch(s: &mut Session) -> Value {
    let Some(st) = s.step.clone() else { s.phase = Phase::Plan; return json!({"cmd":"observe","purpose":"plan"}) };
    let label = if st.intent == "shell" { shell_cmd(&st) } else { st.target.clone() };
    // Only the explicit resume-after-approval path sets this bit. Convert that
    // single action to User origin so the core policy can consume the approval;
    // all planner-generated actions remain Plan origin.
    let origin = if s.approved { policy::Origin::User } else { policy::Origin::Plan };
    let action = policy::Action { verb: verb_of(&st).into(), target_label: label, app: st.app.clone(), origin };
    // Shell steps are classified by the shared shell policy before anything else.
    if st.intent == "shell" {
        match shell::classify(&shell_cmd(&st)) {
            shell::ShellClass::Forbidden { why } => { s.history.push(format!("DENIED shell: {why}")); s.step = None; s.phase = Phase::Plan; return json!({"cmd":"observe","purpose":"plan"}) }
            shell::ShellClass::Consequential { why, .. } if !s.approved => { s.phase = Phase::AwaitApproval;
                return json!({"cmd":"approval","why": format!("Run shell command “{}”: {}", shell_cmd(&st), why), "action": {"verb": action.verb, "targetLabel": action.target_label, "app": action.app}}) }
            _ => {}
        }
    }
    match policy::gate(&action, s.mode, policy::Destination::OnDevice, policy::Payload::Text, stopped(), s.approved) {
        policy::Decision::Deny { why } => { s.history.push(format!("DENIED: {why}")); s.step = None; s.phase = Phase::Plan; s.plan_fails += 1;
            if s.plan_fails >= MAX_PLAN_FAILS { return finish(s, tasks::Status::Failed, &format!("Blocked: {why}"), "blocked") }
            json!({"cmd":"observe","purpose":"plan"}) }
        policy::Decision::NeedsApproval { why } => {
            if s.approved { return finish(s, tasks::Status::Failed, "The approved action still requires authorization; it was not dispatched.", "blocked") }
            s.phase = Phase::AwaitApproval;
            json!({"cmd":"approval","why": why, "action": {"verb": action.verb, "targetLabel": action.target_label, "app": action.app}})
        }
        _ => {
            let env: Result<router::Env, _> = serde_json::from_value(s.env.clone());
            let Ok(env) = env else { return finish(s, tasks::Status::Failed, "invalid environment", "blocked") };
            let intent = router::Intent { kind: kind_of(&st.intent), is_web_page: st.intent == "navigate", sensitive: false };
            let mut excluded = s.excluded.clone();
            match st.intent.as_str() {
                "shell" => excluded.extend([router::Engine::McpTool, router::Engine::Codex]),
                "mcp" => excluded.extend([router::Engine::Shell, router::Engine::Codex]),
                "code" => excluded.push(router::Engine::Shell),
                _ => {}
            }
            match router::route(&intent, &env, &s.tracks, &excluded) {
                router::Route::Blocked { why } => { s.history.push(format!("no engine: {why}"));
                    if s.attempts == 0 { finish(s, tasks::Status::Failed, &format!("Blocked: {why}"), "blocked") } else { s.excluded.clear(); s.step = None; s.phase = Phase::Plan; json!({"cmd":"observe","purpose":"plan"}) } }
                router::Route::Plan { candidates } => {
                    let e = candidates[0].engine; s.engine = Some(e); s.phase = Phase::Executing; s.approved = false;
                    json!({"cmd":"execute","engine": e, "action": {"verb": action.verb, "targetLabel": action.target_label, "app": action.app}, "fallbacks": candidates.iter().skip(1).map(|c| c.engine).collect::<Vec<_>>(),
                        "step": {"intent": st.intent, "target": st.target, "app": st.app, "text": st.text, "expect": st.expect}})
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn approval_session() -> Session {
        Session {
            id: "approval-test".into(), objective: "Send the draft".into(), mode: policy::Mode::Cloud,
            config: json!({}), env: json!({
                "mode": "cloud", "accessibilityGranted": true, "screenRecordingGranted": true,
                "cloudReasoningAvailable": true, "codexAvailable": false, "freeMemoryGb": 8.0
            }), phase: Phase::Plan, history: vec![],
            step: Some(Step { intent: "click".into(), target: "Send".into(), app: "Mail".into(), text: String::new(), expect: String::new() }),
            attempts: 0, excluded: vec![], engine: None, file_proof: None, steps_done: 0, plan_fails: 0,
            paused: false, approved: false, heavy: false, tracks: HashMap::new(),
        }
    }

    #[test]
    fn consequential_action_waits_for_approval_then_dispatches_once() {
        let mut s = approval_session();
        assert_eq!(dispatch(&mut s)["cmd"], "approval");
        s.approved = true;
        assert_eq!(dispatch(&mut s)["cmd"], "execute");
        assert!(!s.approved, "approval is consumed when the action is dispatched");
    }

    #[test]
    fn task_store_pause_survives_a_concurrent_session_advance() {
        let id = format!("pause-test-{}", std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos());
        tasks::create(&id, None, "pause test").unwrap();
        tasks::update(&id, Some(tasks::Status::Running), None, None, None).unwrap();
        tasks::update(&id, Some(tasks::Status::Paused), None, None, None).unwrap();
        let mut s = approval_session(); s.id = id.clone(); s.step = None; s.phase = Phase::Plan;
        assert_eq!(step(&mut s, &json!({"observation":"fresh"}))["cmd"], "paused");
        tasks::update(&id, Some(tasks::Status::Running), None, None, None).unwrap();
        assert_eq!(step(&mut s, &json!({}))["cmd"], "observe");
        tasks::update(&id, Some(tasks::Status::Cancelled), None, None, None).unwrap();
    }

    #[test]
    fn new_task_checkpoint_keeps_reviewed_hints_and_excludes_provider_credentials() {
        let id = format!("memory-test-{}", std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos());
        start(&id, "open a blank note", policy::Mode::Offline,
              json!({"geminiKey":"secret-canary"}),
              json!({"mode":"offline","accessibilityGranted":true,"screenRecordingGranted":false}),
              false, Some("Use the stable toolbar button"),
              Some(FileProofRequest { path: "/private/tmp/result.txt".into() }), None, None, false).unwrap();
        let checkpoint = checkpoint_of(&id).unwrap();
        assert!(checkpoint.contains("reviewed strategy memory"));
        assert!(!checkpoint.contains("secret-canary"));
        discard(&id);
        tasks::cancel(&id);
    }

    #[test]
    fn clarification_resumes_from_checkpoint_as_authoritative_context() {
        let id = format!("clarify-test-{}", std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos());
        let env = json!({"mode":"cloud","accessibilityGranted":true,"screenRecordingGranted":true,"cloudReasoningAvailable":true});
        let request = FileProofRequest { path: "/private/tmp/result.txt".into() };
        start(&id, "create and save the exact result", policy::Mode::Cloud, json!({}), env.clone(), false,
              None, Some(request), None, None, false).unwrap();
        let checkpoint = checkpoint_of(&id).unwrap();
        discard(&id);
        start(&id, "create and save the exact result", policy::Mode::Cloud, json!({}), env, false,
              None, None, Some("The title should be Quarterly Results."), Some(&checkpoint), false).unwrap();
        let resumed = checkpoint_of(&id).unwrap();
        assert!(resumed.contains("USER CLARIFICATION (authoritative): The title should be Quarterly Results."));
        assert!(resumed.contains("/private/tmp/result.txt"));
        discard(&id);
        tasks::cancel(&id);
    }

    #[test]
    fn exact_file_proof_is_required_before_completion() {
        let mut s = approval_session();
        s.file_proof = Some(FileProofRequest { path: "/private/tmp/result.txt".into() });
        assert!(!file_proof_matches(&s, &json!({"fileProof":{"path":"/private/tmp/result.txt","pathMatches":true,"contentMatches":false}})));
        assert!(!file_proof_matches(&s, &json!({"fileProof":{"path":"/private/tmp/other.txt","pathMatches":true,"contentMatches":true}})));
        assert!(file_proof_matches(&s, &json!({"fileProof":{"path":"/private/tmp/result.txt","pathMatches":true,"contentMatches":true}})));
    }

    #[test]
    fn exact_file_proof_path_validator_accepts_resolved_user_destinations() {
        for path in ["/home/test/Documents/result.txt", "/private/tmp/result.txt"] {
            assert!(valid_file_proof_path(path), "{path}");
        }
        for path in ["", "~/Documents/result.txt", "Documents/result.txt", "relative.txt",
                     "/home/test/../outside/result.txt", "/home/test/result\n.txt", "/home/test/\u{0000}result.txt"] {
            assert!(!valid_file_proof_path(path), "{path:?}");
        }
    }

    #[test]
    fn failed_compound_file_proof_replans_without_resetting_completed_steps() {
        let mut s = approval_session();
        s.file_proof = Some(FileProofRequest { path: "/private/tmp/result.txt".into() });
        s.phase = Phase::FinalVerify;
        s.steps_done = 4;
        let next = retry_final_verification(&mut s, "requested file proof missing");
        assert_eq!(next["cmd"], "observe");
        assert_eq!(next["purpose"], "plan");
        assert_eq!(s.phase, Phase::Plan);
        assert_eq!(s.steps_done, 4, "verified prior substeps remain checkpointed for recovery");
        assert!(s.history.last().unwrap().contains("requested file proof missing"));
    }

    #[test]
    fn shell_intent_cannot_fall_back_to_mcp_or_codex() {
        let mut s = approval_session();
        s.approved = true;
        s.step = Some(Step { intent: "shell".into(), target: "ls .".into(), app: String::new(), text: String::new(), expect: String::new() });
        s.env["mcpToolCount"] = json!(1);
        s.env["codexAvailable"] = json!(true);
        assert_eq!(dispatch(&mut s)["cmd"], "blocked");
    }

    #[test]
    fn mcp_intent_routes_only_to_mcp() {
        let mut s = approval_session();
        s.approved = true;
        s.step = Some(Step { intent: "mcp".into(), target: "mcp:fixture.tool".into(), app: String::new(), text: "{}".into(), expect: String::new() });
        s.env["mcpToolCount"] = json!(1);
        s.env["codexAvailable"] = json!(true);
        assert_eq!(dispatch(&mut s)["engine"], "mcpTool");
    }
}

fn fail_attempt(s: &mut Session, why: &str) -> Value {
    if let Some(e) = s.engine { s.tracks.entry(e).or_default().failures += 1; s.excluded.push(e); memory::remember("failure", &format!("{:?} failed for '{}': {}", e, s.step.as_ref().map(|x| x.target.as_str()).unwrap_or(""), why)); }
    s.attempts += 1; s.history.push(format!("attempt failed ({:?}): {}", s.engine, why));
    if s.attempts >= MAX_ATTEMPTS { s.step = None; s.attempts = 0; s.excluded.clear(); s.plan_fails += 1; s.phase = Phase::Plan;
        if s.plan_fails >= MAX_PLAN_FAILS { return finish(s, tasks::Status::Failed, &format!("Could not complete the step after retries: {why}"), "blocked") }
        return json!({"cmd":"observe","purpose":"plan"}) }
    dispatch(s)
}

fn retry_final_verification(s: &mut Session, reason: &str) -> Value {
    s.history.push(format!("final check failed: {reason}"));
    s.phase = Phase::Plan;
    s.plan_fails += 1;
    if s.plan_fails >= MAX_PLAN_FAILS {
        finish(s, tasks::Status::Failed, "The goal could not be verified as complete.", "unverified")
    } else {
        json!({"cmd":"observe","purpose":"plan"})
    }
}

/// Feed one event; returns the next command for the host. `input`: {observation}|{result:{ok,detail}}|{approved:bool}.
pub fn advance(id: &str, input: &Value) -> Result<Value, String> {
    let mut s = sessions().lock().unwrap().remove(id).ok_or("unknown session")?;
    let out = step(&mut s, input);
    if s.phase != Phase::Finished { checkpoint(&s); sessions().lock().unwrap().insert(id.into(), s); }
    Ok(out)
}

fn step(s: &mut Session, input: &Value) -> Value {
    if stopped() { return finish(s, tasks::Status::Cancelled, "Emergency stop", "cancelled") }
    if tasks::get(&s.id).map_or(false, |t| t.status == tasks::Status::Cancelled) { s.phase = Phase::Finished; return json!({"cmd":"cancelled","summary":"Cancelled"}) }
    // `advance` temporarily removes this session while calling a provider. A
    // concurrent pause/resume can miss the in-memory session; reconcile from
    // durable task state at every step boundary.
    if let Some(t) = tasks::get(&s.id) {
        if t.status == tasks::Status::Paused { s.paused = true; }
        else if t.status == tasks::Status::Running { s.paused = false; }
    }
    if s.paused { return json!({"cmd":"paused"}) }
    let obs = input["observation"].as_str();
    match s.phase {
        Phase::AwaitApproval => match input["approved"].as_bool() {
            Some(true) => { s.approved = true; dispatch(s) }
            Some(false) => { s.history.push("User declined the last action.".into()); finish(s, tasks::Status::Cancelled, "You declined the action.", "cancelled") }
            None => json!({"cmd":"await"}),
        },
        Phase::Plan => {
            let Some(o) = obs else { return json!({"cmd":"observe","purpose":"plan"}) };
            if s.steps_done >= MAX_STEPS { return finish(s, tasks::Status::Failed, "Step budget exhausted without verified completion.", "unverified") }
            match agent::plan(s.mode, &s.config, &s.objective, o, &history_text(s), s.heavy) {
                Err(e) => { s.plan_fails += 1; if s.plan_fails >= MAX_PLAN_FAILS { finish(s, tasks::Status::Failed, &format!("Planner unavailable: {e}"), "blocked") } else { json!({"cmd":"observe","purpose":"plan"}) } }
                Ok(v) => {
                    let say = v["say"].as_str().unwrap_or("").to_string();
                    if v["done"].as_bool() == Some(true) { s.phase = Phase::FinalVerify; return json!({"cmd":"observe","purpose":"verify","say":say}) }
                    let st = &v["step"]; let g = |k: &str| st[k].as_str().unwrap_or("").to_string();
                    if g("intent") == "ask" { return json!({"cmd":"ask","say": if say.is_empty() { g("text") } else { say }}) }
                    if g("intent").is_empty() { s.plan_fails += 1; return json!({"cmd":"observe","purpose":"plan"}) }
                    s.step = Some(Step { intent: g("intent"), target: g("target"), app: g("app"), text: g("text"), expect: g("expect") });
                    s.attempts = 0; s.excluded.clear();
                    let _ = tasks::update(&s.id, None, None, Some(&say.chars().take(120).collect::<String>()), None);
                    let mut r = dispatch(s); if let Some(m) = r.as_object_mut() { m.insert("say".into(), json!(say)); } r
                }
            }
        }
        Phase::Executing => {
            let ok = input["result"]["ok"].as_bool().unwrap_or(false);
            let detail = input["result"]["detail"].as_str().unwrap_or("").to_string();
            if !ok { return fail_attempt(s, &detail) }
            s.history.push(format!("executed via {:?}: {} {}", s.engine, s.step.as_ref().map(|x| x.intent.as_str()).unwrap_or(""), s.step.as_ref().map(|x| x.target.as_str()).unwrap_or("")));
            if s.step.as_ref().map_or(true, |x| x.expect.is_empty()) { s.tracks.entry(s.engine.unwrap_or(router::Engine::Accessibility)).or_default().successes += 1; s.steps_done += 1; s.step = None; s.phase = Phase::Plan; return json!({"cmd":"observe","purpose":"plan"}) }
            s.phase = Phase::VerifyStep; json!({"cmd":"observe","purpose":"verify"})
        }
        Phase::VerifyStep => {
            let Some(o) = obs else { return json!({"cmd":"observe","purpose":"verify"}) };
            let expect = s.step.as_ref().map(|x| x.expect.clone()).unwrap_or_default();
            match agent::verify(s.mode, &s.config, &expect, o) {
                Ok(v) if v["met"].as_bool() == Some(true) => { if let Some(e) = s.engine { s.tracks.entry(e).or_default().successes += 1 }
                    s.steps_done += 1; s.step = None; s.phase = Phase::Plan; s.history.push(format!("verified: {expect}")); s.plan_fails = 0;
                    // Reuse the verification observation for the next plan to save a capture.
                    step(s, &json!({"observation": o})) }
                Ok(v) => fail_attempt(s, &format!("postcondition not met: {}", v["why"].as_str().unwrap_or(""))),
                Err(e) => fail_attempt(s, &format!("verifier unavailable: {e}")),
            }
        }
        Phase::FinalVerify => {
            let Some(o) = obs else { return json!({"cmd":"observe","purpose":"verify"}) };
            match agent::verify(s.mode, &s.config, &format!("The objective is fully achieved: {}", s.objective), o) {
                Ok(v) if v["met"].as_bool() == Some(true) && file_proof_matches(s, input) => finish(s, tasks::Status::Done, v["why"].as_str().unwrap_or("Verified complete."), "done"),
                Ok(v) if v["met"].as_bool() == Some(true) => {
                    retry_final_verification(s, "screen says done but the requested file path/content proof is missing")
                }
                Ok(v) => retry_final_verification(s, v["why"].as_str().unwrap_or("verifier did not confirm the objective")),
                Err(e) => finish(s, tasks::Status::Failed, &format!("Verifier unavailable, completion not confirmed: {e}"), "unverified"),
            }
        }
        Phase::Finished => json!({"cmd":"cancelled"}),
    }
}
