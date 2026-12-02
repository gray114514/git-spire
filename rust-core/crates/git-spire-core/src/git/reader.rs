use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::fs;
use std::path::Path;
use std::time::Instant;

use gix::bstr::ByteSlice;
use gix::ObjectId;
use thiserror::Error;

use crate::git::layout::{LayoutConfig, assign_layout};
use crate::git::xray::{XRayGraph, read_xray_graph};
use crate::snapshot::{
    CommitNode, FileStatus, FileStatusKind, HeadMode, HeadState, RefInfo, RefKind, RepoSnapshot,
    RepoState,
};

#[derive(Debug, Error)]
pub enum GitReadError {
    #[error("failed to open git repository at {path}: {source}")]
    Open {
        path: String,
        #[source]
        source: Box<gix::Error>,
    },
    #[error("git internal error: {0}")]
    Internal(String),
}

/// Pure-memory zero-fork repository snapshot reader using `gix` (gitoxide).
///
/// Reads HEAD, refs, reachable commits, reflog dangling ("ghost") commits,
/// repository operation state (merge/rebase/cherry-pick/bisect), and 3-zone
/// file statuses (HEAD vs Index vs Workdir), then computes deterministic DAG layout.
pub fn read_repo_snapshot(
    repo_path: &Path,
    repo_id: &str,
    max_commits: usize,
    layout_config: LayoutConfig,
) -> Result<RepoSnapshot, GitReadError> {
    read_repo_snapshot_with_options(
        repo_path,
        repo_id,
        max_commits,
        layout_config,
        WorkdirScanOptions::sandbox(),
    )
}

/// Strictly read-only inspection of ANY real Git repository on the host filesystem.
///
/// Opens the repository with `gix::open` (zero writes, zero mutations, zero child process forks),
/// skips heavy build/dependency directories (`node_modules/`, `target/`, `.godot/`, etc.) and
/// bounds workdir file reads so inspecting large real-world projects stays fast and low-memory.
pub fn inspect_local_repo_readonly(
    repo_path: &Path,
    max_commits: usize,
) -> Result<(RepoSnapshot, XRayGraph), GitReadError> {
    let effective_commits = if max_commits == 0 { 64 } else { max_commits.min(256) };
    let xray_commits = effective_commits.min(24);
    let repo_id = repo_path
        .file_name()
        .and_then(|n| n.to_str())
        .filter(|s| !s.is_empty())
        .unwrap_or("local_repo");

    let snapshot = read_repo_snapshot_with_options(
        repo_path,
        repo_id,
        effective_commits,
        LayoutConfig::default(),
        WorkdirScanOptions::readonly_host(),
    )?;
    let xray = read_xray_graph(repo_path, xray_commits)?;
    Ok((snapshot, xray))
}

#[derive(Debug, Clone, Copy)]
struct WorkdirScanOptions {
    skip_heavy_dirs: bool,
    max_files: usize,
    max_file_bytes: u64,
}

impl WorkdirScanOptions {
    const fn sandbox() -> Self {
        Self {
            skip_heavy_dirs: false,
            max_files: 4096,
            max_file_bytes: 16 * 1024 * 1024,
        }
    }

    const fn readonly_host() -> Self {
        Self {
            skip_heavy_dirs: true,
            max_files: 512,
            max_file_bytes: 512 * 1024,
        }
    }
}

const HEAVY_IGNORED_DIRS: &[&str] = &[
    "node_modules",
    "target",
    ".godot",
    "dist",
    "build",
    ".venv",
    "venv",
    "__pycache__",
    ".next",
    ".nuxt",
    ".cache",
    "vendor",
    "Pods",
    ".gradle",
];

