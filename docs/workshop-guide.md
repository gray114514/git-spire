# Git Spire Custom Workshop Guide

Git Spire supports **external declarative TOML encounter packs**, enabling teams, educators, and community authors to build custom real-Git drills, incident postmortems, and onboarding exercises without touching Rust or GDScript code.

Every workshop encounter runs inside a **fully isolated temporary sandbox** (`GIT_CONFIG_GLOBAL` + isolated `HOME` + `GIT_CONFIG_NOSYSTEM=1`), so custom scenarios can safely exercise branches, remotes, rebases, tags, stashes, worktrees, and bisection without ever touching your host repositories.

---

## 1. Where to Place Custom Packs

Place `.toml` encounter files inside your Godot user data `workshop/` directory:

| Platform | Default `user://workshop/` Path |
|---|---|
| **macOS** | `~/Library/Application Support/Godot/app_userdata/Git Spire/workshop/` |
| **Linux** | `~/.local/share/godot/app_userdata/Git Spire/workshop/` |
| **Windows** | `%APPDATA%\Godot\app_userdata\Git Spire\workshop\` |

You can organize encounters in two ways:
1. **Loose encounter file**: drop `my_incident.toml` directly in `workshop/`.
2. **Pack folder** (recommended for teams): create a subdirectory such as `workshop/team_onboarding/` with an optional `pack.toml` manifest alongside one or more encounter `.toml` files:

```toml
# workshop/team_onboarding/pack.toml (optional)
id = "team_onboarding"
title = "Acme Backend Onboarding Pack"
author = "Platform Engineering"
```

Open **关卡工坊 / 全幕演练** from the Git Spire title screen and click **↻ 重新扫描** to load or refresh packs immediately.

---

## 2. Encounter TOML Schema

Each encounter `.toml` file has four sections:

### 2.1 `[meta]`

| Field | Type | Default | Description |
|---|---|---|---|
| `id` | `string` | *(required)* | Unique encounter slug (e.g. `"custom_hotfix_drill"`). |
| `act` | `int` | *(required)* | Difficulty tier (`1`, `2`, or `3`). |
| `floor` | `int` | `1` | Display floor index in the HUD header. |
| `kind` | `string` | *(required)* | `"battle"`, `"elite"`, or `"boss"`. |
| `title` | `string` | *(required)* | Encounter headline shown in the HUD and browser. |
| `enemy_name` | `string` | *(required)* | Adversary label (e.g. `"AI 队友 origin"` or `"CI Pipeline"`). |
| `enemy_dialogue` | `string` | `""` | Opening flavor quote displayed in the right-hand panel. |
| `par_turns` | `int` | `4` | Target turn budget shown in `TURN.01/04`. |
| `max_hp` | `int` | `80` | Starting repository stability (HP). |
| `max_ap` | `int` | `3` | Action Points per turn (`99` for unlimited sandbox drills). |
| `starter_deck` | `string[]` | `[]` | Card IDs from `godot-app/data/cards.toml` (e.g. `"fetch"`, `"add_all"`, `"add_patch"`, `"commit"`, `"switch_branch"`, `"stash"`, `"rebase"`, `"merge"`, `"cherry_pick"`, `"revert"`, `"reset_hard"`, `"tag"`, `"bisect"`, `"blame"`, `"worktree"`, `"clean"`, `"plumbing_cat_file"`, `"reflog_eye"`). |
| `starting_relics` | `string[]` | `[]` | Relic IDs from `godot-app/data/relics.toml` (e.g. `".gitignore"`, `"rerere"`, `"reflog_watch"`, `"pre_commit_shield"`, `"alias_feather"`, `"autostash_belt"`, `"bisect_automator"`, `"worktree_anchor"`). |

### 2.2 `[repos.<name>]`

Defines one or more real Git repositories inside the encounter sandbox. Standalone repositories (such as `[repos.origin]`) initialize first; repositories with `clone_from` initialize afterward. At minimum, include `[repos.yours]`.

| Field | Type | Description |
|---|---|---|
| `clone_from` | `string` *(optional)* | Clones an already-initialized repo in the same sandbox (e.g. `"origin"`). |
| `init_script` | `string` | Line-by-line setup script supporting `write <path> "<escaped content>"`, `append <path> "<content>"`, `rm <path>`, `mkdir <path>`, and real `git ...` commands. |

### 2.3 `[[enemy_turns]]` *(optional)*

Scripted actions executed by the AI adversary or CI system at the end of a turn if win conditions are not yet satisfied.

| Field | Type | Default | Description |
|---|---|---|---|
| `turn` | `int` | *(required)* | 1-based turn number on which this intent fires. |
| `intent_title` | `string` | *(required)* | Short headline shown in the red Next Intent panel. |
| `intent_desc` | `string` | *(required)* | Player-facing explanation of what will happen. |
| `dialogue` | `string` | `""` | Updated adversary quote when the turn fires. |
| `damage_if_unhandled` | `int` | `0` | Stability (HP) lost when this turn executes. |
| `repo` | `string` | `"origin"` | Which sandbox repository executes `script` (`"origin"` or `"yours"`). |
| `script` | `string` | `""` | Same mini-DSL as `init_script` (`write`, `append`, `rm`, `git ...`). |

### 2.4 `[[win_conditions]]`

Every entry defines a player-visible `label` and a zero-fork `[win_conditions.check]` evaluated directly via `gix` against the live sandbox repositories. When **all** assertions pass, the encounter is won immediately.

| `type` | Parameters (`repo` defaults to `"yours"`) | Passes When |
|---|---|---|
| `ref_exists` | `ref_name` (alias `ref`) | Reference resolves to a valid commit OID. |
| `ref_matches_remote` | `ref_name`, `remote_repo` (`"origin"`), `remote_ref` (`"refs/heads/main"`), `require_ahead_of` *(opt)* | Local ref OID equals remote ref OID (and optionally strictly descends from `require_ahead_of`). |
| `is_linear_descendant` | `branch`, `ancestor`, `clean_worktree` (`false`), `no_conflicts` (`true`), `no_in_progress_op` (`true`) | `branch` descends from `ancestor` with no merge commits along the chain. |
| `branch_exists` | `branch` | Local branch `refs/heads/<branch>` exists. |
| `branch_merged_into` | `branch`, `into` | `branch` tip is an ancestor of `into`. |
| `head_on_branch` | `branch` | `HEAD` is symbolic and points to `refs/heads/<branch>`. |
| `head_detached` | `expected` (`true`) | `HEAD` detached state equals `expected`. |
| `tag_exists` | `tag` | Tag `refs/tags/<tag>` exists. |
| `clean_worktree` | *(none)* | Every working-tree file is `Clean` or `Ignored`. |
| `no_untracked_files` | *(none)* | Zero `Untracked` files exist in working tree. |
| `no_file_matching` | `pattern` | No non-ignored, non-deleted file matches `pattern` (supports `*` wildcards). |
| `file_contains` | `path`, `substring` | File `<repo>/<path>` exists and contains `substring`. |
| `file_staged` | `path` | File is staged in the Git index (`Staged` or `StagedAndModified`). |
| `file_clean` | `path` | File status is `Clean` or `Ignored`. |
| `file_not_in_index` | `path` | File is absent from the Git index (useful for `git rm --cached` / `git restore --staged`). |
| `stash_count_at_least` | `min_count` | Number of entries in `.git/logs/refs/stash` is `>= min_count`. |
| `commit_count_on_branch` | `branch`, `min_commits`, `max_commits` *(opt)* | First-parent commit count on `branch` is within `[min_commits, max_commits]`. |
| `commit_count_at_least` | `branch` *(opt, default HEAD)*, `min_commits` | First-parent commit count is `>= min_commits`. |
| `commit_message_contains` | `branch` *(opt, default HEAD)*, `substring` | Tip commit message contains `substring`. |

---

## 3. Copy-Paste Minimal Template

Save this file as `user://workshop/custom_cherry_pick_drill.toml` and reload the Workshop browser:

