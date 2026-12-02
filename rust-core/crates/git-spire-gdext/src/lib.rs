use std::fs;
use std::path::PathBuf;
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use git_spire_core::{
    BattleEngine, BattleStateView, CardTargetPreview, ConflictFileData, FileDiffData, LayoutConfig,
    PtyExecOutput, PtyRunner, RepoSnapshot, SandboxManager, complete_input, compute_file_hunks,
    parse_conflict_file, read_repo_snapshot,
};
use godot::prelude::*;
use notify::{Event, RecommendedWatcher, RecursiveMode, Watcher};

struct GitSpireExtension;

#[gdextension]
unsafe impl ExtensionLibrary for GitSpireExtension {}

enum WorkerEvent {
    SnapshotReady(Result<RepoSnapshot, String>),
    BattleStateChanged(BattleStateView),
    CommandFinished {
        result: Result<PtyExecOutput, String>,
        auto_snapshot: bool,
    },
    ConflictDataReady(Result<ConflictFileData, String>),
    DiffDataReady(Result<FileDiffData, String>),
    BridgeError(String),
}

struct FsWatcherHandle {
    _watcher: RecommendedWatcher,
    stop_flag: Arc<AtomicBool>,
}

impl Drop for FsWatcherHandle {
    fn drop(&mut self) {
        self.stop_flag.store(true, Ordering::Relaxed);
    }
}

