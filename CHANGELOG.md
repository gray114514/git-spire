# Changelog

All notable milestones in **Git Spire** are documented in this file.

## [0.5.0] - Phase 4: 5-Zone File Workspace, Visual `.gitignore` Editor & 4-Chapter × 25-Case Open-Source Puzzle Archive

### Added
- **5-Zone Explicit File Workspace (`BattleScene`)**:
  - Replaced flat `WD/IDX/HD` columns with split status counter pills (`冲突 N` / `未add N` / `已暂存 N` / `全部已提交 ✓`) and 5 color-coded physical buckets inside `FileMatrixRows`: Conflict (`#FF3B4E`), Unstaged Working Tree WD (`#FF5E1A`), Staged Index IDX (`#36C2CF`), Committed HEAD (neutral gray), and Ignored `.gitignore` (dashed gray with matched `ignored_rule`, e.g. `*.log`).
  - Partially staged files (`staged_and_modified`) physically render in **both** the Orange Working Tree bucket and Cyan Staging Index bucket, with bucket-exact drag/click targeting for `restore_wd`, `restore_staged`, `rm_cached`, `add_patch`, and `blame_lens`.
- **Visual `.gitignore` Rule Editor (`GitignoreModal`)**:
  - Locked v3 FUI modal pushed via `ScreenStack` with current `.gitignore` rule listing, 6 quick-add chips (`*.log`, `*.tmp`, `.env`, `dist/`, `build/`, `*.o`), custom pattern input, live untracked-file match preview, and Signal Orange warning banner when matching an already-tracked file (`git rm --cached`).
  - Wired to `[+ .gitignore]` header button, `gitignore_add` tool card, and live `GitSpireBridge.append_gitignore_rule`.
- **4-Chapter × 25-Case Real-World Open-Source Puzzle Archive (`PuzzleArchiveScene` + `godot-app/data/puzzles/*.toml`)**:
  - Promoted `拓扑解谜档案 · 4 章 25 关 (Git / GitHub 真实名场面) ▸` as #1 default-focused Signal Orange CTA on `TitleScene`, backed by atomic `puzzle_progress_v1.json` star/step persistence (`list_puzzle_chapters_json`, `start_puzzle_case`, `reset_current_encounter`, `record_puzzle_clear`).
  - **Persistent Tool-Dock Mode (`is_tool_dock_mode`)**: Up to 10 persistent non-shuffled tools laid out side-by-side (`CardHand`), free `↺ 撤销一步` & `↻ 重置本关`, live `STEPS // PAR` `★★★` telemetry, GitHub Branch Protection rules, real-time **Classic Trap Diagnostic Card** (`TrapAlertPanel`), and victory **「开源真实案例档案」** dossier.
  - **Multi-Remote & Octopus Merge DAG Polish (`DagCanvas`)**: Instrument Cyan (`#36C2CF`) styling for `upstream/*` rails/nodes/tags distinct from Crimson `origin/*` and staggered 45° fan-in edges for 2/3/4+ parent merges (Linux Kernel Octopus Merge).
- **CI & Headless Verification**:
  - Added `godot-app/tests/test_puzzle_workbench.gd` and expanded `.github/workflows/ci.yml` to run all 7 Godot headless test suites.

### Verified Checks (Phase 4 Full Suite)
- **Rust Workspace**: 39/39 unit & integration tests passing across `git-spire-core` & `git-spire-gdext` (including all 25 real-Git puzzle cases), 0 Clippy warnings.
- **Godot 4.7.2 Static & Resource Checks**: `check_godot_project.py` (96 files checked, 0 errors, 0 warnings), `check_scripts_compile.gd` (39/39 scripts compiled, 0 broken), `check_audio_buses.gd` (0 unknown bus refs), `TitleScene` & `PuzzleArchiveScene` headless smoke runs (0 `SCRIPT ERROR` / `ERROR:`).
- **Godot 4.7.2 Headless Live GDExtension Suites (504/504 assertions across 7 suites)**:
  - `test_phase0_ui.gd`: 30 passed, 0 failed
  - `test_phase1_vertical_slice.gd`: 72 passed, 0 failed
  - `test_phase2_core_loop.gd`: 108 passed, 0 failed
  - `test_phase3_modes.gd`: 77 passed, 0 failed
  - `test_ftue_onboarding.gd`: 42 passed, 0 failed
  - `test_tutorial_campaign.gd`: 70 passed, 0 failed
  - `test_puzzle_workbench.gd`: 105 passed, 0 failed (including live `list_puzzle_chapters_json` returning 4 chapters / 25 cases, `start_puzzle_case("ch1_04_gitignore_trap")` + `append_gitignore_rule("*.log")` moving `debug.log` to Ignored with `ignored_rule == "*.log"`, live `gitignore_tracked_trap` alert on `.env`, `reset_current_encounter`, `start_puzzle_case("ch2_06_linux_octopus_merge")`, and `record_puzzle_clear` persistence)

