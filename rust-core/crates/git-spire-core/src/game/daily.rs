use std::collections::BTreeMap;

use crate::game::content::{
    EncounterDef, EncounterMeta, EnemyTurnDef, RepoSetupDef, WinConditionCheck, WinConditionDef,
};
use crate::game::engine::SplitMix64;

const SERVICES: [&str; 6] = ["auth", "billing", "gateway", "ledger", "router", "worker"];
const FEATURE_TAGS: [&str; 6] = ["oauth", "cache", "retry", "quota", "webhook", "trace"];

/// Deterministically synthesizes a realistic chaotic production incident encounter from `date_seed`
/// (e.g. `20261203`), rotating cleanly across 3 distinct production disaster archetypes:
///
/// 1. **Diverged Hotfix + Reflog Ghost**: `origin/main` pushed ahead + diverged `feat/daily`
///    + abandoned reflog ghost commit + dirty untracked temp file.
/// 2. **Detached HEAD + Leaked Secret Commit**: detached `HEAD` with an uncommitted hotfix and a
///    force-tracked `.env` secret needing branch rescue & index purge.
/// 3. **Regression Hunt + Release Tag**: 6-commit history with a hidden broken config commit needing
///    `bisect` / investigation, clean config restoration, and a `v-daily` release tag on `main`.
pub fn generate_daily_encounter(date_seed: u64) -> EncounterDef {
    let mut rng = SplitMix64::new(date_seed ^ 0xD411_7EED_C0DE_5EED);
    let archetype = (date_seed % 3) as usize;
    let service = SERVICES[rng.next_usize_inclusive(SERVICES.len() - 1)];
    let feature_tag = FEATURE_TAGS[rng.next_usize_inclusive(FEATURE_TAGS.len() - 1)];
    let minor_ver = 1 + rng.next_usize_inclusive(8);
    let incident_code = 100 + (rng.next_u64() % 900);

    match archetype {
        0 => build_diverged_hotfix_ghost(date_seed, service, feature_tag, minor_ver, incident_code),
        1 => build_detached_leaked_secret(date_seed, service, feature_tag, minor_ver, incident_code),
        _ => build_regression_hunt_tag(
            date_seed,
            service,
            minor_ver,
            incident_code,
            &mut rng,
        ),
    }
}