/// Asynchronous GDExtension bridge exposing zero-fork `gix` snapshots, full `BattleEngine`,
/// conflict/diff parsers, 0ms Tab completion, real PTY execution, and 30ms debounced filesystem
/// watching to Godot 4 without EVER blocking the main render thread.
#[derive(GodotClass)]
#[class(base=Node)]
pub struct GitSpireBridge {
    base: Base<Node>,
    sandbox_root: Option<PathBuf>,
    sandbox_dir: Option<PathBuf>,
    repo_dir: Option<PathBuf>,
    engine: Option<Arc<Mutex<BattleEngine>>>,
    last_snapshot: Arc<Mutex<Option<RepoSnapshot>>>,
    watcher: Option<FsWatcherHandle>,
    rx: Option<Receiver<WorkerEvent>>,
    tx: Option<Sender<WorkerEvent>>,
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
            engine: None,
            last_snapshot: Arc::new(Mutex::new(None)),
            watcher: None,
            rx: Some(rx),
            tx: Some(tx),
        }
    }

    fn ready(&mut self) {
        // Polling only drains non-blocking channel results; stays idle-friendly under low_processor_mode.
        self.base_mut().set_process(true);
    }

    fn exit_tree(&mut self) {
        self.watcher = None;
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
                    if let Ok(mut guard) = self.last_snapshot.lock() {
                        *guard = Some(snap.clone());
                    }
                    if let Ok(json) = serde_json::to_string(&snap) {
                        self.base_mut()
                            .emit_signal("snapshot_ready", &[GString::from(&json).to_variant()]);
                    }
                }
                WorkerEvent::SnapshotReady(Err(err)) => {
                    self.emit_error(&err);
                }
                WorkerEvent::BattleStateChanged(state) => {
                    if let Ok(json) = serde_json::to_string(&state) {
                        self.base_mut().emit_signal(
                            "battle_state_changed",
                            &[GString::from(&json).to_variant()],
                        );
                    }
                }
                WorkerEvent::CommandFinished {
                    result: Ok(output),
                    auto_snapshot,
                } => {
                    if let Ok(json) = serde_json::to_string(&output) {
                        self.base_mut()
                            .emit_signal("command_finished", &[GString::from(&json).to_variant()]);
                    }
                    if auto_snapshot {
                        self.request_snapshot();
                    }
                }
                WorkerEvent::CommandFinished {
                    result: Err(err), ..
                } => {
                    self.emit_error(&err);
                }
                WorkerEvent::ConflictDataReady(Ok(data)) => {
                    if let Ok(json) = serde_json::to_string(&data) {
                        self.base_mut().emit_signal(
                            "conflict_data_ready",
                            &[GString::from(&json).to_variant()],
                        );
                    }
                }
                WorkerEvent::ConflictDataReady(Err(err)) => {
                    self.emit_error(&err);
                }
                WorkerEvent::DiffDataReady(Ok(data)) => {
                    if let Ok(json) = serde_json::to_string(&data) {
                        self.base_mut()
                            .emit_signal("diff_data_ready", &[GString::from(&json).to_variant()]);
                    }
                }
                WorkerEvent::DiffDataReady(Err(err)) => {
                    self.emit_error(&err);
                }
                WorkerEvent::BridgeError(err) => {
                    self.emit_error(&err);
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
    fn battle_state_changed(state_json: GString);

    #[signal]
    fn command_finished(output_json: GString);

    #[signal]
    fn conflict_data_ready(conflict_json: GString);

    #[signal]
    fn diff_data_ready(diff_json: GString);

    #[signal]
    fn completions_ready(completions_json: GString);

    #[signal]
    fn bridge_error(message: GString);

    /// Backward-compatible Phase 0 demo sandbox initializer (keeps `test_phase0_ui.gd` green).
    #[func]
    pub fn init_demo_sandbox(&mut self, base_dir: GString) -> GString {
        self.watcher = None;
        self.engine = None;

        let root_path = PathBuf::from(base_dir.to_string());
        let manager = match SandboxManager::new(root_path.clone()) {
            Ok(m) => m,
            Err(e) => {
                self.emit_error(&format!("sandbox init failed: {e}"));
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
                self.emit_error(&e);
                GString::new()
            }
        }
    }

    /// Starts a full Phase 1 TOML-driven encounter with `BattleEngine`, 30ms debounced filesystem
    /// watcher, and initial `snapshot_ready` + `battle_state_changed` signals.
    #[func]
    pub fn start_encounter(
        &mut self,
        base_dir: GString,
        data_dir: GString,
        encounter_id: GString,
        seed: i64,
        pure_cli_mode: bool,
    ) -> GString {
        self.watcher = None;

        let root_path = PathBuf::from(base_dir.to_string());
        let data_path = PathBuf::from(data_dir.to_string());
        let enc_id = encounter_id.to_string();
        let seed_u64 = seed as u64;

        match BattleEngine::start_encounter(&root_path, &data_path, &enc_id, seed_u64, pure_cli_mode)
        {
            Ok(engine) => {
                let sandbox_dir = engine.sandbox_dir().to_path_buf();
                let repo_dir = engine.yours_dir().to_path_buf();
                let initial_snap = engine.snapshot().clone();
                let initial_state = engine.battle_state();

                if let Ok(mut guard) = self.last_snapshot.lock() {
                    *guard = Some(initial_snap.clone());
                }

                let shared_engine = Arc::new(Mutex::new(engine));
                self.sandbox_root = Some(root_path);
                self.sandbox_dir = Some(sandbox_dir);
                self.repo_dir = Some(repo_dir.clone());
                self.engine = Some(Arc::clone(&shared_engine));

                if let Some(tx) = self.tx.clone() {
                    let _ = tx.send(WorkerEvent::SnapshotReady(Ok(initial_snap)));
                    let _ = tx.send(WorkerEvent::BattleStateChanged(initial_state));

                    // Start 30ms debounced filesystem watcher on `yours`.
                    self.watcher = start_debounced_watcher(
                        repo_dir.clone(),
                        Arc::clone(&shared_engine),
                        tx,
                    );
                }

                GString::from(&repo_dir.display().to_string())
            }
            Err(e) => {
                self.emit_error(&format!("start_encounter failed: {e}"));
                GString::new()
            }
        }
    }

    /// Reads the current sandbox repository on a background thread (0 main-thread I/O).
    #[func]
    pub fn request_snapshot(&self) {
        let Some(tx) = self.tx.clone() else {
            return;
        };
        if let Some(engine_arc) = self.engine.clone() {
            thread::spawn(move || match engine_arc.lock() {
                Ok(mut engine) => match engine.refresh_from_repo() {
                    Ok((snap, state)) => {
                        let _ = tx.send(WorkerEvent::SnapshotReady(Ok(snap)));
                        let _ = tx.send(WorkerEvent::BattleStateChanged(state));
                    }
                    Err(e) => {
                        let _ = tx.send(WorkerEvent::SnapshotReady(Err(e.to_string())));
                    }
                },
                Err(_) => {
                    let _ = tx.send(WorkerEvent::BridgeError("engine lock poisoned".to_string()));
                }
            });
            return;
        }

        let Some(repo_dir) = self.repo_dir.clone() else {
            return;
        };
        thread::spawn(move || {
            let res = read_repo_snapshot(&repo_dir, "yours", 200, LayoutConfig::default())
                .map_err(|e| e.to_string());
            let _ = tx.send(WorkerEvent::SnapshotReady(res));
        });
    }

    /// Plays a card from hand asynchronously via `BattleEngine`, executing its real Git command
    /// in PTY and emitting `command_finished`, `snapshot_ready`, and `battle_state_changed`.
    #[func]
    pub fn play_card(&self, instance_id: i64, target_ref: GString) {
        let (Some(engine_arc), Some(tx)) = (self.engine.clone(), self.tx.clone()) else {
            return;
        };
        let target = target_ref.to_string();
        let card_id = instance_id as u64;
        thread::spawn(move || match engine_arc.lock() {
            Ok(mut engine) => match engine.play_card(card_id, &target) {
                Ok(outcome) => {
                    let _ = tx.send(WorkerEvent::CommandFinished {
                        result: Ok(outcome.command_output),
                        auto_snapshot: false,
                    });
                    let _ = tx.send(WorkerEvent::SnapshotReady(Ok(outcome.snapshot)));
                    let _ = tx.send(WorkerEvent::BattleStateChanged(outcome.battle_state));
                }
                Err(e) => {
                    let _ = tx.send(WorkerEvent::BridgeError(e.to_string()));
                }
            },
            Err(_) => {
                let _ = tx.send(WorkerEvent::BridgeError("engine lock poisoned".to_string()));
            }
        });
    }

    /// Runs a real command in the sandboxed PTY on a background thread.
    /// When an encounter is active, routes through `BattleEngine` (AP accounting + pure CLI intact).
    /// When running Phase 0 demo mode (`init_demo_sandbox`), runs directly through `PtyRunner`.
    #[func]
    pub fn run_command_async(&self, command_line: GString) {
        let Some(tx) = self.tx.clone() else {
            return;
        };
        let cmd = command_line.to_string();

        if let Some(engine_arc) = self.engine.clone() {
            thread::spawn(move || match engine_arc.lock() {
                Ok(mut engine) => match engine.run_cli_command(&cmd) {
                    Ok(outcome) => {
                        let _ = tx.send(WorkerEvent::CommandFinished {
                            result: Ok(outcome.command_output),
                            auto_snapshot: false,
                        });
                        let _ = tx.send(WorkerEvent::SnapshotReady(Ok(outcome.snapshot)));
                        let _ = tx.send(WorkerEvent::BattleStateChanged(outcome.battle_state));
                    }
                    Err(e) => {
                        let _ = tx.send(WorkerEvent::BridgeError(e.to_string()));
                    }
                },
                Err(_) => {
                    let _ = tx.send(WorkerEvent::BridgeError("engine lock poisoned".to_string()));
                }
            });
            return;
        }

        let (Some(sandbox_dir), Some(repo_dir)) = (self.sandbox_dir.clone(), self.repo_dir.clone())
        else {
            return;
        };
        thread::spawn(move || {
            let runner = PtyRunner::new(sandbox_dir, repo_dir);
            let res = runner.run_command_line(&cmd).map_err(|e| e.to_string());
            let _ = tx.send(WorkerEvent::CommandFinished {
                result: res,
                auto_snapshot: true,
            });
        });
    }

    /// Ends the player's turn asynchronously (runs AI teammate script on `origin`, applies damage,
    /// refills AP, redraws hand, updates curses & assertions).
    #[func]
    pub fn end_turn(&self) {
        let (Some(engine_arc), Some(tx)) = (self.engine.clone(), self.tx.clone()) else {
            return;
        };
        thread::spawn(move || match engine_arc.lock() {
            Ok(mut engine) => match engine.end_turn() {
                Ok((snap, state)) => {
                    let _ = tx.send(WorkerEvent::SnapshotReady(Ok(snap)));
                    let _ = tx.send(WorkerEvent::BattleStateChanged(state));
                }
                Err(e) => {
                    let _ = tx.send(WorkerEvent::BridgeError(e.to_string()));
                }
            },
            Err(_) => {
                let _ = tx.send(WorkerEvent::BridgeError("engine lock poisoned".to_string()));
            }
        });
    }

    /// Undoes the previous mutating step (when `!pure_cli_mode`), restoring sandbox + battle state.
    #[func]
    pub fn undo_step(&self) {
        let (Some(engine_arc), Some(tx)) = (self.engine.clone(), self.tx.clone()) else {
            return;
        };
        thread::spawn(move || match engine_arc.lock() {
            Ok(mut engine) => match engine.undo_step() {
                Ok((snap, state)) => {
                    let _ = tx.send(WorkerEvent::SnapshotReady(Ok(snap)));
                    let _ = tx.send(WorkerEvent::BattleStateChanged(state));
                }
                Err(e) => {
                    let _ = tx.send(WorkerEvent::BridgeError(e.to_string()));
                }
            },
            Err(_) => {
                let _ = tx.send(WorkerEvent::BridgeError("engine lock poisoned".to_string()));
            }
        });
    }

    /// Parses 3-way conflict blocks for `rel_path` on a worker thread and emits `conflict_data_ready`.
    #[func]
    pub fn request_conflict_file(&self, rel_path: GString) {
        let (Some(repo_dir), Some(tx)) = (self.repo_dir.clone(), self.tx.clone()) else {
            return;
        };
        let path = rel_path.to_string();
        thread::spawn(move || {
            let res = parse_conflict_file(&repo_dir, &path).map_err(|e| e.to_string());
            let _ = tx.send(WorkerEvent::ConflictDataReady(res));
        });
    }

    /// Writes resolved content for a conflicted file, optionally runs real `git add` (0 AP),
    /// purges linked Conflict Curse card, and emits updated signals.
    #[func]
    pub fn resolve_conflict_file(
        &self,
        rel_path: GString,
        resolved_content: GString,
        stage_with_git_add: bool,
    ) {
        let (Some(engine_arc), Some(tx)) = (self.engine.clone(), self.tx.clone()) else {
            return;
        };
        let path = rel_path.to_string();
        let content = resolved_content.to_string();
        thread::spawn(move || match engine_arc.lock() {
            Ok(mut engine) => match engine.resolve_conflict_file(&path, &content, stage_with_git_add)
            {
                Ok((cmd_out, snap, state)) => {
                    if let Some(output) = cmd_out {
                        let _ = tx.send(WorkerEvent::CommandFinished {
                            result: Ok(output),
                            auto_snapshot: false,
                        });
                    }
                    let _ = tx.send(WorkerEvent::SnapshotReady(Ok(snap)));
                    let _ = tx.send(WorkerEvent::BattleStateChanged(state));
                }
                Err(e) => {
                    let _ = tx.send(WorkerEvent::BridgeError(e.to_string()));
                }
            },
            Err(_) => {
                let _ = tx.send(WorkerEvent::BridgeError("engine lock poisoned".to_string()));
            }
        });
    }

    /// Computes pure-Rust unified diff hunks for `rel_path` on a worker thread and emits `diff_data_ready`.
    #[func]
    pub fn request_file_diff(&self, rel_path: GString) {
        let (Some(repo_dir), Some(tx)) = (self.repo_dir.clone(), self.tx.clone()) else {
            return;
        };
        let path = rel_path.to_string();
        thread::spawn(move || {
            let res = compute_file_hunks(&repo_dir, &path).map_err(|e| e.to_string());
            let _ = tx.send(WorkerEvent::DiffDataReady(res));
        });
    }

    /// 0ms in-memory Tab completion against cached `RepoSnapshot`.
    /// Returns JSON array directly AND emits `completions_ready`.
    #[func]
    pub fn request_completions(&mut self, prefix: GString) -> GString {
        let input = prefix.to_string();
        let snap_clone = self
            .last_snapshot
            .lock()
            .ok()
            .and_then(|guard| guard.clone());
        let items = complete_input(&input, snap_clone.as_ref());
        let json = serde_json::to_string(&items).unwrap_or_else(|_| "[]".to_string());
        self.base_mut()
            .emit_signal("completions_ready", &[GString::from(&json).to_variant()]);
        GString::from(&json)
    }

    /// Computes live drag-targeting validation & ghost replay preview for a card in hand.
    #[func]
    pub fn preview_card_target(&self, instance_id: i64, target_oid: GString) -> GString {
        let target = target_oid.to_string();
        let preview = if let Some(engine_arc) = &self.engine {
            if let Ok(engine) = engine_arc.lock() {
                engine.preview_card_target(instance_id as u64, &target)
            } else {
                invalid_preview("engine busy")
            }
        } else {
            invalid_preview("no active encounter")
        };
        let json = serde_json::to_string(&preview).unwrap_or_else(|_| "{}".to_string());
        GString::from(&json)
    }

    fn emit_error(&mut self, msg: &str) {
        self.base_mut()
            .emit_signal("bridge_error", &[GString::from(msg).to_variant()]);
    }
}

