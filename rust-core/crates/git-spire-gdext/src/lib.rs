use std::fs;
use std::path::PathBuf;
use std::process::Command;
use std::sync::mpsc::{self, Receiver};
use std::thread;

use git_spire_core::{
    LayoutConfig, PtyExecOutput, PtyRunner, RepoSnapshot, SandboxManager, read_repo_snapshot,
};
use godot::prelude::*;

struct GitSpireExtension;

#[gdextension]
unsafe impl ExtensionLibrary for GitSpireExtension {}

enum WorkerEvent {
    SnapshotReady(Result<RepoSnapshot, String>),
    CommandFinished(Result<PtyExecOutput, String>),
}

/// Asynchronous GDExtension bridge exposing zero-fork `gix` snapshots and real PTY command
/// execution to Godot 4 without EVER blocking the main render thread.
#[derive(GodotClass)]
#[class(base=Node)]
pub struct GitSpireBridge {
    base: Base<Node>,
    sandbox_root: Option<PathBuf>,
    sandbox_dir: Option<PathBuf>,
    repo_dir: Option<PathBuf>,
    rx: Option<Receiver<WorkerEvent>>,
    tx: Option<mpsc::Sender<WorkerEvent>>,
}

#[godot_api]
impl INode for GitSpireBridge {
    fn init(base: Base<Node>) -> Self {
        let (tx, rx) = mpsc::channel();
        Self {
            base,
            sandbox_root: None,
            sandbox_dir: None,
            repo_dir: None,
            rx: Some(rx),
            tx: Some(tx),
        }
    }

    fn ready(&mut self) {
        // Polling only drains non-blocking channel results; stays idle-friendly under low_processor_mode.
        self.base_mut().set_process(true);
    }

    fn process(&mut self, _delta: f64) {
        let mut events = Vec::new();
        if let Some(rx) = &self.rx {
            while let Ok(ev) = rx.try_recv() {
                events.push(ev);
            }
        }

        for ev in events {
            match ev {
                WorkerEvent::SnapshotReady(Ok(snap)) => {
                    if let Ok(json) = serde_json::to_string(&snap) {
                        self.base_mut()
                            .emit_signal("snapshot_ready", &[GString::from(&json).to_variant()]);
                    }
                }
                WorkerEvent::SnapshotReady(Err(err)) => {
                    self.base_mut()
                        .emit_signal("bridge_error", &[GString::from(&err).to_variant()]);
                }
                WorkerEvent::CommandFinished(Ok(output)) => {
                    if let Ok(json) = serde_json::to_string(&output) {
                        self.base_mut()
                            .emit_signal("command_finished", &[GString::from(&json).to_variant()]);
                    }
                    // Immediately trigger a fresh zero-fork snapshot after every command.
                    self.request_snapshot();
                }
                WorkerEvent::CommandFinished(Err(err)) => {
                    self.base_mut()
                        .emit_signal("bridge_error", &[GString::from(&err).to_variant()]);
                }
            }
        }
    }
}

#[godot_api]
impl GitSpireBridge {
    #[signal]
    fn snapshot_ready(snapshot_json: GString);

    #[signal]
    fn command_finished(output_json: GString);

    #[signal]
    fn bridge_error(message: GString);

    /// Initializes the Phase 0 / Act 2 demo encounter sandbox (isolated origin + yours repos)
    /// and emits `snapshot_ready` asynchronously.
    #[func]
    pub fn init_demo_sandbox(&mut self, base_dir: GString) -> GString {
        let root_path = PathBuf::from(base_dir.to_string());
        let manager = match SandboxManager::new(root_path.clone()) {
            Ok(m) => m,
            Err(e) => {
                let msg = format!("sandbox init failed: {e}");
                self.base_mut()
                    .emit_signal("bridge_error", &[GString::from(&msg).to_variant()]);
                return GString::new();
            }
        };

        match setup_act2_demo_repos(&manager) {
            Ok((sandbox_dir, repo_dir)) => {
                self.sandbox_root = Some(root_path);
                self.sandbox_dir = Some(sandbox_dir);
                self.repo_dir = Some(repo_dir.clone());
                self.request_snapshot();
                GString::from(&repo_dir.display().to_string())
            }
            Err(e) => {
                self.base_mut()
                    .emit_signal("bridge_error", &[GString::from(&e).to_variant()]);
                GString::new()
            }
        }
    }