fn read_repo_snapshot_with_options(
    repo_path: &Path,
    repo_id: &str,
    max_commits: usize,
    layout_config: LayoutConfig,
    scan_options: WorkdirScanOptions,
) -> Result<RepoSnapshot, GitReadError> {
    let started = Instant::now();
    let repo = gix::open(repo_path).map_err(|source| GitReadError::Open {
        path: repo_path.display().to_string(),
        source: Box::new(source),
    })?;

    let git_dir = repo.git_dir();
    let repo_state = detect_repo_state(git_dir);

    // 1. Read HEAD state.
    let head = read_head_state(&repo)?;

    // 2. Enumerate refs (local branches, remote branches, tags, stash).
    let refs = read_refs(&repo)?;

    // 3. Traverse all reachable commits from refs + HEAD using BFS (zero child process forks).
    let mut reachable_oids: HashSet<ObjectId> = HashSet::new();
    let mut queue: VecDeque<ObjectId> = VecDeque::new();

    if !head.commit_oid.is_empty()
        && let Ok(oid) = ObjectId::from_hex(head.commit_oid.as_bytes())
        && reachable_oids.insert(oid)
    {
        queue.push_back(oid);
    }
    for r in &refs {
        if let Ok(oid) = ObjectId::from_hex(r.target_oid.as_bytes())
            && reachable_oids.insert(oid)
        {
            queue.push_back(oid);
        }
    }

    let mut commits: Vec<CommitNode> = Vec::new();
    let mut visited_nodes: HashSet<ObjectId> = HashSet::new();

    while let Some(oid) = queue.pop_front() {
        if commits.len() >= max_commits {
            break;
        }
        if !visited_nodes.insert(oid) {
            continue;
        }
        if let Some((node, parent_oids)) = decode_commit(&repo, oid, false) {
            for parent_oid in parent_oids {
                if reachable_oids.insert(parent_oid) {
                    queue.push_back(parent_oid);
                }
            }
            commits.push(node);
        }
    }

    // 4. Scan HEAD & branch reflogs for dangling ("ghost") commits left behind by reset/rebase.
    let ghost_oids = collect_reflog_dangling_oids(git_dir, &visited_nodes);
    for ghost_oid in ghost_oids {
        if commits.len() >= max_commits.saturating_add(16) {
            break;
        }
        if let Some((node, _)) = decode_commit(&repo, ghost_oid, true) {
            commits.push(node);
        }
    }

    // 5. Compute 3-zone file status matrix (HEAD / Index / Workdir).
    let files = read_three_zone_files(&repo, &head, scan_options)?;

    // 6. Run deterministic swimlane layout engine.
    let lane_labels = assign_layout(&mut commits, &refs, &head, layout_config);

    let parse_and_layout_us = started.elapsed().as_micros() as u64;

    Ok(RepoSnapshot {
        repo_id: repo_id.to_string(),
        head,
        repo_state,
        commits,
        refs,
        files,
        lane_labels,
        parse_and_layout_us,
    })
}

fn detect_repo_state(git_dir: &Path) -> RepoState {
    if git_dir.join("rebase-merge").exists() || git_dir.join("rebase-apply").exists() {
        RepoState::Rebasing
    } else if git_dir.join("MERGE_HEAD").exists() {
        RepoState::Merging
    } else if git_dir.join("CHERRY_PICK_HEAD").exists() {
        RepoState::CherryPicking
    } else if git_dir.join("REVERT_HEAD").exists() {
        RepoState::Reverting
    } else if git_dir.join("BISECT_LOG").exists() {
        RepoState::Bisecting
    } else {
        RepoState::Clean
    }
}

fn read_head_state(repo: &gix::Repository) -> Result<HeadState, GitReadError> {
    let head = repo
        .head()
        .map_err(|e| GitReadError::Internal(format!("read HEAD failed: {e}")))?;

    let commit_oid = head
        .id()
        .map(|id| id.to_hex().to_string())
        .unwrap_or_default();

    if head.is_unborn() {
        let target = head
            .referent_name()
            .map(|n| n.as_bstr().to_str_lossy().into_owned())
            .unwrap_or_default();
        Ok(HeadState {
            mode: HeadMode::Unborn,
            target,
            commit_oid: String::new(),
        })
    } else if head.is_detached() {
        Ok(HeadState {
            mode: HeadMode::Detached,
            target: String::new(),
            commit_oid,
        })
    } else {
        let target = head
            .referent_name()
            .map(|n| n.as_bstr().to_str_lossy().into_owned())
            .unwrap_or_default();
        Ok(HeadState {
            mode: HeadMode::Symbolic,
            target,
            commit_oid,
        })
    }
}