fn invalid_preview(reason: &str) -> CardTargetPreview {
    CardTargetPreview {
        valid: false,
        command_preview: String::new(),
        ap_cost: 0,
        preview_mode: "none".to_string(),
        projected_commits: Vec::new(),
        reason: reason.to_string(),
    }
}

/// Starts a 30ms debounced `notify` filesystem watcher on `repo_dir` (`yours/` + `yours/.git/`).
/// External edits to files or `.git` automatically trigger `snapshot_ready` + `battle_state_changed`.
fn start_debounced_watcher(
    repo_dir: PathBuf,
    engine_arc: Arc<Mutex<BattleEngine>>,
    tx: Sender<WorkerEvent>,
) -> Option<FsWatcherHandle> {
    let (fs_tx, fs_rx) = mpsc::channel::<()>();
    let stop_flag = Arc::new(AtomicBool::new(false));
    let stop_clone = Arc::clone(&stop_flag);

    let mut watcher = notify::recommended_watcher(move |res: notify::Result<Event>| {
        if let Ok(event) = res {
            // Ignore pure access/open events so reading snapshots doesn't self-trigger a loop.
            if !matches!(event.kind, notify::EventKind::Access(_)) {
                let _ = fs_tx.send(());
            }
        }
    })
    .ok()?;

    watcher.watch(&repo_dir, RecursiveMode::Recursive).ok()?;

    thread::spawn(move || {
        const DEBOUNCE: Duration = Duration::from_millis(30);
        let mut pending = false;
        let mut last_event = Instant::now();

        while !stop_clone.load(Ordering::Relaxed) {
            match fs_rx.recv_timeout(Duration::from_millis(20)) {
                Ok(()) => {
                    pending = true;
                    last_event = Instant::now();
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    if pending && last_event.elapsed() >= DEBOUNCE {
                        pending = false;
                        // Use try_lock so active play_card / run_cli_command operations aren't doubled.
                        if let Ok(mut engine) = engine_arc.try_lock()
                            && let Ok((snap, state)) = engine.refresh_from_repo()
                        {
                            let _ = tx.send(WorkerEvent::SnapshotReady(Ok(snap)));
                            let _ = tx.send(WorkerEvent::BattleStateChanged(state));
                        }
                    }
                }
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
            }
        }
    });

    Some(FsWatcherHandle {
        _watcher: watcher,
        stop_flag,
    })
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
