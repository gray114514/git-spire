use std::collections::{BTreeSet, HashSet, VecDeque};
use std::fs;
use std::path::Path;

use gix::bstr::ByteSlice;
use gix::hash::ObjectId;
use serde::{Deserialize, Serialize};

/// Pure-memory zero-fork telemetry snapshot of an active `git bisect` session.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BisectState {
    pub active: bool,
    pub good_oids: Vec<String>,
    pub bad_oids: Vec<String>,
    pub current_oid: String,
    pub remaining_candidates: usize,
    pub culprit_oid: String,
}

/// Reads `.git/BISECT_START`, `.git/BISECT_LOG`, `.git/refs/bisect/*`, and `HEAD`
/// purely via filesystem + `gix` (0 child process forks).
pub fn read_bisect_state(repo_path: &Path) -> BisectState {
    let Ok(repo) = gix::open(repo_path) else {
        return BisectState::default();
    };

    let git_dir = repo.git_dir();
    let bisect_start = git_dir.join("BISECT_START");
    let bisect_log = git_dir.join("BISECT_LOG");
    let active = bisect_start.exists() || bisect_log.exists();

    let current_oid = repo
        .head()
        .ok()
        .and_then(|h| h.id().map(|id| id.to_hex().to_string()))
        .unwrap_or_default();

    if !active {
        return BisectState {
            active: false,
            good_oids: Vec::new(),
            bad_oids: Vec::new(),
            current_oid,
            remaining_candidates: 0,
            culprit_oid: String::new(),
        };
    }

    let (bad_term, good_term) = read_bisect_terms(git_dir);
    let mut good_set: BTreeSet<ObjectId> = BTreeSet::new();
    let mut bad_set: BTreeSet<ObjectId> = BTreeSet::new();

    // 1. Read loose refs directly from `.git/refs/bisect/*` (zero fork, instant).
    let bisect_refs_dir = git_dir.join("refs").join("bisect");
    if let Ok(entries) = fs::read_dir(&bisect_refs_dir) {
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if let Ok(raw) = fs::read_to_string(entry.path()) {
                let trimmed = raw.trim();
                if let Ok(oid) = ObjectId::from_hex(trimmed.as_bytes()) {
                    classify_bisect_ref(&name, oid, &good_term, &bad_term, &mut good_set, &mut bad_set);
                }
            }
        }
    }

    // 2. Also inspect `gix` reference store (`refs/bisect/*`) to catch packed refs.
    if let Ok(platform) = repo.references()
        && let Ok(iter) = platform.prefixed("refs/bisect/")
    {
        for mut reference in iter.flatten() {
            let full = reference.name().as_bstr().to_str_lossy().into_owned();
            if let Some(short) = full.strip_prefix("refs/bisect/")
                && let Ok(peeled) = reference.peel_to_id()
            {
                classify_bisect_ref(
                    short,
                    peeled.detach(),
                    &good_term,
                    &bad_term,
                    &mut good_set,
                    &mut bad_set,
                );
            }
        }
    }

    let (remaining_candidates, mut culprit_oid) =
        compute_bisect_candidates(&repo, &good_set, &bad_set);

    // If Git already logged `# first bad commit: [<oid>]` in BISECT_LOG, reflect it as culprit.
    if culprit_oid.is_empty()
        && let Ok(log_text) = fs::read_to_string(&bisect_log)
        && let Some(logged_culprit) = extract_logged_culprit(&log_text)
    {
        culprit_oid = logged_culprit;
    }

    let good_oids = good_set.iter().map(|id| id.to_hex().to_string()).collect();
    let bad_oids = bad_set.iter().map(|id| id.to_hex().to_string()).collect();

    BisectState {
        active: true,
        good_oids,
        bad_oids,
        current_oid,
        remaining_candidates,
        culprit_oid,
    }
}

fn read_bisect_terms(git_dir: &Path) -> (String, String) {
    let terms_path = git_dir.join("BISECT_TERMS");
    if let Ok(content) = fs::read_to_string(terms_path) {
        let mut lines = content.lines().map(str::trim).filter(|l| !l.is_empty());
        if let (Some(bad), Some(good)) = (lines.next(), lines.next()) {
            return (bad.to_string(), good.to_string());
        }
    }
    ("bad".to_string(), "good".to_string())
}

