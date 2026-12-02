use std::collections::{BTreeMap, HashMap, HashSet};

use crate::snapshot::{CommitNode, HeadState, RefInfo, RefKind};

/// Deterministic swimlane layout configuration matching the v3 FUI DAG stage.
#[derive(Debug, Clone, Copy)]
pub struct LayoutConfig {
    pub origin_x: f32,
    pub origin_y: f32,
    pub col_spacing: f32,
    pub lane_spacing: f32,
}

impl Default for LayoutConfig {
    fn default() -> Self {
        Self {
            origin_x: 168.0,
            origin_y: 130.0,
            col_spacing: 140.0,
            lane_spacing: 104.0,
        }
    }
}

/// Assigns deterministic topological columns, stable swimlanes, and logical screen coordinates
/// to every commit node. Zero spring physics, zero random drift.
///
/// Swimlane priority order:
/// 1. `origin/main` (and other remote branches alphabetically)
/// 2. `main` / `master`
/// 3. Active HEAD branch (if distinct from main)
/// 4. Remaining local branches alphabetically
/// 5. Tags / detached non-dangling branches
/// 6. Bottom ghost lane (`reflog`) for dangling commits
pub fn assign_layout(
    commits: &mut [CommitNode],
    refs: &[RefInfo],
    head: &HeadState,
    config: LayoutConfig,
) -> Vec<String> {
    if commits.is_empty() {
        return Vec::new();
    }

    let oid_to_idx: HashMap<String, usize> = commits
        .iter()
        .enumerate()
        .map(|(i, c)| (c.oid.clone(), i))
        .collect();

    // 1. Topological chronological column: col(c) = max(col(parent) + 1), roots = 0.
    // Memoized DFS handles any order in O(V + E).
    let mut cols: Vec<Option<u32>> = vec![None; commits.len()];
    for idx in 0..commits.len() {
        compute_column(idx, commits, &oid_to_idx, &mut cols);
    }

    // Break column ties cleanly within the same lane later if needed; first assign columns.
    for (idx, commit) in commits.iter_mut().enumerate() {
        commit.column = cols[idx].unwrap_or(0);
    }

    // 2. Build ordered swimlane seeds from refs.
    // Each seed is (label, tip_oid, priority_tier).
    let mut lane_seeds: Vec<(String, String)> = Vec::new();
    let mut seen_labels: HashSet<String> = HashSet::new();

    // Tier 0: Remote branches (origin/main or origin/master first, then alphabetical)
    let mut remotes: Vec<&RefInfo> = refs
        .iter()
        .filter(|r| r.kind == RefKind::RemoteBranch)
        .collect();
    remotes.sort_by(|a, b| {
        let a_main = is_remote_primary(&a.short_name);
        let b_main = is_remote_primary(&b.short_name);
        b_main.cmp(&a_main).then_with(|| a.short_name.cmp(&b.short_name))
    });
    for r in remotes {
        if seen_labels.insert(r.short_name.clone()) {
            lane_seeds.push((r.short_name.clone(), r.target_oid.clone()));
        }
    }

    // Tier 1: Local primary branch (`main` / `master`)
    let mut locals: Vec<&RefInfo> = refs
        .iter()
        .filter(|r| r.kind == RefKind::LocalBranch)
        .collect();
    locals.sort_by(|a, b| a.short_name.cmp(&b.short_name));

    for r in locals.iter().filter(|r| is_local_primary(&r.short_name)) {
        if seen_labels.insert(r.short_name.clone()) {
            lane_seeds.push((r.short_name.clone(), r.target_oid.clone()));
        }
    }

    // Tier 2: Current HEAD symbolic branch if not already placed
    let head_short = head.target.strip_prefix("refs/heads/");
    if let Some(short) = head_short
        && let Some(r) = locals.iter().find(|r| r.short_name == short)
        && seen_labels.insert(r.short_name.clone())
    {
        lane_seeds.push((r.short_name.clone(), r.target_oid.clone()));
    }

    // Tier 3: Remaining local branches alphabetically
    for r in &locals {
        if seen_labels.insert(r.short_name.clone()) {
            lane_seeds.push((r.short_name.clone(), r.target_oid.clone()));
        }
    }

    // Tier 4: Detached HEAD (if pointing to a commit not yet owned)
    if !head.commit_oid.is_empty() && head_short.is_none() && seen_labels.insert("HEAD".to_string()) {
        lane_seeds.push(("HEAD".to_string(), head.commit_oid.clone()));
    }

    // 3. Assign lane numbers by walking first-parent spine for each branch seed.
    // Priority order is crucial: main claims the shared trunk BEFORE remote hotfixes and feature branches!
    // We keep visual row order as `lane_seeds` (origin/main on top, main middle, feat/* below),
    // but we walk spine ownership starting with local `main` so shared history stays on the `main` rail.
    let mut commit_lane: Vec<Option<u32>> = vec![None; commits.len()];

    let mut claim_order: Vec<usize> = (0..lane_seeds.len()).collect();
    claim_order.sort_by_key(|&lane_idx| {
        let label = &lane_seeds[lane_idx].0;
        if is_local_primary(label) {
            0u8
        } else if is_remote_primary(label) {
            1u8
        } else {
            2u8
        }
    });

    for lane_idx in claim_order {
        let tip_oid = &lane_seeds[lane_idx].1;
        let mut cursor = oid_to_idx.get(tip_oid).copied();
        let mut guard = 0usize;
        while let Some(idx) = cursor {
            if guard > commits.len() {
                break;
            }
            guard += 1;
            if commits[idx].is_dangling {
                break;
            }
            if commit_lane[idx].is_some() {
                // Reached an ancestor already owned by a higher-priority trunk (e.g. main).
                break;
            }
            commit_lane[idx] = Some(lane_idx as u32);
            // Follow first parent along the branch spine.
            cursor = commits[idx]
                .parents
                .first()
                .and_then(|p| oid_to_idx.get(p).copied());
        }
    }

    // Assign any remaining reachable commits (e.g. second parents of merges) to their first child's lane or a fallback lane.
    let mut fallback_lane = lane_seeds.len() as u32;
    let mut needs_fallback = false;
    for idx in 0..commits.len() {
        if !commits[idx].is_dangling && commit_lane[idx].is_none() {
            commit_lane[idx] = Some(fallback_lane);
            needs_fallback = true;
        }
    }

    let mut lane_labels: Vec<String> = lane_seeds.into_iter().map(|(label, _)| label).collect();
    if needs_fallback {
        lane_labels.push("history".to_string());
        fallback_lane += 1;
    }

    // Bottom ghost lane for dangling / reflog commits.
    let has_dangling = commits.iter().any(|c| c.is_dangling);
    let ghost_lane = fallback_lane;
    if has_dangling {
        lane_labels.push("reflog".to_string());
        for (idx, commit) in commits.iter().enumerate() {
            if commit.is_dangling {
                commit_lane[idx] = Some(ghost_lane);
            }
        }
    }

    // 4. Resolve any (lane, column) collisions deterministically by bumping column rightwards.
    let mut occupied: BTreeMap<(u32, u32), usize> = BTreeMap::new();
    // Sort indices by (column, timestamp, oid) for deterministic placement.
    let mut order: Vec<usize> = (0..commits.len()).collect();
    order.sort_by(|&a, &b| {
        commits[a]
            .column
            .cmp(&commits[b].column)
            .then_with(|| commits[a].timestamp.cmp(&commits[b].timestamp))
            .then_with(|| commits[a].oid.cmp(&commits[b].oid))
    });

    for idx in order {
        let lane = commit_lane[idx].unwrap_or(0);
        let mut col = commits[idx].column;
        while occupied.contains_key(&(lane, col)) {
            col += 1;
        }
        occupied.insert((lane, col), idx);
        commits[idx].lane = lane;
        commits[idx].column = col;
        commits[idx].x = config.origin_x + (col as f32) * config.col_spacing;
        commits[idx].y = config.origin_y + (lane as f32) * config.lane_spacing;
    }

    lane_labels
}

fn compute_column(
    idx: usize,
    commits: &[CommitNode],
    oid_to_idx: &HashMap<String, usize>,
    memo: &mut [Option<u32>],
) -> u32 {
    if let Some(v) = memo[idx] {
        return v;
    }
    // Temporarily mark 0 to prevent infinite recursion on corrupted cyclic history.
    memo[idx] = Some(0);
    let mut max_parent_plus_one = 0u32;
    for parent_oid in &commits[idx].parents {
        if let Some(&p_idx) = oid_to_idx.get(parent_oid) {
            let p_col = compute_column(p_idx, commits, oid_to_idx, memo);
            max_parent_plus_one = max_parent_plus_one.max(p_col + 1);
        }
    }
    memo[idx] = Some(max_parent_plus_one);
    max_parent_plus_one
}

fn is_local_primary(short_name: &str) -> bool {
    short_name == "main" || short_name == "master"
}

fn is_remote_primary(short_name: &str) -> bool {
    short_name == "origin/main" || short_name == "origin/master"
}
