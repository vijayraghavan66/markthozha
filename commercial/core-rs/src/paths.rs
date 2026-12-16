//! File-path confinement with traversal and symlink protection. Portable (std::fs only).
use std::path::{Component, Path, PathBuf};

/// Resolves `candidate` (absolute, or relative to `root`) and returns the real path only if it
/// stays inside one of `roots` after resolving every existing symlink. For a not-yet-existing
/// leaf, the nearest existing ancestor is canonicalized and the remaining components must be
/// plain names (no `..`).
pub fn confine(candidate: &str, roots: &[String]) -> Result<PathBuf, String> {
    if candidate.is_empty() || candidate.contains('\0') { return Err("Empty or invalid path.".into()) }
    let canon_roots: Vec<PathBuf> = roots.iter().filter_map(|r| std::fs::canonicalize(r).ok()).collect();
    if canon_roots.is_empty() { return Err("No permitted folders are available.".into()) }
    let p = Path::new(candidate);
    let abs = if p.is_absolute() { p.to_path_buf() } else { canon_roots[0].join(p) };
    // Walk to the nearest existing ancestor.
    let mut existing = abs.clone();
    let mut tail: Vec<std::ffi::OsString> = vec![];
    while std::fs::symlink_metadata(&existing).is_err() {
        match (existing.file_name(), existing.parent()) {
            (Some(n), Some(par)) => { tail.push(n.to_owned()); existing = par.to_path_buf(); }
            _ => return Err("Path has no existing ancestor.".into()),
        }
    }
    let mut real = std::fs::canonicalize(&existing).map_err(|e| format!("Cannot resolve path: {e}"))?;
    for n in tail.iter().rev() {
        let c = Path::new(n);
        if c.components().any(|x| !matches!(x, Component::Normal(_))) { return Err("Path traversal is not allowed.".into()) }
        real.push(n);
    }
    if canon_roots.iter().any(|r| real == *r || real.starts_with(r)) { Ok(real) }
    else { Err(format!("{} is outside the permitted folders.", real.display())) }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn traversal_and_symlink() {
        let base = std::env::temp_dir().join(format!("thz-confine-{}", std::process::id()));
        let root = base.join("root"); let out = base.join("outside");
        std::fs::create_dir_all(&root).unwrap(); std::fs::create_dir_all(&out).unwrap();
        let roots = vec![root.to_string_lossy().to_string()];
        assert!(confine("a/new.txt", &roots).is_ok());
        assert!(confine("../outside/x", &roots).is_err());
        assert!(confine(&format!("{}/../outside/x", root.display()), &roots).is_err());
        #[cfg(unix)] {
            std::os::unix::fs::symlink(&out, root.join("link")).unwrap();
            assert!(confine("link/secret.txt", &roots).is_err(), "symlink escape must be refused");
        }
        let _ = std::fs::remove_dir_all(&base);
    }
}