fn classify_bisect_ref(
    short_name: &str,
    oid: ObjectId,
    good_term: &str,
    bad_term: &str,
    good_set: &mut BTreeSet<ObjectId>,
    bad_set: &mut BTreeSet<ObjectId>,
) {
    let good_prefix = format!("{good_term}-");
    let bad_prefix = format!("{bad_term}-");

    if short_name == good_term
        || short_name.starts_with(&good_prefix)
        || short_name == "good"
        || short_name.starts_with("good-")
    {
        good_set.insert(oid);
    } else if short_name == bad_term
        || short_name.starts_with(&bad_prefix)
        || short_name == "bad"
        || short_name.starts_with("bad-")
    {
        bad_set.insert(oid);
    }
}

/// Computes the set of candidate commits in `(good..bad]` (reachable from every known-bad commit
/// and NOT reachable from any known-good commit).
///
/// When narrowed down to exactly 1 candidate, that single commit is the culprit (`culprit_oid`).
fn compute_bisect_candidates(
    repo: &gix::Repository,
    good_set: &BTreeSet<ObjectId>,
    bad_set: &BTreeSet<ObjectId>,
) -> (usize, String) {
    if good_set.is_empty() || bad_set.is_empty() {
        return (0, String::new());
    }

    const MAX_WALK: usize = 4096;

    // 1. Collect all commits reachable from any good commit (known-good ancestry).
    let good_ancestors = collect_ancestors(repo, good_set.iter().copied(), MAX_WALK);

    // 2. Intersect reachable sets of all bad commits (typically 1 commit: `refs/bisect/bad`).
    let mut bad_iter = bad_set.iter().copied();
    let Some(first_bad) = bad_iter.next() else {
        return (0, String::new());
    };
    let mut candidate_set = collect_ancestors_stopping_at(repo, first_bad, &good_ancestors, MAX_WALK);
    for other_bad in bad_iter {
        let other_reach = collect_ancestors_stopping_at(repo, other_bad, &good_ancestors, MAX_WALK);
        candidate_set.retain(|oid| other_reach.contains(oid));
    }

    // Remove any commit explicitly marked good (already excluded by stop-set, defensive retain).
    candidate_set.retain(|oid| !good_ancestors.contains(oid));

    let count = candidate_set.len();
    let culprit = if count == 1 {
        candidate_set
            .iter()
            .next()
            .map(|id| id.to_hex().to_string())
            .unwrap_or_default()
    } else {
        String::new()
    };

    (count, culprit)
}

fn collect_ancestors(
    repo: &gix::Repository,
    seeds: impl IntoIterator<Item = ObjectId>,
    max_nodes: usize,
) -> HashSet<ObjectId> {
    let mut visited = HashSet::new();
    let mut queue = VecDeque::new();
    for oid in seeds {
        if visited.insert(oid) {
            queue.push_back(oid);
        }
    }

    while let Some(oid) = queue.pop_front() {
        if visited.len() >= max_nodes {
            break;
        }
        let Ok(commit) = repo.find_commit(oid) else {
            continue;
        };
        for parent in commit.parent_ids() {
            let p = parent.detach();
            if visited.insert(p) {
                queue.push_back(p);
            }
        }
    }
    visited
}

fn collect_ancestors_stopping_at(
    repo: &gix::Repository,
    seed: ObjectId,
    stop_set: &HashSet<ObjectId>,
    max_nodes: usize,
) -> HashSet<ObjectId> {
    let mut visited = HashSet::new();
    let mut queue = VecDeque::new();
    if !stop_set.contains(&seed) && visited.insert(seed) {
        queue.push_back(seed);
    }

    while let Some(oid) = queue.pop_front() {
        if visited.len() >= max_nodes {
            break;
        }
        let Ok(commit) = repo.find_commit(oid) else {
            continue;
        };
        for parent in commit.parent_ids() {
            let p = parent.detach();
            if !stop_set.contains(&p) && visited.insert(p) {
                queue.push_back(p);
            }
        }
    }
    visited
}

fn extract_logged_culprit(log_text: &str) -> Option<String> {
    for line in log_text.lines().rev() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("# first bad commit: [")
            && let Some(hex) = rest.split(']').next()
            && hex.len() == 40
            && hex.chars().all(|c| c.is_ascii_hexdigit())
        {
            return Some(hex.to_ascii_lowercase());
        }
    }
    None
}
