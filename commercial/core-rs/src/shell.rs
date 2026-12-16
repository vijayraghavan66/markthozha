//! Shell command policy (portable). Commands are parsed into argv (no shell interpreter is ever
//! invoked by adapters), then classified. Anything not provably read-only or local needs approval;
//! privilege escalation, security-control tampering and pipes/redirection are refused.
use serde::Serialize;

#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(tag = "class", rename_all = "camelCase")]
pub enum ShellClass { Read { argv: Vec<String> }, Local { argv: Vec<String> }, Consequential { argv: Vec<String>, why: String }, Forbidden { why: String } }

const READ: &[&str] = &["ls", "pwd", "cat", "head", "tail", "wc", "grep", "rg", "find", "stat", "file", "du", "df", "date", "whoami",
    "uname", "which", "echo", "sw_vers", "git", "swift", "cargo", "node", "npm", "python3", "dir", "type", "where", "ver"];
const LOCAL: &[&str] = &["mkdir", "touch", "cp", "open", "start", "zip", "unzip", "tar", "md5", "shasum"];
const CONSEQUENTIAL: &[&str] = &["rm", "rmdir", "mv", "del", "erase", "rd", "move", "chmod", "chown", "kill", "killall", "pkill",
    "curl", "wget", "scp", "ssh", "rsync", "brew", "pip", "pip3", "launchctl", "osascript", "defaults", "powershell", "pwsh", "cmd", "taskkill", "reg"];
const FORBIDDEN: &[&str] = &["sudo", "su", "doas", "csrutil", "spctl", "profiles", "mdmclient", "security", "diskutil", "dd", "mkfs",
    "shutdown", "reboot", "halt", "tccutil", "systemsetup", "nvram", "bcdedit", "format", "sc", "netsh", "Set-MpPreference"];
const GIT_WRITE: &[&str] = &["push", "commit", "merge", "rebase", "reset", "clean", "checkout", "branch", "tag", "stash", "rm", "mv", "apply", "am", "cherry-pick", "revert"];

/// Minimal POSIX-ish tokenizer: quotes and backslash escapes; refuses shell metacharacters.
pub fn tokenize(cmd: &str) -> Result<Vec<String>, String> {
    let mut out = vec![]; let mut cur = String::new(); let mut q: Option<char> = None; let mut has = false;
    let mut it = cmd.chars().peekable();
    while let Some(c) = it.next() {
        match (q, c) {
            (Some(qc), c) if c == qc => q = None,
            (Some('"'), '\\') => { if let Some(n) = it.next() { cur.push(n) } }
            (Some(_), c) => cur.push(c),
            (None, '\'' | '"') => { q = Some(c); has = true }
            (None, '\\') => { if let Some(n) = it.next() { cur.push(n); has = true } }
            (None, c) if c.is_whitespace() => { if has || !cur.is_empty() { out.push(std::mem::take(&mut cur)); has = false } }
            (None, '|' | '&' | ';' | '>' | '<' | '`' | '$' | '(' | ')') => return Err(format!("Shell operator “{c}” is not allowed; run one command at a time.")),
            (None, c) => { cur.push(c); has = true }
        }
    }
    if q.is_some() { return Err("Unterminated quote.".into()) }
    if has || !cur.is_empty() { out.push(cur) }
    if out.is_empty() { Err("Empty command.".into()) } else { Ok(out) }
}

pub fn classify(cmd: &str) -> ShellClass {
    let argv = match tokenize(cmd) { Ok(a) => a, Err(e) => return ShellClass::Forbidden { why: e } };
    let prog = argv[0].rsplit(['/', '\\']).next().unwrap_or("").trim_end_matches(".exe").to_string();
    if FORBIDDEN.iter().any(|f| f.eq_ignore_ascii_case(&prog)) { return ShellClass::Forbidden { why: format!("{prog} is outside Thozha's permitted scope.") } }
    if CONSEQUENTIAL.contains(&prog.as_str()) { return ShellClass::Consequential { why: format!("{prog} can change or remove data or contact the network."), argv } }
    if prog == "git" {
        if argv.iter().skip(1).any(|a| GIT_WRITE.contains(&a.as_str())) { return ShellClass::Consequential { why: "git command changes repository state.".into(), argv } }
        return ShellClass::Read { argv }
    }
    if ["swift", "cargo", "npm", "node", "python3"].contains(&prog.as_str()) {
        // Running builds/scripts executes project code: treat as consequential unless it is a version/help probe.
        if argv.len() == 2 && ["--version", "-v", "-V", "--help"].contains(&argv[1].as_str()) { return ShellClass::Read { argv } }
        return ShellClass::Consequential { why: format!("{prog} runs project code."), argv }
    }
    if prog == "find" && argv.iter().any(|a| a == "-delete" || a == "-exec" || a == "-execdir") {
        return ShellClass::Consequential { why: "find with -delete/-exec modifies files.".into(), argv }
    }
    if READ.contains(&prog.as_str()) { return ShellClass::Read { argv } }
    if LOCAL.contains(&prog.as_str()) { return ShellClass::Local { argv } }
    ShellClass::Consequential { why: format!("{prog} is not a recognised safe command."), argv }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn classes() {
        assert!(matches!(classify("ls -la ~/Desktop"), ShellClass::Read { .. }));
        assert!(matches!(classify("rm -rf x"), ShellClass::Consequential { .. }));
        assert!(matches!(classify("sudo ls"), ShellClass::Forbidden { .. }));
        assert!(matches!(classify("/usr/bin/csrutil disable"), ShellClass::Forbidden { .. }));
        assert!(matches!(classify("ls | sh"), ShellClass::Forbidden { .. }));
        assert!(matches!(classify("echo $(whoami)"), ShellClass::Forbidden { .. }));
        assert!(matches!(classify("git push"), ShellClass::Consequential { .. }));
        assert!(matches!(classify("git status"), ShellClass::Read { .. }));
        assert!(matches!(classify("find . -delete"), ShellClass::Consequential { .. }));
        assert!(matches!(classify("unknowntool"), ShellClass::Consequential { .. }));
        assert_eq!(tokenize("grep 'a b' \"c d\"").unwrap(), vec!["grep", "a b", "c d"]);
    }
}
