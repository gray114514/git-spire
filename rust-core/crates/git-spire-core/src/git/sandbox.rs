use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

use crate::terminal::pty::PtyExecOutput;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum SandboxError {
    #[error("sandbox I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("path escape blocked: {0} is outside sandbox root {1}")]
    PathEscape(String, String),
    #[error("git initialization command failed: {0}")]
    GitInitFailed(String),
}

/// Manages strictly isolated sandbox directories so real Git runs never leak into host config
/// or touch files outside `${sandbox_root}`.
#[derive(Debug, Clone)]
pub struct SandboxManager {
    root: PathBuf,
}

impl SandboxManager {
    pub fn new(root: PathBuf) -> Result<Self, SandboxError> {
        fs::create_dir_all(&root)?;
        let canonical = fs::canonicalize(&root)?;
        Ok(Self { root: canonical })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    /// Creates a new isolated sandbox containing a clean `home/` dir, `gitconfig`, and `yours/` repo.
    pub fn create_encounter_sandbox(&self, encounter_id: &str) -> Result<PathBuf, SandboxError> {
        let dir = self.root.join(encounter_id);
        if dir.exists() {
            self.safe_remove(&dir)?;
        }
        fs::create_dir_all(dir.join("home"))?;
        fs::create_dir_all(dir.join("yours"))?;
        fs::write(
            dir.join("gitconfig"),
            "[user]\n\tname = you\n\temail = you@git-spire.local\n[init]\n\tdefaultBranch = main\n[advice]\n\tdetachedHead = false\n[rerere]\n\tenabled = true\n[merge]\n\tconflictStyle = diff3\n",
        )?;
        Ok(dir)
    }

    /// Runs a real `git` command strictly confined to sandbox environment variables.
    pub fn run_isolated_git(
        &self,
        sandbox_dir: &Path,
        repo_subdir: &str,
        args: &[&str],
    ) -> Result<String, SandboxError> {
        let repo_dir = sandbox_dir.join(repo_subdir);
        let canonical_sandbox = fs::canonicalize(sandbox_dir)?;
        if !canonical_sandbox.starts_with(&self.root) {
            return Err(SandboxError::PathEscape(
                canonical_sandbox.display().to_string(),
                self.root.display().to_string(),
            ));
        }

        let output = Command::new("git")
            .args(args)
            .current_dir(&repo_dir)
            .env("HOME", canonical_sandbox.join("home"))
            .env("GIT_CONFIG_GLOBAL", canonical_sandbox.join("gitconfig"))
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_TERMINAL_PROMPT", "0")
            .env("GIT_EDITOR", "true")
            .env("GIT_SEQUENCE_EDITOR", "true")
            .env("GIT_PAGER", "cat")
            .output()?;

        let mut combined = String::from_utf8_lossy(&output.stdout).into_owned();
        if !output.stderr.is_empty() {
            combined.push_str(&String::from_utf8_lossy(&output.stderr));
        }

        if !output.status.success() {
            return Err(SandboxError::GitInitFailed(combined));
        }
        Ok(combined)
    }

    /// Removes a directory ONLY after canonicalize confirms it lives strictly inside `self.root`.
    pub fn safe_remove(&self, target: &Path) -> Result<(), SandboxError> {
        if !target.exists() {
            return Ok(());
        }
        let canonical = fs::canonicalize(target)?;
        if !canonical.starts_with(&self.root) || canonical == self.root {
            return Err(SandboxError::PathEscape(
                canonical.display().to_string(),
                self.root.display().to_string(),
            ));
        }
        fs::remove_dir_all(canonical)?;
        Ok(())
    }

    /// Ensures `path` resolves inside `base_dir` (which itself must be inside `self.root`).
    pub fn resolve_safe_path(&self, base_dir: &Path, rel_path: &str) -> Result<PathBuf, SandboxError> {
        let rel = Path::new(rel_path);
        if rel.is_absolute()
            || rel
                .components()
                .any(|c| matches!(c, std::path::Component::ParentDir | std::path::Component::RootDir | std::path::Component::Prefix(_)))
        {
            return Err(SandboxError::PathEscape(
                rel_path.to_string(),
                base_dir.display().to_string(),
            ));
        }
        let canonical_base = fs::canonicalize(base_dir)?;
        if !canonical_base.starts_with(&self.root) {
            return Err(SandboxError::PathEscape(
                canonical_base.display().to_string(),
                self.root.display().to_string(),
            ));
        }
        Ok(canonical_base.join(rel))
    }

    /// Clones a local sibling repo inside the sandbox (`origin` -> `yours`).
    pub fn clone_local_repo(
        &self,
        sandbox_dir: &Path,
        from_subdir: &str,
        to_subdir: &str,
    ) -> Result<(), SandboxError> {
        let canonical_sandbox = fs::canonicalize(sandbox_dir)?;
        if !canonical_sandbox.starts_with(&self.root) {
            return Err(SandboxError::PathEscape(
                canonical_sandbox.display().to_string(),
                self.root.display().to_string(),
            ));
        }
        let from_dir = canonical_sandbox.join(from_subdir);
        let to_dir = canonical_sandbox.join(to_subdir);
        if to_dir.exists() {
            self.safe_remove(&to_dir)?;
        }
        let output = Command::new("git")
            .args([
                "clone",
                from_dir.to_string_lossy().as_ref(),
                to_dir.to_string_lossy().as_ref(),
            ])
            .env("HOME", canonical_sandbox.join("home"))
            .env("GIT_CONFIG_GLOBAL", canonical_sandbox.join("gitconfig"))
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_TERMINAL_PROMPT", "0")
            .output()?;
        if !output.status.success() {
            return Err(SandboxError::GitInitFailed(
                String::from_utf8_lossy(&output.stderr).into_owned(),
            ));
        }
        Ok(())
    }

    /// Configures a non-bare sandbox repository (`origin`, `upstream`, etc.) to accept real
    /// `git push`, `git push --force-with-lease`, and `git push --force` cleanly onto checked-out
    /// branches without failing `receive.denyCurrentBranch`.
    pub fn allow_push_to_checked_out_branch(
        &self,
        sandbox_dir: &Path,
        repo_subdir: &str,
    ) -> Result<(), SandboxError> {
        self.run_isolated_git(
            sandbox_dir,
            repo_subdir,
            &["config", "receive.denyCurrentBranch", "updateInstead"],
        )?;
        Ok(())
    }

    /// Wires a local sibling repository as a named Git remote inside `target_subdir`
    /// (e.g. `git remote add upstream ../upstream` inside `yours`). If the remote already exists,
    /// updates its URL to point to the sibling repo cleanly.
    pub fn wire_sibling_remote(
        &self,
        sandbox_dir: &Path,
        target_subdir: &str,
        remote_name: &str,
        remote_subdir: &str,
    ) -> Result<(), SandboxError> {
        let canonical_sandbox = fs::canonicalize(sandbox_dir)?;
        if !canonical_sandbox.starts_with(&self.root) {
            return Err(SandboxError::PathEscape(
                canonical_sandbox.display().to_string(),
                self.root.display().to_string(),
            ));
        }
        let remote_dir = canonical_sandbox.join(remote_subdir);
        let remote_url = remote_dir.to_string_lossy().into_owned();
        if self
            .run_isolated_git(
                sandbox_dir,
                target_subdir,
                &["remote", "get-url", remote_name],
            )
            .is_ok()
        {
            self.run_isolated_git(
                sandbox_dir,
                target_subdir,
                &["remote", "set-url", remote_name, &remote_url],
            )?;
        } else {
            self.run_isolated_git(
                sandbox_dir,
                target_subdir,
                &["remote", "add", remote_name, &remote_url],
            )?;
        }
        Ok(())
    }

    /// Safely appends a single `.gitignore` rule pattern to `repo_dir/.gitignore` (deduplicating
    /// if already present) and returns a `PtyExecOutput` echoing the equivalent shell command.
    pub fn append_gitignore_rule(
        &self,
        sandbox_dir: &Path,
        repo_dir: &Path,
        pattern: &str,
    ) -> Result<PtyExecOutput, SandboxError> {
        let canonical_sandbox = fs::canonicalize(sandbox_dir)?;
        if !canonical_sandbox.starts_with(&self.root) {
            return Err(SandboxError::PathEscape(
                canonical_sandbox.display().to_string(),
                self.root.display().to_string(),
            ));
        }
        let trimmed = pattern.trim();
        if trimmed.is_empty() || trimmed.contains('\n') || trimmed.contains('\r') {
            return Err(SandboxError::GitInitFailed(format!(
                "invalid .gitignore rule pattern: '{pattern}'"
            )));
        }
        let target = self.resolve_safe_path(repo_dir, ".gitignore")?;
        let existing = if target.exists() {
            fs::read_to_string(&target)?
        } else {
            String::new()
        };

        let already_exists = existing.lines().any(|l| l.trim() == trimmed);
        let cmd_text = format!("echo '{trimmed}' >> .gitignore");
        if already_exists {
            let msg = format!("规则 `{trimmed}` 已存在于 .gitignore 中（跳过重复追加）。\n");
            return Ok(PtyExecOutput {
                command: cmd_text,
                exit_code: 0,
                screen_text: msg.clone(),
                raw_ansi: msg,
            });
        }

        let mut updated = existing;
        if !updated.is_empty() && !updated.ends_with('\n') {
            updated.push('\n');
        }
        updated.push_str(trimmed);
        updated.push('\n');
        fs::write(&target, updated)?;

        let msg = format!("已写入 .gitignore 规则：{trimmed}\n");
        Ok(PtyExecOutput {
            command: cmd_text,
            exit_code: 0,
            screen_text: msg.clone(),
            raw_ansi: msg,
        })
    }

    /// Recursively copies a directory tree inside the sandbox (used for undo snapshots).
    pub fn copy_dir_within_sandbox(&self, src: &Path, dst: &Path) -> Result<(), SandboxError> {
        let canonical_src = fs::canonicalize(src)?;
        if !canonical_src.starts_with(&self.root) {
            return Err(SandboxError::PathEscape(
                canonical_src.display().to_string(),
                self.root.display().to_string(),
            ));
        }
        if dst.exists() {
            self.safe_remove(dst)?;
        }
        if let Some(parent) = dst.parent() {
            fs::create_dir_all(parent)?;
            let canonical_parent = fs::canonicalize(parent)?;
            if !canonical_parent.starts_with(&self.root) {
                return Err(SandboxError::PathEscape(
                    canonical_parent.display().to_string(),
                    self.root.display().to_string(),
                ));
            }
        }
        copy_dir_recursive(&canonical_src, dst)?;
        Ok(())
    }

    /// Executes a declarative encounter script line-by-line without spawning a host shell.
    /// Supports:
    /// - `write <rel_path> "<content>"` (with `\n`, `\t`, `\"`, `\\` escapes)
    /// - `append <rel_path> "<content>"`
    /// - `rm <rel_path>`
    /// - `mkdir <rel_path>`
    /// - `git <args...>`
    pub fn run_script(
        &self,
        sandbox_dir: &Path,
        repo_subdir: &str,
        script: &str,
    ) -> Result<(), SandboxError> {
        let repo_dir = sandbox_dir.join(repo_subdir);
        for raw_line in script.lines() {
            let line = raw_line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let tokens = tokenize_script_line(line)?;
            if tokens.is_empty() {
                continue;
            }
            match tokens[0].as_str() {
                "write" | "append" => {
                    if tokens.len() < 3 {
                        return Err(SandboxError::GitInitFailed(format!(
                            "invalid script line: {line}"
                        )));
                    }
                    let target = self.resolve_safe_path(&repo_dir, &tokens[1])?;
                    if let Some(parent) = target.parent() {
                        fs::create_dir_all(parent)?;
                    }
                    let decoded = unescape_script_str(&tokens[2]);
                    if tokens[0] == "append" && target.exists() {
                        let mut existing = fs::read_to_string(&target)?;
                        existing.push_str(&decoded);
                        fs::write(&target, existing)?;
                    } else {
                        fs::write(&target, decoded)?;
                    }
                }
                "rm" => {
                    if tokens.len() < 2 {
                        continue;
                    }
                    let target = self.resolve_safe_path(&repo_dir, &tokens[1])?;
                    if target.is_dir() {
                        fs::remove_dir_all(&target)?;
                    } else if target.exists() {
                        fs::remove_file(&target)?;
                    }
                }
                "mkdir" => {
                    if tokens.len() < 2 {
                        continue;
                    }
                    let target = self.resolve_safe_path(&repo_dir, &tokens[1])?;
                    fs::create_dir_all(&target)?;
                }
                "git" => {
                    let arg_refs: Vec<&str> = tokens[1..].iter().map(String::as_str).collect();
                    self.run_isolated_git(sandbox_dir, repo_subdir, &arg_refs)?;
                }
                other => {
                    return Err(SandboxError::GitInitFailed(format!(
                        "unsupported encounter script command '{other}' in line: {line}"
                    )));
                }
            }
        }
        Ok(())
    }
}

fn copy_dir_recursive(src: &Path, dst: &Path) -> Result<(), SandboxError> {
    fs::create_dir_all(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let file_type = entry.file_type()?;
        let src_path = entry.path();
        let dst_path = dst.join(entry.file_name());
        if file_type.is_dir() {
            copy_dir_recursive(&src_path, &dst_path)?;
        } else if file_type.is_file() {
            fs::copy(&src_path, &dst_path)?;
        } else if file_type.is_symlink() {
            // Materialize symlink target content if regular file; skip dangling symlinks.
            if let Ok(meta) = fs::metadata(&src_path)
                && meta.is_file()
            {
                fs::copy(&src_path, &dst_path)?;
            }
        }
    }
    Ok(())
}

fn tokenize_script_line(line: &str) -> Result<Vec<String>, SandboxError> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    let mut in_single = false;
    let mut in_double = false;
    let mut chars = line.chars().peekable();
    let mut had_token = false;

