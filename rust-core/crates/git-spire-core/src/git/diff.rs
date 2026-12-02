use std::collections::{BTreeSet, HashMap};
use std::fs;
use std::path::{Component, Path, PathBuf};
use std::process::Command;

use gix::bstr::ByteSlice;
use gix::hash::ObjectId;
use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::git::sandbox::{SandboxError, SandboxManager};
use crate::snapshot::FileStatusKind;
use crate::terminal::pty::PtyExecOutput;

#[derive(Debug, Error)]
pub enum DiffError {
    #[error("failed to open repository at {0}: {1}")]
    OpenRepo(String, String),
    #[error("invalid or unsafe relative path '{0}'")]
    UnsafePath(String),
    #[error("file not found: {0}")]
    NotFound(String),
    #[error("no hunks selected or available for '{0}'")]
    NoHunksSelected(String),
    #[error("git apply --cached failed: {0}")]
    ApplyFailed(String),
    #[error("sandbox error: {0}")]
    Sandbox(#[from] SandboxError),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiffLine {
    /// One of `"+"`, `"-"`, or `" "`.
    pub kind: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiffHunk {
    pub index: usize,
    pub header: String,
    pub old_start: usize,
    pub old_lines: usize,
    pub new_start: usize,
    pub new_lines: usize,
    pub lines: Vec<DiffLine>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileDiffData {
    pub path: String,
    pub status: FileStatusKind,
    pub hunks: Vec<DiffHunk>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConflictBlock {
    pub index: usize,
    pub current_label: String,
    pub incoming_label: String,
    pub current_lines: Vec<String>,
    pub incoming_lines: Vec<String>,
    pub base_lines: Vec<String>,
    /// 1-based inclusive start line number in the conflicted file.
    pub start_line: usize,
    /// 1-based inclusive end line number in the conflicted file.
    pub end_line: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConflictFileData {
    pub path: String,
    pub blocks: Vec<ConflictBlock>,
    pub full_content: String,
    pub context_before: Vec<String>,
    pub context_after: Vec<String>,
    pub rerere_cached: bool,
}

/// Validates and resolves `rel_path` strictly inside `repo_path` (no absolute paths or `..`).
pub fn resolve_repo_file_path(repo_path: &Path, rel_path: &str) -> Result<PathBuf, DiffError> {
    let trimmed = rel_path.trim();
    if trimmed.is_empty() {
        return Err(DiffError::UnsafePath(rel_path.to_string()));
    }
    let rel = Path::new(trimmed);
    if rel.is_absolute()
        || rel.components().any(|c| {
            matches!(
                c,
                Component::ParentDir | Component::RootDir | Component::Prefix(_)
            )
        })
    {
        return Err(DiffError::UnsafePath(rel_path.to_string()));
    }
    let first = rel.components().next();
    if let Some(Component::Normal(seg)) = first
        && seg == ".git"
    {
        return Err(DiffError::UnsafePath(rel_path.to_string()));
    }
    Ok(repo_path.join(rel))
}

/// Pure-Rust unified hunk diff calculator for a single repository file (0 shell forks).
///
/// Compares the workdir bytes against the Index blob (or HEAD blob if staged/deleted),
/// emitting standard unified diff hunks with up to 3 lines of context.
pub fn compute_file_hunks(repo_path: &Path, rel_path: &str) -> Result<FileDiffData, DiffError> {
    let abs_path = resolve_repo_file_path(repo_path, rel_path)?;
    let repo = gix::open(repo_path)
        .map_err(|e| DiffError::OpenRepo(repo_path.display().to_string(), e.to_string()))?;

    let head_blob = read_head_blob(&repo, rel_path);
    let (index_blob, is_conflicted) = read_index_blob(&repo, rel_path);
    let wd_bytes = fs::read(&abs_path).ok();

    let status = if is_conflicted {
        FileStatusKind::Conflicted
    } else if head_blob.is_none() && index_blob.is_none() && wd_bytes.is_some() {
        FileStatusKind::Untracked
    } else if (head_blob.is_some() || index_blob.is_some()) && wd_bytes.is_none() {
        FileStatusKind::Deleted
    } else {
        let staged_diff = head_blob != index_blob;
        let wd_diff = match (&index_blob, &wd_bytes) {
            (Some(idx), Some(wd)) => idx != wd,
            (None, Some(_)) => true,
            _ => false,
        };
        match (staged_diff, wd_diff) {
            (true, true) => FileStatusKind::StagedAndModified,
            (true, false) => FileStatusKind::Staged,
            (false, true) => FileStatusKind::Modified,
            (false, false) => FileStatusKind::Clean,
        }
    };

    let (old_text, new_text) = match status {
        FileStatusKind::Staged => (
            bytes_to_string(head_blob.as_deref()),
            bytes_to_string(index_blob.as_deref()),
        ),
        FileStatusKind::Untracked => (String::new(), bytes_to_string(wd_bytes.as_deref())),
        FileStatusKind::Deleted => (
            bytes_to_string(index_blob.as_deref().or(head_blob.as_deref())),
            String::new(),
        ),
        FileStatusKind::Modified | FileStatusKind::StagedAndModified => (
            bytes_to_string(index_blob.as_deref().or(head_blob.as_deref())),
            bytes_to_string(wd_bytes.as_deref()),
        ),
        FileStatusKind::Conflicted => (
            bytes_to_string(head_blob.as_deref()),
            bytes_to_string(wd_bytes.as_deref()),
        ),
        FileStatusKind::Clean | FileStatusKind::Ignored => (
            bytes_to_string(head_blob.as_deref()),
            bytes_to_string(wd_bytes.as_deref()),
        ),
    };

    let hunks = compute_unified_hunks(&old_text, &new_text, 3);
    Ok(FileDiffData {
        path: rel_path.to_string(),
        status,
        hunks,
    })
}

/// Pure-Rust 3-way conflict parser supporting both standard 2-way (`<<<<<<<` / `=======` / `>>>>>>>`)
/// and diff3 (`<<<<<<<` / `|||||||` / `=======` / `>>>>>>>`) conflict markers, plus `.git/rr-cache` detection.
pub fn parse_conflict_file(
    repo_path: &Path,
    rel_path: &str,
) -> Result<ConflictFileData, DiffError> {
    let abs_path = resolve_repo_file_path(repo_path, rel_path)?;
    if !abs_path.exists() {
        return Err(DiffError::NotFound(rel_path.to_string()));
    }
    let full_content = fs::read_to_string(&abs_path)?;
    let lines: Vec<String> = full_content.lines().map(ToOwned::to_owned).collect();

    let mut blocks = Vec::new();
    let mut i = 0usize;
    while i < lines.len() {
        if let Some(rest) = lines[i].strip_prefix("<<<<<<<") {
            let start_line = i + 1;
            let current_label = rest.trim().to_string();
            let mut current_lines = Vec::new();
            let mut base_lines = Vec::new();
            let mut incoming_lines = Vec::new();

            #[derive(Copy, Clone, PartialEq, Eq)]
            enum Section {
                Current,
                Base,
                Incoming,
            }
            let mut section = Section::Current;
            i += 1;
            let mut closed = false;
            while i < lines.len() {
                let line = &lines[i];
                if line.starts_with("|||||||") {
                    section = Section::Base;
                    i += 1;
                    continue;
                }
                if line.starts_with("=======") {
                    section = Section::Incoming;
                    i += 1;
                    continue;
                }
                if let Some(inc_rest) = line.strip_prefix(">>>>>>>") {
                    let incoming_label = inc_rest.trim().to_string();
                    let end_line = i + 1;
                    blocks.push(ConflictBlock {
                        index: blocks.len(),
                        current_label,
                        incoming_label,
                        current_lines,
                        incoming_lines,
                        base_lines,
                        start_line,
                        end_line,
                    });
                    closed = true;
                    i += 1;
                    break;
                }
                match section {
                    Section::Current => current_lines.push(line.clone()),
                    Section::Base => base_lines.push(line.clone()),
                    Section::Incoming => incoming_lines.push(line.clone()),
                }
                i += 1;
            }
            if !closed {
                break;
            }
        } else {
            i += 1;
        }
    }

    let (context_before, context_after) = if let (Some(first), Some(last)) = (blocks.first(), blocks.last()) {
        let before_end = first.start_line.saturating_sub(1);
        let before_start = before_end.saturating_sub(4);
        let after_start = last.end_line.min(lines.len());
        let after_end = (after_start + 4).min(lines.len());
        (
            lines[before_start..before_end].to_vec(),
            lines[after_start..after_end].to_vec(),
        )
    } else {
        (Vec::new(), Vec::new())
    };

    let rerere_cached = detect_rerere_cache(repo_path);

    Ok(ConflictFileData {
        path: rel_path.to_string(),
        blocks,
        full_content,
        context_before,
        context_after,
        rerere_cached,
    })
}

/// Writes resolved conflict content safely confined to `repo_path`.
pub fn apply_conflict_resolution(
    repo_path: &Path,
    rel_path: &str,
    resolved_content: &str,
) -> Result<PathBuf, DiffError> {
    let abs_path = resolve_repo_file_path(repo_path, rel_path)?;
    if let Some(parent) = abs_path.parent() {
        fs::create_dir_all(parent)?;
    }
    fs::write(&abs_path, resolved_content)?;
    Ok(abs_path)
}

/// Stages ONLY the requested unified diff hunk indices (`0`-based) from Workdir into Git's real
/// Index via a pure-Rust synthesized unified patch + `git apply --cached` strictly inside the
/// isolated sandbox.
///
/// Unselected hunks remain untouched in the Working Tree while selected hunks become staged in
/// `.git/index`, mirroring real `git add -p <rel_path>`.
pub fn stage_selected_hunks(
    sandbox: &SandboxManager,
    sandbox_dir: &Path,
    repo_dir: &Path,
    rel_path: &str,
    selected_hunk_indices: &[usize],
) -> Result<PtyExecOutput, DiffError> {
    let abs_path = resolve_repo_file_path(repo_dir, rel_path)?;
    let canonical_sandbox = fs::canonicalize(sandbox_dir)?;
    if !canonical_sandbox.starts_with(sandbox.root()) {
        return Err(DiffError::Sandbox(SandboxError::PathEscape(
            canonical_sandbox.display().to_string(),
            sandbox.root().display().to_string(),
        )));
    }

    let repo = gix::open(repo_dir)
        .map_err(|e| DiffError::OpenRepo(repo_dir.display().to_string(), e.to_string()))?;

    let head_blob = read_head_blob(&repo, rel_path);
    let (index_blob, is_conflicted) = read_index_blob(&repo, rel_path);
    if is_conflicted {
        return Err(DiffError::ApplyFailed(format!(
            "cannot stage hunks on conflicted file '{rel_path}'; resolve conflicts first"
        )));
    }
    let wd_bytes = fs::read(&abs_path).ok();

    let is_new_file = index_blob.is_none() && head_blob.is_none() && wd_bytes.is_some();
    let is_deleted_file = (index_blob.is_some() || head_blob.is_some()) && wd_bytes.is_none();

    // Always diff Index -> Workdir (matching `git add -p`), falling back to empty for untracked.
    let old_text = bytes_to_string(index_blob.as_deref());
    let new_text = bytes_to_string(wd_bytes.as_deref());
    let hunks = compute_unified_hunks(&old_text, &new_text, 3);

    if hunks.is_empty() {
        return Err(DiffError::NoHunksSelected(rel_path.to_string()));
    }

    let selected_set: BTreeSet<usize> = selected_hunk_indices
        .iter()
        .copied()
        .filter(|&idx| idx < hunks.len())
        .collect();

    if selected_set.is_empty() {
        return Err(DiffError::NoHunksSelected(rel_path.to_string()));
    }

    let yn_seq = (0..hunks.len())
        .map(|i| if selected_set.contains(&i) { "y" } else { "n" })
        .collect::<Vec<_>>()
        .join(", ");
    let cmd_echo = format!("git add -p {rel_path} ({yn_seq})");

    let patch_text = synthesize_unified_patch(
        rel_path,
        &old_text,
        &new_text,
        &hunks,
        &selected_set,
        is_new_file,
        is_deleted_file,
    );

    let patch_dir = canonical_sandbox.join("tmp");
    fs::create_dir_all(&patch_dir)?;
    let patch_path = patch_dir.join("stage_hunks.patch");
    fs::write(&patch_path, &patch_text)?;

    let patch_arg = patch_path.to_string_lossy().into_owned();

    // Primary: `git apply --cached --unidiff-zero <patch>` inside isolated sandbox.
    let primary = run_git_apply(&canonical_sandbox, repo_dir, &[
        "apply",
        "--cached",
        "--unidiff-zero",
        &patch_arg,
    ])?;

    let output = if primary.status.success() {
        primary
    } else {
        // Fallback: standard `git apply --cached <patch>`.
        let fallback =
            run_git_apply(&canonical_sandbox, repo_dir, &["apply", "--cached", &patch_arg])?;
        if !fallback.status.success() {
            let stderr_primary = String::from_utf8_lossy(&primary.stderr);
            let stderr_fallback = String::from_utf8_lossy(&fallback.stderr);
            return Err(DiffError::ApplyFailed(format!(
                "{}{}",
                stderr_primary.trim(),
                if stderr_fallback.trim().is_empty() {
                    String::new()
                } else {
                    format!(" | fallback: {}", stderr_fallback.trim())
                }
            )));
        }
        fallback
    };

    let mut combined = String::from_utf8_lossy(&output.stdout).into_owned();
    if !output.stderr.is_empty() {
        combined.push_str(&String::from_utf8_lossy(&output.stderr));
    }
    let screen_text = if combined.trim().is_empty() {
        format!(
            "$ {cmd_echo}\nStaged {}/{} hunks of {rel_path} into index.",
            selected_set.len(),
            hunks.len()
        )
    } else {
        format!("$ {cmd_echo}\n{}", combined.trim_end())
    };

    Ok(PtyExecOutput {
        command: cmd_echo,
        exit_code: 0,
        raw_ansi: screen_text.clone(),
        screen_text,
    })
}

fn run_git_apply(
    canonical_sandbox: &Path,
    repo_dir: &Path,
    args: &[&str],
) -> Result<std::process::Output, DiffError> {
    Ok(Command::new("git")
        .args(args)
        .current_dir(repo_dir)
        .env("HOME", canonical_sandbox.join("home"))
        .env("GIT_CONFIG_GLOBAL", canonical_sandbox.join("gitconfig"))
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_PAGER", "cat")
        .output()?)
}

/// Synthesizes a valid unified patch file containing ONLY the selected hunks, adjusting each
/// hunk's `new_start` offset accurately when intermediate hunks are skipped.
fn synthesize_unified_patch(
    rel_path: &str,
    old_text: &str,
    new_text: &str,
    hunks: &[DiffHunk],
    selected: &BTreeSet<usize>,
    is_new_file: bool,
    is_deleted_file: bool,
) -> String {
    let normalized_path = rel_path.replace('\\', "/");
    let mut out = String::new();
    out.push_str(&format!("diff --git a/{normalized_path} b/{normalized_path}\n"));
    if is_new_file {
        out.push_str("new file mode 100644\n");
        out.push_str("--- /dev/null\n");
        out.push_str(&format!("+++ b/{normalized_path}\n"));
    } else if is_deleted_file {
        out.push_str("deleted file mode 100644\n");
        out.push_str(&format!("--- a/{normalized_path}\n"));
        out.push_str("+++ /dev/null\n");
    } else {
        out.push_str(&format!("--- a/{normalized_path}\n"));
        out.push_str(&format!("+++ b/{normalized_path}\n"));
    }

    let old_line_total = old_text.lines().count();
    let new_line_total = new_text.lines().count();
    let old_missing_nl = !old_text.is_empty() && !old_text.ends_with('\n');
    let new_missing_nl = !new_text.is_empty() && !new_text.ends_with('\n');

    let mut cumulative_delta: isize = 0;
    for &idx in selected {
        let hunk = &hunks[idx];
        let old_start = if hunk.old_lines == 0 {
            hunk.old_start
        } else {
            hunk.old_start.max(1)
        };
        let new_start = if hunk.new_lines == 0 {
            0
        } else if hunk.old_lines == 0 {
            ((hunk.old_start as isize) + cumulative_delta + 1).max(1) as usize
        } else {
            ((old_start as isize) + cumulative_delta).max(1) as usize
        };

        out.push_str(&format!(
            "@@ -{},{} +{},{} @@\n",
            old_start, hunk.old_lines, new_start, hunk.new_lines
        ));

        let mut cur_old = old_start;
        let mut cur_new = hunk.new_start;
        for line in &hunk.lines {
            out.push_str(&line.kind);
            out.push_str(&line.text);
            out.push('\n');
            match line.kind.as_str() {
                " " => {
                    if old_missing_nl && new_missing_nl && cur_old == old_line_total {
                        out.push_str("\\ No newline at end of file\n");
                    }
                    cur_old += 1;
                    cur_new += 1;
                }
                "-" => {
                    if old_missing_nl && cur_old == old_line_total {
                        out.push_str("\\ No newline at end of file\n");
                    }
                    cur_old += 1;
                }
                "+" => {
                    if new_missing_nl && cur_new == new_line_total {
                        out.push_str("\\ No newline at end of file\n");
                    }
                    cur_new += 1;
                }
                _ => {}
            }
        }

        cumulative_delta += (hunk.new_lines as isize) - (hunk.old_lines as isize);
    }

    out
}

fn detect_rerere_cache(repo_path: &Path) -> bool {
    let rr_cache = repo_path.join(".git").join("rr-cache");
    let Ok(entries) = fs::read_dir(&rr_cache) else {
        return false;
    };
    for entry in entries.flatten() {
        let p = entry.path();
        if p.is_dir() && p.join("postimage").exists() {
            return true;
        }
    }
    false
}

fn bytes_to_string(bytes: Option<&[u8]>) -> String {
    match bytes {
        Some(b) => String::from_utf8_lossy(b).into_owned(),
        None => String::new(),
    }
}

fn read_head_blob(repo: &gix::Repository, rel_path: &str) -> Option<Vec<u8>> {
    let head = repo.head().ok()?;
    let commit_id = head.id()?;
    let commit = repo.find_commit(commit_id.detach()).ok()?;
    let tree = commit.tree().ok()?;
    let mut blobs = HashMap::new();
    collect_tree_blobs(repo, &tree, "", &mut blobs);
    let oid = blobs.get(rel_path).copied()?;
    let obj = repo.find_object(oid).ok()?;
    Some(obj.data.clone())
}

fn read_index_blob(repo: &gix::Repository, rel_path: &str) -> (Option<Vec<u8>>, bool) {
    let Ok(index) = repo.index_or_empty() else {
        return (None, false);
    };
    let mut stage0: Option<ObjectId> = None;
    let mut conflicted = false;
    for entry in index.entries() {
        let path = entry.path(&index).to_str_lossy();
        if path == rel_path {
            if entry.stage() != gix::index::entry::Stage::Unconflicted {
                conflicted = true;
            } else {
                stage0 = Some(entry.id);
            }
        }
    }
    let bytes = stage0.and_then(|oid| repo.find_object(oid).ok().map(|o| o.data.clone()));
    (bytes, conflicted)
}

fn collect_tree_blobs(
    repo: &gix::Repository,
    tree: &gix::Tree<'_>,
    prefix: &str,
    out: &mut HashMap<String, ObjectId>,
) {
    for entry in tree.iter().flatten() {
        let name = entry.filename().to_str_lossy();
        let full = if prefix.is_empty() {
            name.into_owned()
        } else {
            format!("{prefix}/{name}")
        };
        if entry.mode().is_tree() {
            if let Ok(sub_tree) = repo.find_tree(entry.oid()) {
                collect_tree_blobs(repo, &sub_tree, &full, out);
            }
        } else if entry.mode().is_blob_or_symlink() {
            out.insert(full, entry.oid().to_owned());
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum EditOp {
    Equal(usize, usize),
    Delete(usize),
    Insert(usize),
}

/// Computes standard unified diff hunks using pure-Rust LCS edit script generation.
pub fn compute_unified_hunks(old_text: &str, new_text: &str, context: usize) -> Vec<DiffHunk> {
    let old_lines: Vec<&str> = old_text.lines().collect();
    let new_lines: Vec<&str> = new_text.lines().collect();

    if old_lines == new_lines {
        return Vec::new();
    }

    let ops = compute_edit_script(&old_lines, &new_lines);
    let change_indices: Vec<usize> = ops
        .iter()
        .enumerate()
        .filter_map(|(idx, op)| match op {
            EditOp::Equal(_, _) => None,
            EditOp::Delete(_) | EditOp::Insert(_) => Some(idx),
        })
        .collect();

    if change_indices.is_empty() {
        return Vec::new();
    }

    // Group adjacent changes within `2 * context` ops into unified hunks.
    let mut ranges: Vec<(usize, usize)> = Vec::new();
    let mut start = change_indices[0].saturating_sub(context);
    let mut end = (change_indices[0] + context + 1).min(ops.len());

    for &idx in &change_indices[1..] {
        let next_start = idx.saturating_sub(context);
        let next_end = (idx + context + 1).min(ops.len());
        if next_start <= end {
            end = next_end;
        } else {
            ranges.push((start, end));
            start = next_start;
            end = next_end;
        }
    }
    ranges.push((start, end));

    let mut hunks = Vec::with_capacity(ranges.len());
    for (hunk_idx, (r_start, r_end)) in ranges.into_iter().enumerate() {
        let slice = &ops[r_start..r_end];
        let mut old_start: Option<usize> = None;
        let mut new_start: Option<usize> = None;
        let mut old_count = 0usize;
        let mut new_count = 0usize;
        let mut lines = Vec::with_capacity(slice.len());

        for &op in slice {
            match op {
                EditOp::Equal(o, n) => {
                    old_start.get_or_insert(o + 1);
                    new_start.get_or_insert(n + 1);
                    old_count += 1;
                    new_count += 1;
                    lines.push(DiffLine {
                        kind: " ".to_string(),
                        text: old_lines[o].to_string(),
                    });
                }
                EditOp::Delete(o) => {
                    old_start.get_or_insert(o + 1);
                    old_count += 1;
                    lines.push(DiffLine {
                        kind: "-".to_string(),
                        text: old_lines[o].to_string(),
                    });
                }
                EditOp::Insert(n) => {
                    new_start.get_or_insert(n + 1);
                    new_count += 1;
                    lines.push(DiffLine {
                        kind: "+".to_string(),
                        text: new_lines[n].to_string(),
                    });
                }
            }
        }

        let o_start = old_start.unwrap_or(0);
        let n_start = new_start.unwrap_or(0);
        let header = format!("@@ -{o_start},{old_count} +{n_start},{new_count} @@");

        hunks.push(DiffHunk {
            index: hunk_idx,
            header,
            old_start: o_start,
            old_lines: old_count,
            new_start: n_start,
            new_lines: new_count,
            lines,
        });
    }

    hunks
}

fn compute_edit_script(old_lines: &[&str], new_lines: &[&str]) -> Vec<EditOp> {
    let n = old_lines.len();
    let m = new_lines.len();

    // Trim common prefix and suffix to keep DP compact.
    let mut prefix = 0usize;
    while prefix < n && prefix < m && old_lines[prefix] == new_lines[prefix] {
        prefix += 1;
    }
    let mut suffix = 0usize;
    while suffix < (n - prefix)
        && suffix < (m - prefix)
        && old_lines[n - 1 - suffix] == new_lines[m - 1 - suffix]
    {
        suffix += 1;
    }

    let mut ops = Vec::with_capacity(n + m);
    for i in 0..prefix {
        ops.push(EditOp::Equal(i, i));
    }

    let a = &old_lines[prefix..n - suffix];
    let b = &new_lines[prefix..m - suffix];
    let an = a.len();
    let bm = b.len();

    if an.saturating_mul(bm) <= 40_000 {
        let mut dp = vec![vec![0u32; bm + 1]; an + 1];
        for i in (0..an).rev() {
            for j in (0..bm).rev() {
                if a[i] == b[j] {
                    dp[i][j] = dp[i + 1][j + 1] + 1;
                } else {
                    dp[i][j] = dp[i + 1][j].max(dp[i][j + 1]);
                }
            }
        }

        let mut i = 0usize;
        let mut j = 0usize;
        while i < an && j < bm {
            if a[i] == b[j] {
                ops.push(EditOp::Equal(prefix + i, prefix + j));
                i += 1;
                j += 1;
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                ops.push(EditOp::Delete(prefix + i));
                i += 1;
            } else {
                ops.push(EditOp::Insert(prefix + j));
                j += 1;
            }
        }
        while i < an {
            ops.push(EditOp::Delete(prefix + i));
            i += 1;
        }
        while j < bm {
            ops.push(EditOp::Insert(prefix + j));
            j += 1;
        }
    } else {
        // Bounded fallback for huge files.
        for i in 0..an {
            ops.push(EditOp::Delete(prefix + i));
        }
        for j in 0..bm {
            ops.push(EditOp::Insert(prefix + j));
        }
    }

    for k in 0..suffix {
        ops.push(EditOp::Equal(n - suffix + k, m - suffix + k));
    }

    ops
}