fn read_refs(repo: &gix::Repository) -> Result<Vec<RefInfo>, GitReadError> {
    let mut out = Vec::new();
    let platform = repo
        .references()
        .map_err(|e| GitReadError::Internal(format!("open references failed: {e}")))?;
    let iter = platform
        .all()
        .map_err(|e| GitReadError::Internal(format!("iterate references failed: {e}")))?;

    for item in iter.flatten() {
        let full_name = item.name().as_bstr().to_str_lossy().into_owned();
        if full_name.ends_with("/HEAD") {
            continue;
        }

        let (kind, short_name) = if let Some(s) = full_name.strip_prefix("refs/heads/") {
            (RefKind::LocalBranch, s.to_string())
        } else if let Some(s) = full_name.strip_prefix("refs/remotes/") {
            (RefKind::RemoteBranch, s.to_string())
        } else if let Some(s) = full_name.strip_prefix("refs/tags/") {
            (RefKind::Tag, s.to_string())
        } else if full_name == "refs/stash" {
            (RefKind::Stash, "stash".to_string())
        } else {
            continue;
        };

        // Peel annotated tags or symbolic refs to the target commit OID.
        let mut r = item;
        let target_oid = match r.peel_to_id() {
            Ok(id) => id.to_hex().to_string(),
            Err(_) => continue,
        };

        out.push(RefInfo {
            full_name,
            short_name,
            kind,
            target_oid,
        });
    }

    out.sort_by(|a, b| a.full_name.cmp(&b.full_name));
    Ok(out)
}

fn decode_commit(
    repo: &gix::Repository,
    oid: ObjectId,
    is_dangling: bool,
) -> Option<(CommitNode, Vec<ObjectId>)> {
    let commit = repo.find_commit(oid).ok()?;
    let parent_oids: Vec<ObjectId> = commit.parent_ids().map(|id| id.detach()).collect();
    let parents: Vec<String> = parent_oids
        .iter()
        .map(|id| id.to_hex().to_string())
        .collect();

    let message = commit.message_raw_sloppy();
    let summary = message
        .to_str_lossy()
        .lines()
        .next()
        .unwrap_or("")
        .trim()
        .to_string();

    let author_sig = commit.author().ok();
    let author = author_sig
        .as_ref()
        .map(|s| s.name.to_str_lossy().into_owned())
        .unwrap_or_else(|| "unknown".to_string());
    let timestamp = commit
        .time()
        .map(|t| t.seconds)
        .unwrap_or(0);

    let full_hex = oid.to_hex().to_string();
    let short_oid = full_hex.chars().take(4).collect();

    let node = CommitNode {
        oid: full_hex,
        short_oid,
        parents,
        summary,
        author,
        timestamp,
        is_dangling,
        lane: 0,
        column: 0,
        x: 0.0,
        y: 0.0,
    };
    Some((node, parent_oids))
}

fn collect_reflog_dangling_oids(
    git_dir: &Path,
    reachable: &HashSet<ObjectId>,
) -> Vec<ObjectId> {
    let mut ghosts = Vec::new();
    let mut seen: HashSet<ObjectId> = HashSet::new();

    let head_log = git_dir.join("logs").join("HEAD");
    if let Ok(content) = fs::read_to_string(&head_log) {
        for line in content.lines().rev() {
            let mut parts = line.split_whitespace();
            let old_hex = parts.next();
            let new_hex = parts.next();
            for hex in [new_hex, old_hex].into_iter().flatten() {
                if hex.chars().all(|c| c == '0') {
                    continue;
                }
                if let Ok(oid) = ObjectId::from_hex(hex.as_bytes())
                    && !reachable.contains(&oid)
                    && seen.insert(oid)
                {
                    ghosts.push(oid);
                }
            }
        }
    }

    ghosts
}

