//! Execution router: ordered engine candidates per step. Ported from Swift `ExecutionRouter`.
use crate::policy::{permits, Destination, Mode, Payload};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
#[serde(rename_all = "camelCase")]
pub enum Engine { Accessibility, BrowserCompanion, BrowserNative, DirectApi, McpTool, Shell, Codex, Visual, LocalModel }

impl Engine {
    pub fn destination(self) -> Destination {
        match self {
            Engine::Codex | Engine::McpTool => Destination::CloudProvider,
            Engine::LocalModel => Destination::LocalhostRuntime,
            _ => Destination::OnDevice,
        }
    }
    pub fn semantic(self) -> bool { matches!(self, Engine::Accessibility | Engine::BrowserCompanion | Engine::DirectApi | Engine::McpTool) }
    pub fn latency(self) -> f64 {
        match self { Engine::Accessibility => 0.15, Engine::DirectApi => 0.05, Engine::BrowserCompanion => 0.3, Engine::BrowserNative => 0.5,
            Engine::McpTool => 1.0, Engine::Shell => 0.5, Engine::Visual => 1.2, Engine::LocalModel => 2.5, Engine::Codex => 30.0 }
    }
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[serde(rename_all = "camelCase")]
pub enum Kind { LocateAndActivate, EnterText, ReadState, NavigateWeb, FileOperation, WindowManagement, MenuCommand, Scroll, Drag, RunCommand, CodeChange, KeyboardShortcut }

fn priors(k: Kind) -> &'static [(Engine, f64)] {
    use Engine::*;
    match k {
        Kind::LocateAndActivate => &[(Accessibility, 0.9), (BrowserCompanion, 0.88), (Visual, 0.7), (LocalModel, 0.55)],
        Kind::EnterText => &[(Accessibility, 0.9), (BrowserCompanion, 0.9), (Visual, 0.65)],
        Kind::ReadState => &[(Accessibility, 0.9), (BrowserCompanion, 0.9), (DirectApi, 0.95), (Visual, 0.75), (LocalModel, 0.6)],
        Kind::NavigateWeb => &[(BrowserCompanion, 0.92), (BrowserNative, 0.85), (DirectApi, 0.8), (Visual, 0.5)],
        Kind::FileOperation => &[(DirectApi, 0.97), (Shell, 0.8), (Accessibility, 0.6), (Visual, 0.4)],
        Kind::WindowManagement => &[(Accessibility, 0.92), (DirectApi, 0.85), (Visual, 0.5)],
        Kind::MenuCommand => &[(Accessibility, 0.95), (Visual, 0.55)],
        Kind::Scroll => &[(Accessibility, 0.75), (BrowserCompanion, 0.9), (Visual, 0.8)],
        Kind::Drag => &[(Visual, 0.75), (Accessibility, 0.4)],
        Kind::RunCommand => &[(Shell, 0.9), (McpTool, 0.85)],
        Kind::CodeChange => &[(Codex, 0.9), (Shell, 0.3)],
        Kind::KeyboardShortcut => &[(Visual, 0.8), (Accessibility, 0.6)],
    }
}

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Env {
    pub mode: Mode,
    pub accessibility_granted: bool,
    pub screen_recording_granted: bool,
    #[serde(default)] pub browser_companion_connected: bool,
    #[serde(default)] pub local_runtime_available: bool,
    #[serde(default)] pub local_grounder_available: bool,
    #[serde(default)] pub cloud_reasoning_available: bool,
    #[serde(default)] pub codex_available: bool,
    /// Must be true only when the host runs commands inside an OS-enforced sandbox.
    #[serde(default)] pub shell_available: bool,
    #[serde(default)] pub mcp_tool_count: usize,
    #[serde(default = "eight")] pub free_memory_gb: f64,
}
fn eight() -> f64 { 8.0 }

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Intent { pub kind: Kind, #[serde(default)] pub is_web_page: bool, #[serde(default)] pub sensitive: bool }

#[derive(Deserialize, Clone, Copy, Debug, Default)]
pub struct Track { pub successes: u32, pub failures: u32 }
impl Track { pub fn rate(&self) -> f64 { (self.successes as f64 + 1.0) / ((self.successes + self.failures) as f64 + 2.0) } }

#[derive(Serialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Candidate { pub engine: Engine, pub score: f64, pub reason: String }

#[derive(Serialize, Clone, Debug, PartialEq)]
#[serde(tag = "decision", rename_all = "camelCase")]
pub enum Route { Plan { candidates: Vec<Candidate> }, Blocked { why: String } }

pub fn unavailable(e: Engine, i: &Intent, env: &Env) -> Option<String> {
    if !permits(env.mode, e.destination(), Payload::Text) { return Some(format!("{:?} mode keeps this step on your computer.", env.mode)) }
    match e {
        Engine::Accessibility => (!env.accessibility_granted).then(|| "Accessibility permission is required.".into()),
        Engine::Visual => {
            if !env.accessibility_granted { return Some("Accessibility permission is required for input.".into()) }
            if !env.screen_recording_granted { return Some("Screen Recording permission is required for visual grounding.".into()) }
            let cloud = env.cloud_reasoning_available && permits(env.mode, Destination::CloudProvider, Payload::Screenshot);
            (!cloud && !env.local_grounder_available).then(|| if env.mode == Mode::Cloud { "No visual grounding model is configured.".into() }
                else { format!("{:?} mode needs a local grounding model.", env.mode) })
        }
        Engine::BrowserCompanion => (!env.browser_companion_connected).then(|| "The browser companion is not connected.".into()),
        Engine::BrowserNative | Engine::DirectApi => None,
        Engine::McpTool => (env.mcp_tool_count == 0).then(|| "No MCP tools are configured.".into()),
        Engine::Shell => if !env.shell_available { Some("Shell is unavailable because this host has no OS-enforced command sandbox.".into()) }
            else { i.sensitive.then(|| "Shell is not used for sensitive data.".into()) },
        Engine::Codex => (!env.codex_available).then(|| "Codex is not configured.".into()),
        Engine::LocalModel => if !env.local_runtime_available { Some("No local model runtime is running.".into()) }
            else if env.free_memory_gb < 3.0 { Some("Not enough free memory to load a local model.".into()) } else { None },
    }
}

pub fn route(i: &Intent, env: &Env, history: &HashMap<Engine, Track>, exclude: &[Engine]) -> Route {
    let mut out = vec![];
    let mut blockers = vec![];
    for &(e, prior) in priors(i.kind) {
        if exclude.contains(&e) { continue }
        if let Some(w) = unavailable(e, i, env) { blockers.push(w); continue }
        let rec = history.get(&e).map(|t| t.rate()).unwrap_or(prior);
        let mut s = 0.6 * prior + 0.4 * rec - (e.latency() / 200.0).min(0.15);
        if e.semantic() { s += 0.05 }
        if i.is_web_page && e == Engine::BrowserCompanion { s += 0.1 }
        out.push(Candidate { engine: e, score: s, reason: format!("prior {prior}, observed {rec:.2}") });
    }
    out.sort_by(|a, b| b.score.partial_cmp(&a.score).unwrap().then(a.engine.cmp(&b.engine)));
    if out.is_empty() { Route::Blocked { why: blockers.into_iter().next().unwrap_or_else(|| "No authorized engine is available for this step.".into()) } }
    else { Route::Plan { candidates: out } }
}

/// Background agent concurrency: 3 on 16 GB when cool and memory is free (mission target), fewer under pressure.
pub fn recommended_concurrency(physical_gb: f64, free_gb: f64, thermal: u8) -> u32 {
    if thermal >= 2 { return 1 }
    let base = if physical_gb >= 32.0 { 4 } else if physical_gb >= 15.5 { 3 } else { 1 };
    if free_gb < 1.5 { 1 } else if free_gb < 3.0 { base.min(2) } else if thermal == 1 { base.min(2) } else { base }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn env(mode: Mode) -> Env { Env { mode, accessibility_granted: true, screen_recording_granted: true, browser_companion_connected: false,
        local_runtime_available: false, local_grounder_available: false, cloud_reasoning_available: true, codex_available: true, shell_available: false, mcp_tool_count: 0, free_memory_gb: 8.0 } }
    #[test] fn ax_first_for_activate() {
        let Route::Plan { candidates } = route(&Intent { kind: Kind::LocateAndActivate, is_web_page: false, sensitive: false }, &env(Mode::Cloud), &HashMap::new(), &[]) else { panic!() };
        assert_eq!(candidates[0].engine, Engine::Accessibility);
        assert!(candidates.iter().any(|c| c.engine == Engine::Visual));
    }
    #[test] fn offline_blocks_codex_and_cloud_visual() {
        let e = env(Mode::Offline);
        let r = route(&Intent { kind: Kind::CodeChange, is_web_page: false, sensitive: false }, &e, &HashMap::new(), &[]);
        assert!(matches!(r, Route::Blocked { .. }));
        let drag = route(&Intent { kind: Kind::Drag, is_web_page: false, sensitive: false }, &e, &HashMap::new(), &[]);
        let Route::Plan { candidates } = drag else { panic!() };
        assert!(candidates.iter().all(|c| c.engine != Engine::Visual));
    }
    #[test] fn offline_blocks_user_configured_mcp_servers_as_network_destinations() {
        let mut e = env(Mode::Offline); e.mcp_tool_count = 1; e.codex_available = false;
        let result = route(&Intent { kind: Kind::RunCommand, is_web_page: false, sensitive: false }, &e, &HashMap::new(), &[]);
        assert!(matches!(result, Route::Blocked { .. }));
    }
    #[test] fn failures_demote() {
        let mut h = HashMap::new(); h.insert(Engine::Accessibility, Track { successes: 0, failures: 30 });
        let Route::Plan { candidates } = route(&Intent { kind: Kind::LocateAndActivate, is_web_page: false, sensitive: false }, &env(Mode::Cloud), &h, &[]) else { panic!() };
        assert_ne!(candidates[0].engine, Engine::Accessibility);
    }
    #[test] fn shell_is_not_routed_without_a_host_sandbox() {
        let e = env(Mode::Cloud);
        let result = route(&Intent { kind: Kind::RunCommand, is_web_page: false, sensitive: false }, &e, &HashMap::new(), &[]);
        assert!(matches!(result, Route::Blocked { .. }));
    }
    #[test] fn run_command_never_routes_to_coding_delegation() {
        let mut e = env(Mode::Cloud); e.mcp_tool_count = 1;
        let Route::Plan { candidates } = route(&Intent { kind: Kind::RunCommand, is_web_page: false, sensitive: false }, &e, &HashMap::new(), &[]) else { panic!() };
        assert_eq!(candidates.len(), 1);
        assert_eq!(candidates[0].engine, Engine::McpTool);
    }
    #[test] fn concurrency() { assert_eq!(recommended_concurrency(16.0, 6.0, 0), 3); assert_eq!(recommended_concurrency(16.0, 1.0, 0), 1); assert_eq!(recommended_concurrency(16.0, 6.0, 2), 1) }
}
