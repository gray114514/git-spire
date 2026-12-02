use std::collections::{HashSet, VecDeque};
use std::fs;
use std::path::{Path, PathBuf};

use gix::hash::ObjectId;
use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::game::content::{EncounterDef, WinConditionCheck, WinConditionDef};
use crate::git::sandbox::{SandboxError, SandboxManager};
use crate::snapshot::{FileStatusKind, HeadMode, RepoSnapshot, RepoState};

#[derive(Debug, Error)]
pub enum EncounterError {
    #[error("sandbox error: {0}")]
    Sandbox(#[from] SandboxError),
    #[error("encounter setup failed: {0}")]
    Setup(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AssertionResult {
    pub label: String,
    pub passed: bool,
}

/// Initializes all declarative repositories for an encounter inside an isolated sandbox.
/// First initializes standalone repos (no `clone_from`), then initializes cloned repos.
pub fn initialize_encounter_sandbox(
    manager: &SandboxManager,
    encounter: &EncounterDef,
    sandbox_name: &str,
) -> Result<(PathBuf, PathBuf), EncounterError> {
    let sandbox_dir = manager.create_encounter_sandbox(sandbox_name)?;

    // Pass 1: base repos (e.g. `origin`).
    for (repo_name, repo_def) in &encounter.repos {
        if repo_def.clone_from.is_some() {
            continue;
        }
        let repo_dir = sandbox_dir.join(repo_name);
        fs::create_dir_all(&repo_dir).map_err(|e| EncounterError::Setup(e.to_string()))?;
        manager.run_isolated_git(&sandbox_dir, repo_name, &["init", "-b", "main"])?;
        manager.run_script(&sandbox_dir, repo_name, &repo_def.init_script)?;
    }

    // Pass 2: cloned repos (e.g. `yours` cloned from `origin`).
    for (repo_name, repo_def) in &encounter.repos {
        let Some(clone_from) = &repo_def.clone_from else {
            continue;
        };
        manager.clone_local_repo(&sandbox_dir, clone_from, repo_name)?;
        manager.run_script(&sandbox_dir, repo_name, &repo_def.init_script)?;
    }

    let yours_dir = sandbox_dir.join("yours");
    if !yours_dir.exists() {
        return Err(EncounterError::Setup(
            "encounter did not initialize a 'yours' repository".to_string(),
        ));
    }
    Ok((sandbox_dir, yours_dir))
}

/// Evaluates all encounter win conditions purely via `gix` and in-memory `RepoSnapshot` checks
/// (0 shell forks).
pub fn evaluate_win_conditions(
    sandbox_dir: &Path,
    yours_snapshot: &RepoSnapshot,
    conditions: &[WinConditionDef],
) -> Vec<AssertionResult> {
    conditions
        .iter()
        .map(|cond| AssertionResult {
            label: cond.label.clone(),
            passed: evaluate_single_condition(sandbox_dir, yours_snapshot, &cond.check),
        })
        .collect()
}

fn evaluate_single_condition(
    sandbox_dir: &Path,
    yours_snapshot: &RepoSnapshot,
    check: &WinConditionCheck,
) -> bool {
    match check {
        WinConditionCheck::RefExists { repo, ref_name } => {
            resolve_ref_oid(&sandbox_dir.join(repo), ref_name).is_some()
        }
        WinConditionCheck::RefMatchesRemote {
            repo,
            ref_name,
            remote_repo,
            remote_ref,
            require_ahead_of,
        } => {
            let local_repo_path = sandbox_dir.join(repo);
            let remote_repo_path = sandbox_dir.join(remote_repo);
            let Some(local_oid) = resolve_ref_oid(&local_repo_path, ref_name) else {
                return false;
            };
            let Some(remote_oid) = resolve_ref_oid(&remote_repo_path, remote_ref) else {
                return false;
            };
            if local_oid != remote_oid {
                return false;
            }
            if let Some(base_ref) = require_ahead_of {
                let Some(base_oid) = resolve_ref_oid(&local_repo_path, base_ref) else {
                    return false;
                };
                if local_oid == base_oid {
                    return false;
                }
                let Ok(gix_repo) = gix::open(&local_repo_path) else {
                    return false;
                };
                is_ancestor(&gix_repo, base_oid, local_oid)
            } else {
                true
            }
        }
        WinConditionCheck::IsLinearDescendant {
            repo,
            branch,
            ancestor,
            clean_worktree,
            no_conflicts,
            no_in_progress_op,
        } => {
            let repo_path = sandbox_dir.join(repo);
            if *no_in_progress_op && repo == "yours" && yours_snapshot.repo_state != RepoState::Clean
            {
                return false;
            }
            if *no_conflicts
                && repo == "yours"
                && yours_snapshot
                    .files
                    .iter()
                    .any(|f| f.status == FileStatusKind::Conflicted)
            {
                return false;
            }
            if *clean_worktree && repo == "yours" && !is_worktree_clean(yours_snapshot) {
                return false;
            }

            let Ok(gix_repo) = gix::open(&repo_path) else {
                return false;
            };
            let branch_ref = normalize_branch_ref(branch);
            let Some(tip_oid) = resolve_ref_oid(&repo_path, &branch_ref) else {
                return false;
            };
            let Some(anc_oid) = resolve_ref_oid(&repo_path, ancestor) else {
                return false;
            };
            is_linear_descendant(&gix_repo, tip_oid, anc_oid)
        }
        WinConditionCheck::BranchExists { repo, branch } => {
            let branch_ref = normalize_branch_ref(branch);
            resolve_ref_oid(&sandbox_dir.join(repo), &branch_ref).is_some()
        }
        WinConditionCheck::CleanWorktree { repo } => {
            if repo == "yours" {
                is_worktree_clean(yours_snapshot)
            } else {
                false
            }
        }
        WinConditionCheck::CommitCountOnBranch {
            repo,
            branch,
            min_commits,
            max_commits,
        } => {
            let repo_path = sandbox_dir.join(repo);
            let Ok(gix_repo) = gix::open(&repo_path) else {
                return false;
            };
            let branch_ref = normalize_branch_ref(branch);
            let Some(tip_oid) = resolve_ref_oid(&repo_path, &branch_ref) else {
                return false;
            };
            let count = count_first_parent_commits(&gix_repo, tip_oid);
            if count < *min_commits {
                return false;
            }
            if let Some(max_c) = max_commits {
                count <= *max_c
            } else {
                true
            }
        }
        WinConditionCheck::NoFileMatching { repo, pattern } => {
            if repo == "yours" {
                !yours_snapshot
                    .files
                    .iter()
                    .filter(|f| f.status != FileStatusKind::Ignored && f.status != FileStatusKind::Deleted)
                    .any(|f| matches_simple_pattern(&f.path, pattern))
            } else {
                true
            }
        }
        WinConditionCheck::HeadOnBranch { repo, branch } => {
            if repo == "yours" {
                yours_snapshot.head.mode == HeadMode::Symbolic
                    && yours_snapshot.head.target == normalize_branch_ref(branch)
            } else {
                false
            }
        }
        WinConditionCheck::TagExists { repo, tag } => {
            let tag_ref = if tag.starts_with("refs/tags/") {
                tag.clone()
            } else {
                format!("refs/tags/{tag}")
            };
            resolve_ref_oid(&sandbox_dir.join(repo), &tag_ref).is_some()
        }
        WinConditionCheck::FileContains {
            repo,
            path,
            substring,
        } => {
            let full = sandbox_dir.join(repo).join(path);
            fs::read_to_string(full)
                .map(|s| s.contains(substring))
                .unwrap_or(false)
        }
        WinConditionCheck::FileStaged { repo, path } => {
            if repo == "yours" {
                yours_snapshot.files.iter().any(|f| {
                    f.path == *path
                        && matches!(
                            f.status,
                            FileStatusKind::Staged | FileStatusKind::StagedAndModified
                        )
                })
            } else {
                false
            }
        }
        WinConditionCheck::FileClean { repo, path } => {
            if repo == "yours" {
                yours_snapshot.files.iter().any(|f| {
                    f.path == *path
                        && matches!(f.status, FileStatusKind::Clean | FileStatusKind::Ignored)
                })
            } else {
                false
            }
        }
        WinConditionCheck::StashCountAtLeast { repo, min_count } => {
            let repo_path = sandbox_dir.join(repo);
            count_stash_entries(&repo_path) >= *min_count
        }
        WinConditionCheck::CommitCountAtLeast {
            repo,
            branch,
            min_commits,
        } => {
            let repo_path = sandbox_dir.join(repo);
            let Ok(gix_repo) = gix::open(&repo_path) else {
                return false;
            };
            let tip_oid = if let Some(br) = branch {
                resolve_ref_oid(&repo_path, &normalize_branch_ref(br))
            } else {
                gix_repo.head().ok().and_then(|h| h.id().map(|id| id.detach()))
            };
            let Some(oid) = tip_oid else {
                return false;
            };
            count_first_parent_commits(&gix_repo, oid) >= *min_commits
        }
        WinConditionCheck::CommitMessageContains {
            repo,
            branch,
            substring,
        } => {
            let repo_path = sandbox_dir.join(repo);
            let Ok(gix_repo) = gix::open(&repo_path) else {
                return false;
            };
            let tip_oid = if let Some(br) = branch {
                resolve_ref_oid(&repo_path, &normalize_branch_ref(br))
            } else {
                gix_repo.head().ok().and_then(|h| h.id().map(|id| id.detach()))
            };
            let Some(oid) = tip_oid else {
                return false;
            };
            let Ok(commit) = gix_repo.find_commit(oid) else {
                return false;
            };
            let msg = String::from_utf8_lossy(commit.message_raw_sloppy().as_ref());
            msg.contains(substring.as_str())
        }
        WinConditionCheck::NoUntrackedFiles { repo } => {
            if repo == "yours" {
                !yours_snapshot
                    .files
                    .iter()
                    .any(|f| f.status == FileStatusKind::Untracked)
            } else {
                false
            }
        }
        WinConditionCheck::BranchMergedInto { repo, branch, into } => {
            let repo_path = sandbox_dir.join(repo);
            let Ok(gix_repo) = gix::open(&repo_path) else {
                return false;
            };
            let Some(branch_oid) = resolve_ref_oid(&repo_path, &normalize_branch_ref(branch))
            else {
                return false;
            };
            let Some(into_oid) = resolve_ref_oid(&repo_path, &normalize_branch_ref(into)) else {
                return false;
            };
            is_ancestor(&gix_repo, branch_oid, into_oid)
        }
        WinConditionCheck::HeadDetached { repo, expected } => {
            if repo == "yours" {
                (yours_snapshot.head.mode == HeadMode::Detached) == *expected
            } else {
                let repo_path = sandbox_dir.join(repo);
                let Ok(gix_repo) = gix::open(&repo_path) else {
                    return false;
                };
                gix_repo
                    .head()
                    .map(|h| h.is_detached() == *expected)
                    .unwrap_or(false)
            }
        }
        WinConditionCheck::FileNotInIndex { repo, path } => {
            if repo == "yours" {
                !yours_snapshot
                    .files
                    .iter()
                    .any(|f| f.path == *path && f.in_index)
            } else {
                let repo_path = sandbox_dir.join(repo);
                let Ok(gix_repo) = gix::open(&repo_path) else {
                    return false;
                };
                let Ok(index) = gix_repo.index_or_empty() else {
                    return true;
                };
                !index
                    .entries()
                    .iter()
                    .any(|e| String::from_utf8_lossy(e.path(&index).as_ref()) == *path)
            }
        }
    }
}

pub fn is_worktree_clean(snapshot: &RepoSnapshot) -> bool {
    snapshot.files.iter().all(|f| {
        matches!(
            f.status,
            FileStatusKind::Clean | FileStatusKind::Ignored
        )
    })
}

pub fn resolve_ref_oid(repo_path: &Path, ref_or_rev: &str) -> Option<ObjectId> {
    let repo = gix::open(repo_path).ok()?;
    if let Ok(mut reference) = repo.find_reference(ref_or_rev)
        && let Ok(peeled) = reference.peel_to_id()
    {
        return Some(peeled.detach());
    }
    for candidate in [
        format!("refs/heads/{ref_or_rev}"),
        format!("refs/remotes/{ref_or_rev}"),
        format!("refs/tags/{ref_or_rev}"),
    ] {
        if let Ok(mut reference) = repo.find_reference(candidate.as_str())
            && let Ok(peeled) = reference.peel_to_id()
        {
            return Some(peeled.detach());
        }
    }
    if ref_or_rev.len() >= 7
        && ref_or_rev.len() <= 40
        && ref_or_rev.chars().all(|c| c.is_ascii_hexdigit())
        && let Ok(oid) = ObjectId::from_hex(ref_or_rev.as_bytes())
        && repo.find_commit(oid).is_ok()
    {
        return Some(oid);
    }
    None
}

/// Checks if `anc_oid` is reachable from `desc_oid` in the commit DAG.
pub fn is_ancestor(repo: &gix::Repository, anc_oid: ObjectId, desc_oid: ObjectId) -> bool {
    if anc_oid == desc_oid {
        return true;
    }
    let mut visited = HashSet::new();
    let mut queue = VecDeque::new();
    visited.insert(desc_oid);
    queue.push_back(desc_oid);

    while let Some(oid) = queue.pop_front() {
        let Ok(commit) = repo.find_commit(oid) else {
            continue;
        };
        for parent in commit.parent_ids() {
            let p = parent.detach();
            if p == anc_oid {
                return true;
            }
            if visited.insert(p) {
                queue.push_back(p);
            }
        }
    }
    false
}

/// Checks that `tip_oid` descends from `anc_oid` strictly linearly (every commit along the path
/// from `tip_oid` down to `anc_oid` has at most 1 parent — no merge commits).
pub fn is_linear_descendant(
    repo: &gix::Repository,
    tip_oid: ObjectId,
    anc_oid: ObjectId,
) -> bool {
    let mut current = tip_oid;
    let mut steps = 0usize;
    while steps < 2048 {
        if current == anc_oid {
            return true;
        }
        let Ok(commit) = repo.find_commit(current) else {
            return false;
        };
        let parents: Vec<ObjectId> = commit.parent_ids().map(|p| p.detach()).collect();
        if parents.len() != 1 {
            return false;
        }
        current = parents[0];
        steps += 1;
    }
    false
}

/// Computes commits on `head_oid` that are NOT reachable from `target_oid`, returned in
/// oldest-to-newest replay order (matching `git rebase <target>`).
pub fn compute_rebase_replay_commits(
    repo_path: &Path,
    head_oid_hex: &str,
    target_oid_hex: &str,
) -> Vec<(String, String, String)> {
    let Ok(repo) = gix::open(repo_path) else {
        return Vec::new();
    };
    let Ok(head_oid) = ObjectId::from_hex(head_oid_hex.as_bytes()) else {
        return Vec::new();
    };
    let Ok(target_oid) = ObjectId::from_hex(target_oid_hex.as_bytes()) else {
        return Vec::new();
    };

    // Collect all commits reachable from target_oid.
    let mut target_reachable = HashSet::new();
    let mut queue = VecDeque::new();
    target_reachable.insert(target_oid);
    queue.push_back(target_oid);
    while let Some(oid) = queue.pop_front() {
        if let Ok(commit) = repo.find_commit(oid) {
            for p in commit.parent_ids() {
                let p_oid = p.detach();
                if target_reachable.insert(p_oid) {
                    queue.push_back(p_oid);
                }
            }
        }
    }

    // Walk first-parent chain from head_oid until hitting target_reachable.
    let mut to_replay = Vec::new();
    let mut current = head_oid;
    let mut guard = 0usize;
    while !target_reachable.contains(&current) && guard < 128 {
        let Ok(commit) = repo.find_commit(current) else {
            break;
        };
        let oid_hex = current.to_hex().to_string();
        let short_oid = oid_hex[..oid_hex.len().min(7)].to_string();
        let summary = commit
            .message_raw_sloppy()
            .to_string()
            .lines()
            .next()
            .unwrap_or("")
            .trim()
            .to_string();
        to_replay.push((oid_hex, short_oid, summary));

        let mut parents = commit.parent_ids();
        let Some(first_parent) = parents.next() else {
            break;
        };
        current = first_parent.detach();
        guard += 1;
    }

    to_replay.reverse();
    to_replay
}

fn count_first_parent_commits(repo: &gix::Repository, tip_oid: ObjectId) -> usize {
    let mut current = Some(tip_oid);
    let mut count = 0usize;
    while let Some(oid) = current {
        if count > 4096 {
            break;
        }
        let Ok(commit) = repo.find_commit(oid) else {
            break;
        };
        count += 1;
        current = commit.parent_ids().next().map(|p| p.detach());
    }
    count
}

fn count_stash_entries(repo_path: &Path) -> usize {
    let Ok(repo) = gix::open(repo_path) else {
        return 0;
    };
    let stash_log = repo.git_dir().join("logs").join("refs").join("stash");
    if let Ok(content) = fs::read_to_string(&stash_log) {
        let count = content.lines().filter(|l| !l.trim().is_empty()).count();
        if count > 0 {
            return count;
        }
    }
    if repo.find_reference("refs/stash").is_ok() {
        1
    } else {
        0
    }
}

fn normalize_branch_ref(branch: &str) -> String {
    if branch.starts_with("refs/") {
        branch.to_string()
    } else {
        format!("refs/heads/{branch}")
    }
}

fn matches_simple_pattern(path: &str, pattern: &str) -> bool {
    if let Some(ext) = pattern.strip_prefix("*.") {
        path.ends_with(&format!(".{ext}"))
    } else if let Some(prefix) = pattern.strip_suffix('*') {
        path.starts_with(prefix)
    } else {
        path == pattern || path.ends_with(&format!("/{pattern}"))
    }
}
