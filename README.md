# Git Spire

An interactive **Git & GitHub multi-branch topology puzzle game and real-Git deckbuilder**, built with **Godot 4.7** (Mobile/Metal renderer, HiDPI MSDF fonts, low-power idle) and a **Rust GDExtension** core (`gix` / `portable-pty` / `vt100` / `notify`).

Every tool card played or terminal command executed mutates a real, isolated `.git` sandbox on disk; 5-zone file states (including matched `.gitignore` rules), commit DAG layouts, trap diagnostics, win assertions, bisect telemetry, and X-Ray plumbing object graphs are read directly from `.git` in Rust memory with **zero child-process forks** (`< 3 ms` parse + layout).

---

## Key Features & Game Modes

1. **Real-World Open-Source Topology Puzzle Archive (`拓扑解谜档案 · 4 章 25 关`)** — *Primary Mode*
   - **Persistent Tool-Dock Mode (`tool_mode = true`)**: Zero random card draw frustration — all chapter tools remain permanently available with unlimited free **Undo** and **Reset**, step counters with **Par `★★★`** star ratings, GitHub **Branch Protection** rules, and real-time **Classic Trap Diagnostics** when you step into famous Git pitfalls.
   - **Chapter 1 (5 Cases) — 5-Zone Workspace, `.gitignore` & Branching**: `git add`, `git commit`, `restore` vs `restore --staged`, `.gitignore` + `git rm --cached` tracked-file trap, parallel branching (`switch -c`).
   - **Chapter 2 (6 Cases) — Merge Strategies & Conflict Triage**: `--ff-only`, `--no-ff`, `--squash`, 3-way conflict resolution, `-s ours` vs `-X ours` strategy trap, and the **Linux Kernel Octopus Merge** (4-parent commit).
   - **Chapter 3 (7 Cases) — GitHub Multi-Branch Collaboration & Sync**: `fetch` vs `pull`, `pull --rebase`, `--force` vs `--force-with-lease`, **Fork Triangle (`upstream ↔ origin ↔ local`)**, **Kubernetes `cherry-pick` backport**, **Git 2.38 `rebase --update-refs`**, and **GitHub Squash + Stacked PR `rebase --onto`**.
   - **Chapter 4 (7 Cases) — Legendary Open-Source Rescues**: **Linus Torvalds Revert-a-Merge + Revert-the-Revert**, **Junio Hamano `git rerere`**, `reflog` rescue, **Linux `bisect --first-parent`**, `worktree` emergency hotfix, interactive `rebase -i` secret purge, and the Multi-Repo Release Crisis Finale.
2. **5-Zone Explicit File Workspace & Visual `.gitignore` Rule Editor (`GitignoreModal`)**
   - Replaces ambiguous single-character tables with 5 physical, color-coded file buckets and split counter pills (`冲突 N` / `未add N` / `已暂存 N` / `全部已提交 ✓`):
     - **Conflict (`#FF3B4E`)**, **Unstaged Working Tree WD (`#FF5E1A`)**, **Staged Index IDX (`#36C2CF`)** (partially staged `staged_and_modified` files appear in **both** WD and IDX simultaneously), **Committed HEAD (neutral gray)**, and **Ignored `.gitignore` (dashed gray showing matched rule, e.g. `*.log`)**.
   - Visual `.gitignore` editor with quick chips, live untracked-file match preview, and instant tracked-file warning (`git rm --cached`).
3. **Beginner Academy (`新手学院 · 6 课入门`)**: Interactive 6-lesson zero-pressure onboarding with concept briefings (`tut_01_git_add` → `tut_06_first_combat`).
4. **3-Act Roguelike Campaign (`爬塔肉鸽模式 · ACT 1 → ACT 3 · 36 Encounters`)**: Solo Ruins (`单兵废墟`), Forking Spire (`分叉高塔`), and Abyssal Kernel (`深渊内核`) playable via Card Aiming, Pure CLI Master, or hybrid workflow.
5. **Free Sandbox Lab (`自由沙盒实验室`)**, **Read-Only Local Repository Inspector (`本地仓库透视器`)**, **Daily Production Emergency (`每日生产急救室`)**, and **Custom TOML Workshop (`关卡工坊`)** (see [`docs/workshop-guide.md`](./docs/workshop-guide.md)).

---

## Quick Start

### Prerequisites
- **Rust** (stable toolchain, 1.80+)
- **Git** (2.30+ available in `PATH`)
- **Godot 4.7.2+** (`godot` binary in `PATH`, e.g. `/opt/homebrew/bin/godot` on macOS Apple Silicon)

