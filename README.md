# Git Spire

A Slay-the-Spire-inspired deckbuilding roguelike powered by **real Git**, built with **Godot 4.7** (Mobile/Metal renderer, HiDPI MSDF fonts, low-power idle) and a **Rust GDExtension** core (`gix` / `portable-pty` / `vt100` / `notify`).

Every card played or terminal command executed mutates a real, isolated `.git` sandbox on disk; snapshots, win assertions, bisect telemetry, and X-Ray plumbing object graphs are read directly from `.git` in Rust memory with **zero child-process forks** (`< 3 ms` parse + layout).

---

## Game Modes

1. **3-Act Roguelike Campaign (ACT 1 → ACT 3 · 36 Encounters)**
   - **Act 1 — Solo Ruins (`单兵废墟`)**: Working Tree / Staging / HEAD fundamentals (`add`, `add -p`, `commit --amend`, `restore`, `stash`, `switch`, `.gitignore`) culminating in **Dirty Code Slime**.
   - **Act 2 — Forking Spire (`分叉高塔`)**: Branching, three-way merges, conflict triage, linear `rebase`, interactive `rebase -i`, `cherry-pick`, `revert`, `reset` modes, `reflog`, tags, and **3 AM Fork Behemoth**.
   - **Act 3 — Abyssal Kernel (`深渊内核`)**: `git bisect` visual binary search, `blame`, `rerere`, `clean`, hooks, `worktree`, `rebase --onto`, and **X-Ray Plumbing** (`Commit → Tree → Blob`) culminating in **Thousand Ghosts**.
   - Play via **Card Aiming**, **Pure CLI Master** (embedded real PTY terminal), or hybrid workflow.
2. **Daily Production Emergency (`每日生产急救室`)**
   - Deterministic `YYYYMMDD`-seeded chaotic Git disaster generator combining real divergence, hotfix conflicts, reflog ghosts, detached HEADs, and dirty worktrees with live `gix` win assertions.
3. **Free Sandbox Lab (`自由沙盒实验室`)**
   - Unrestricted multi-branch real Git playground (`origin` + `yours`) with unlimited AP (`∞`) and the full card toolkit for safe experimentation.
4. **Read-Only Local Repository Inspector (`本地仓库透视器`)**
   - Open **any real Git repository on your machine** strictly in read-only mode (`gix::open`, zero writes) to visualize its deterministic swimlane DAG and X-Ray `Commit → Tree → Blob` deduplication graph.
5. **Custom TOML Workshop & 3-Act Browser (`关卡工坊 / 全幕演练`)**
   - Launch any built-in encounter from Acts 1–3 directly or load custom community/team onboarding TOML packs from `user://workshop/`. See [`docs/workshop-guide.md`](./docs/workshop-guide.md).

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
# Godot headless suites (Phase 0 -> Phase 3)
godot --headless --path godot-app --script res://tests/test_phase0_ui.gd
godot --headless --path godot-app --script res://tests/test_phase1_vertical_slice.gd
godot --headless --path godot-app --script res://tests/test_phase2_core_loop.gd
godot --headless --path godot-app --script res://tests/test_phase3_modes.gd
```

---

## Architecture Overview

```text
┌──────────────────────────────────────────────────────────────────────┐
│ Godot 4.7 Frontend (godot-app/) — Zero blocking I/O, Zero idle spin  │
│  ├─ TitleScene / SpireMapScene / BattleScene / LocalRepoScene        │
│  ├─ DagCanvas (swimlanes, 45° metro edges, bisect tags, 250ms Tween) │
│  ├─ Workbenches: ConflictResolver, HunkStager, RebaseEditor, XRay    │
│  ├─ WorkshopModal (3-Act practice browser + external TOML packs)     │
│  └─ Autoloads: GameDirector, ScreenStack, FrameRateGuard, AudioMgr   │
└─────────────────────────────────▲────────────────────────────────────┘
                                  │ Non-blocking GDExtension Signals
┌─────────────────────────────────▼────────────────────────────────────┐
│ Rust Core (rust-core/) — Worker-thread execution, zero-fork reads    │
│  ├─ git-spire-core                                                   │
│  │   ├─ git/: reader (gix), layout, diff, rebase, xray, bisect,      │
│  │   │        completion, sandbox (isolated GIT_CONFIG_GLOBAL)       │
│  │   ├─ game/: engine, encounter, content, map, run, daily, workshop │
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
