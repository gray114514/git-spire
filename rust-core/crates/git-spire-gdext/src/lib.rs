use std::fs;
use std::path::PathBuf;
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use git_spire_core::{
    BattleEngine, BattleStateView, BisectState, CardTargetPreview, ConflictFileData,
    ContentCatalog, FileDiffData, LayoutConfig, PtyExecOutput, PtyRunner, RebaseOp, RebasePlan,
    RepoSnapshot, RepoState, RunState, SandboxManager, SelectNodeOutcome, XRayGraph,
    build_free_sandbox_encounter, build_puzzle_chapters_catalog, build_rebase_plan,
    complete_input, compute_file_hunks, enrich_free_sandbox_from_catalog,
    execute_interactive_rebase, generate_daily_encounter, inspect_local_repo_readonly,
    load_workshop_encounter, parse_conflict_file, read_bisect_state, read_repo_snapshot,
    read_xray_graph, record_puzzle_clear_atomic, scan_workshop_packs, stage_selected_hunks,
};
use godot::prelude::*;
use notify::{Event, RecommendedWatcher, RecursiveMode, Watcher};

struct GitSpireExtension;

#[gdextension]
unsafe impl ExtensionLibrary for GitSpireExtension {}

enum WorkerEvent {
    SnapshotReady(Result<RepoSnapshot, String>),
    BattleStateChanged(Box<BattleStateView>),
    CommandFinished {
        result: Result<PtyExecOutput, String>,
        auto_snapshot: bool,
    },
    ConflictDataReady(Result<ConflictFileData, String>),
    DiffDataReady(Result<FileDiffData, String>),
    XRayGraphReady(Result<XRayGraph, String>),
    RebasePlanReady(Result<RebasePlan, String>),
    BisectStateReady(BisectState),
    LocalRepoReady(Result<(RepoSnapshot, XRayGraph), String>),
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
    run_state: Option<RunState>,
    run_catalog: Option<ContentCatalog>,
    run_save_dir: Option<PathBuf>,
    run_data_dir: Option<PathBuf>,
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
            run_state: None,
            run_catalog: None,
            run_save_dir: None,
            run_data_dir: None,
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
                    let is_bisecting = snap.repo_state == RepoState::Bisecting;
                    if let Ok(mut guard) = self.last_snapshot.lock() {
                        *guard = Some(snap.clone());
                    }
                    if let Ok(json) = serde_json::to_string(&snap) {
                        self.base_mut()
                            .emit_signal("snapshot_ready", &[GString::from(&json).to_variant()]);
                    }
                    if is_bisecting {
                        self.request_bisect_state();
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
                WorkerEvent::XRayGraphReady(Ok(graph)) => {
                    if let Ok(json) = serde_json::to_string(&graph) {
                        self.base_mut().emit_signal(
                            "xray_graph_ready",
                            &[GString::from(&json).to_variant()],
                        );
                    }
                }
                WorkerEvent::XRayGraphReady(Err(err)) => {
                    self.emit_error(&err);
                }
                WorkerEvent::RebasePlanReady(Ok(plan)) => {
                    if let Ok(json) = serde_json::to_string(&plan) {
                        self.base_mut().emit_signal(
                            "rebase_plan_ready",
                            &[GString::from(&json).to_variant()],
                        );
                    }
                }
                WorkerEvent::RebasePlanReady(Err(err)) => {
                    self.emit_error(&err);
                }
                WorkerEvent::BisectStateReady(bisect) => {
                    if let Ok(json) = serde_json::to_string(&bisect) {
                        self.base_mut().emit_signal(
                            "bisect_state_ready",
                            &[GString::from(&json).to_variant()],
                        );
                    }
                }
                WorkerEvent::LocalRepoReady(Ok((snap, xray))) => {
                    if let (Ok(snap_json), Ok(xray_json)) =
                        (serde_json::to_string(&snap), serde_json::to_string(&xray))
                    {
                        self.base_mut().emit_signal(
                            "local_repo_ready",
                            &[
                                GString::from(&snap_json).to_variant(),
                                GString::from(&xray_json).to_variant(),
                            ],
                        );
                    }
                }
                WorkerEvent::LocalRepoReady(Err(err)) => {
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
    fn xray_graph_ready(xray_json: GString);

    #[signal]
    fn rebase_plan_ready(plan_json: GString);

    #[signal]
    fn run_state_changed(run_json: GString);

    #[signal]
    fn bisect_state_ready(bisect_json: GString);

    #[signal]
    fn local_repo_ready(snapshot_json: GString, xray_json: GString);

    #[signal]
    fn workshop_packs_ready(packs_json: GString);

    #[signal]
    fn puzzle_progress_changed(progress_json: GString);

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
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(initial_state)));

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

