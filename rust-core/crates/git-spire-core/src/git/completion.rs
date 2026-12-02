use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use crate::snapshot::{FileStatusKind, RefKind, RepoSnapshot};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompletionItem {
    pub insert_text: String,
    pub label: String,
    pub detail: String,
    /// One of `"command"`, `"subcommand"`, `"branch"`, `"remote_branch"`, `"tag"`, `"commit"`, `"ghost"`, `"file"`, `"flag"`.
    pub kind: String,
}

const GIT_SUBCOMMANDS: &[(&str, &str)] = &[
    ("status", "查看工作区与暂存区状态 (0 AP)"),
    ("diff", "查看行级差异 (0 AP)"),
    ("log", "查看提交历史 (0 AP)"),
    ("show", "查看提交详情 (0 AP)"),
    ("reflog", "查看 HEAD 移动轨迹与幽灵提交 (0 AP)"),
    ("fetch", "拉取远端更新 (1 AP)"),
    ("add", "暂存工作区修改 (1 AP)"),
    ("commit", "生成新提交快照 (1 AP)"),
    ("switch", "切换分支 (0/1 AP)"),
    ("branch", "列出或管理分支"),
    ("stash", "储藏工作区修改 (1 AP)"),
    ("restore", "恢复工作区或取消暂存 (1 AP)"),
    ("rebase", "变基重放提交 (2 AP / --continue 0 AP)"),
    ("merge", "合并分支 (2 AP / --continue 0 AP)"),
    ("cherry-pick", "摘取单条提交 (1 AP)"),
    ("reset", "重置分支指针 (2 AP)"),
    ("revert", "生成反向撤销提交 (1 AP)"),
    ("tag", "创建或查看标签 (1 AP)"),
    ("bisect", "二分查找引入缺陷的提交 (0/1 AP)"),
    ("blame", "逐行追溯文件历史作者与提交 (0 AP)"),
    ("worktree", "管理并行工作区 (0/1 AP)"),
    ("clean", "清理未追踪文件与目录 (1 AP)"),
    ("gc", "压缩松散对象为 Packfile (1 AP)"),
    ("cat-file", "查看底层 Git 对象内容 (0 AP)"),
    ("hash-object", "计算或写入底层 Blob 哈希 (0 AP)"),
    ("write-tree", "从暂存区构建底层 Tree 对象 (0 AP)"),
    ("commit-tree", "由 Tree 构建底层 Commit 对象 (0 AP)"),
    ("update-ref", "原子更新底层 Git 引用指针 (1 AP)"),
    ("symbolic-ref", "读写 HEAD 等符号引用 (1 AP)"),
    ("push", "推送分支至远端 (2 AP)"),
    ("pull", "拉取并合并远端分支 (2 AP)"),
];

const SHELL_UTILS: &[(&str, &str)] = &[
    ("git", "Git 版本控制命令"),
    ("ls", "列出沙盒目录文件 (0 AP)"),
    ("cat", "查看文件内容 (0 AP)"),
    ("pwd", "显示当前目录 (0 AP)"),
    ("head", "查看文件前几行 (0 AP)"),
    ("tail", "查看文件末尾 (0 AP)"),
];

