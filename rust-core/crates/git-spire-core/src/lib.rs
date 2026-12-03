pub mod game;
pub mod git;
pub mod snapshot;
pub mod terminal;

pub use game::content::{
    CardDef, CardUpgradeDef, ContentCatalog, ContentError, EncounterDef, EncounterMeta,
    EncounterSummary, EnemyTurnDef, EventDef, EventOptionDef, PuzzleMeta, RelicDef, RepoSetupDef,
    TrapAlert, TutorialMeta, WinConditionCheck, WinConditionDef,
};
pub use game::daily::generate_daily_encounter;
pub use game::encounter::{
    AssertionResult, EncounterError, compute_rebase_replay_commits, evaluate_win_conditions,
    history_contains_message, initialize_encounter_sandbox,
};
pub use game::puzzles::{
    PUZZLE_PROGRESS_FILENAME, PUZZLE_PROGRESS_SCHEMA_VERSION, PuzzleCaseProgress,
    PuzzleCaseSummary, PuzzleChapterView, PuzzleChaptersCatalog, PuzzleProgressStore,
    PuzzleStoreError, build_puzzle_chapters_catalog, chapter_header, compute_star_rating,
    record_puzzle_clear_atomic,
};
pub use game::engine::{
    BattleEngine, BattleError, BattleGuidance, BattleStateView, CardInstance, CardTargetPreview,
    CliCommandOutcome, DEFAULT_DRAW_COUNT, DeckZones, EnemyIntentView, HAND_CAP, PlayCardOutcome,
    ProjectedCommit, RelicView, SplitMix64, classify_cli_ap_cost,
};
pub use game::map::{SPIRE_LANES, SPIRE_LAYERS, SpireMap, SpireMapNode, act_title};
pub use game::run::{
    ActiveCampfire, ActiveEvent, ActiveShop, CAMPFIRE_HEAL_AMOUNT, CURRENT_SAVE_SCHEMA_VERSION,
    DEFAULT_STARTING_HP, DEFAULT_STARTING_TOKENS, PendingReward, RewardCardChoice, RunCardInstance,
    RunError, RunState, SAVE_FILENAME, SHOP_REMOVE_CARD_PRICE, SelectNodeOutcome, ShopCardOffer,
    ShopRelicOffer,
};
pub use game::workshop::{
    WorkshopEncounterEntry, WorkshopError, WorkshopPackSummary, build_free_sandbox_encounter,
    enrich_free_sandbox_from_catalog, load_workshop_encounter, scan_workshop_packs,
};
pub use git::bisect::{BisectState, read_bisect_state};
pub use git::completion::{CompletionItem, complete_input};
pub use git::diff::{
    ConflictBlock, ConflictFileData, DiffError, DiffHunk, DiffLine, FileDiffData,
    apply_conflict_resolution, compute_file_hunks, compute_unified_hunks, parse_conflict_file,
    stage_selected_hunks,
};
pub use git::layout::{LayoutConfig, assign_layout};
pub use git::reader::{
    GitReadError, inspect_local_repo_readonly, match_gitignore_rule_in_repo, read_gitignore_rules,
    read_repo_snapshot,
};
pub use git::rebase::{
    RebaseError, RebaseOp, RebasePlan, RebasePlanCommit, build_rebase_plan,
    execute_interactive_rebase,
};
pub use git::sandbox::{SandboxError, SandboxManager};
pub use git::xray::{XRayBlob, XRayCommit, XRayGraph, XRayTree, XRayTreeEntry, read_xray_graph};
pub use snapshot::{
    CommitNode, FileStatus, FileStatusKind, HeadMode, HeadState, RefInfo, RefKind, RepoSnapshot,
    RepoState,
};
pub use terminal::pty::{PtyError, PtyExecOutput, PtyRunner};