    /// Reads the current sandbox repository on a background thread (0 main-thread I/O).
    #[func]
    pub fn request_snapshot(&self) {
        let (Some(repo_dir), Some(tx)) = (self.repo_dir.clone(), self.tx.clone()) else {
            return;
        };
        thread::spawn(move || {
            let res = read_repo_snapshot(&repo_dir, "yours", 200, LayoutConfig::default())
                .map_err(|e| e.to_string());
            let _ = tx.send(WorkerEvent::SnapshotReady(res));
        });
    }

    /// Runs a real command in the sandboxed PTY on a background thread and emits `command_finished`.
    #[func]
    pub fn run_command_async(&self, command_line: GString) {
        let (Some(sandbox_dir), Some(repo_dir), Some(tx)) = (
            self.sandbox_dir.clone(),
            self.repo_dir.clone(),
            self.tx.clone(),
        ) else {
            return;
        };
        let cmd = command_line.to_string();
        thread::spawn(move || {
            let runner = PtyRunner::new(sandbox_dir, repo_dir);
            let res = runner.run_command_line(&cmd).map_err(|e| e.to_string());
            let _ = tx.send(WorkerEvent::CommandFinished(res));
        });
    }
}

fn setup_act2_demo_repos(manager: &SandboxManager) -> Result<(PathBuf, PathBuf), String> {
    let dir = manager
        .create_encounter_sandbox("act2_hotfix_beast")
        .map_err(|e| e.to_string())?;
    let origin = dir.join("origin");
    fs::create_dir_all(&origin).map_err(|e| e.to_string())?;

    manager
        .run_isolated_git(&dir, "origin", &["init", "-b", "main"])
        .map_err(|e| e.to_string())?;
    fs::write(origin.join("auth.ts"), "export const auth = \"v1\";\n")
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "origin", &["add", "."])
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "origin", &["commit", "-m", "init"])
        .map_err(|e| e.to_string())?;

    fs::write(origin.join("router.ts"), "export const router = \"v1\";\n")
        .map_err(|e| e.to_string())?;
    fs::write(origin.join("config.toml"), "env = \"prod\"\n").map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "origin", &["add", "."])
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "origin", &["commit", "-m", "v1.0"])
        .map_err(|e| e.to_string())?;

    let yours = dir.join("yours");
    fs::remove_dir_all(&yours).map_err(|e| e.to_string())?;
    let out = Command::new("git")
        .args(["clone", origin.to_str().unwrap(), yours.to_str().unwrap()])
        .env("HOME", dir.join("home"))
        .env("GIT_CONFIG_GLOBAL", dir.join("gitconfig"))
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .output()
        .map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).into_owned());
    }

    // Create a reflog ghost commit then reset back so the ghost rail is populated immediately.
    manager
        .run_isolated_git(&dir, "yours", &["switch", "-c", "feat/auth"])
        .map_err(|e| e.to_string())?;
    fs::write(yours.join("scratch.ts"), "export const abandoned = true;\n")
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "yours", &["add", "."])
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "yours", &["commit", "-m", "abandoned attempt"])
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "yours", &["reset", "--hard", "HEAD~1"])
        .map_err(|e| e.to_string())?;

    fs::write(yours.join("auth.ts"), "export const auth = \"oauth2\";\n")
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "yours", &["add", "."])
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "yours", &["commit", "-m", "add oauth"])
        .map_err(|e| e.to_string())?;

    fs::write(
        yours.join("auth.ts"),
        "export const auth = \"oauth2\";\nexport const guard = true;\n",
    )
    .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "yours", &["add", "."])
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "yours", &["commit", "-m", "token guard"])
        .map_err(|e| e.to_string())?;

    // Teammate advances origin/main.
    fs::write(origin.join("router.ts"), "export const router = \"v1.1\";\n")
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "origin", &["add", "."])
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "origin", &["commit", "-m", "router fix"])
        .map_err(|e| e.to_string())?;

    fs::write(origin.join("auth.ts"), "export const auth = \"hotfix\";\n")
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "origin", &["add", "."])
        .map_err(|e| e.to_string())?;
    manager
        .run_isolated_git(&dir, "origin", &["commit", "-m", "urgent hotfix"])
        .map_err(|e| e.to_string())?;

    manager
        .run_isolated_git(&dir, "yours", &["fetch", "origin"])
        .map_err(|e| e.to_string())?;

    fs::write(yours.join(".gitignore"), "*.log\n").map_err(|e| e.to_string())?;
    fs::write(yours.join("debug.log"), "debug trace\n").map_err(|e| e.to_string())?;
    fs::write(yours.join("ui.ts"), "export const ui = true;\n").map_err(|e| e.to_string())?;

    Ok((dir, yours))
}
