# Git Spire — Art Direction Brief (v3 Locked Visual Contract)

> Status: **LOCKED** (2026-12-02)  
> Authoritative visual targets: `docs/git-spire-mockup-v3.svg`, `docs/git-spire-pty-v3.svg`, `docs/git-spire-conflict-v3.svg`, `docs/git-spire-interactive-v3.svg`, `docs/git-spire-map-v3.svg`.

---

## 1. Game Frame

- **Player fantasy**: Operating a precision temporal-orbit git console during a high-stakes production incident — combining Slay-the-Spire tactical foresight with surgical real Git control.
- **Core verbs**: Inspect (`status`/`diff`/`log`), Stage (`add -p`), Rewrite (`rebase`/`amend`/`squash`), Branch & Route (`switch`/`merge`/`cherry-pick`), Rescue (`reflog`/`bisect`), Purge Curses (3-way conflict resolution).
- **Engine & renderer**: Godot 4.4+ (Apple Silicon native `arm64`), **Mobile** renderer (Metal backend), MSDF vector font rendering, `low_processor_mode = true`.
- **Target platforms**: macOS (baseline: MacBook Air M1 / 8GB / fanless / 4K external monitor), Windows, Linux.
- **Camera / view**: 2D orthographic UI + full-bleed vector tactical stage (`Control` + `CanvasLayer` + custom `_draw()` DAG canvas).
- **Native viewport & scaling**:
  - Reference viewport: `1920×1080` (16:9; SVG specs authored at `1600×900` exact 16:9 ratio, 1.2× linear scale to 1080p).
  - Stretch mode: `window/stretch/mode = "canvas_items"`, `window/stretch/aspect = "expand"`.
  - Safe-area & ultrawide rule: top telemetry bar (`48px` @ 900p / `58px` @ 1080p) and bottom command bar (`48px` @ 900p) stretch full-width; left file matrix (`276px`) and right adversary column (`336px`) anchor to outer edges; center DAG + card fan claim expanded horizontal space.

---

## 2. Visual System (Industrial Minimalist FUI / Swiss Tech)

Reference lineage (translated to concrete rules, never copied verbatim): architectural FUI, precision laboratory instrumentation, monochrome matte surfaces with surgical signal accents.

### 2.1 Shape Language
- **0px sharp corners** across every HUD bar, panel, card body, button, badge, and modal frame (`corner_radius_* = 0` in `StyleBoxFlat`).
- **Semantic geometry** (so state never relies on color alone):
  - **Circle**: standard commit node / normal battle node.
  - **Solid high-contrast white circle**: active `HEAD` pointer (both Battle DAG and Spire Map).
  - **Hexagon**: projected / ghost cloned commit (`rebase` preview) / relic shop / Boss monolith.
  - **Diamond**: elite production firefight node.
  - **Triangle**: campfire / card upgrade (`+`).
  - **Square**: tech event / status indicator / checkboxes.
  - **45° chamfered orthogonal routing** (Metro Routing): all DAG edges and spire route lines use straight horizontals/verticals + 45° diagonals (no mushy wide glowing beziers).
  - **4-corner optical reticle brackets**: magnetic target lock on DAG drop targets and selected map nodes.

### 2.2 Palette Roles & Exact Swatches

**90% Matte Carbon-Graphite Monochrome + 3 Locked Functional Accents**

| Token | Hex | Role |
|---|---|---|
| `bg_canvas_top` | `#0B0D10` | Primary deep carbon canvas |
| `bg_canvas_bottom` | `#07080A` | Bottom matte depth gradient |
| `bg_bar` | `#0D1014` | Top telemetry bar & modal shell |
| `bg_terminal` | `#090B0E` | Embedded PTY console & footer execution bar |
| `surface_card` | `#12161C` | Matte graphite card body & inactive buttons |
| `surface_elevated` | `#161A22` | Lifted/hovered card & active modal header |
| `hairline_subtle` | `#FFFFFF` @ 12% | Structural architectural grid & column dividers |
| `border_default` | `#252C36` | Standard 1px component outline |
| `border_focus` | `#303845` | Elevated container / modal outline |
| `text_primary` | `#EEF2F6` | Primary labels, active branches, command text |
| `text_secondary` | `#9AA5B4` | Body rules, secondary metadata |
| `text_muted` | `#5E6878` | Index prefixes (`01 //`), inactive files, hints |
| `accent_action` | `#FF5E1A` | **Signal Orange** — active card lock, End Turn, AP bars, `HEAD` tag, `rebase` / `squash` rewrite |
| `accent_danger` | `#FF3B4E` | **Alert Crimson** — `origin/main`, remote adversary, conflict markers, Curse cards, `drop` |
| `accent_system` | `#36C2CF` | **Instrument Cyan** — staged (`IDX`), `git add -p`, passed assertions, `CURRENT (HEAD)` diff, PTY active |