```toml
[meta]
id = "custom_cherry_pick_drill"
act = 2
floor = 1
kind = "battle"
title = "自定义演练 · 抢救线上支付补丁"
enemy_name = "CI Gatekeeper"
enemy_dialogue = "只把 hotfix 分支上的支付修复摘取到 main，不要把实验代码带进来！"
par_turns = 3
max_hp = 80
max_ap = 3
starter_deck = [
    "switch_branch",
    "cherry_pick",
    "tag",
    "commit",
]
starting_relics = [
    ".gitignore",
    "reflog_watch",
]

[repos.yours]
init_script = '''
write app.ts "export const version = \"1.0.0\";\n"
write pay.ts "export const feeRate = 0.05;\n"
git add .
git commit -m "chore: baseline v1.0.0"

git switch -c hotfix/pay
write pay.ts "export const feeRate = 0.02;\n"
git add pay.ts
git commit -m "fix(pay): lower feeRate to 0.02"

write experimental.ts "export const unfinished = true;\n"
git add experimental.ts
git commit -m "wip: experimental banner"

git switch main
'''

[[enemy_turns]]
turn = 2
intent_title = "发布窗口超时"
intent_desc = "若未及时完成补丁摘取与版本打标，CI 将发出稳定性告警"
dialogue = "发布冻结窗口只剩最后 1 个回合！"
damage_if_unhandled = 10
repo = "yours"
script = ""

[[win_conditions]]
label = "HEAD 位于 main 分支且工作区干净"
[win_conditions.check]
type = "head_on_branch"
branch = "main"

[[win_conditions]]
label = "main 上的 pay.ts 已包含 feeRate = 0.02"
[win_conditions.check]
type = "file_contains"
path = "pay.ts"
substring = "feeRate = 0.02"

[[win_conditions]]
label = "未混入 experimental.ts 实验文件"
[win_conditions.check]
type = "no_file_matching"
pattern = "experimental.ts"

[[win_conditions]]
label = "已为修复版本打上 v1.0.1 标签"
[win_conditions.check]
type = "tag_exists"
tag = "v1.0.1"
```

---

## 4. Validation & Troubleshooting

- Malformed TOML files never crash Git Spire: `scan_workshop_packs` safely skips invalid files and surfaces parse diagnostics in the pack summary.
- Ensure every card ID in `starter_deck` exists in `godot-app/data/cards.toml` (and relic IDs exist in `godot-app/data/relics.toml`), or players can always complete the encounter via the embedded real PTY terminal in **Pure CLI Mode**.
- Test your pack directly in Pure CLI mode from the Workshop browser (`纯 CLI 模式` checkbox) to verify that all win assertions are solvable with clean Git commands.