---

## [0.4.0] - Phase 3: Full 3-Act Campaign, Bisect Telemetry, Post-Campaign Modes & CI

### Added
- **Full 3-Act Content Catalog (36 Encounters, 12 Relics, Expanded Act 3 Cards & Events)**:
  - Act 1 (12 encounters): Working Tree / Index / HEAD mastery through Boss `act1_12_dirty_slime_boss`.
  - Act 2 (12 encounters): Branching collaboration, three-way merges, conflict resolution, linear rebases, interactive squash, cherry-pick, revert, reset modes, reflog rescue, tags, `act2_hotfix_beast`, and Boss `act2_12_fork_behemoth_boss`.
  - Act 3 (12 encounters): `git bisect`, `blame`, `rerere`, `clean`, hooks, `worktree`, `rebase --onto`, plumbing (`cat-file` / blob & tree objects), `symbolic-ref`, history secret purge, multi-branch convergence, and Boss `act3_12_thousand_ghosts_boss`.
  - Act 3 card additions: `revert`, `reset_hard`, `tag`, `bisect`, `blame`, `worktree`, `clean`, `plumbing_cat_file`.
- **Pure-Rust Zero-Fork Bisect Telemetry & DAG Highlighting**:
  - `git/bisect.rs` parses `.git/BISECT_START`, `.git/BISECT_LOG`, `.git/refs/bisect/*`, and `HEAD` directly in memory with zero child forks.
  - `DagCanvas` highlights `GOOD` commits (cyan `#36C2CF`), `BAD` / `CULPRIT` commits (crimson `#FF3B4E`), and the active `BISECT PROBE` commit (Signal Orange `#FF5E1A` reticle).
  - `BattleScene` automatically displays a 0-AP top-of-DAG **Bisect Action Strip** (`标记 GOOD`, `标记 BAD`, `结束 BISECT`) whenever `RepoState::Bisecting` is active.
- **Post-Campaign Modes**:
  - **Daily Production Emergency (`start_daily_emergency`)**: Deterministic YYYYMMDD seeded chaotic Git disaster generator with real win assertions.
  - **Free Sandbox Lab (`start_free_sandbox`)**: Multi-branch real Git playground (`origin` + `yours`) with unlimited AP (`99/99`) and full toolkit cards.
  - **Read-Only Local Repository Inspector (`LocalRepoScene` + `inspect_local_repo_readonly`)**: Open any real `.git` repository on the host filesystem strictly in read-only `gix::open` mode (zero writes) to explore its swimlane DAG and X-Ray `Commit -> Tree -> Blob` deduplication graph.
  - **Custom TOML Workshop & 3-Act Browser (`WorkshopModal` + `scan_workshop_packs` / `start_workshop_encounter`)**: Filterable 3-Act encounter browser plus external TOML pack loader from `user://workshop/`.
- **CI/CD & Documentation**:
  - Added `.github/workflows/ci.yml` running Rust Clippy/tests/cdylib build + Godot 4.7.2 headless validation and all 4 test suites on macOS arm64 & Linux x86_64.
  - Added `docs/workshop-guide.md` documenting the full external TOML encounter schema and all 19 win condition checks.
  - Added `godot-app/tests/test_phase3_modes.gd`.

### Verified Checks (Phase 3 Full Suite)
- **Rust Workspace**: 22/22 unit & integration tests passing across `git-spire-core` & `git-spire-gdext`.
- **Godot 4.7.2 Static & Resource Checks**: `check_godot_project.py` (81 files, 0 errors, 0 warnings), `check_scripts_compile.gd` (33/33 scripts compiled), `check_audio_buses.gd` (0 unknown bus refs), `TitleScene` headless smoke run (0 `SCRIPT ERROR` / `ERROR:`).
- **Godot 4.7.2 Headless Live GDExtension Suites (287/287 assertions)**:
  - `test_phase0_ui.gd`: 30 passed, 0 failed
  - `test_phase1_vertical_slice.gd`: 72 passed, 0 failed
  - `test_phase2_core_loop.gd`: 108 passed, 0 failed
  - `test_phase3_modes.gd`: 77 passed, 0 failed (including live `list_all_encounters_json`, `start_daily_emergency`, `start_free_sandbox`, `inspect_local_repo_readonly`, `request_bisect_state`, `scan_workshop_packs`, and `start_workshop_encounter`)