/// Reads HEAD tree blobs, Index entries (including stage 1-3 conflict markers), and Workdir files
/// purely in memory without spawning any `git status` subprocess.
fn read_three_zone_files(
    repo: &gix::Repository,
    head: &HeadState,
    scan_options: WorkdirScanOptions,
) -> Result<Vec<FileStatus>, GitReadError> {
    // 1. Collect HEAD tree files -> blob OIDs.
    let mut head_blobs: HashMap<String, ObjectId> = HashMap::new();
    if !head.commit_oid.is_empty()
        && let Ok(commit_oid) = ObjectId::from_hex(head.commit_oid.as_bytes())
        && let Ok(commit) = repo.find_commit(commit_oid)
        && let Ok(tree) = commit.tree()
    {
        collect_tree_blobs(repo, &tree, "", &mut head_blobs);
    }

    // 2. Collect Index entries -> (stage0 blob OID, has_conflict_stage).
    let mut index_blobs: HashMap<String, ObjectId> = HashMap::new();
    let mut conflicted_paths: HashSet<String> = HashSet::new();
    if let Ok(index) = repo.index_or_empty() {
        for entry in index.entries() {
            let path = entry.path(&index).to_str_lossy().into_owned();
            if entry.stage() != gix::index::entry::Stage::Unconflicted {
                conflicted_paths.insert(path);
            } else {
                index_blobs.insert(path, entry.id);
            }
        }
    }

    // 3. Collect Workdir files (fast recursive walk skipping `.git`).
    let mut workdir_files: HashMap<String, Vec<u8>> = HashMap::new();
    if let Some(workdir) = repo.workdir() {
        walk_workdir(workdir, workdir, scan_options, &mut workdir_files);
    }

    // 4. Union all paths deterministically.
    let mut all_paths: BTreeMap<String, ()> = BTreeMap::new();
    for p in head_blobs.keys() {
        all_paths.insert(p.clone(), ());
    }
    for p in index_blobs.keys() {
        all_paths.insert(p.clone(), ());
    }
    for p in &conflicted_paths {
        all_paths.insert(p.clone(), ());
    }
    for p in workdir_files.keys() {
        all_paths.insert(p.clone(), ());
    }

    // Optional .gitignore patterns (lightweight check for Phase 0; gix excludes wired in Phase 1).
    let gitignore_patterns = read_simple_gitignore(repo.workdir());

    let mut statuses = Vec::with_capacity(all_paths.len());
    for path in all_paths.into_keys() {
        if scan_options.skip_heavy_dirs && path_has_heavy_dir(&path) {
            continue;
        }
        let head_oid = head_blobs.get(&path).copied();
        let index_oid = index_blobs.get(&path).copied();
        let wd_bytes = workdir_files.get(&path);

        let in_head = head_oid.is_some();
        let in_index = index_oid.is_some() || conflicted_paths.contains(&path);
        // When capped in read-only host mode, avoid falsely marking skipped/oversized tracked
        // files as Deleted by checking lightweight metadata existence on disk.
        let in_workdir = if wd_bytes.is_some() {
            true
        } else if scan_options.skip_heavy_dirs
            && let Some(wd) = repo.workdir()
        {
            wd.join(&path).exists()
        } else {
            false
        };
        let status = if conflicted_paths.contains(&path) {
            FileStatusKind::Conflicted
        } else if !in_head && !in_index && in_workdir {
            if is_ignored_simple(&path, &gitignore_patterns) {
                FileStatusKind::Ignored
            } else {
                FileStatusKind::Untracked
            }
        } else if (in_head || in_index) && !in_workdir {
            FileStatusKind::Deleted
        } else {
            let staged_diff = head_oid != index_oid;
            let wd_diff = match (index_oid, wd_bytes) {
                (Some(idx_oid), Some(bytes)) => {
                    let computed = gix::objs::compute_hash(
                        repo.object_hash(),
                        gix::objs::Kind::Blob,
                        bytes,
                    )
                    .ok();
                    computed != Some(idx_oid)
                }
                _ => false,
            };

            match (staged_diff, wd_diff) {
                (true, true) => FileStatusKind::StagedAndModified,
                (true, false) => FileStatusKind::Staged,
                (false, true) => FileStatusKind::Modified,
                (false, false) => FileStatusKind::Clean,
            }
        };

        let (added, removed) = compute_file_diff_stats(
            repo,
            status,
            head_oid,
            index_oid,
            wd_bytes.map(Vec::as_slice),
        );

        statuses.push(FileStatus {
            path,
            in_head,
            in_index,
            in_workdir,
            status,
            added,
            removed,
        });
    }

    // Sort conflicted & dirty files to top for immediate player readability (matches v3 left matrix).
    statuses.sort_by(|a, b| {
        status_sort_rank(a.status)
            .cmp(&status_sort_rank(b.status))
            .then_with(|| a.path.cmp(&b.path))
    });

    Ok(statuses)
}

