use std::io::Read;
use std::num::NonZeroU16;
use std::path::{Path, PathBuf};
use portable_pty::{CommandBuilder, PtySize, native_pty_system};
use serde::{Deserialize, Serialize};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum PtyError {
    #[error("empty command")]
    EmptyCommand,
    #[error("blocked unsafe command '{0}': only git and sandboxed file utilities are permitted")]
    BlockedCommand(String),
    #[error("blocked path escape argument '{0}'")]
    PathEscape(String),
    #[error("pty runtime error: {0}")]
    Runtime(String),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PtyExecOutput {
    pub command: String,
    pub exit_code: i32,
    /// Rendered plain terminal lines from the `vt100` screen buffer.
    pub screen_text: String,
    /// Raw ANSI byte output converted lossily to UTF-8.
    pub raw_ansi: String,
}

const ALLOWED_COMMANDS: &[&str] = &[
    "git", "ls", "cat", "echo", "touch", "mv", "rm", "mkdir", "pwd", "head", "tail",
];

/// Runs real commands inside a `portable-pty` + `vt100` virtual terminal with strict
/// sandbox environment isolation and command allowlisting (per design plan §9).
#[derive(Debug, Clone)]
pub struct PtyRunner {
    sandbox_dir: PathBuf,
    repo_dir: PathBuf,
    rows: u16,
    cols: u16,
}

impl PtyRunner {
    pub fn new(sandbox_dir: PathBuf, repo_dir: PathBuf) -> Self {
        Self {
            sandbox_dir,
            repo_dir,
            rows: 24,
            cols: 110,
        }
    }

    pub fn with_size(mut self, rows: u16, cols: u16) -> Self {
        self.rows = rows;
        self.cols = cols;
        self
    }

    pub fn repo_dir(&self) -> &Path {
        &self.repo_dir
    }

    /// Parses and executes a single command line in a real PTY, feeding all output through
    /// `vt100::Parser` so interactive/colored Git output is accurately captured.
    pub fn run_command_line(&self, line: &str) -> Result<PtyExecOutput, PtyError> {
        let tokens = split_shell_tokens(line)?;
        if tokens.is_empty() {
            return Err(PtyError::EmptyCommand);
        }

        let program = &tokens[0];
        if !ALLOWED_COMMANDS.contains(&program.as_str()) {
            return Err(PtyError::BlockedCommand(program.clone()));
        }

        // Prevent accessing parent directories or host absolute paths outside the sandbox.
        let is_git_worktree =
            program == "git" && tokens.get(1).is_some_and(|s| s == "worktree");
        let is_git_remote_add = program == "git"
            && tokens.get(1).is_some_and(|s| s == "remote")
            && tokens.get(2).is_some_and(|s| matches!(s.as_str(), "add" | "set-url"));
        for arg in &tokens[1..] {
            if is_disallowed_path_arg(arg)
                && !(is_git_worktree && is_safe_sandbox_worktree_arg(arg))
                && !(is_git_remote_add && is_safe_sandbox_remote_arg(arg))
            {
                return Err(PtyError::PathEscape(arg.clone()));
            }
        }
        let pty_system = native_pty_system();
        let pair = pty_system
            .openpty(PtySize {
                rows: self.rows,
                cols: self.cols,
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|e| PtyError::Runtime(format!("openpty failed: {e}")))?;

        let mut cmd = CommandBuilder::new(program);
        for arg in &tokens[1..] {
            cmd.arg(arg);
        }
        cmd.cwd(&self.repo_dir);
        cmd.env("HOME", self.sandbox_dir.join("home"));
        cmd.env("GIT_CONFIG_GLOBAL", self.sandbox_dir.join("gitconfig"));
        cmd.env("GIT_CONFIG_NOSYSTEM", "1");
        cmd.env("GIT_TERMINAL_PROMPT", "0");
        cmd.env("GIT_EDITOR", "true");
        cmd.env("GIT_SEQUENCE_EDITOR", "true");
        cmd.env("GIT_PAGER", "cat");
        cmd.env("TERM", "xterm-256color");
        cmd.env("CLICOLOR_FORCE", "1");

        let mut child = pair
            .slave
            .spawn_command(cmd)
            .map_err(|e| PtyError::Runtime(format!("spawn_command failed: {e}")))?;

        // Drop slave in parent so reader receives clean EOF once child exits.
        drop(pair.slave);

        let mut reader = pair
            .master
            .try_clone_reader()
            .map_err(|e| PtyError::Runtime(format!("clone reader failed: {e}")))?;

        // Drop master write handle once cloned so child stdin doesn't block waiting for input.
        drop(pair.master);

        let mut raw_bytes = Vec::new();
        let mut buf = [0u8; 4096];
        loop {
            match reader.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => raw_bytes.extend_from_slice(&buf[..n]),
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                // On macOS, PTY master returns EIO once the slave side closes.
                Err(e) if e.raw_os_error() == Some(5) => break,
                Err(e) => return Err(PtyError::Runtime(format!("pty read failed: {e}"))),
            }
        }

        let status = child
            .wait()
            .map_err(|e| PtyError::Runtime(format!("wait failed: {e}")))?;
        let exit_code = status.exit_code() as i32;

        let rows = NonZeroU16::new(self.rows.max(1)).expect("max(1) is non-zero");
        let cols = NonZeroU16::new(self.cols.max(1)).expect("max(1) is non-zero");
        let mut parser = vt100::Parser::new(rows, cols, 1000);
        parser.process(&raw_bytes);
        let screen_text = parser.screen().contents();
        let raw_ansi = String::from_utf8_lossy(&raw_bytes).into_owned();

        Ok(PtyExecOutput {
            command: line.trim().to_string(),
            exit_code,
            screen_text,
            raw_ansi,
        })
    }
}

fn is_disallowed_path_arg(arg: &str) -> bool {
    if arg.starts_with('-') {
        return false;
    }
    if arg.starts_with('/') || arg.starts_with('~') {
        return true;
    }
    // Allow git revision ranges like `main..origin/main` or `HEAD~1`,
    // while blocking filesystem traversal like `../` or `..`.
    if arg == ".." || arg.starts_with("../") || arg.contains("/../") || arg.ends_with("/..") {
        return true;
    }
    false
}

/// Permits single-level sibling worktree paths like `../hotfix` strictly inside the current
/// encounter's sandbox directory (for `git worktree add ../hotfix -b ...` / `remove ../hotfix`),
/// while still blocking escaping above the sandbox or touching reserved sandbox files.
fn is_safe_sandbox_worktree_arg(arg: &str) -> bool {
    let Some(rest) = arg.strip_prefix("../") else {
        return false;
    };
    if rest.is_empty()
        || rest.contains('/')
        || rest.contains('\\')
        || rest == "."
        || rest == ".."
        || matches!(
            rest,
            "home" | "gitconfig" | "origin" | "upstream" | "yours" | ".undo_stack"
        )
    {
        return false;
    }
    rest.chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.'))
}

/// Permits pointing a git remote strictly at sibling sandbox repositories (`../origin` or `../upstream`).
fn is_safe_sandbox_remote_arg(arg: &str) -> bool {
    matches!(arg, "../origin" | "../upstream")
}

/// Minimal quote-aware tokenizer supporting single and double quotes without launching a host shell.
fn split_shell_tokens(input: &str) -> Result<Vec<String>, PtyError> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    let mut in_single = false;
    let mut in_double = false;
    let mut chars = input.chars().peekable();

    while let Some(c) = chars.next() {
        match c {
            '\'' if !in_double => {
                in_single = !in_single;
            }
            '"' if !in_single => {
                in_double = !in_double;
            }
            '\\' if !in_single => {
                if let Some(next) = chars.next() {
                    current.push(next);
                }
            }
            ch if ch.is_whitespace() && !in_single && !in_double => {
                if !current.is_empty() {
                    tokens.push(std::mem::take(&mut current));
                }
            }
            ch => current.push(ch),
        }
    }

    if in_single || in_double {
        return Err(PtyError::Runtime("unterminated quote in command".to_string()));
    }
    if !current.is_empty() {
        tokens.push(current);
    }
    Ok(tokens)
}