---

## [0.3.0] - Phase 2: Complete Roguelike Core Loop, Interactive Workbenches & X-Ray Plumbing

### Added
- **Spire Route Map & Campaign Loop**: Deterministic seeded branching route DAG (`SpireMapScene`, `SpireRouteCanvas`), `TitleScene`, persistent `GameDirector` autoload, and versioned atomic JSON save/load (`save_v1.json`).
- **Campaign Support Modals**: `RewardModal`, `CampfireModal` (rest / upgrade+ / remove), `ShopModal`, `EventModal`, and `DeckViewerModal`.
- **Interactive Git Workbenches**:
  - `HunkStagerModal` (`git add -p` hunk-level staging backed by Rust `git/diff.rs` + `git apply --cached`).
  - `RebaseEditorModal` (`git rebase -i` pick/reword/squash/fixup/drop/reorder with live topology preview backed by Rust `git/rebase.rs`).
  - `XRayOverlay` + `XRayCanvas` (`Commit -> Tree -> Blob` content-addressable graph with deduplication reference counts and `git cat-file -p` inspection).
- **Shaders & Procedural Audio**:
  - `card_hover_sheen.gdshader`, `conflict_glitch.gdshader`, `curse_dissolve.gdshader` (strictly Tween-gated via `FrameRateGuard`, zero idle GPU cost).
  - `AudioManager` autoload with procedural tactile SFX on dedicated `SFX` and `Ambience` buses.
- **Act 1 Content**: 12 Act 1 encounters (`act1_01_first_snapshot` through `act1_12_dirty_slime_boss`), initial card/relic/event TOML catalog, and `test_phase2_core_loop.gd`.

---

## [0.2.0] - Phase 1: Playable Vertical Slice (`act2_hotfix_beast`)

### Added
- **Real Git Battle Engine**: Declarative TOML encounter runner (`game/encounter.rs`, `game/engine.rs`), turn-based AP/HP/draw/discard/exhaust loop, Pure CLI Master tracking, undo snapshot stack, and zero-fork `gix` win-condition evaluator.
- **Card Aiming & Real PTY Cockpit**:
  - `CardHand`, `CardView`, and `AimingOverlay` with magnetic DAG node targeting and hexagonal rebase replay previews.
  - Expandable `PtyDrawer` backed by `portable-pty` + `vt100` with 0ms in-memory Tab completion (`git/completion.rs`) and right-click DAG hash injection.
  - Three-Way `ConflictResolverModal` (`Current` / `Incoming` / `Both` / manual edit + `git add`) and `ScreenStack` modal focus-trap autoload.
- Verified end-to-end headless tests (`phase1_vertical_slice.rs` & `test_phase1_vertical_slice.gd`).

---

## [0.1.0] - Phase 0: Core Architecture, Zero-Fork `gix` Snapshot & v3 FUI Skeleton

### Added
- **Rust GDExtension Core (`rust-core`)**:
  - Isolated `SandboxManager` preventing host `~/.gitconfig` or repository interference.
  - Zero-fork `gix` repository reader (`git/reader.rs`) + deterministic topological swimlane `DagLayoutEngine` (`git/layout.rs`) achieving **< 1–3 ms** snapshot + layout latency (`parse_and_layout_us < 5000` asserted in CI).
  - Debounced 30ms filesystem watcher (`notify`) and non-blocking worker-thread `GitSpireBridge`.
- **Godot 4.7 v3 Industrial Minimalist FUI (`godot-app`)**:
  - Locked v3 Swiss-Tech theme (`FuiThemeBuilder`, 0px sharp corners, 1px hairlines, Mobile/Metal renderer, HiDPI MSDF fonts).
  - `FrameRateGuard` keeping `low_processor_usage_mode = true` while idle and waking only during finite 250ms Tweens.
  - Precision vector `DagCanvas` and initial `BattleScene` layout verified at `1600×900`, `1280×720`, and `2560×1080` (`test_phase0_ui.gd`).