    /// Convenience entrypoint for Act 0 beginner tutorial lessons (`tut_01_git_add`..`tut_06_first_combat`).
    /// Delegates directly to `start_encounter` with a deterministic tutorial seed and card mode enabled.
    #[func]
    pub fn start_tutorial_lesson(
        &mut self,
        base_dir: GString,
        data_dir: GString,
        lesson_id: GString,
    ) -> GString {
        self.start_encounter(base_dir, data_dir, lesson_id, 20261203, false)
    }

    /// Starts a 4-Chapter Interactive Git & GitHub Puzzle Case from `data_dir/puzzles/{case_id}.toml`.
    /// Enables persistent Tool Dock mode (`is_tool_dock_mode = true`), unlimited Undo/Reset,
    /// step/star tracking, and real-time Classic Trap Diagnostics.
    #[func]
    pub fn start_puzzle_case(
        &mut self,
        base_dir: GString,
        data_dir: GString,
        case_id: GString,
        pure_cli_mode: bool,
    ) -> GString {
        self.watcher = None;

        let root_path = PathBuf::from(base_dir.to_string());
        let data_path = PathBuf::from(data_dir.to_string());
        let cid = case_id.to_string();

        match BattleEngine::start_puzzle_case(&root_path, &data_path, &cid, pure_cli_mode) {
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
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(initial_state)));
                    self.watcher = start_debounced_watcher(
                        repo_dir.clone(),
                        Arc::clone(&shared_engine),
                        tx,
                    );
                }

                GString::from(&repo_dir.display().to_string())
            }
            Err(e) => {
                self.emit_error(&format!("start_puzzle_case failed: {e}"));
                GString::new()
            }
        }
    }

    /// Cleanly re-initializes the active encounter/puzzle sandbox from scratch on a background
    /// thread, emitting fresh `snapshot_ready` + `battle_state_changed`.
    #[func]
    pub fn reset_current_encounter(&self) {
        let (Some(engine_arc), Some(tx)) = (self.engine.clone(), self.tx.clone()) else {
            return;
        };
        thread::spawn(move || match engine_arc.lock() {
            Ok(mut engine) => match engine.reset_current_encounter() {
                Ok((snap, state)) => {
                    let _ = tx.send(WorkerEvent::SnapshotReady(Ok(snap)));
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(state)));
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

    /// Safely appends a rule line to `yours/.gitignore` on a background thread, automatically
    /// evaluating the `gitignore_tracked_trap` diagnostic and emitting `command_finished`,
    /// `snapshot_ready`, and `battle_state_changed`.
    #[func]
    pub fn append_gitignore_rule(&self, pattern: GString) {
        let (Some(engine_arc), Some(tx)) = (self.engine.clone(), self.tx.clone()) else {
            return;
        };
        let pat = pattern.to_string();
        thread::spawn(move || match engine_arc.lock() {
            Ok(mut engine) => match engine.append_gitignore_rule(&pat) {
                Ok((cmd_out, snap, state)) => {
                    let _ = tx.send(WorkerEvent::CommandFinished {
                        result: Ok(cmd_out),
                        auto_snapshot: false,
                    });
                    let _ = tx.send(WorkerEvent::SnapshotReady(Ok(snap)));
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(state)));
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

    /// Returns JSON catalog of all 4 chapters and 25 puzzle cases joined with persistent player
    /// star/step progress from `save_dir/puzzle_progress_v1.json`.
    #[func]
    pub fn list_puzzle_chapters_json(
        &mut self,
        data_dir: GString,
        save_dir: GString,
    ) -> GString {
        let data_path = PathBuf::from(data_dir.to_string());
        let save_path = PathBuf::from(save_dir.to_string());
        match build_puzzle_chapters_catalog(&data_path, &save_path) {
            Ok(catalog) => {
                let json = serde_json::to_string(&catalog).unwrap_or_else(|_| "{}".to_string());
                GString::from(&json)
            }
            Err(e) => {
                self.emit_error(&format!("list_puzzle_chapters_json failed: {e}"));
                GString::from("{\"total_cases\":0,\"completed_cases\":0,\"total_stars\":0,\"max_stars\":0,\"chapters\":[]}")
            }
        }
    }

    /// Atomically saves a puzzle clear to `save_dir/puzzle_progress_v1.json` and emits
    /// `puzzle_progress_changed(progress_json)`.
    #[func]
    pub fn record_puzzle_clear(
        &mut self,
        save_dir: GString,
        case_id: GString,
        steps: i32,
        stars: i32,
        pure_cli: bool,
    ) {
        let save_path = PathBuf::from(save_dir.to_string());
        let cid = case_id.to_string();
        let steps_u32 = steps.max(0) as u32;
        let stars_u32 = stars.clamp(1, 3) as u32;
        match record_puzzle_clear_atomic(&save_path, &cid, steps_u32, stars_u32, pure_cli) {
            Ok(store) => {
                if let Ok(json) = serde_json::to_string(&store) {
                    self.base_mut().emit_signal(
                        "puzzle_progress_changed",
                        &[GString::from(&json).to_variant()],
                    );
                }
            }
            Err(e) => {
                self.emit_error(&format!("record_puzzle_clear failed: {e}"));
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
                        let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(state)));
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
                    let tags = outcome.battle_state.last_event_tags.clone();
                    let _ = tx.send(WorkerEvent::CommandFinished {
                        result: Ok(outcome.command_output),
                        auto_snapshot: false,
                    });
                    let _ = tx.send(WorkerEvent::SnapshotReady(Ok(outcome.snapshot)));
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(outcome.battle_state)));

                    // If an upgraded interactive modal card (`add_patch+` or `rebase+`) was played,
                    // proactively emit `diff_data_ready` or `rebase_plan_ready` so Godot opens the modal.
                    for tag in tags {
                        if let Some(rel_path) = tag.strip_prefix("open_hunk_modal:") {
                            let res =
                                engine.request_file_diff(rel_path).map_err(|e| e.to_string());
                            let _ = tx.send(WorkerEvent::DiffDataReady(res));
                        } else if let Some(base_ref) = tag.strip_prefix("open_rebase_modal:") {
                            let res = engine
                                .request_rebase_plan(base_ref)
                                .map_err(|e| e.to_string());
                            let _ = tx.send(WorkerEvent::RebasePlanReady(res));
                        }
                    }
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
                        let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(outcome.battle_state)));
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
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(state)));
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
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(state)));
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
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(state)));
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


    // ==================== PHASE 2: HUNK STAGING, INTERACTIVE REBASE, X-RAY ====================

    /// Applies only the selected hunk indices (`git add -p`) into Git's real Index on a worker
    /// thread, emitting `command_finished`, `snapshot_ready`, and `battle_state_changed`.
    #[func]
    pub fn stage_selected_hunks(
        &self,
        rel_path: GString,
        selected_hunk_indices: PackedInt32Array,
    ) {
        let Some(tx) = self.tx.clone() else {
            return;
        };
        let path = rel_path.to_string();
        let indices: Vec<usize> = selected_hunk_indices
            .as_slice()
            .iter()
            .filter_map(|&v| usize::try_from(v).ok())
            .collect();

        if let Some(engine_arc) = self.engine.clone() {
            thread::spawn(move || match engine_arc.lock() {
                Ok(mut engine) => match engine.stage_selected_hunks(&path, &indices) {
                    Ok((cmd_out, snap, state)) => {
                        let _ = tx.send(WorkerEvent::CommandFinished {
                            result: Ok(cmd_out),
                            auto_snapshot: false,
                        });
                        let _ = tx.send(WorkerEvent::SnapshotReady(Ok(snap)));
                        let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(state)));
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

        let (Some(root), Some(sandbox_dir), Some(repo_dir)) = (
            self.sandbox_root.clone(),
            self.sandbox_dir.clone(),
            self.repo_dir.clone(),
        ) else {
            return;
        };
        thread::spawn(move || {
            let res = SandboxManager::new(root)
                .map_err(|e| e.to_string())
                .and_then(|mgr| {
                    stage_selected_hunks(&mgr, &sandbox_dir, &repo_dir, &path, &indices)
                        .map_err(|e| e.to_string())
                });
            let _ = tx.send(WorkerEvent::CommandFinished {
                result: res,
                auto_snapshot: true,
            });
        });
    }

    /// Builds the chronological `base_ref..HEAD` interactive rebase commit plan via `gix`
    /// on a background thread and emits `rebase_plan_ready`.
    #[func]
    pub fn request_rebase_plan(&self, base_ref: GString) {
        let (Some(repo_dir), Some(tx)) = (self.repo_dir.clone(), self.tx.clone()) else {
            return;
        };
        let base = base_ref.to_string();
        thread::spawn(move || {
            let res = build_rebase_plan(&repo_dir, &base).map_err(|e| e.to_string());
            let _ = tx.send(WorkerEvent::RebasePlanReady(res));
        });
    }

    /// Executes a REAL `git rebase -i <base_ref>` using deterministic POSIX sequence & message
    /// editor shims strictly inside the sandbox, emitting `command_finished`, `snapshot_ready`,
    /// and `battle_state_changed`.
    #[func]
    pub fn execute_interactive_rebase(&self, base_ref: GString, ops_json: GString) {
        let Some(tx) = self.tx.clone() else {
            return;
        };
        let base = base_ref.to_string();
        let ops: Vec<RebaseOp> = match serde_json::from_str(&ops_json.to_string()) {
            Ok(parsed) => parsed,
            Err(e) => {
                let _ = tx.send(WorkerEvent::BridgeError(format!(
                    "invalid rebase ops_json: {e}"
                )));
                return;
            }
        };

        if let Some(engine_arc) = self.engine.clone() {
            thread::spawn(move || match engine_arc.lock() {
                Ok(mut engine) => match engine.execute_interactive_rebase(&base, &ops) {
                    Ok((cmd_out, snap, state)) => {
                        let _ = tx.send(WorkerEvent::CommandFinished {
                            result: Ok(cmd_out),
                            auto_snapshot: false,
                        });
                        let _ = tx.send(WorkerEvent::SnapshotReady(Ok(snap)));
                        let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(state)));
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

        let (Some(root), Some(sandbox_dir), Some(repo_dir)) = (
            self.sandbox_root.clone(),
            self.sandbox_dir.clone(),
            self.repo_dir.clone(),
        ) else {
            return;
        };
        thread::spawn(move || {
            let res = SandboxManager::new(root)
                .map_err(|e| e.to_string())
                .and_then(|mgr| {
                    execute_interactive_rebase(&mgr, &sandbox_dir, &repo_dir, &base, &ops)
                        .map_err(|e| e.to_string())
                });
            let _ = tx.send(WorkerEvent::CommandFinished {
                result: res,
                auto_snapshot: true,
            });
        });
    }

    /// Traverses `Commit -> Tree -> Blob` objects purely via `gix` (0 forks) on a background
    /// thread and emits `xray_graph_ready`.
    #[func]
    pub fn request_xray_graph(&self, max_commits: i32) {
        let (Some(repo_dir), Some(tx)) = (self.repo_dir.clone(), self.tx.clone()) else {
            return;
        };
        let cap = if max_commits <= 0 {
            16
        } else {
            max_commits as usize
        };
        thread::spawn(move || {
            let res = read_xray_graph(&repo_dir, cap).map_err(|e| e.to_string());
            let _ = tx.send(WorkerEvent::XRayGraphReady(res));
        });
    }

    // ==================== PHASE 2: ROGUELIKE RUN, MAP, REWARDS & SAVES ====================

    /// Starts a fresh seeded roguelike campaign run, persists `save_v1.json` atomically, and
    /// emits `run_state_changed`.
    #[func]
    pub fn start_new_run(&mut self, save_dir: GString, data_dir: GString, act: i32, seed: i64) {
        let save_path = PathBuf::from(save_dir.to_string());
        let data_path = PathBuf::from(data_dir.to_string());
        let act_u32 = act.clamp(1, 3) as u32;
        let seed_u64 = seed as u64;

        let catalog = match ContentCatalog::load_from_dir(&data_path) {
            Ok(c) => c,
            Err(e) => {
                self.emit_error(&format!("load catalog failed: {e}"));
                return;
            }
        };
        let run = match RunState::start_new(&data_path, act_u32, seed_u64) {
            Ok(r) => r,
            Err(e) => {
                self.emit_error(&format!("start_new_run failed: {e}"));
                return;
            }
        };
        if let Err(e) = run.save_atomic(&save_path) {
            self.emit_error(&format!("save run failed: {e}"));
            return;
        }

        self.watcher = None;
        self.engine = None;
        self.run_save_dir = Some(save_path);
        self.run_data_dir = Some(data_path);
        self.run_catalog = Some(catalog);
        self.run_state = Some(run);
        self.emit_run_state_now();
    }

    /// Loads an existing versioned `save_v1.json` (with `.bak` fallback) and emits `run_state_changed`.
    #[func]
    pub fn load_run(&mut self, save_dir: GString, data_dir: GString) -> bool {
        let save_path = PathBuf::from(save_dir.to_string());
        let data_path = PathBuf::from(data_dir.to_string());

        let catalog = match ContentCatalog::load_from_dir(&data_path) {
            Ok(c) => c,
            Err(e) => {
                self.emit_error(&format!("load catalog failed: {e}"));
                return false;
            }
        };
        match RunState::load_atomic(&save_path) {
            Ok(run) => {
                self.watcher = None;
                self.engine = None;
                self.run_save_dir = Some(save_path);
                self.run_data_dir = Some(data_path);
                self.run_catalog = Some(catalog);
                self.run_state = Some(run);
                self.emit_run_state_now();
                true
            }
            Err(e) => {
                self.emit_error(&format!("load_run failed: {e}"));
                false
            }
        }
    }

    /// Returns `true` if a loadable run save exists in `save_dir`.
    #[func]
    pub fn has_saved_run(&self, save_dir: GString) -> bool {
        RunState::has_saved_run(&PathBuf::from(save_dir.to_string()))
    }

    /// Validates reachability of `node_id` on the Spire map, advances run state, saves atomically,
    /// and either starts the battle encounter (emitting `snapshot_ready` + `battle_state_changed`
    /// + `run_state_changed`) or opens a campfire/shop/event modal (`run_state_changed`).
    #[func]
    pub fn select_map_node(&mut self, node_id: GString, pure_cli_mode: bool) {
        let nid = node_id.to_string();
        let (Some(run), Some(catalog), Some(save_dir), Some(data_dir)) = (
            self.run_state.as_mut(),
            self.run_catalog.as_ref(),
            self.run_save_dir.clone(),
            self.run_data_dir.clone(),
        ) else {
            self.emit_error("no active run; call start_new_run or load_run first");
            return;
        };

        let outcome = match run.select_map_node(catalog, &nid, pure_cli_mode) {
            Ok(out) => out,
            Err(e) => {
                self.emit_error(&format!("select_map_node failed: {e}"));
                return;
            }
        };

        if let Err(e) = run.save_atomic(&save_dir) {
            self.emit_error(&format!("save run failed: {e}"));
            return;
        }

        let battle_params = match outcome {
            SelectNodeOutcome::StartBattle {
                encounter_id,
                battle_seed,
                pure_cli_mode,
            } => Some((
                encounter_id,
                battle_seed,
                pure_cli_mode,
                run.deck.clone(),
                run.relics.clone(),
                run.hp,
                run.max_hp,
            )),
            SelectNodeOutcome::NodeModalOpened { .. } => None,
        };

        if let Some((enc_id, battle_seed, cli_mode, deck, relics, hp, max_hp)) = battle_params {
            let sandbox_root = save_dir.join("sandboxes");
            self.start_battle_from_run(
                sandbox_root,
                data_dir,
                &enc_id,
                battle_seed,
                cli_mode,
                &deck,
                &relics,
                hp,
                max_hp,
            );
        }

        self.emit_run_state_now();
    }

    /// Concludes the current battle inside the active run, generates card/relic/token/Pure-CLI
    /// rewards, saves atomically, and emits `run_state_changed`.
    #[func]
    pub fn complete_battle_in_run(
        &mut self,
        victory: bool,
        remaining_hp: i32,
        pure_cli_master: bool,
    ) {
        self.watcher = None;
        let (Some(run), Some(catalog), Some(save_dir)) = (
            self.run_state.as_mut(),
            self.run_catalog.as_ref(),
            self.run_save_dir.clone(),
        ) else {
            self.emit_error("no active run");
            return;
        };

        if let Err(e) = run.complete_battle(catalog, victory, remaining_hp, pure_cli_master) {
            self.emit_error(&format!("complete_battle_in_run failed: {e}"));
            return;
        }
        if let Err(e) = run.save_atomic(&save_dir) {
            self.emit_error(&format!("save run failed: {e}"));
            return;
        }
        self.emit_run_state_now();
    }

    /// Claims a reward card (`card_id`) or skips card reward (`""`), saves, and emits `run_state_changed`.
    #[func]
    pub fn claim_card_reward(&mut self, card_id: GString) {
        let cid = card_id.to_string();
        let (Some(run), Some(catalog), Some(save_dir)) = (
            self.run_state.as_mut(),
            self.run_catalog.as_ref(),
            self.run_save_dir.clone(),
        ) else {
            self.emit_error("no active run");
            return;
        };
        if let Err(e) = run.claim_card_reward(catalog, &cid) {
            self.emit_error(&format!("claim_card_reward failed: {e}"));
            return;
        }
        if let Err(e) = run.save_atomic(&save_dir) {
            self.emit_error(&format!("save run failed: {e}"));
            return;
        }
        self.emit_run_state_now();
    }

    /// Claims the offered relic reward (`relic_id`) or skips (`""`), saves, and emits `run_state_changed`.
    #[func]
    pub fn claim_relic_reward(&mut self, relic_id: GString) {
        let rid = relic_id.to_string();
        let (Some(run), Some(catalog), Some(save_dir)) = (
            self.run_state.as_mut(),
            self.run_catalog.as_ref(),
            self.run_save_dir.clone(),
        ) else {
            self.emit_error("no active run");
            return;
        };
        if let Err(e) = run.claim_relic_reward(catalog, &rid) {
            self.emit_error(&format!("claim_relic_reward failed: {e}"));
            return;
        }
        if let Err(e) = run.save_atomic(&save_dir) {
            self.emit_error(&format!("save run failed: {e}"));
            return;
        }
        self.emit_run_state_now();
    }

    /// Applies a campfire action (`"upgrade"` | `"remove"` | `"rest"` | `"leave"`), saves, and emits `run_state_changed`.
    #[func]
    pub fn campfire_action(&mut self, action: GString, card_instance_id: i64) {
        let act = action.to_string();
        let cid = card_instance_id.max(0) as u64;
        let (Some(run), Some(catalog), Some(save_dir)) = (
            self.run_state.as_mut(),
            self.run_catalog.as_ref(),
            self.run_save_dir.clone(),
        ) else {
            self.emit_error("no active run");
            return;
        };
        if let Err(e) = run.campfire_action(catalog, &act, cid) {
            self.emit_error(&format!("campfire_action failed: {e}"));
            return;
        }
        if let Err(e) = run.save_atomic(&save_dir) {
            self.emit_error(&format!("save run failed: {e}"));
            return;
        }
        self.emit_run_state_now();
    }

    /// Buys a shop item (`"card"` | `"relic"` | `"remove_card"` | `"leave"`), saves, and emits `run_state_changed`.
    #[func]
    pub fn shop_buy(&mut self, kind: GString, item_id: GString) {
        let k = kind.to_string();
        let id = item_id.to_string();
        let (Some(run), Some(catalog), Some(save_dir)) = (
            self.run_state.as_mut(),
            self.run_catalog.as_ref(),
            self.run_save_dir.clone(),
        ) else {
            self.emit_error("no active run");
            return;
        };
        if let Err(e) = run.shop_buy(catalog, &k, &id) {
            self.emit_error(&format!("shop_buy failed: {e}"));
            return;
        }
        if let Err(e) = run.save_atomic(&save_dir) {
            self.emit_error(&format!("save run failed: {e}"));
            return;
        }
        self.emit_run_state_now();
    }

    /// Chooses an option in the active tech-dilemma event, saves, and emits `run_state_changed`.
    #[func]
    pub fn choose_event_option(&mut self, option_id: GString) {
        let opt = option_id.to_string();
        let (Some(run), Some(catalog), Some(save_dir)) = (
            self.run_state.as_mut(),
            self.run_catalog.as_ref(),
            self.run_save_dir.clone(),
        ) else {
            self.emit_error("no active run");
            return;
        };
        if let Err(e) = run.choose_event_option(catalog, &opt) {
            self.emit_error(&format!("choose_event_option failed: {e}"));
            return;
        }
        if let Err(e) = run.save_atomic(&save_dir) {
            self.emit_error(&format!("save run failed: {e}"));
            return;
        }
        self.emit_run_state_now();
    }

    /// Transitions Act 1 -> Act 2 -> Act 3 keeping deck/relics/HP, saves, and emits `run_state_changed`.
    #[func]
    pub fn advance_to_next_act(&mut self) {
        let (Some(run), Some(save_dir), Some(data_dir)) = (
            self.run_state.as_mut(),
            self.run_save_dir.clone(),
            self.run_data_dir.clone(),
        ) else {
            self.emit_error("no active run");
            return;
        };
        if let Err(e) = run.advance_to_next_act(&data_dir) {
            self.emit_error(&format!("advance_to_next_act failed: {e}"));
            return;
        }
        if let Err(e) = run.save_atomic(&save_dir) {
            self.emit_error(&format!("save run failed: {e}"));
            return;
        }
        self.emit_run_state_now();
    }

    /// Synchronous getter returning the current enriched run state JSON (or `"{}"` if no run active).
    #[func]
    pub fn get_run_state_json(&self) -> GString {
        let json = self.serialize_run_state().unwrap_or_else(|| "{}".to_string());
        GString::from(&json)
    }

    // ==================== PHASE 3: BISECT, DAILY, SANDBOX, LOCAL INSPECTOR & WORKSHOP ====================

    /// Reads `.git/refs/bisect/*`, `.git/BISECT_START`, `.git/BISECT_LOG`, and `HEAD` purely via
    /// filesystem + `gix` (0 forks) on a background thread and emits `bisect_state_ready`.
    #[func]
    pub fn request_bisect_state(&self) {
        let (Some(repo_dir), Some(tx)) = (self.repo_dir.clone(), self.tx.clone()) else {
            return;
        };
        thread::spawn(move || {
            let state = read_bisect_state(&repo_dir);
            let _ = tx.send(WorkerEvent::BisectStateReady(state));
        });
    }

    /// Deterministically synthesizes a Daily Production Emergency encounter from `date_seed`
    /// (e.g. `20261203`), starts `BattleEngine` inside an isolated sandbox, and emits
    /// `snapshot_ready` + `battle_state_changed`.
    #[func]
    pub fn start_daily_emergency(
        &mut self,
        base_dir: GString,
        data_dir: GString,
        date_seed: i64,
        pure_cli_mode: bool,
    ) -> GString {
        let root_path = PathBuf::from(base_dir.to_string());
        let data_path = PathBuf::from(data_dir.to_string());
        let seed_u64 = date_seed as u64;
        let encounter = generate_daily_encounter(seed_u64);
        self.start_custom_battle_engine(root_path, data_path, encounter, seed_u64, pure_cli_mode, false)
    }

    /// Starts an unrestricted real Git Free Sandbox (`origin` + `yours`) with unlimited AP
    /// (`99/99`) and all playable catalog cards available for experimentation.
    #[func]
    pub fn start_free_sandbox(&mut self, base_dir: GString, data_dir: GString) -> GString {
        let root_path = PathBuf::from(base_dir.to_string());
        let data_path = PathBuf::from(data_dir.to_string());
        let mut encounter = build_free_sandbox_encounter();
        if let Ok(catalog) = ContentCatalog::load_from_dir(&data_path) {
            enrich_free_sandbox_from_catalog(&mut encounter, &catalog);
        }
        self.start_custom_battle_engine(root_path, data_path, encounter, 0x5A4D_B0C5, false, true)
    }

    /// Opens ANY real `.git` repository on the host filesystem strictly in read-only mode
    /// (`gix::open`, zero writes, zero mutations) on a background thread and emits
    /// `local_repo_ready(snapshot_json, xray_json)`.
    #[func]
    pub fn inspect_local_repo_readonly(&mut self, repo_path: GString, max_commits: i32) -> bool {
        let path = PathBuf::from(repo_path.to_string());
        if !path.exists() {
            self.emit_error(&format!(
                "inspect_local_repo_readonly failed: path does not exist: {}",
                path.display()
            ));
            return false;
        }
        let Some(tx) = self.tx.clone() else {
            return false;
        };
        let cap = if max_commits <= 0 {
            64
        } else {
            max_commits as usize
        };
        thread::spawn(move || {
            let res = inspect_local_repo_readonly(&path, cap).map_err(|e| e.to_string());
            let _ = tx.send(WorkerEvent::LocalRepoReady(res));
        });
        true
    }

    /// Scans `workshop_dir` recursively for external TOML encounter packs, returning JSON summary
    /// AND emitting `workshop_packs_ready`.
    #[func]
    pub fn scan_workshop_packs(&mut self, workshop_dir: GString) -> GString {
        let dir = PathBuf::from(workshop_dir.to_string());
        let packs = scan_workshop_packs(&dir);
        let json = serde_json::to_string(&packs).unwrap_or_else(|_| "[]".to_string());
        self.base_mut().emit_signal(
            "workshop_packs_ready",
            &[GString::from(&json).to_variant()],
        );
        GString::from(&json)
    }

    /// Loads a custom external `.toml` encounter and runs it safely inside an isolated sandbox.
    #[func]
    pub fn start_workshop_encounter(
        &mut self,
        base_dir: GString,
        data_dir: GString,
        encounter_toml_path: GString,
        seed: i64,
        pure_cli_mode: bool,
    ) -> GString {
        let root_path = PathBuf::from(base_dir.to_string());
        let data_path = PathBuf::from(data_dir.to_string());
        let toml_path = PathBuf::from(encounter_toml_path.to_string());
        let seed_u64 = seed as u64;

        let encounter = match load_workshop_encounter(&toml_path) {
            Ok(enc) => enc,
            Err(e) => {
                self.emit_error(&format!("start_workshop_encounter failed: {e}"));
                return GString::new();
            }
        };
        self.start_custom_battle_engine(root_path, data_path, encounter, seed_u64, pure_cli_mode, false)
    }

    /// Returns a JSON array listing all authored encounters across Acts 1–3
    /// (`[{ id, act, floor, kind, title, enemy_name, par_turns }]`).
    #[func]
    pub fn list_all_encounters_json(&mut self, data_dir: GString) -> GString {
        let data_path = PathBuf::from(data_dir.to_string());
        match ContentCatalog::list_all_encounters(&data_path) {
            Ok(list) => {
                let json = serde_json::to_string(&list).unwrap_or_else(|_| "[]".to_string());
                GString::from(&json)
            }
            Err(e) => {
                self.emit_error(&format!("list_all_encounters_json failed: {e}"));
                GString::from("[]")
            }
        }
    }

    fn start_custom_battle_engine(
        &mut self,
        root_path: PathBuf,
        data_path: PathBuf,
        encounter: git_spire_core::EncounterDef,
        seed_u64: u64,
        pure_cli_mode: bool,
        unlimited_ap: bool,
    ) -> GString {
        self.watcher = None;
        match BattleEngine::start_custom_encounter(
            &root_path,
            &data_path,
            encounter,
            seed_u64,
            pure_cli_mode,
            unlimited_ap,
        ) {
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
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(initial_state)));
                    self.watcher = start_debounced_watcher(
                        repo_dir.clone(),
                        Arc::clone(&shared_engine),
                        tx,
                    );
                }

                GString::from(&repo_dir.display().to_string())
            }
            Err(e) => {
                self.emit_error(&format!("start_custom_battle_engine failed: {e}"));
                GString::new()
            }
        }
    }

    fn serialize_run_state(&self) -> Option<String> {
        let run = self.run_state.as_ref()?;
        let catalog = self.run_catalog.as_ref()?;
        serde_json::to_string(&run.to_enriched_json(catalog)).ok()
    }

    fn emit_run_state_now(&mut self) {
        if let Some(json) = self.serialize_run_state() {
            self.base_mut()
                .emit_signal("run_state_changed", &[GString::from(&json).to_variant()]);
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn start_battle_from_run(
        &mut self,
        sandbox_root: PathBuf,
        data_dir: PathBuf,
        encounter_id: &str,
        seed: u64,
        pure_cli_mode: bool,
        deck: &[git_spire_core::RunCardInstance],
        relics: &[String],
        hp: i32,
        max_hp: i32,
    ) {
        self.watcher = None;
        match BattleEngine::start_encounter_with_run_deck(
            &sandbox_root,
            &data_dir,
            encounter_id,
            seed,
            pure_cli_mode,
            deck,
            relics,
            hp,
            max_hp,
        ) {
            Ok(engine) => {
                let sandbox_dir = engine.sandbox_dir().to_path_buf();
                let repo_dir = engine.yours_dir().to_path_buf();
                let initial_snap = engine.snapshot().clone();
                let initial_state = engine.battle_state();

                if let Ok(mut guard) = self.last_snapshot.lock() {
                    *guard = Some(initial_snap.clone());
                }

                let shared_engine = Arc::new(Mutex::new(engine));
                self.sandbox_root = Some(sandbox_root);
                self.sandbox_dir = Some(sandbox_dir);
                self.repo_dir = Some(repo_dir.clone());
                self.engine = Some(Arc::clone(&shared_engine));

                if let Some(tx) = self.tx.clone() {
                    let _ = tx.send(WorkerEvent::SnapshotReady(Ok(initial_snap)));
                    let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(initial_state)));
                    self.watcher = start_debounced_watcher(
                        repo_dir,
                        Arc::clone(&shared_engine),
                        tx,
                    );
                }
            }
            Err(e) => {
                self.emit_error(&format!("start_battle_from_run failed: {e}"));
            }
        }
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
                            let _ = tx.send(WorkerEvent::BattleStateChanged(Box::new(state)));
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