**Contrast floor**: All gameplay text ≥ 4.5:1 against its surface (`#EEF2F6` on `#12161C` ≈ 15.8:1; `#0B0D10` on `#FF5E1A` ≈ 6.7:1). Every color state pairs with shape/symbol (`✓`, `!`, `✕`, `M`, `+`, dashed vs solid).

### 2.3 Edge, Surface & Lighting Policy
- **Hairline framing**: `1px` crisp strokes (`border_width_* = 1`), `2px` reserved strictly for active focus/target lock, `3px–5px` top/left semantic accent bars.
- **Zero neon bloom / zero Gaussian blur halos** in static state. Depth comes exclusively from value steps, hairline registration crosshairs (`+`), and crisp downward cast shadow on lifted cards/modals.
- **Materials**: Matte anodized graphite (`StyleBoxFlat` solid fills). Micro diagonal hatch (`45°`, 14% crimson) exclusively on Curse cards.

### 2.4 Typography & Hierarchy
- **Primary UI sans**: System geometric sans / Inter + PingFang SC / Noto Sans CJK SC (MSDF enabled).
- **Technical & Git monospace**: JetBrains Mono / SF Mono / Menlo (MSDF enabled) for hashes, refs, `01 // SECTION` telemetry indices, AP counters, and PTY console.
- **Minimum sizes at 1080p PC**: Body/card rules ≥ `15–18px` (`12.5–15px` at 900p spec), mono telemetry labels ≥ `12px`, scalable via UI scale setting (`1.0x–1.5x`).

### 2.5 Motion Character & Shader Restraint
- **Snappy & mechanical**: `220–320ms` cubic/expo ease-out (`TRANS_CUBIC` / `EASE_OUT`) Tweens; zero perpetual spring physics; zero idle particle loops.
- **Idle power rule**: `FrameRateGuard` drops to `low_processor_mode = true` (`sleep_usec = 33000`) immediately when active animation count hits `0`.
- **Allowed localized shaders**:
  1. Subtle brushed-metal sheen / 3° pseudo-3D tilt strictly while hovering/dragging a card.
  2. `120ms` horizontal tear glitch burst on commit node when a merge conflict triggers.
  3. Crisp shard dissolve (`260ms`) when a Conflict Curse card purges after `git add`.

### 2.6 Explicit Exclusions (Forbidden Drift)
- No multi-color rainbow card gradients or candy-colored pill badges.
- No rounded corners (`rx > 2`) on containers, cards, or HUD bars.
- No glowing neon drop-shadows or soft radial spotlights behind static panels.
- No cartoon faces on Boss entities (adversaries are abstract geometric Git-topology constructs).
- No debug/marketing copy inside gameplay UI (e.g. "0% GPU", "realtime mirror").

---

## 3. Technical Contract (Godot 4 Implementation)

- **Central Theme**: Single `res://ui/theme/git_spire_fui.tres` (generated via typed GDScript builder or `.tres` resource) applied at root `Control`. Per-node overrides allowed only for semantic accent swaps.
- **No bitmap slicing required for FUI**: Panels, borders, cards, and schematic diagrams render natively with `StyleBoxFlat`, `Control._draw()`, and crisp SVG icons (imported with high scale / MSDF) for razor-sharp 4K HiDPI output and minimal VRAM.
- **Screen Stack & Modal Focus Trap**: Modals (`ConflictResolver`, `HunkStager`, `RebaseEditor`, `DeckViewer`) push onto a `ScreenStack` under a `CanvasLayer`, dimming the battle frame (`#050608` @ 72%) and disabling `focus_behavior_recursive` + `mouse_behavior_recursive` on screens below.
- **Directory mapping**:
  - `docs/git-spire-mockup-v3.svg` → `godot-app/scenes/battle/battle_scene.tscn` (Card Mode)
  - `docs/git-spire-pty-v3.svg` → `godot-app/scenes/terminal/pty_drawer.tscn` (Expanded PTY / Pure CLI Mode)
  - `docs/git-spire-conflict-v3.svg` → `godot-app/scenes/workbench/conflict_resolver_modal.tscn`
  - `docs/git-spire-interactive-v3.svg` → `godot-app/scenes/workbench/hunk_stager_modal.tscn` & `rebase_editor_modal.tscn`
  - `docs/git-spire-map-v3.svg` → `godot-app/scenes/map/spire_map_scene.tscn`
