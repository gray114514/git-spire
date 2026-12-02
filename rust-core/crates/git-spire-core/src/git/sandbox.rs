use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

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
            "[user]\n\tname = you\n\temail = you@git-spire.local\n[init]\n\tdefaultBranch = main\n[advice]\n\tdetachedHead = false\n",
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
}