fn status_sort_rank(kind: FileStatusKind) -> u8 {
    match kind {
        FileStatusKind::Conflicted => 0,
        FileStatusKind::StagedAndModified => 1,
        FileStatusKind::Modified => 2,
        FileStatusKind::Staged => 3,
        FileStatusKind::Deleted => 4,
        FileStatusKind::Untracked => 5,
        FileStatusKind::Clean => 6,
        FileStatusKind::Ignored => 7,
    }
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
            if let Ok(obj) = repo.find_object(entry.oid())
                && let Ok(subtree) = obj.try_into_tree()
            {
                collect_tree_blobs(repo, &subtree, &rel, out);
            }
        } else {
            out.insert(rel, entry.oid().to_owned());
        }
    }
}

fn path_has_heavy_dir(rel_path: &str) -> bool {
    rel_path
        .split('/')
        .any(|seg| HEAVY_IGNORED_DIRS.contains(&seg))
}

fn walk_workdir(
    root: &Path,
    dir: &Path,
    options: WorkdirScanOptions,
    out: &mut HashMap<String, Vec<u8>>,
) {
    if out.len() >= options.max_files {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if out.len() >= options.max_files {
            break;
        }
        let path = entry.path();
        let name = entry.file_name();
        if name == ".git" {
            continue;
        }
        let Ok(ft) = entry.file_type() else {
            continue;
        };
        if ft.is_dir() {
            if options.skip_heavy_dirs
                && name
                    .to_str()
                    .is_some_and(|s| HEAVY_IGNORED_DIRS.contains(&s))
            {
                continue;
            }
            walk_workdir(root, &path, options, out);
        } else if ft.is_file()
            && let Ok(rel) = path.strip_prefix(root)
        {
            if let Ok(meta) = entry.metadata()
                && meta.len() > options.max_file_bytes
            {
                continue;
            }
            let rel_str = rel.to_string_lossy().replace('\\', "/");
            if let Ok(bytes) = fs::read(&path) {
                out.insert(rel_str, bytes);
            }
        }
    }
}

fn read_simple_gitignore(workdir: Option<&Path>) -> Vec<String> {
    let Some(wd) = workdir else {
        return Vec::new();
    };
    let Ok(content) = fs::read_to_string(wd.join(".gitignore")) else {
        return Vec::new();
    };
    content
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .map(ToOwned::to_owned)
        .collect()
}

fn is_ignored_simple(path: &str, patterns: &[String]) -> bool {
    for pat in patterns {
        if let Some(ext) = pat.strip_prefix("*.") {
            if path.ends_with(&format!(".{ext}")) {
                return true;
            }
        } else if pat == path || path.starts_with(&format!("{}/", pat.trim_end_matches('/'))) {
            return true;
        }
    }
    false
}

/// Computes lightweight pure-Rust line diff statistics (`added`, `removed`) without spawning Git.
/// Only decodes blobs for dirty files so clean repositories incur zero extra object reads.
fn compute_file_diff_stats(
    repo: &gix::Repository,
    status: FileStatusKind,
    head_oid: Option<ObjectId>,
    index_oid: Option<ObjectId>,
    wd_bytes: Option<&[u8]>,
) -> (u32, u32) {
    match status {
        FileStatusKind::Clean | FileStatusKind::Ignored => (0, 0),
        FileStatusKind::Untracked => {
            let lines = wd_bytes.map(count_text_lines).unwrap_or(0);
            (lines, 0)
        }
        FileStatusKind::Deleted => {
            let base_oid = head_oid.or(index_oid);
            let lines = base_oid
                .and_then(|oid| read_blob_bytes(repo, oid))
                .map(|b| count_text_lines(&b))
                .unwrap_or(0);
            (0, lines)
        }
        FileStatusKind::Modified | FileStatusKind::Conflicted => {
            let base_oid = index_oid.or(head_oid);
            let old_bytes = base_oid.and_then(|oid| read_blob_bytes(repo, oid));
            diff_line_counts(old_bytes.as_deref().unwrap_or(&[]), wd_bytes.unwrap_or(&[]))
        }
        FileStatusKind::Staged => {
            let old_bytes = head_oid.and_then(|oid| read_blob_bytes(repo, oid));
            let new_bytes = index_oid.and_then(|oid| read_blob_bytes(repo, oid));
            diff_line_counts(
                old_bytes.as_deref().unwrap_or(&[]),
                new_bytes.as_deref().unwrap_or(&[]),
            )
        }
        FileStatusKind::StagedAndModified => {
            // Total net diff from HEAD (or empty for newly staged file) to current working tree.
            let old_bytes = head_oid.and_then(|oid| read_blob_bytes(repo, oid));
            diff_line_counts(old_bytes.as_deref().unwrap_or(&[]), wd_bytes.unwrap_or(&[]))
        }
    }
}