fn build_diverged_hotfix_ghost(
    date_seed: u64,
    service: &str,
    feature_tag: &str,
    minor_ver: usize,
    incident_code: u64,
) -> EncounterDef {
    let id = format!("daily_{date_seed}");
    let branch_name = format!("feat/daily-{feature_tag}");
    let service_file = format!("{service}.ts");

    let origin_script = format!(
        concat!(
            "write .gitignore \"*.log\\n*.tmp\\n\"\n",
            "write {service_file} \"export const {service} = \\\"v1.0\\\";\\n\"\n",
            "git add .\n",
            "git commit -m \"chore: init {service} service\"\n",
            "write config.toml \"service = \\\"{service}\\\"\\nversion = \\\"1.{minor_ver}\\\"\\n\"\n",
            "git add .\n",
            "git commit -m \"release: v1.{minor_ver} baseline\"\n",
            "write {service_file} \"export const {service} = \\\"v1.{minor_ver}-hotfix-{incident_code}\\\";\\n\"\n",
            "git add {service_file}\n",
            "git commit -m \"hotfix(INC-{incident_code}): urgent prod patch on {service}\"\n",
        ),
        service_file = service_file,
        service = service,
        minor_ver = minor_ver,
        incident_code = incident_code,
    );

    let yours_script = format!(
        concat!(
            "git switch -c {branch_name} HEAD~1\n",
            "write ghost_experiment.ts \"export const abandoned = \\\"INC-{incident_code}\\\";\\n\"\n",
            "git add .\n",
            "git commit -m \"wip: abandoned {feature_tag} attempt\"\n",
            "git reset --hard HEAD~1\n",
            "write {service_file} \"export const {service} = \\\"v1.{minor_ver}-{feature_tag}\\\";\\n\"\n",
            "git add {service_file}\n",
            "git commit -m \"feat({service}): implement {feature_tag}\"\n",
            "write metrics.ts \"export const metricTag = \\\"{feature_tag}\\\";\\n\"\n",
            "git add metrics.ts\n",
            "git commit -m \"chore({service}): add {feature_tag} telemetry\"\n",
            "write scratch.log \"ignored debug trace\\n\"\n",
            "write scratch_notes.wip \"temp emergency checklist\\n\"\n",
        ),
        branch_name = branch_name,
        incident_code = incident_code,
        feature_tag = feature_tag,
        service_file = service_file,
        service = service,
        minor_ver = minor_ver,
    );

    let mut repos = BTreeMap::new();
    repos.insert(
        "origin".to_string(),
        RepoSetupDef {
            clone_from: None,
            init_script: origin_script,
            post_clone_script: String::new(),
        },
    );
    repos.insert(
        "yours".to_string(),
        RepoSetupDef {
            clone_from: Some("origin".to_string()),
            init_script: yours_script,
            post_clone_script: String::new(),
        },
    );

    let enemy_turns = vec![
        EnemyTurnDef {
            turn: 1,
            intent_title: format!("INC-{incident_code} 热修跟进"),
            intent_desc: format!(
                "向 origin/main 追加监控断言，若 {branch_name} 未线性变基收口将造成 12 点稳定度伤害"
            ),
            dialogue: format!(
                "线上 INC-{incident_code} 已经把 {service_file} 紧急热修推上 origin/main，快整理分叉并清理工作区！"
            ),
            damage_if_unhandled: 12,
            repo: "origin".to_string(),
            script: format!(
                "write config.toml \"service = \\\"{service}\\\"\\nversion = \\\"1.{minor_ver}\\\"\\nincident = \\\"INC-{incident_code}\\\"\\n\"\ngit add config.toml\ngit commit -m \"ops(INC-{incident_code}): pin prod monitor\"\n"
            ),
        },
        EnemyTurnDef {
            turn: 2,
            intent_title: "发布闸门超时".to_string(),
            intent_desc: "未完成的变基或残留未追踪文件将触发发布阻断（-15 HP）".to_string(),
            dialogue: "CI 流水线还在等一条干净无冲突的线性历史！".to_string(),
            damage_if_unhandled: 15,
            repo: "origin".to_string(),
            script: String::new(),
        },
    ];

    let win_conditions = vec![
        WinConditionDef {
            label: "已同步远端 origin/main 最新提交".to_string(),
            check: WinConditionCheck::RefMatchesRemote {
                repo: "yours".to_string(),
                ref_name: "refs/remotes/origin/main".to_string(),
                remote_repo: "origin".to_string(),
                remote_ref: "refs/heads/main".to_string(),
                require_ahead_of: None,
            },
        },
        WinConditionDef {
            label: format!("{branch_name} 线性变基至 origin/main 且无冲突"),
            check: WinConditionCheck::IsLinearDescendant {
                repo: "yours".to_string(),
                branch: branch_name,
                ancestor: "refs/remotes/origin/main".to_string(),
                clean_worktree: true,
                no_conflicts: true,
                no_in_progress_op: true,
            },
        },
        WinConditionDef {
            label: "清理工作区并消除未追踪临时文件".to_string(),
            check: WinConditionCheck::NoUntrackedFiles {
                repo: "yours".to_string(),
            },
        },
    ];

    EncounterDef {
        meta: EncounterMeta {
            id,
            act: 3,
            floor: 1,
            kind: "daily".to_string(),
            title: format!("每日生产急救 · INC-{incident_code} 分叉热修与幽灵残片"),
            enemy_name: format!("生产事故 INC-{incident_code}"),
            enemy_dialogue: format!(
                "seed #{date_seed}：{service} 服务远端已强推热修，本地分支分叉、reflog 残留幽灵提交，且工作区散落未追踪临时文件！"
            ),
            par_turns: 4,
            max_hp: 80,
            max_ap: 3,
            starter_deck: vec![
                "fetch".to_string(),
                "stash".to_string(),
                "rebase".to_string(),
                "rebase".to_string(),
                "add_all".to_string(),
                "commit".to_string(),
                "reflog_eye".to_string(),
                "cherry_pick".to_string(),
                "switch_branch".to_string(),
                "restore_wd".to_string(),
            ],
            starting_relics: vec![
                ".gitignore".to_string(),
                "rerere".to_string(),
                "reflog_watch".to_string(),
                "pre_commit_shield".to_string(),
            ],
        },
        tutorial: None,
        puzzle: None,
        repos,
        enemy_turns,
        win_conditions,
    }
}