    while let Some(c) = chars.next() {
        match c {
            '\'' if !in_double => {
                in_single = !in_single;
                had_token = true;
            }
            '"' if !in_single => {
                in_double = !in_double;
                had_token = true;
            }
            '\\' if in_double => {
                if let Some(next) = chars.next() {
                    current.push('\\');
                    current.push(next);
                }
            }
            ch if ch.is_whitespace() && !in_single && !in_double => {
                if had_token || !current.is_empty() {
                    tokens.push(std::mem::take(&mut current));
                    had_token = false;
                }
            }
            ch => {
                current.push(ch);
                had_token = true;
            }
        }
    }

    if in_single || in_double {
        return Err(SandboxError::GitInitFailed(format!(
            "unterminated quote in script line: {line}"
        )));
    }
    if had_token || !current.is_empty() {
        tokens.push(current);
    }
    Ok(tokens)
}

fn unescape_script_str(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut chars = raw.chars();
    while let Some(c) = chars.next() {
        if c == '\\' {
            match chars.next() {
                Some('n') => out.push('\n'),
                Some('r') => out.push('\r'),
                Some('t') => out.push('\t'),
                Some('"') => out.push('"'),
                Some('\\') => out.push('\\'),
                Some(other) => {
                    out.push('\\');
                    out.push(other);
                }
                None => out.push('\\'),
            }
        } else {
            out.push(c);
        }
    }
    out
}
