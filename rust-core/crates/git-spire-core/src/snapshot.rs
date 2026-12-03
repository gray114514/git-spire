use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HeadMode {
    Symbolic,
    Detached,
    Unborn,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HeadState {
    pub mode: HeadMode,
    /// Symbolic ref name (e.g. "refs/heads/feat/auth") when symbolic/unborn, or empty when detached.
    pub target: String,
    /// Full 40-char hex commit OID, or empty when unborn.
    pub commit_oid: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RepoState {
    Clean,
    Merging,
    Rebasing,
    CherryPicking,
    Reverting,
    Bisecting,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CommitNode {
    pub oid: String,
    pub short_oid: String,
    pub parents: Vec<String>,
    pub summary: String,
    pub author: String,
    pub timestamp: i64,
    pub is_dangling: bool,
    /// Deterministic swimlane assigned by `DagLayoutEngine`.
    pub lane: u32,
    /// Topological chronological column (0 = oldest root).
    pub column: u32,
    /// Target logical screen X coordinate (1600x900 reference space).
    pub x: f32,
    /// Target logical screen Y coordinate (1600x900 reference space).
    pub y: f32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RefKind {
    LocalBranch,
    RemoteBranch,
    Tag,
    Stash,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RefInfo {
    pub full_name: String,
    pub short_name: String,
    pub kind: RefKind,
    pub target_oid: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FileStatusKind {
    Clean,
    Modified,
    Staged,
    StagedAndModified,
    Untracked,
    Deleted,
    Conflicted,
    Ignored,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileStatus {
    pub path: String,
    pub in_head: bool,
    pub in_index: bool,
    pub in_workdir: bool,
    pub status: FileStatusKind,
    pub added: u32,
    pub removed: u32,
    #[serde(default)]
    pub ignored_rule: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RepoSnapshot {
    pub repo_id: String,
    pub head: HeadState,
    pub repo_state: RepoState,
    pub commits: Vec<CommitNode>,
    pub refs: Vec<RefInfo>,
    pub files: Vec<FileStatus>,
    /// Lane labels ordered by swimlane index (0..lane_count).
    pub lane_labels: Vec<String>,
    /// Elapsed snapshot + layout duration in microseconds for performance telemetry.
    pub parse_and_layout_us: u64,
}