fn read_blob_bytes(repo: &gix::Repository, oid: ObjectId) -> Option<Vec<u8>> {
    let obj = repo.find_object(oid).ok()?;
    Some(obj.data.clone())
}

fn is_probably_binary(bytes: &[u8]) -> bool {
    let sample_len = bytes.len().min(8192);
    bytes[..sample_len].contains(&0)
}

fn split_lines(bytes: &[u8]) -> Vec<&[u8]> {
    if bytes.is_empty() {
        return Vec::new();
    }
    let mut lines: Vec<&[u8]> = bytes.split(|&b| b == b'\n').collect();
    if bytes.ends_with(b"\n") {
        lines.pop();
    }
    for line in &mut lines {
        if let Some(stripped) = line.strip_suffix(b"\r") {
            *line = stripped;
        }
    }
    lines
}

fn count_text_lines(bytes: &[u8]) -> u32 {
    if bytes.is_empty() || is_probably_binary(bytes) {
        return 0;
    }
    split_lines(bytes).len() as u32
}

/// Pure-Rust line diff returning `(added, removed)`.
/// Uses common prefix/suffix trimming plus Myers/LCS DP on trimmed middle slices,
/// falling back to linear multiset comparison for very large files so runtime stays bounded.
fn diff_line_counts(old_bytes: &[u8], new_bytes: &[u8]) -> (u32, u32) {
    if is_probably_binary(old_bytes) || is_probably_binary(new_bytes) {
        return (0, 0);
    }
    let old_lines = split_lines(old_bytes);
    let new_lines = split_lines(new_bytes);

    let mut start = 0usize;
    let min_len = old_lines.len().min(new_lines.len());
    while start < min_len && old_lines[start] == new_lines[start] {
        start += 1;
    }

    let mut old_end = old_lines.len();
    let mut new_end = new_lines.len();
    while old_end > start && new_end > start && old_lines[old_end - 1] == new_lines[new_end - 1] {
        old_end -= 1;
        new_end -= 1;
    }

    let a = &old_lines[start..old_end];
    let b = &new_lines[start..new_end];
    let n = a.len();
    let m = b.len();
    if n == 0 {
        return (m as u32, 0);
    }
    if m == 0 {
        return (0, n as u32);
    }

    // Guard DP memory/time for huge files: exact LCS up to 256k cells (~1ms worst-case).
    let lcs = if n.saturating_mul(m) <= 262_144 {
        lcs_len_two_row(a, b)
    } else {
        multiset_overlap(a, b)
    };

    let added = m.saturating_sub(lcs) as u32;
    let removed = n.saturating_sub(lcs) as u32;
    (added, removed)
}

fn lcs_len_two_row(a: &[&[u8]], b: &[&[u8]]) -> usize {
    let (short, long) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    let mut prev = vec![0usize; short.len() + 1];
    let mut curr = vec![0usize; short.len() + 1];

    for &line_l in long {
        curr[0] = 0;
        for (j, &line_s) in short.iter().enumerate() {
            curr[j + 1] = if line_l == line_s {
                prev[j] + 1
            } else {
                prev[j + 1].max(curr[j])
            };
        }
        std::mem::swap(&mut prev, &mut curr);
    }
    prev[short.len()]
}

fn multiset_overlap(a: &[&[u8]], b: &[&[u8]]) -> usize {
    let mut counts: HashMap<&[u8], usize> = HashMap::with_capacity(a.len());
    for &line in a {
        *counts.entry(line).or_insert(0) += 1;
    }
    let mut common = 0usize;
    for &line in b {
        if let Some(c) = counts.get_mut(line)
            && *c > 0
        {
            *c -= 1;
            common += 1;
        }
    }
    common
}
