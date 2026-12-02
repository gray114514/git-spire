# Git Spire

A Slay-the-Spire-inspired deckbuilding roguelike powered by **real Git**, built with **Godot 4** (Metal / HiDPI / low-power idle) and a **Rust GDExtension** core (`gix` / `portable-pty` / `vt100`).

## Visual Design Prototypes (Locked v3 FUI)

- **Battle Arena (Card Mode)**: [`docs/git-spire-mockup-v3.svg`](./docs/git-spire-mockup-v3.svg)
- **Expanded PTY / Pure CLI Mode**: [`docs/git-spire-pty-v3.svg`](./docs/git-spire-pty-v3.svg)
- **Three-Way Conflict Resolver**: [`docs/git-spire-conflict-v3.svg`](./docs/git-spire-conflict-v3.svg)
- **Interactive `git add -p` & `git rebase -i` Modals**: [`docs/git-spire-interactive-v3.svg`](./docs/git-spire-interactive-v3.svg)
- **Act 2 Branching Route Map**: [`docs/git-spire-map-v3.svg`](./docs/git-spire-map-v3.svg)

## Architecture & Docs

- Full design & development plan: [`docs/git-spire-plan.md`](./docs/git-spire-plan.md)
- Visual & UI contract: [`docs/art-direction-brief.md`](./docs/art-direction-brief.md)

## Repository Layout

```text
git-spire/
├── docs/          # Design plan, locked v3 FUI brief, and 16:9 SVG prototypes
├── rust-core/     # Pure Rust Git kernel (gix reader, deterministic DAG layout, PTY runner) + gdext bridge
└── godot-app/     # Godot 4.4+ frontend (v3 FUI Theme, FrameRateGuard, Battle/Map/Workbench scenes)
```
