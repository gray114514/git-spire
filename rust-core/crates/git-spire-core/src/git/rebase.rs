use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::path::Path;
use std::process::Command;

use gix::bstr::ByteSlice;
use gix::hash::ObjectId;
use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::game::encounter::resolve_ref_oid;
use crate::git::sandbox::SandboxManager;
use crate::terminal::pty::PtyExecOutput;

#[derive(Debug, Error)]
pub enum RebaseError {
    #[error("failed to open repository at {0}: {1}")]
    OpenRepo(String, String),
    #[error("could not resolve base ref '{0}'")]
    BaseRefNotFound(String),
    #[error("HEAD has no commit to rebase")]
    UnbornHead,
    #[error("invalid rebase action '{0}' (expected pick, squash, fixup, reword, or drop)")]
    InvalidAction(String),
    #[error("rebase plan cannot be empty")]
    EmptyPlan,
    #[error("sandbox/io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("sandbox error: {0}")]
    Sandbox(#[from] crate::git::sandbox::SandboxError),
    #[error("interactive rebase execution failed: {0}")]
    Exec(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RebasePlanCommit {
    pub oid: String,
    pub short_oid: String,
    pub summary: String,
    /// Default `"pick"`; UI can mutate to `"pick" | "squash" | "fixup" | "reword" | "drop"`.
    pub action: String,
    pub diff_summary: String,
    #[serde(default)]
    pub new_message: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RebasePlan {
    pub base_ref: String,
    pub base_oid: String,
    pub base_short_oid: String,
    pub base_summary: String,
    pub commits: Vec<RebasePlanCommit>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RebaseOp {
    pub oid: String,
    #[serde(default)]
    pub short_oid: String,
    pub action: String,
    #[serde(default)]
    pub new_message: String,
}

/// Walks `base_ref..HEAD` in chronological order (oldest -> newest) purely in memory via `gix`
/// (0 shell forks), building the interactive rebase plan for the modal sequence editor.
pub fn build_rebase_plan(repo_path: &Path, base_ref: &str) -> Result<RebasePlan, RebaseError> {
    let repo = gix::open(repo_path)
        .map_err(|e| RebaseError::OpenRepo(repo_path.display().to_string(), e.to_string()))?;

    let head = repo
        .head()
        .map_err(|e| RebaseError::OpenRepo(repo_path.display().to_string(), e.to_string()))?;
    let head_id = head.id().ok_or(RebaseError::UnbornHead)?.detach();

    let resolved_base_ref = base_ref.trim();
    let base_oid = resolve_ref_or_rev(&repo, repo_path, resolved_base_ref)
        .ok_or_else(|| RebaseError::BaseRefNotFound(resolved_base_ref.to_string()))?;

    let base_oid_hex = base_oid.to_hex().to_string();
    let base_short_oid = base_oid_hex.chars().take(7).collect::<String>();
    let base_summary = repo
        .find_commit(base_oid)
        .ok()
        .map(|c| commit_summary(&c))
        .unwrap_or_default();

    // Collect all commits reachable from `base_oid`.
    let mut base_reachable: HashSet<ObjectId> = HashSet::new();
    let mut queue: VecDeque<ObjectId> = VecDeque::new();
    base_reachable.insert(base_oid);
    queue.push_back(base_oid);
    while let Some(oid) = queue.pop_front() {
        if let Ok(commit) = repo.find_commit(oid) {
            for parent in commit.parent_ids() {
                let p_oid = parent.detach();
                if base_reachable.insert(p_oid) {
                    queue.push_back(p_oid);
                }
            }
        }
    }

    // Walk first-parent history from HEAD back to `base_reachable`.
    let mut commits: Vec<RebasePlanCommit> = Vec::new();
    let mut current = head_id;
    let mut guard = 0usize;
    while !base_reachable.contains(&current) && guard < 128 {
        let Ok(commit) = repo.find_commit(current) else {
            break;
        };
        let oid_hex = current.to_hex().to_string();
        let short_oid = oid_hex.chars().take(7).collect::<String>();
        let summary = commit_summary(&commit);
        let first_parent = commit.parent_ids().next().map(|p| p.detach());
        let diff_summary = summarize_commit_diff(&repo, &commit, first_parent);

        commits.push(RebasePlanCommit {
            oid: oid_hex,
            short_oid,
            summary,
            action: "pick".to_string(),
            diff_summary,
            new_message: String::new(),
        });

        let Some(next_parent) = first_parent else {
            break;
        };
        current = next_parent;
        guard += 1;
    }

    // Chronological oldest -> newest (matching git-rebase-todo ordering).
    commits.reverse();

    Ok(RebasePlan {
        base_ref: resolved_base_ref.to_string(),
        base_oid: base_oid_hex,
        base_short_oid,
        base_summary,
        commits,
    })
}

/// Executes a REAL `git rebase -i <base_ref>` strictly inside the isolated sandbox by writing
/// deterministic POSIX editor shims into `<sandbox_dir>/bin/` for `GIT_SEQUENCE_EDITOR` and
/// `GIT_EDITOR` (supporting `pick`, `squash`, `fixup`, `reword`, `drop` without ever launching
/// an interactive TTY editor or hanging).
pub fn execute_interactive_rebase(
    sandbox: &SandboxManager,
    sandbox_dir: &Path,
    repo_dir: &Path,
    base_ref: &str,
    ops: &[RebaseOp],
) -> Result<PtyExecOutput, RebaseError> {
    if ops.is_empty() {
        return Err(RebaseError::EmptyPlan);
    }

    let canonical_sandbox = fs::canonicalize(sandbox_dir)?;
    if !canonical_sandbox.starts_with(sandbox.root()) {
        return Err(RebaseError::Sandbox(
            crate::git::sandbox::SandboxError::PathEscape(
                canonical_sandbox.display().to_string(),
                sandbox.root().display().to_string(),
            ),
        ));
    }

    let repo = gix::open(repo_dir)
        .map_err(|e| RebaseError::OpenRepo(repo_dir.display().to_string(), e.to_string()))?;

    let mut todo_lines = Vec::with_capacity(ops.len());
    let mut editor_messages: Vec<String> = Vec::new();
    let mut active_chain_messages: Vec<String> = Vec::new();
    let mut active_chain_has_squash = false;

    for (idx, op) in ops.iter().enumerate() {
        let action = op.action.trim().to_ascii_lowercase();
        if !matches!(
            action.as_str(),
            "pick" | "squash" | "fixup" | "reword" | "drop"
        ) {
            return Err(RebaseError::InvalidAction(op.action.clone()));
        }

        let token_oid = if !op.oid.trim().is_empty() {
            op.oid.trim()
        } else {
            op.short_oid.trim()
        };
        if token_oid.is_empty() {
            return Err(RebaseError::Exec(format!(
                "rebase op at index {idx} has empty oid"
            )));
        }
        let short = token_oid.chars().take(12).collect::<String>();

        let orig_summary = resolve_commit_summary(&repo, token_oid)
            .unwrap_or_else(|| "commit".to_string());
        let cleaned_summary = orig_summary.replace('\n', " ");

        todo_lines.push(format!("{action} {short} {cleaned_summary}"));

        // Predict Git's exact GIT_EDITOR invocation sequence:
        // - `reword` triggers GIT_EDITOR immediately after picking the commit.
        // - A sequence of `squash` commits triggers ONE GIT_EDITOR at the end of the squash group.
        // - `fixup` and `drop` do NOT trigger GIT_EDITOR (unless mixed with squash in the same group).
        match action.as_str() {
            "pick" => {
                if active_chain_has_squash {
                    editor_messages.push(join_chain_messages(&active_chain_messages));
                }
                active_chain_messages.clear();
                active_chain_has_squash = false;
                active_chain_messages.push(orig_summary);
            }
            "reword" => {
                if active_chain_has_squash {
                    editor_messages.push(join_chain_messages(&active_chain_messages));
                }
                active_chain_messages.clear();
                active_chain_has_squash = false;
                let msg = if !op.new_message.trim().is_empty() {
                    op.new_message.trim().to_string()
                } else {
                    orig_summary
                };
                editor_messages.push(msg.clone());
                active_chain_messages.push(msg);
            }
            "squash" => {
                active_chain_has_squash = true;
                if !op.new_message.trim().is_empty() {
                    // Explicit override replaces the combined squash message.
                    active_chain_messages.clear();
                    active_chain_messages.push(op.new_message.trim().to_string());
                } else {
                    active_chain_messages.push(orig_summary);
                }
            }
            "fixup" | "drop" => {
                // `fixup` discards its own commit message; `drop` drops the commit completely.
            }
            _ => {}
        }
    }
    if active_chain_has_squash {
        editor_messages.push(join_chain_messages(&active_chain_messages));
    }

    let bin_dir = canonical_sandbox.join("bin");
    fs::create_dir_all(&bin_dir)?;

    let todo_path = bin_dir.join("rebase_todo.txt");
    let mut todo_body = todo_lines.join("\n");
    todo_body.push('\n');
    fs::write(&todo_path, &todo_body)?;

    // Write numbered message files + counter so GIT_EDITOR deterministically writes each expected
    // message in order without ever blocking or launching vim.
    let msg_dir = bin_dir.join("rebase_msgs");
    if msg_dir.exists() {
        let _ = fs::remove_dir_all(&msg_dir);
    }
    fs::create_dir_all(&msg_dir)?;
    for (i, msg) in editor_messages.iter().enumerate() {
        let mut body = msg.clone();
        if !body.ends_with('\n') {
            body.push('\n');
        }
        fs::write(msg_dir.join(format!("msg_{i}.txt")), body)?;
    }
    let counter_path = msg_dir.join("counter.txt");
    fs::write(&counter_path, "0\n")?;

    let seq_editor_path = bin_dir.join("seq_editor.sh");
    let seq_script = format!(
        "#!/bin/sh\nset -e\ncp '{}' \"$1\"\n",
        shell_single_quote(&todo_path.to_string_lossy())
    );
    fs::write(&seq_editor_path, seq_script)?;

    let msg_editor_path = bin_dir.join("msg_editor.sh");
    let msg_script = format!(
        "#!/bin/sh\nset -e\nCOUNTER_FILE='{}'\nMSG_DIR='{}'\nIDX=$(cat \"$COUNTER_FILE\" 2>/dev/null || echo 0)\nNEXT=$((IDX + 1))\nprintf '%s\\n' \"$NEXT\" > \"$COUNTER_FILE\"\nif [ -f \"$MSG_DIR/msg_${{IDX}}.txt\" ]; then\n  cp \"$MSG_DIR/msg_${{IDX}}.txt\" \"$1\"\nfi\n",
        shell_single_quote(&counter_path.to_string_lossy()),
        shell_single_quote(&msg_dir.to_string_lossy())
    );
    fs::write(&msg_editor_path, msg_script)?;

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&seq_editor_path, fs::Permissions::from_mode(0o755))?;
        fs::set_permissions(&msg_editor_path, fs::Permissions::from_mode(0o755))?;
    }

    let output = Command::new("git")
        .args(["rebase", "-i", base_ref.trim()])
        .current_dir(repo_dir)
        .env("HOME", canonical_sandbox.join("home"))
        .env("GIT_CONFIG_GLOBAL", canonical_sandbox.join("gitconfig"))
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_SEQUENCE_EDITOR", &seq_editor_path)
        .env("GIT_EDITOR", &msg_editor_path)
        .env("GIT_PAGER", "cat")
        .output()?;

    let exit_code = output.status.code().unwrap_or(1);
    let mut combined = String::from_utf8_lossy(&output.stdout).into_owned();
    if !output.stderr.is_empty() {
        if !combined.is_empty() && !combined.ends_with('\n') {
            combined.push('\n');
        }
        combined.push_str(&String::from_utf8_lossy(&output.stderr));
    }

    let op_summary = ops
        .iter()
        .map(|o| {
            let short = if !o.short_oid.is_empty() {
                o.short_oid.as_str()
            } else {
                &o.oid[..o.oid.len().min(7)]
            };
            format!("{} {}", o.action, short)
        })
        .collect::<Vec<_>>()
        .join(", ");

    let command_echo = format!("git rebase -i {} ({op_summary})", base_ref.trim());
    let screen_text = if combined.trim().is_empty() {
        format!("$ {command_echo}\nSuccessfully rebased and updated HEAD.")
    } else {
        format!("$ {command_echo}\n{}", combined.trim_end())
    };

    Ok(PtyExecOutput {
        command: command_echo,
        exit_code,
        raw_ansi: screen_text.clone(),
        screen_text,
    })
}

fn resolve_ref_or_rev(repo: &gix::Repository, repo_path: &Path, spec: &str) -> Option<ObjectId> {
    if let Some(oid) = resolve_ref_oid(repo_path, spec) {
        return Some(oid);
    }
    // Support rev-parse style specs like `HEAD~3`, `HEAD^`, `main~2`.
    if let Ok(parsed) = repo.rev_parse_single(spec) {
        return Some(parsed.detach());
    }
    None
}

fn resolve_commit_summary(repo: &gix::Repository, oid_or_prefix: &str) -> Option<String> {
    if let Ok(oid) = ObjectId::from_hex(oid_or_prefix.as_bytes())
        && let Ok(commit) = repo.find_commit(oid)
    {
        return Some(commit_summary(&commit));
    }
    if let Ok(parsed) = repo.rev_parse_single(oid_or_prefix)
        && let Ok(commit) = repo.find_commit(parsed.detach())
    {
        return Some(commit_summary(&commit));
    }
    None
}

fn commit_summary(commit: &gix::Commit<'_>) -> String {
    commit
        .message_raw_sloppy()
        .to_str_lossy()
        .lines()
        .next()
        .unwrap_or("")
        .trim()
        .to_string()
}

fn join_chain_messages(msgs: &[String]) -> String {
    msgs.iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join("\n\n")
}

fn shell_single_quote(s: &str) -> String {
    s.replace('\'', "'\\''")
}

/// Computes a concise human-readable diff summary (e.g. `"auth.ts (+4 -1)"` or `"2 files changed"`)
/// purely via `gix` tree comparison.
fn summarize_commit_diff(
    repo: &gix::Repository,
    commit: &gix::Commit<'_>,
    parent_oid: Option<ObjectId>,
) -> String {
    let mut cur_blobs: HashMap<String, ObjectId> = HashMap::new();
    if let Ok(tree) = commit.tree() {
        collect_tree_blobs(repo, &tree, "", &mut cur_blobs);
    }

    let mut parent_blobs: HashMap<String, ObjectId> = HashMap::new();
    if let Some(p_oid) = parent_oid
        && let Ok(p_commit) = repo.find_commit(p_oid)
        && let Ok(p_tree) = p_commit.tree()
    {
        collect_tree_blobs(repo, &p_tree, "", &mut parent_blobs);
    }

    let mut changed_files: Vec<String> = Vec::new();
    let mut added_lines = 0usize;
    let mut removed_lines = 0usize;

    for (path, cur_oid) in &cur_blobs {
        match parent_blobs.get(path) {
            Some(prev_oid) if prev_oid == cur_oid => {}
            Some(prev_oid) => {
                changed_files.push(path.clone());
                let old_cnt = count_blob_lines(repo, *prev_oid);
                let new_cnt = count_blob_lines(repo, *cur_oid);
                if new_cnt >= old_cnt {
                    added_lines += new_cnt - old_cnt;
                } else {
                    removed_lines += old_cnt - new_cnt;
                }
            }
            None => {
                changed_files.push(path.clone());
                added_lines += count_blob_lines(repo, *cur_oid);
            }
        }
    }
    for (path, prev_oid) in &parent_blobs {
        if !cur_blobs.contains_key(path) {
            changed_files.push(path.clone());
            removed_lines += count_blob_lines(repo, *prev_oid);
        }
    }
    changed_files.sort();

    match changed_files.len() {
        0 => "empty commit".to_string(),
        1 => format!("{} (+{added_lines} -{removed_lines})", changed_files[0]),
        n => format!(
            "{} + {} more (+{added_lines} -{removed_lines})",
            changed_files[0],
            n - 1
        ),
    }
}

fn count_blob_lines(repo: &gix::Repository, oid: ObjectId) -> usize {
    repo.find_object(oid)
        .ok()
        .map(|obj| String::from_utf8_lossy(&obj.data).lines().count())
        .unwrap_or(0)
}

fn collect_tree_blobs(
    repo: &gix::Repository,
    tree: &gix::Tree<'_>,
    prefix: &str,
    out: &mut HashMap<String, ObjectId>,
) {
    for entry in tree.iter().flatten() {
        let name = entry.filename().to_str_lossy();
        let rel = if prefix.is_empty() {
            name.into_owned()
        } else {
            format!("{prefix}/{name}")
        };
        if entry.mode().is_tree() {
            if let Ok(sub_tree) = repo.find_tree(entry.oid()) {
                collect_tree_blobs(repo, &sub_tree, &rel, out);
            }
        } else if entry.mode().is_blob_or_symlink() {
            out.insert(rel, entry.oid().to_owned());
        }
    }
}