### 1. Build the Rust GDExtension Core

```bash
cd rust-core
cargo test --workspace
cargo build -p git-spire-gdext
```

This produces the native GDExtension library expected by `godot-app/git_spire.gdextension`:
- macOS: `rust-core/target/debug/libgit_spire_gdext.dylib`
- Linux: `rust-core/target/debug/libgit_spire_gdext.so`
- Windows: `rust-core/target/debug/git_spire_gdext.dll`

### 2. Import & Run the Godot Frontend

```bash
godot --headless --path godot-app --import
godot --path godot-app
```

### 3. Run Headless Verification Suites

```bash
# Godot headless suites (7 suites · 504 assertions against live Rust GDExtension)
godot --headless --path godot-app --script res://tests/test_phase0_ui.gd
godot --headless --path godot-app --script res://tests/test_phase1_vertical_slice.gd
godot --headless --path godot-app --script res://tests/test_phase2_core_loop.gd
godot --headless --path godot-app --script res://tests/test_phase3_modes.gd
godot --headless --path godot-app --script res://tests/test_ftue_onboarding.gd
godot --headless --path godot-app --script res://tests/test_tutorial_campaign.gd
godot --headless --path godot-app --script res://tests/test_puzzle_workbench.gd
```

---

## Architecture Overview

```text
┌──────────────────────────────────────────────────────────────────────┐
│ Godot 4.7 Frontend (godot-app/) — Zero blocking I/O, Zero idle spin  │
│  ├─ TitleScene / PuzzleArchiveScene / SpireMapScene / BattleScene    │
│  ├─ LocalRepoScene (Read-Only gix Inspector)                         │
│  ├─ 5-Zone File Workspace (Conflict / WD / IDX / HEAD / .gitignore)  │
│  ├─ DagCanvas (upstream cyan, origin crimson, 45° Octopus fan-in)    │
│  ├─ Workbenches: GitignoreModal, ConflictResolver, HunkStager,       │
│  │               RebaseEditor, XRayOverlay, TutorialBriefingModal    │
│  ├─ WorkshopModal (3-Act practice browser + external TOML packs)     │
│  └─ Autoloads: GameDirector, ScreenStack, FrameRateGuard, AudioMgr   │
└─────────────────────────────────▲────────────────────────────────────┘
                                  │ Non-blocking GDExtension Signals
┌─────────────────────────────────▼────────────────────────────────────┐
│ Rust Core (rust-core/) — Worker-thread execution, zero-fork reads    │
│  ├─ git-spire-core                                                   │
│  │   ├─ git/: reader (gix + .gitignore rule match), layout, diff,    │
│  │   │        rebase, xray, bisect, completion, sandbox (yours/      │
│  │   │        origin/upstream multi-remote isolated sandboxes)       │
│  │   ├─ game/: engine (tool_mode, trap diagnostics, star ratings),   │
│  │   │         encounter, content, map, run, daily, workshop, puzzle │
│  │   └─ terminal/: portable-pty + vt100 real PTY command runner      │
│  └─ git-spire-gdext: GitSpireBridge + 30ms debounced notify watcher  │
└──────────────────────────────────────────────────────────────────────┘
```
---

## Visual Design Prototypes (Locked v3 FUI)

- **Battle Arena (Card Mode)**: [`docs/git-spire-mockup-v3.svg`](./docs/git-spire-mockup-v3.svg)
- **Expanded PTY / Pure CLI Mode**: [`docs/git-spire-pty-v3.svg`](./docs/git-spire-pty-v3.svg)
- **Three-Way Conflict Resolver**: [`docs/git-spire-conflict-v3.svg`](./docs/git-spire-conflict-v3.svg)
- **Interactive `git add -p` & `git rebase -i` Modals**: [`docs/git-spire-interactive-v3.svg`](./docs/git-spire-interactive-v3.svg)
- **Act 2 Branching Route Map**: [`docs/git-spire-map-v3.svg`](./docs/git-spire-map-v3.svg)

## Documentation & Release Notes

- Full design & architecture plan: [`docs/git-spire-plan.md`](./docs/git-spire-plan.md)
- Visual & UI contract: [`docs/art-direction-brief.md`](./docs/art-direction-brief.md)
- Custom TOML Workshop authoring guide: [`docs/workshop-guide.md`](./docs/workshop-guide.md)
- Milestone history: [`CHANGELOG.md`](./CHANGELOG.md)
