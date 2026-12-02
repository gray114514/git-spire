pub mod game;
pub mod git;
pub mod snapshot;
pub mod terminal;

pub use game::content::{
    CardDef, CardUpgradeDef, ContentCatalog, ContentError, EncounterDef, EncounterMeta,
    EnemyTurnDef, RelicDef, RepoSetupDef, WinConditionCheck, WinConditionDef,
};
pub use game::encounter::{
    AssertionResult, EncounterError, compute_rebase_replay_commits, evaluate_win_conditions,
    initialize_encounter_sandbox,
};
pub use game::engine::{
    BattleEngine, BattleError, BattleStateView, CardInstance, CardTargetPreview, CliCommandOutcome,
    DEFAULT_DRAW_COUNT, DeckZones, EnemyIntentView, HAND_CAP, PlayCardOutcome, ProjectedCommit,
    RelicView, SplitMix64, classify_cli_ap_cost,
};
pub use git::completion::{CompletionItem, complete_input};
pub use git::diff::{
    ConflictBlock, ConflictFileData, DiffError, DiffHunk, DiffLine, FileDiffData,
    apply_conflict_resolution, compute_file_hunks, compute_unified_hunks, parse_conflict_file,
};
pub use git::layout::{LayoutConfig, assign_layout};
pub use git::reader::{GitReadError, read_repo_snapshot};
pub use git::sandbox::{SandboxError, SandboxManager};
pub use snapshot::{
    CommitNode, FileStatus, FileStatusKind, HeadMode, HeadState, RefInfo, RefKind, RepoSnapshot,
    RepoState,
};
pub use terminal::pty::{PtyError, PtyExecOutput, PtyRunner};