fn build_detached_leaked_secret(
    date_seed: u64,
    service: &str,
    feature_tag: &str,
    minor_ver: usize,
    incident_code: u64,
) -> EncounterDef {
    let id = format!("daily_{date_seed}");
    let service_file = format!("{service}.ts");

    let yours_script = format!(
        concat!(
            "write .gitignore \"*.log\\n.env\\n\"\n",
            "write {service_file} \"export const {service} = \\\"v1.{minor_ver}\\\";\\n\"\n",
            "git add .\n",
            "git commit -m \"chore: baseline {service} v1.{minor_ver}\"\n",
            "write deploy.toml \"region = \\\"ap-east\\\"\\nfeature = \\\"{feature_tag}\\\"\\n\"\n",
            "git add deploy.toml\n",
            "git commit -m \"ops: add deploy manifest\"\n",
            "git checkout --detach HEAD\n",
            "write .env \"PROD_API_KEY=sk-live-INC-{incident_code}\\n\"\n",
            "git add -f .env\n",
            "git commit -m \"wip: emergency debug with leaked .env\"\n",
            "write {service_file} \"export const {service} = \\\"v1.{minor_ver}\\\";\\nexport const hotfix = true;\\n\"\n",
        ),
        service_file = service_file,
        service = service,
        minor_ver = minor_ver,
        feature_tag = feature_tag,
        incident_code = incident_code,
    );

    let mut repos = BTreeMap::new();
    repos.insert(
        "yours".to_string(),
        RepoSetupDef {
            clone_from: None,
            init_script: yours_script,
            post_clone_script: String::new(),
        },
    );

    let enemy_turns = vec![
        EnemyTurnDef {
            turn: 1,
            intent_title: format!("密钥审计扫描 INC-{incident_code}"),
            intent_desc: "安全网关正在扫描暂存区与提交索引中的 .env 密钥并检查游离 HEAD（-12 HP）"
                .to_string(),
            dialogue: format!(
                "告警！检测到 .env 被强制追踪且 HEAD 处于 Detached 游离态，立即抢救 {service_file} 并剥离密钥！"
            ),
            damage_if_unhandled: 12,
            repo: "yours".to_string(),
            script: String::new(),
        },
        EnemyTurnDef {
            turn: 2,
            intent_title: "合规熔断".to_string(),
            intent_desc: "密钥泄漏超过 SLA 时限将触发生产熔断（-16 HP）".to_string(),
            dialogue: "使用 git switch -c 抢救分支 + git rm --cached .env 剥离索引并固化补丁！"
                .to_string(),
            damage_if_unhandled: 16,
            repo: "yours".to_string(),
            script: String::new(),
        },
    ];

    let win_conditions = vec![
        WinConditionDef {
            label: "HEAD 已脱离 Detached 游离态并附着到本地分支".to_string(),
            check: WinConditionCheck::HeadDetached {
                repo: "yours".to_string(),
                expected: false,
            },
        },
        WinConditionDef {
            label: "敏感文件 .env 已从 Git 追踪索引（Index）中移除".to_string(),
            check: WinConditionCheck::FileNotInIndex {
                repo: "yours".to_string(),
                path: ".env".to_string(),
            },
        },
        WinConditionDef {
            label: format!("{service_file} 保留 hotfix = true 抢救补丁"),
            check: WinConditionCheck::FileContains {
                repo: "yours".to_string(),
                path: service_file,
                substring: "hotfix = true".to_string(),
            },
        },
        WinConditionDef {
            label: "工作区与暂存区完全干净".to_string(),
            check: WinConditionCheck::CleanWorktree {
                repo: "yours".to_string(),
            },
        },
    ];

    EncounterDef {
        meta: EncounterMeta {
            id,
            act: 3,
            floor: 1,
            kind: "daily".to_string(),
            title: format!("每日生产急救 · INC-{incident_code} 游离态密钥泄漏"),
            enemy_name: format!("安全审计警报 INC-{incident_code}"),
            enemy_dialogue: format!(
                "seed #{date_seed}：你在 Detached HEAD 上误把 .env 密钥塞进了索引，还带着未提交的 {service} 急救补丁！"
            ),
            par_turns: 4,
            max_hp: 80,
            max_ap: 3,
            starter_deck: vec![
                "switch_create".to_string(),
                "rm_cached".to_string(),
                "add_all".to_string(),
                "add_patch".to_string(),
                "commit".to_string(),
                "commit_amend".to_string(),
                "restore_staged".to_string(),
                "stash".to_string(),
                "reset_soft".to_string(),
            ],
            starting_relics: vec![
                ".gitignore".to_string(),
                "pre_commit_shield".to_string(),
                "default_branch_seal".to_string(),
            ],
        },
        tutorial: None,
        puzzle: None,
        repos,
        enemy_turns,
        win_conditions,
    }
}