/// Zero-latency (<1ms) in-memory Tab completion over the current `RepoSnapshot`.
/// Never spawns `find` or `git` subprocesses.
pub fn complete_input(prefix: &str, snapshot: Option<&RepoSnapshot>) -> Vec<CompletionItem> {
    let trimmed_start = prefix.trim_start();
    let ends_with_space = prefix.ends_with(' ');
    let parts: Vec<&str> = trimmed_start.split_whitespace().collect();

    if parts.is_empty() {
        return SHELL_UTILS
            .iter()
            .map(|(cmd, detail)| CompletionItem {
                insert_text: format!("{cmd} "),
                label: (*cmd).to_string(),
                detail: (*detail).to_string(),
                kind: "command".to_string(),
            })
            .collect();
    }

    // Completing the first word (program name).
    if parts.len() == 1 && !ends_with_space {
        let needle = parts[0];
        let mut items = Vec::new();
        for (cmd, detail) in SHELL_UTILS {
            if cmd.starts_with(needle) {
                items.push(CompletionItem {
                    insert_text: format!("{cmd} "),
                    label: (*cmd).to_string(),
                    detail: (*detail).to_string(),
                    kind: "command".to_string(),
                });
            }
        }
        return items;
    }

    let program = parts[0];
    if program != "git" {
        let token = if ends_with_space {
            ""
        } else {
            parts.last().copied().unwrap_or("")
        };
        let base_prefix = compute_base_prefix(prefix, token, ends_with_space);
        return complete_files(&base_prefix, token, snapshot, false);
    }

    // Completing git subcommand (`git <sub...>`).
    if (parts.len() == 1 && ends_with_space) || (parts.len() == 2 && !ends_with_space) {
        let needle = if ends_with_space { "" } else { parts[1] };
        let base_prefix = compute_base_prefix(prefix, needle, ends_with_space);
        let mut items = Vec::new();
        for (sub, detail) in GIT_SUBCOMMANDS {
            if sub.starts_with(needle) {
                items.push(CompletionItem {
                    insert_text: format!("{base_prefix}{sub} "),
                    label: (*sub).to_string(),
                    detail: (*detail).to_string(),
                    kind: "subcommand".to_string(),
                });
            }
        }
        return items;
    }

    let subcommand = parts[1];
    let token = if ends_with_space {
        ""
    } else {
        parts.last().copied().unwrap_or("")
    };
    let base_prefix = compute_base_prefix(prefix, token, ends_with_space);

    let mut out = Vec::new();
    let mut seen = HashSet::new();

    // Context-sensitive flags first when token starts with `-` or subcommand expects flags.
    if token.starts_with('-')
        || matches!(
            subcommand,
            "rebase" | "merge" | "reset" | "stash" | "bisect" | "worktree" | "cat-file" | "clean"
        )
    {
        let flags: &[(&str, &str)] = match subcommand {
            "rebase" => &[
                ("--continue", "解决冲突后继续变基 (0 AP)"),
                ("--abort", "中止当前变基并回到原状态 (1 AP)"),
                ("-i", "交互式变基"),
            ],
            "merge" => &[
                ("--no-ff", "保留分叉拓扑并生成合并提交"),
                ("--continue", "解决冲突后继续合并 (0 AP)"),
                ("--abort", "中止当前合并 (1 AP)"),
            ],
            "reset" => &[
                ("--soft", "仅移动 HEAD 指针"),
                ("--mixed", "重置 HEAD 与暂存区"),
                ("--hard", "重置三区（慎用）"),
            ],
            "stash" => &[
                ("-u", "包含未追踪文件一起储藏"),
                ("pop", "弹出最近一次储藏"),
                ("list", "列出储藏栈 (0 AP)"),
            ],
            "add" => &[("-p", "交互式拆块暂存"), ("-A", "暂存所有变更")],
            "restore" => &[("--staged", "从暂存区撤回至工作区")],
            "bisect" => &[
                ("start", "启动二分排查会话"),
                ("good", "标记当前提交为正常"),
                ("bad", "标记当前提交为故障"),
                ("reset", "结束二分排查并回到原分支"),
                ("log", "查看二分排查日志 (0 AP)"),
            ],
            "worktree" => &[
                ("list", "列出所有工作区 (0 AP)"),
                ("add", "创建新的并行工作区"),
                ("remove", "移除并行工作区"),
                ("prune", "清理失效工作区记录"),
            ],
            "clean" => &[("-fd", "删除未追踪文件与目录"), ("-n", "仅预览待清理文件 (0 AP)")],
            "cat-file" => &[("-p", "格式化输出对象内容"), ("-t", "查看对象类型")],
            "log" => &[("--oneline", "单行紧凑日志"), ("--graph", "ASCII 分支图")],
            "status" => &[("-sb", "紧凑分支与文件状态")],
            _ => &[],
        };
        for (flag, detail) in flags {
            if flag.starts_with(token) && seen.insert((*flag).to_string()) {
                out.push(CompletionItem {
                    insert_text: format!("{base_prefix}{flag}"),
                    label: (*flag).to_string(),
                    detail: (*detail).to_string(),
                    kind: "flag".to_string(),
                });
            }
        }
    }

    match subcommand {
        "add" | "restore" | "diff" | "blame" => {
            let dirty_first = subcommand == "add" || subcommand == "restore";
            for item in complete_files(&base_prefix, token, snapshot, dirty_first) {
                if seen.insert(item.label.clone()) {
                    out.push(item);
                }
            }
        }
        "fetch" | "push" | "pull" => {
            if "origin".starts_with(token) && seen.insert("origin".to_string()) {
                out.push(CompletionItem {
                    insert_text: format!("{base_prefix}origin"),
                    label: "origin".to_string(),
                    detail: "远端队友仓库".to_string(),
                    kind: "remote_branch".to_string(),
                });
            }
            append_refs(&mut out, &mut seen, &base_prefix, token, snapshot, true, true);
        }
        "switch" | "checkout" | "branch" => {
            append_refs(&mut out, &mut seen, &base_prefix, token, snapshot, true, false);
        }
        "rebase" | "merge" | "reset" | "log" | "show" => {
            append_refs(&mut out, &mut seen, &base_prefix, token, snapshot, true, true);
            append_commits(&mut out, &mut seen, &base_prefix, token, snapshot, true);
        }
        "cherry-pick" | "revert" | "cat-file" | "bisect" => {
            append_commits(&mut out, &mut seen, &base_prefix, token, snapshot, true);
            append_refs(&mut out, &mut seen, &base_prefix, token, snapshot, true, true);
        }
        _ => {
            append_refs(&mut out, &mut seen, &base_prefix, token, snapshot, true, true);
            for item in complete_files(&base_prefix, token, snapshot, false) {
                if seen.insert(item.label.clone()) {
                    out.push(item);
                }
            }
        }
    }

    out.truncate(16);
    out
}

