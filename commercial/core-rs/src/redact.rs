//! Secret redaction and sensitive-line scrubbing (ported from Swift `Redactor`/`SensitiveContentFilter`).
use regex::Regex;
use std::sync::OnceLock;

const SECRET: &[&str] = &[r"sk-[A-Za-z0-9_\-]{16,}", r"AIza[0-9A-Za-z_\-]{30,}", r"(?i)bearer\s+[A-Za-z0-9._\-]{12,}",
    r#"(?i)\b(?:api[_-]?key|access[_-]?token|refresh[_-]?token|password|passwd|client[_-]?secret)\s*[:=]\s*["']?[^\s,;"']{4,}"#,
    r"(?i)\b(?:cookie|set-cookie)\s*:\s*[^\r\n]{1,512}", r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"];
const DIAG: &[&str] = &[r"\b[0-9]{13,19}\b", r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"];

fn compiled(diag: bool) -> &'static Vec<Regex> {
    static S: OnceLock<Vec<Regex>> = OnceLock::new();
    static D: OnceLock<Vec<Regex>> = OnceLock::new();
    let build = |extra: bool| SECRET.iter().chain(if extra { DIAG } else { &[][..] }).map(|p| Regex::new(p).unwrap()).collect();
    if diag { D.get_or_init(|| build(true)) } else { S.get_or_init(|| build(false)) }
}

pub fn redact(s: &str, for_user: bool) -> String {
    compiled(!for_user).iter().fold(s.to_string(), |acc, r| r.replace_all(&acc, "[redacted]").into_owned())
}

pub fn scrub(text: &str) -> String {
    let lines: Vec<String> = text.split('\n').map(|l| if crate::policy::is_credential_target(l) && l.contains(':') { "[sensitive line removed]".into() } else { l.to_string() }).collect();
    redact(&lines.join("\n"), false)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn redacts() {
        assert!(!redact("key sk-abcdefghijklmnopqrstu", true).contains("sk-abc"));
        assert!(!redact("mail a.b@example.com", false).contains("example"));
        assert!(redact("mail a.b@example.com", true).contains("example"));
        assert_eq!(scrub("Password: hunter22\nok"), "[sensitive line removed]\nok");
    }
}