fn build_regression_hunt_tag(
    date_seed: u64,
    service: &str,
    minor_ver: usize,
    incident_code: u64,
    rng: &mut SplitMix64,
) -> EncounterDef {
    let id = format!("daily_{date_seed}");
    // Inject the broken config deterministically at commit index 2, 3, or 4 (0-based out of 6 commits).
    let culprit_step = 2 + rng.next_usize_inclusive(2);

    let mut script = String::new();
    script.push_str("write .gitignore \"*.log\\n\"\n");

    let steps: [(&str, &str, &str); 6] = [
        (
            "config.toml",
            "service = \"__SVC__\"\ntimeout_ms = 3000\nretries = 3\n",
            "chore: init safe prod config",
        ),
        (
            "health.ts",
            "export const health = () => \"ok\";\n",
            "feat: add liveness probe",
        ),
        (
            "pool.ts",
            "export const poolSize = 16;\n",
            "refactor: tune worker pool",
        ),
        (
            "cache.ts",
            "export const cacheTtl = 60;\n",
            "perf: enable response cache",
        ),
        (
            "runbook.md",
            "# Incident Runbook\nVerify timeout_ms >= 3000.\n",
            "docs: update oncall runbook",
        ),
        (
            "dashboard.ts",
            "export const dashboard = true;\n",
            "chore: wire latency dashboard",
        ),
    ];

    for (idx, (file, body, msg)) in steps.iter().enumerate() {
        if idx == culprit_step {
            script.push_str(&format!(
                "write config.toml \"service = \\\"{service}\\\"\\ntimeout_ms = 0\\nretries = 0\\n# regression INC-{incident_code}\\n\"\n"
            ));
            script.push_str("git add config.toml\n");
            script.push_str(&format!(
                "git commit -m \"perf({service}): aggressive v1.{minor_ver} timeout tweak\"\n"
            ));
        } else {
            let rendered = body
                .replace("__SVC__", service)
                .replace('\n', "\\n")
                .replace('"', "\\\"");
            script.push_str(&format!("write {file} \"{rendered}\"\n"));
            script.push_str(&format!("git add {file}\n"));
            script.push_str(&format!("git commit -m \"{msg}\"\n"));
        }
    }

    let mut repos = BTreeMap::new();
    repos.insert(
        "yours".to_string(),
        RepoSetupDef {
            clone_from: None,
            init_script: script,
            post_clone_script: String::new(),
        },
    );

    let enemy_turns = vec![
        EnemyTurnDef {
            turn: 1,
            intent_title: format!("INC-{incident_code} 回归风暴"),
            intent_desc: "生产超时配置被破坏为 timeout_ms = 0，每回合消耗 10 点仓库稳定度"
                .to_string(),
            dialogue: format!(
                "6 条提交里藏着把 {service} 超时改坏的元凶！用 git bisect / git log 定位并修复，再打上 v-daily 标签！"
            ),
            damage_if_unhandled: 10,
            repo: "yours".to_string(),
            script: String::new(),
        },
        EnemyTurnDef {
            turn: 2,
            intent_title: "SLA 告警升级".to_string(),
            intent_desc: "未恢复 config.toml 或缺少 v-daily 发布标签（-14 HP）".to_string(),
            dialogue: "提醒：可用 git bisect start HEAD HEAD~5 定位坏提交，或 revert 后 git tag v-daily！"
                .to_string(),
            damage_if_unhandled: 14,
            repo: "yours".to_string(),
            script: String::new(),
        },
    ];

    let win_conditions = vec![
        WinConditionDef {
            label: "config.toml 已恢复安全的 timeout_ms = 3000 配置".to_string(),
            check: WinConditionCheck::FileContains {
                repo: "yours".to_string(),
                path: "config.toml".to_string(),
                substring: "timeout_ms = 3000".to_string(),
            },
        },
        WinConditionDef {
            label: "已在 main 上创建发布标签 v-daily".to_string(),
            check: WinConditionCheck::TagExists {
                repo: "yours".to_string(),
                tag: "v-daily".to_string(),
            },
        },
        WinConditionDef {
            label: "HEAD 位于 main 分支且工作区干净".to_string(),
            check: WinConditionCheck::HeadOnBranch {
                repo: "yours".to_string(),
                branch: "main".to_string(),
            },
        },
        WinConditionDef {
            label: "工作区与暂存区完全干净".to_string(),
            check: WinConditionCheck::CleanWorktree {
                repo: "yours".to_string(),
            },
        },
    ];

    EncounterDef {
        meta: EncounterMeta {
            id,
            act: 3,
            floor: 1,
            kind: "daily".to_string(),
            title: format!("每日生产急救 · INC-{incident_code} 回归排查与发版标签"),
            enemy_name: format!("潜伏回归 INC-{incident_code}"),
            enemy_dialogue: format!(
                "seed #{date_seed}：6 条提交中混入了导致 {service} 线上雪崩的错误配置！定位元凶、修复配置并打上 v-daily 发布标签！"
            ),
            par_turns: 4,
            max_hp: 80,
            max_ap: 3,
            starter_deck: vec![
                "add_all".to_string(),
                "commit".to_string(),
                "restore_wd".to_string(),
                "reset_mixed".to_string(),
                "reflog_eye".to_string(),
                "cherry_pick".to_string(),
                "switch_branch".to_string(),
                "stash".to_string(),
            ],
            starting_relics: vec![
                "reflog_watch".to_string(),
                "diff_patience_lens".to_string(),
                "default_branch_seal".to_string(),
            ],
        },
        tutorial: None,
        puzzle: None,
        repos,
        enemy_turns,
        win_conditions,
    }
}
