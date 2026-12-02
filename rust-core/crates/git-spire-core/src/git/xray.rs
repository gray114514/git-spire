use std::collections::{BTreeMap, HashSet, VecDeque};
use std::path::Path;
use std::time::Instant;

use gix::bstr::ByteSlice;
use gix::hash::ObjectId;
use serde::{Deserialize, Serialize};

use crate::git::reader::GitReadError;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct XRayCommit {
    pub oid: String,
    pub short_oid: String,
    pub summary: String,
    pub tree_oid: String,
    pub tree_short_oid: String,
    pub parents: Vec<String>,
    pub is_head: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct XRayTreeEntry {
    pub name: String,
    pub mode: String,
    pub target_oid: String,
    pub target_short_oid: String,
    /// `"blob"` or `"tree"`
    pub kind: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct XRayTree {
    pub oid: String,
    pub short_oid: String,
    pub entries: Vec<XRayTreeEntry>,
    pub ref_count: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct XRayBlob {
    pub oid: String,
    pub short_oid: String,
    pub size: usize,
    pub preview_line: String,
    pub ref_count: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct XRayGraph {
    pub commits: Vec<XRayCommit>,
    pub trees: Vec<XRayTree>,
    pub blobs: Vec<XRayBlob>,
    pub parse_us: u64,
}

/// Pure `gix` zero-fork plumbing object graph traversal (`Commit -> Tree -> Blob`).
///
/// Deduplicates `Tree` and `Blob` nodes by `ObjectId` and counts incoming edges (`ref_count`),
/// making Git's content-addressed deduplication visually tangible when multiple commits share
/// identical unmodified file blobs!
pub fn read_xray_graph(repo_path: &Path, max_commits: usize) -> Result<XRayGraph, GitReadError> {
    let started = Instant::now();
    let cap = if max_commits == 0 { 16 } else { max_commits };

    let repo = gix::open(repo_path).map_err(|source| GitReadError::Open {
        path: repo_path.display().to_string(),
        source: Box::new(source),
    })?;

    let head_oid = repo.head().ok().and_then(|h| h.id().map(|id| id.detach()));

    let mut seeds: Vec<ObjectId> = Vec::new();
    let mut queued: HashSet<ObjectId> = HashSet::new();

    if let Some(h) = head_oid
        && queued.insert(h)
    {
        seeds.push(h);
    }

    if let Ok(platform) = repo.references()
        && let Ok(iter) = platform.all()
    {
        let mut ref_oids: Vec<(String, ObjectId)> = Vec::new();
        for mut r in iter.flatten() {
            let name = r.name().as_bstr().to_str_lossy().into_owned();
            if name.ends_with("/HEAD") {
                continue;
            }
            if let Ok(peeled) = r.peel_to_id() {
                ref_oids.push((name, peeled.detach()));
            }
        }
        ref_oids.sort_by(|a, b| a.0.cmp(&b.0));
        for (_, oid) in ref_oids {
            if queued.insert(oid) {
                seeds.push(oid);
            }
        }
    }

    let mut queue: VecDeque<ObjectId> = seeds.into_iter().collect();
    let mut visited_commits: HashSet<ObjectId> = HashSet::new();
    let mut commits: Vec<XRayCommit> = Vec::new();
    let mut trees_map: BTreeMap<String, XRayTree> = BTreeMap::new();
    let mut blobs_map: BTreeMap<String, XRayBlob> = BTreeMap::new();

    while let Some(oid) = queue.pop_front() {
        if commits.len() >= cap {
            break;
        }
        if !visited_commits.insert(oid) {
            continue;
        }
        let Ok(commit) = repo.find_commit(oid) else {
            continue;
        };

        let parent_oids: Vec<ObjectId> = commit.parent_ids().map(|p| p.detach()).collect();
        for p in &parent_oids {
            if queued.insert(*p) {
                queue.push_back(*p);
            }
        }

        let tree_id = match commit.tree_id() {
            Ok(id) => id.detach(),
            Err(_) => continue,
        };

        let oid_hex = oid.to_hex().to_string();
        let short_oid = oid_hex.chars().take(7).collect();
        let tree_hex = tree_id.to_hex().to_string();
        let tree_short = tree_hex.chars().take(7).collect();
        let summary = commit
            .message_raw_sloppy()
            .to_str_lossy()
            .lines()
            .next()
            .unwrap_or("")
            .trim()
            .to_string();

        commits.push(XRayCommit {
            oid: oid_hex,
            short_oid,
            summary,
            tree_oid: tree_hex,
            tree_short_oid: tree_short,
            parents: parent_oids
                .iter()
                .map(|p| p.to_hex().to_string())
                .collect(),
            is_head: head_oid == Some(oid),
        });

        visit_tree_recursive(&repo, tree_id, &mut trees_map, &mut blobs_map);
    }

    let trees: Vec<XRayTree> = trees_map.into_values().collect();
    let blobs: Vec<XRayBlob> = blobs_map.into_values().collect();
    let parse_us = started.elapsed().as_micros() as u64;

    Ok(XRayGraph {
        commits,
        trees,
        blobs,
        parse_us,
    })
}

fn visit_tree_recursive(
    repo: &gix::Repository,
    tree_oid: ObjectId,
    trees_map: &mut BTreeMap<String, XRayTree>,
    blobs_map: &mut BTreeMap<String, XRayBlob>,
) {
    let tree_hex = tree_oid.to_hex().to_string();
    if let Some(existing) = trees_map.get_mut(&tree_hex) {
        existing.ref_count += 1;
        // Tree is already expanded; increment ref_counts of its direct children so shared blobs
        // referenced via identical subtrees also reflect their multi-commit reuse accurately.
        let child_targets: Vec<(String, String)> = existing
            .entries
            .iter()
            .map(|e| (e.kind.clone(), e.target_oid.clone()))
            .collect();
        for (kind, target_hex) in child_targets {
            if kind == "blob" {
                if let Some(b) = blobs_map.get_mut(&target_hex) {
                    b.ref_count += 1;
                }
            } else if kind == "tree"
                && let Ok(sub_oid) = ObjectId::from_hex(target_hex.as_bytes())
            {
                visit_tree_recursive(repo, sub_oid, trees_map, blobs_map);
            }
        }
        return;
    }

    let Ok(tree) = repo.find_tree(tree_oid) else {
        return;
    };

    let mut entries: Vec<XRayTreeEntry> = Vec::new();
    let mut sub_trees: Vec<ObjectId> = Vec::new();

    for entry in tree.iter().flatten() {
        let name = entry.filename().to_str_lossy().into_owned();
        let target_oid = entry.oid().to_owned();
        let target_hex = target_oid.to_hex().to_string();
        let target_short = target_hex.chars().take(7).collect();
        let mode_raw = entry.mode().value();
        let mode = format!("{mode_raw:06o}");

        if entry.mode().is_tree() {
            entries.push(XRayTreeEntry {
                name,
                mode,
                target_oid: target_hex,
                target_short_oid: target_short,
                kind: "tree".to_string(),
            });
            sub_trees.push(target_oid);
        } else {
            entries.push(XRayTreeEntry {
                name,
                mode,
                target_oid: target_hex.clone(),
                target_short_oid: target_short.clone(),
                kind: "blob".to_string(),
            });
            record_blob(repo, target_oid, target_hex, target_short, blobs_map);
        }
    }

    trees_map.insert(
        tree_hex.clone(),
        XRayTree {
            short_oid: tree_hex.chars().take(7).collect(),
            oid: tree_hex,
            entries,
            ref_count: 1,
        },
    );

    for sub_oid in sub_trees {
        visit_tree_recursive(repo, sub_oid, trees_map, blobs_map);
    }
}

fn record_blob(
    repo: &gix::Repository,
    oid: ObjectId,
    oid_hex: String,
    short_oid: String,
    blobs_map: &mut BTreeMap<String, XRayBlob>,
) {
    if let Some(existing) = blobs_map.get_mut(&oid_hex) {
        existing.ref_count += 1;
        return;
    }

    let (size, preview_line) = match repo.find_object(oid) {
        Ok(obj) => {
            let size = obj.data.len();
            let preview = extract_blob_preview(&obj.data);
            (size, preview)
        }
        Err(_) => (0, String::new()),
    };

    blobs_map.insert(
        oid_hex.clone(),
        XRayBlob {
            oid: oid_hex,
            short_oid,
            size,
            preview_line,
            ref_count: 1,
        },
    );
}

fn extract_blob_preview(bytes: &[u8]) -> String {
    let sample = &bytes[..bytes.len().min(4096)];
    if sample.contains(&0) {
        return format!("<binary {} bytes>", bytes.len());
    }
    let text = String::from_utf8_lossy(sample);
    let first_non_empty = text
        .lines()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .unwrap_or("");
    let mut out = String::new();
    for (idx, ch) in first_non_empty.chars().enumerate() {
        if idx >= 48 {
            out.push('…');
            break;
        }
        out.push(ch);
    }
    out
}