fn compute_base_prefix(full_input: &str, token: &str, ends_with_space: bool) -> String {
    if ends_with_space || token.is_empty() {
        full_input.to_string()
    } else if let Some(stripped) = full_input.strip_suffix(token) {
        stripped.to_string()
    } else {
        full_input.to_string()
    }
}

fn complete_files(
    base_prefix: &str,
    token: &str,
    snapshot: Option<&RepoSnapshot>,
    dirty_first: bool,
) -> Vec<CompletionItem> {
    let Some(snap) = snapshot else {
        return Vec::new();
    };
    let mut items = Vec::new();
    for f in &snap.files {
        if f.status == FileStatusKind::Ignored {
            continue;
        }
        if dirty_first && f.status == FileStatusKind::Clean {
            continue;
        }
        if f.path.starts_with(token) {
            let status_label = match f.status {
                FileStatusKind::Conflicted => "冲突文件",
                FileStatusKind::Modified => "已修改",
                FileStatusKind::Staged => "已暂存",
                FileStatusKind::StagedAndModified => "已暂存+修改",
                FileStatusKind::Untracked => "未追踪",
                FileStatusKind::Deleted => "已删除",
                FileStatusKind::Clean => "干净文件",
                FileStatusKind::Ignored => "忽略",
            };
            items.push(CompletionItem {
                insert_text: format!("{base_prefix}{}", f.path),
                label: f.path.clone(),
                detail: status_label.to_string(),
                kind: "file".to_string(),
            });
        }
    }
    if dirty_first && items.is_empty() {
        // Fall back to all non-ignored files if nothing is dirty.
        return complete_files(base_prefix, token, snapshot, false);
    }
    items
}

fn append_refs(
    out: &mut Vec<CompletionItem>,
    seen: &mut HashSet<String>,
    base_prefix: &str,
    token: &str,
    snapshot: Option<&RepoSnapshot>,
    include_local: bool,
    include_remote: bool,
) {
    let Some(snap) = snapshot else {
        return;
    };
    for r in &snap.refs {
        let (allow, kind, detail) = match r.kind {
            RefKind::LocalBranch => (include_local, "branch", "本地分支"),
            RefKind::RemoteBranch => (include_remote, "remote_branch", "远端跟踪分支"),
            RefKind::Tag => (include_local, "tag", "标签"),
            RefKind::Stash => (false, "stash", "储藏"),
        };
        if !allow {
            continue;
        }
        if r.short_name.starts_with(token) && seen.insert(r.short_name.clone()) {
            let short_oid = &r.target_oid[..r.target_oid.len().min(7)];
            out.push(CompletionItem {
                insert_text: format!("{base_prefix}{}", r.short_name),
                label: r.short_name.clone(),
                detail: format!("{detail} -> {short_oid}"),
                kind: kind.to_string(),
            });
        }
    }
}

fn append_commits(
    out: &mut Vec<CompletionItem>,
    seen: &mut HashSet<String>,
    base_prefix: &str,
    token: &str,
    snapshot: Option<&RepoSnapshot>,
    include_ghosts: bool,
) {
    let Some(snap) = snapshot else {
        return;
    };
    for c in &snap.commits {
        if c.is_dangling && !include_ghosts {
            continue;
        }
        if (c.short_oid.starts_with(token) || c.oid.starts_with(token))
            && seen.insert(c.short_oid.clone())
        {
            out.push(CompletionItem {
                insert_text: format!("{base_prefix}{}", c.short_oid),
                label: c.short_oid.clone(),
                detail: if c.is_dangling {
                    format!("[幽灵] {}", c.summary)
                } else {
                    c.summary.clone()
                },
                kind: if c.is_dangling {
                    "ghost".to_string()
                } else {
                    "commit".to_string()
                },
            });
        }
    }
}
