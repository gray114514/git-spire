use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::game::content::{
    CardDef, ContentCatalog, ContentError, EncounterDef, PuzzleMeta, TrapAlert, TutorialMeta,
};
use crate::game::encounter::{
    AssertionResult, EncounterError, compute_rebase_replay_commits, evaluate_win_conditions,
    initialize_encounter_sandbox, is_ancestor, resolve_ref_oid,
};
use crate::game::puzzles::compute_star_rating;
use crate::game::run::RunCardInstance;
use crate::git::bisect::{BisectState, read_bisect_state};
use crate::git::diff::{
    ConflictFileData, DiffError, FileDiffData, apply_conflict_resolution, compute_file_hunks,
    parse_conflict_file, stage_selected_hunks,
};
use crate::git::layout::LayoutConfig;
use crate::git::reader::{
    GitReadError, match_gitignore_rule_in_repo, read_gitignore_rules, read_repo_snapshot,
};
use crate::git::rebase::{
    RebaseError, RebaseOp, RebasePlan, build_rebase_plan, execute_interactive_rebase,
};
use crate::git::sandbox::{SandboxError, SandboxManager};
use crate::git::xray::{XRayGraph, read_xray_graph};
use crate::snapshot::{FileStatusKind, RefKind, RepoSnapshot, RepoState};
use crate::terminal::pty::{PtyError, PtyExecOutput, PtyRunner};
pub const HAND_CAP: usize = 10;
pub const DEFAULT_DRAW_COUNT: usize = 5;
const MAX_UNDO_DEPTH: usize = 32;

#[derive(Debug, Error)]
pub enum BattleError {
    #[error("content error: {0}")]
    Content(#[from] ContentError),
    #[error("encounter error: {0}")]
    Encounter(#[from] EncounterError),
    #[error("sandbox error: {0}")]
    Sandbox(#[from] SandboxError),
    #[error("git read error: {0}")]
    GitRead(#[from] GitReadError),
    #[error("diff/conflict error: {0}")]
    Diff(#[from] DiffError),
    #[error("rebase error: {0}")]
    Rebase(#[from] RebaseError),
    #[error("pty error: {0}")]
    Pty(#[from] PtyError),
    #[error("battle already ended with outcome '{0}'")]
    BattleEnded(String),
    #[error("card instance {0} is not in hand")]
    CardNotInHand(u64),
    #[error("card '{0}' is unplayable")]
    CardUnplayable(String),
    #[error("insufficient AP: need {need}, have {have}")]
    InsufficientAp { need: u32, have: u32 },
    #[error("{reason}")]
    InvalidTarget {
        card: String,
        target: String,
        reason: String,
    },
    #[error("undo is unavailable in pure CLI challenge mode or undo stack is empty")]
    UndoUnavailable,
}

/// Deterministic SplitMix64 PRNG stored inside `BattleEngine` so deck shuffles, replays,
/// and undo states are 100% reproducible without touching global RNG.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SplitMix64 {
    state: u64,
}

impl SplitMix64 {
    pub fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    pub fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    /// Unbiased inclusive range `[0, max_inclusive]` using Lemire-style rejection sampling.
    pub fn next_usize_inclusive(&mut self, max_inclusive: usize) -> usize {
        if max_inclusive == 0 {
            return 0;
        }
        let span = (max_inclusive as u64).saturating_add(1);
        let zone = u64::MAX - (u64::MAX % span);
        loop {
            let v = self.next_u64();
            if v < zone {
                return (v % span) as usize;
            }
        }
    }

    /// Standard unbiased Fisher-Yates shuffle.
    pub fn shuffle<T>(&mut self, slice: &mut [T]) {
        if slice.len() <= 1 {
            return;
        }
        for i in (1..slice.len()).rev() {
            let j = self.next_usize_inclusive(i);
            slice.swap(i, j);
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CardInstance {
    pub instance_id: u64,
    pub card_id: String,
    pub name: String,
    pub kind: String,
    pub cost: u32,
    pub command_template: String,
    pub target_types: Vec<String>,
    pub preview_mode: String,
    pub description: String,
    pub upgraded: bool,
    pub retain: bool,
    pub exhaust: bool,
    pub unplayable: bool,
    #[serde(default)]
    pub ui_interceptor: String,
    pub linked_file: String,
    /// Dynamic/ephemeral cards (conflict curses, temporary `rebase_continue`) that are not part
    /// of the permanent starter deck invariant.
    #[serde(skip_serializing)]
    pub is_ephemeral: bool,
}

impl CardInstance {
    pub fn from_def(instance_id: u64, def: &CardDef, upgraded: bool) -> Self {
        if upgraded && let Some(up) = &def.upgrade {
            Self {
                instance_id,
                card_id: def.id.clone(),
                name: up.name.clone(),
                kind: def.kind.clone(),
                cost: up.cost,
                command_template: up.command_template.clone(),
                target_types: def.target_types.clone(),
                preview_mode: def.preview_mode.clone(),
                description: up.description.clone(),
                upgraded: true,
                retain: def.retain,
                exhaust: def.exhaust,
                unplayable: def.unplayable,
                ui_interceptor: def.ui_interceptor.clone(),
                linked_file: String::new(),
                is_ephemeral: false,
            }
        } else {
            Self {
                instance_id,
                card_id: def.id.clone(),
                name: def.name.clone(),
                kind: def.kind.clone(),
                cost: def.cost,
                command_template: def.command_template.clone(),
                target_types: def.target_types.clone(),
                preview_mode: def.preview_mode.clone(),
                description: def.description.clone(),
                upgraded: false,
                retain: def.retain,
                exhaust: def.exhaust,
                unplayable: def.unplayable,
                ui_interceptor: def.ui_interceptor.clone(),
                linked_file: String::new(),
                is_ephemeral: false,
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RelicView {
    pub id: String,
    pub name: String,
    pub config_hint: String,
    pub desc: String,
    pub triggered_count: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EnemyIntentView {
    pub turn: u32,
    pub title: String,
    pub desc: String,
    pub damage: i32,
    pub resolved: bool,
    pub target_label: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BattleGuidance {
    pub step_index: u32,
    pub total_steps: u32,
    pub headline: String,
    pub detail: String,
    pub recommended_card_id: String,
    pub highlight_zone: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BattleStateView {
    pub encounter_id: String,
    pub title: String,
    pub act: u32,
    pub floor: u32,
    pub turn: u32,
    pub par_turns: u32,
    pub hp: i32,
    pub max_hp: i32,
    pub ap: u32,
    pub max_ap: u32,
    pub pure_cli_mode: bool,
    pub pure_cli_intact: bool,
    pub can_undo: bool,
    /// `"ongoing" | "victory" | "defeat"`
    pub outcome: String,
    pub enemy_name: String,
    pub enemy_subtitle: String,
    pub enemy_dialogue: String,
    pub next_intent: Option<EnemyIntentView>,
    pub guidance: BattleGuidance,
    pub tutorial: Option<TutorialMeta>,
    pub relics: Vec<RelicView>,
    pub hand: Vec<CardInstance>,
    pub draw_pile_count: usize,
    pub discard_pile_count: usize,
    pub exhaust_pile_count: usize,
    pub assertions: Vec<AssertionResult>,
    pub last_event_tags: Vec<String>,
    #[serde(default)]
    pub puzzle: Option<PuzzleMeta>,
    #[serde(default)]
    pub is_tool_dock_mode: bool,
    #[serde(default)]
    pub steps_taken: u32,
    #[serde(default)]
    pub par_steps: u32,
    #[serde(default)]
    pub star_rating: u32,
    #[serde(default)]
    pub active_trap_alert: Option<TrapAlert>,
    #[serde(default)]
    pub gitignore_rules: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProjectedCommit {
    pub oid: String,
    pub short_oid: String,
    pub summary: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CardTargetPreview {
    pub valid: bool,
    pub command_preview: String,
    pub ap_cost: u32,
    pub preview_mode: String,
    pub projected_commits: Vec<ProjectedCommit>,
    pub reason: String,
}

#[derive(Debug, Clone)]
pub struct DeckZones {
    pub draw_pile: Vec<CardInstance>,
    pub hand: Vec<CardInstance>,
    pub limbo: Vec<CardInstance>,
    pub discard_pile: Vec<CardInstance>,
    pub exhaust_pile: Vec<CardInstance>,
    pub rng: SplitMix64,
    pub next_instance_id: u64,
}

impl DeckZones {
    pub fn from_starter_deck(
        starter_ids: &[String],
        catalog: &ContentCatalog,
        seed: u64,
    ) -> Result<Self, ContentError> {
        let mut draw_pile = Vec::with_capacity(starter_ids.len());
        let mut next_id = 1u64;
        for id in starter_ids {
            let def = catalog.card(id)?;
            draw_pile.push(CardInstance::from_def(next_id, def, false));
            next_id += 1;
        }
        let mut rng = SplitMix64::new(seed);
        rng.shuffle(&mut draw_pile);
        Ok(Self {
            draw_pile,
            hand: Vec::new(),
            limbo: Vec::new(),
            discard_pile: Vec::new(),
            exhaust_pile: Vec::new(),
            rng,
            next_instance_id: next_id,
        })
    }

    /// Builds battle deck zones from a persistent roguelike run deck, honoring each card's
    /// `upgraded` flag so `[card.upgrade]` stats & commands take effect in combat.
    pub fn from_run_deck(
        run_deck: &[RunCardInstance],
        catalog: &ContentCatalog,
        seed: u64,
    ) -> Result<Self, ContentError> {
        let mut draw_pile = Vec::with_capacity(run_deck.len());
        let mut next_id = 1u64;
        for inst in run_deck {
            let def = catalog.card(&inst.card_id)?;
            draw_pile.push(CardInstance::from_def(next_id, def, inst.upgraded));
            next_id += 1;
        }
        let mut rng = SplitMix64::new(seed);
        rng.shuffle(&mut draw_pile);
        Ok(Self {
            draw_pile,
            hand: Vec::new(),
            limbo: Vec::new(),
            discard_pile: Vec::new(),
            exhaust_pile: Vec::new(),
            rng,
            next_instance_id: next_id,
        })
    }

    /// Builds battle deck zones preserving exact authored `run_deck` order (used by Act 0
    /// interactive tutorial lessons so Turn 1 deals cards left-to-right in pedagogical order).
    pub fn from_ordered_run_deck(
        run_deck: &[RunCardInstance],
        catalog: &ContentCatalog,
        seed: u64,
    ) -> Result<Self, ContentError> {
        let mut draw_pile = Vec::with_capacity(run_deck.len());
        let mut next_id = 1u64;
        // Reverse into `draw_pile` because `draw()` pops from the back, so `run_deck[0]` is drawn first.
        for inst in run_deck.iter().rev() {
            let def = catalog.card(&inst.card_id)?;
            draw_pile.push(CardInstance::from_def(next_id, def, inst.upgraded));
            next_id += 1;
        }
        Ok(Self {
            draw_pile,
            hand: Vec::new(),
            limbo: Vec::new(),
            discard_pile: Vec::new(),
            exhaust_pile: Vec::new(),
            rng: SplitMix64::new(seed),
            next_instance_id: next_id,
        })
    }

    /// Moves one matching card per `card_id` (in priority order) to the top (back) of `draw_pile`
    /// so `draw()` is guaranteed to deal those key intro cards on Turn 1 without breaking the
    /// seeded Fisher-Yates shuffle order of the remaining deck.
    pub fn guarantee_opening_cards(&mut self, required_card_ids: &[&str]) {
        // Iterate in reverse so the first listed `card_id` ends up at the very top (last element)
        // and is popped first when `draw()` runs.
        for &cid in required_card_ids.iter().rev() {
            if let Some(pos) = self.draw_pile.iter().rposition(|c| c.card_id == cid) {
                let card = self.draw_pile.remove(pos);
                self.draw_pile.push(card);
            }
        }
    }

    pub fn alloc_id(&mut self) -> u64 {
        let id = self.next_instance_id;
        self.next_instance_id += 1;
        id
    }

    /// Draws `count` cards following card-game Pattern 1:
    /// reshuffles discard into draw with seeded Fisher-Yates when draw pile is empty;
    /// overdraw beyond `HAND_CAP` routes straight to discard so no card is lost or duplicated.
    pub fn draw(&mut self, count: usize) -> usize {
        let mut drawn = 0usize;
        for _ in 0..count {
            if self.draw_pile.is_empty() {
                if self.discard_pile.is_empty() {
                    break;
                }
                self.draw_pile.append(&mut self.discard_pile);
                self.rng.shuffle(&mut self.draw_pile);
            }
            if let Some(card) = self.draw_pile.pop() {
                if self.hand.len() >= HAND_CAP {
                    self.discard_pile.push(card);
                } else {
                    self.hand.push(card);
                    drawn += 1;
                }
            }
        }
        drawn
    }

    /// Moves a card by unique `instance_id` from `hand` to `limbo`.
    pub fn move_hand_to_limbo(&mut self, instance_id: u64) -> Option<CardInstance> {
        let pos = self.hand.iter().position(|c| c.instance_id == instance_id)?;
        let card = self.hand.remove(pos);
        self.limbo.push(card.clone());
        Some(card)
    }

    /// Finalizes a card currently in `limbo`, moving it to `exhaust_pile`, dropping it if ephemeral,
    /// or moving it to `discard_pile`.
    pub fn finish_from_limbo(&mut self, instance_id: u64) {
        if let Some(pos) = self.limbo.iter().position(|c| c.instance_id == instance_id) {
            let card = self.limbo.remove(pos);
            if card.is_ephemeral {
                return;
            }
            if card.exhaust {
                self.exhaust_pile.push(card);
            } else {
                self.discard_pile.push(card);
            }
        }
    }

    /// End-of-turn hand cleanup: retains `retain == true` and `unplayable == true` cards; moves others to discard.
    pub fn discard_non_retain_hand(&mut self) {
        let mut kept = Vec::with_capacity(self.hand.len());
        for card in self.hand.drain(..) {
            if card.retain || card.unplayable {
                kept.push(card);
            } else if !card.is_ephemeral {
                self.discard_pile.push(card);
            }
        }
        self.hand = kept;
    }

    /// Verifies the strict deckbuilder zone invariant: every non-ephemeral `instance_id` appears
    /// in EXACTLY ONE zone (`draw_pile`, `hand`, `limbo`, `discard_pile`, `exhaust_pile`).
    pub fn verify_zone_invariant(&self, expected_non_ephemeral_count: usize) -> Result<(), String> {
        let mut seen = HashSet::new();
        let mut non_ephemeral_total = 0usize;
        let zones: [(&str, &[CardInstance]); 5] = [
            ("draw_pile", &self.draw_pile),
            ("hand", &self.hand),
            ("limbo", &self.limbo),
            ("discard_pile", &self.discard_pile),
            ("exhaust_pile", &self.exhaust_pile),
        ];
        for (zone_name, cards) in zones {
            for c in cards {
                if !seen.insert(c.instance_id) {
                    return Err(format!(
                        "duplicate card instance_id {} found in {zone_name}",
                        c.instance_id
                    ));
                }
                if !c.is_ephemeral {
                    non_ephemeral_total += 1;
                }
            }
        }
        if non_ephemeral_total != expected_non_ephemeral_count {
            return Err(format!(
                "non-ephemeral card count drift: expected {expected_non_ephemeral_count}, got {non_ephemeral_total}"
            ));
        }
        Ok(())
    }
}

#[derive(Debug, Clone)]
struct EngineCheckpoint {
    snapshot_dir: PathBuf,
    turn: u32,
    hp: i32,
    ap: u32,
    pure_cli_intact: bool,
    outcome: String,
    enemy_dialogue: String,
    executed_enemy_turns: HashSet<u32>,
    relics: Vec<RelicView>,
    zones: DeckZones,
    pre_commit_shield_used: bool,
    alias_discount_used_this_turn: bool,
    pending_free_hunk_stage: bool,
    pending_free_interactive_rebase: bool,
    steps_taken: u32,
    active_trap_alert: Option<TrapAlert>,
    origin_tip_before_last_push: Option<String>,
}
#[derive(Debug, Clone)]
pub struct PlayCardOutcome {
    pub command_output: PtyExecOutput,
    pub snapshot: RepoSnapshot,
    pub battle_state: BattleStateView,
}

#[derive(Debug, Clone)]
pub struct CliCommandOutcome {
    pub command_output: PtyExecOutput,
    pub snapshot: RepoSnapshot,
    pub battle_state: BattleStateView,
    pub ap_spent: u32,
}

pub struct BattleEngine {
    sandbox_manager: SandboxManager,
    sandbox_name: String,
    sandbox_dir: PathBuf,
    yours_dir: PathBuf,
    catalog: ContentCatalog,
    encounter: EncounterDef,
    initial_seed: u64,
    initial_deck: Vec<RunCardInstance>,
    initial_relic_ids: Vec<String>,
    initial_hp: i32,
    turn: u32,
    hp: i32,
    max_hp: i32,
    ap: u32,
    max_ap: u32,
    pure_cli_mode: bool,
    pure_cli_intact: bool,
    outcome: String,
    enemy_dialogue: String,
    executed_enemy_turns: HashSet<u32>,
    relics: Vec<RelicView>,
    zones: DeckZones,
    starter_deck_size: usize,
    assertions: Vec<AssertionResult>,
    last_event_tags: Vec<String>,
    last_snapshot: RepoSnapshot,
    undo_stack: Vec<EngineCheckpoint>,
    undo_seq: u64,
    pre_commit_shield_used: bool,
    alias_discount_used_this_turn: bool,
    pending_free_hunk_stage: bool,
    pending_free_interactive_rebase: bool,
    unlimited_ap: bool,
    is_tool_dock_mode: bool,
    steps_taken: u32,
    par_steps: u32,
    active_trap_alert: Option<TrapAlert>,
    origin_tip_before_last_push: Option<String>,
}
impl BattleEngine {
    /// Starts a playable encounter from TOML data files inside an isolated sandbox.
    pub fn start_encounter(
        base_dir: &Path,
        data_dir: &Path,
        encounter_id: &str,
        seed: u64,
        pure_cli_mode: bool,
    ) -> Result<Self, BattleError> {
        let encounter = ContentCatalog::load_encounter(data_dir, encounter_id)?;
        let run_deck: Vec<RunCardInstance> = encounter
            .meta
            .starter_deck
            .iter()
            .enumerate()
            .map(|(i, id)| RunCardInstance {
                run_card_id: (i + 1) as u64,
                card_id: id.clone(),
                upgraded: false,
            })
            .collect();
        let starting_relics = encounter.meta.starting_relics.clone();
        let max_hp = encounter.meta.max_hp;
        Self::start_encounter_with_run_deck(
            base_dir,
            data_dir,
            encounter_id,
            seed,
            pure_cli_mode,
            &run_deck,
            &starting_relics,
            max_hp,
            max_hp,
        )
    }

    /// Convenience entrypoint for Act 0 beginner tutorial lessons (`tut_01_git_add`..`tut_06_first_combat`).
    pub fn start_tutorial_lesson(
        base_dir: &Path,
        data_dir: &Path,
        lesson_id: &str,
    ) -> Result<Self, BattleError> {
        Self::start_encounter(base_dir, data_dir, lesson_id, 20261203, false)
    }

    /// Starts an interactive puzzle case from `data_dir/puzzles/{case_id}.toml`.
    /// When `[puzzle].tool_mode == true` (the default for all 25 puzzle cases), enables
    /// persistent Tool Dock mode: zero random shuffling, ALL `starter_deck` tools placed in exact
    /// order directly in the dock (up to `HAND_CAP`), unlimited AP (`99/99`), unlimited Undo &
    /// Reset, step counter + Par `★★★` star rating, and live Classic Git/GitHub Trap Diagnostics.
    pub fn start_puzzle_case(
        base_dir: &Path,
        data_dir: &Path,
        case_id: &str,
        pure_cli_mode: bool,
    ) -> Result<Self, BattleError> {
        let catalog = ContentCatalog::load_from_dir(data_dir)?;
        let encounter = ContentCatalog::load_puzzle_case(data_dir, case_id)?;
        let mut run_deck: Vec<RunCardInstance> = Vec::new();
        let mut next_id = 1u64;
        for id in &encounter.meta.starter_deck {
            if catalog.cards.contains_key(id) {
                run_deck.push(RunCardInstance {
                    run_card_id: next_id,
                    card_id: id.clone(),
                    upgraded: false,
                });
                next_id += 1;
            }
        }
        let starting_relics = encounter.meta.starting_relics.clone();
        let max_hp = encounter.meta.max_hp;
        let tool_mode = encounter.puzzle.as_ref().is_none_or(|p| p.tool_mode);
        Self::start_custom_encounter_with_deck(
            base_dir,
            catalog,
            encounter,
            20261203,
            pure_cli_mode,
            tool_mode,
            &run_deck,
            &starting_relics,
            max_hp,
            max_hp,
        )
    }

    /// Starts a playable encounter using a persistent roguelike run's deck (honoring upgraded `+`
    /// cards), relics, and current/max stability HP.
    #[allow(clippy::too_many_arguments)]
    pub fn start_encounter_with_run_deck(
        base_dir: &Path,
        data_dir: &Path,
        encounter_id: &str,
        seed: u64,
        pure_cli_mode: bool,
        deck: &[RunCardInstance],
        relic_ids: &[String],
        hp: i32,
        max_hp: i32,
    ) -> Result<Self, BattleError> {
        let catalog = ContentCatalog::load_from_dir(data_dir)?;
        let encounter = ContentCatalog::load_encounter(data_dir, encounter_id)?;
        Self::start_custom_encounter_with_deck(
            base_dir,
            catalog,
            encounter,
            seed,
            pure_cli_mode,
            false,
            deck,
            relic_ids,
            hp,
            max_hp,
        )
    }

    /// Starts a playable custom encounter (used by Daily Production Emergency, Free Sandbox, and
    /// External TOML Workshop packs) inside an isolated sandbox.
    ///
    /// When `unlimited_ap` is `true`, sets `ap = 99` and `max_ap = 99` and skips AP deduction on
    /// card/CLI/hunk/rebase actions for unrestricted experimentation.
    pub fn start_custom_encounter(
        base_dir: &Path,
        data_dir: &Path,
        encounter: EncounterDef,
        seed: u64,
        pure_cli_mode: bool,
        unlimited_ap: bool,
    ) -> Result<Self, BattleError> {
        let catalog = ContentCatalog::load_from_dir(data_dir)?;
        let mut run_deck: Vec<RunCardInstance> = Vec::new();
        let mut next_id = 1u64;
        for id in &encounter.meta.starter_deck {
            if catalog.cards.contains_key(id) {
                run_deck.push(RunCardInstance {
                    run_card_id: next_id,
                    card_id: id.clone(),
                    upgraded: false,
                });
                next_id += 1;
            }
        }
        // Fallback toolkit if custom encounter omits starter_deck or references unavailable cards.
        if run_deck.is_empty() {
            for fallback in ["add_all", "commit", "switch_branch", "stash", "fetch", "rebase"] {
                if catalog.cards.contains_key(fallback) {
                    run_deck.push(RunCardInstance {
                        run_card_id: next_id,
                        card_id: fallback.to_string(),
                        upgraded: false,
                    });
                    next_id += 1;
                }
            }
        }
        let starting_relics = encounter.meta.starting_relics.clone();
        let max_hp = encounter.meta.max_hp;
        Self::start_custom_encounter_with_deck(
            base_dir,
            catalog,
            encounter,
            seed,
            pure_cli_mode,
            unlimited_ap,
            &run_deck,
            &starting_relics,
            max_hp,
            max_hp,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn start_custom_encounter_with_deck(
        base_dir: &Path,
        catalog: ContentCatalog,
        encounter: EncounterDef,
        seed: u64,
        pure_cli_mode: bool,
        unlimited_ap: bool,
        deck: &[RunCardInstance],
        relic_ids: &[String],
        hp: i32,
        max_hp: i32,
    ) -> Result<Self, BattleError> {
        let sandbox_manager = SandboxManager::new(base_dir.to_path_buf())?;
        let safe_id: String = encounter
            .meta
            .id
            .chars()
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '_' || c == '-' {
                    c
                } else {
                    '_'
                }
            })
            .collect();
        let sandbox_name = format!("{safe_id}_{seed}");
        let (sandbox_dir, yours_dir) =
            initialize_encounter_sandbox(&sandbox_manager, &encounter, &sandbox_name)?;

        let is_tool_dock_mode = encounter.puzzle.as_ref().is_some_and(|p| p.tool_mode);
        let effective_unlimited_ap = unlimited_ap || is_tool_dock_mode;
        let par_steps = encounter
            .puzzle
            .as_ref()
            .map(|p| p.par_steps.max(1))
            .unwrap_or(encounter.meta.par_turns.max(1));

        let mut zones = if encounter.tutorial.is_some() || is_tool_dock_mode {
            DeckZones::from_ordered_run_deck(deck, &catalog, seed)?
        } else {
            DeckZones::from_run_deck(deck, &catalog, seed)?
        };
        let starter_deck_size = deck.len();
        // Guarantee playable Turn-1 opening hands for Act 1 intro encounters regardless of seed.
        let guaranteed_intro_cards: &[&str] = match encounter.meta.id.as_str() {
            "act1_01_first_snapshot" => &["add_all", "commit"],
            "act1_02_selective_hunk" => &["add_patch", "commit", "restore_wd"],
            "act1_03_unstage_mistake" => &["restore_staged", "commit"],
            "act1_04_restore_corrupted" => &["restore_wd", "commit"],
            _ => &[],
        };
        if !guaranteed_intro_cards.is_empty() {
            zones.guarantee_opening_cards(guaranteed_intro_cards);
        }

        let mut relics = Vec::with_capacity(relic_ids.len());
        for relic_id in relic_ids {
            if let Ok(def) = catalog.relic(relic_id) {
                relics.push(RelicView {
                    id: def.id.clone(),
                    name: def.name.clone(),
                    config_hint: def.config_hint.clone(),
                    desc: def.desc.clone(),
                    triggered_count: 0,
                });
            }
        }

        // Apply Turn-1 passive relic effects.
        let mut draw_count = DEFAULT_DRAW_COUNT;
        if let Some(r) = relics.iter_mut().find(|r| r.id == "diff_patience_lens") {
            draw_count += 1;
            r.triggered_count += 1;
        }
        if let Some(r) = relics.iter_mut().find(|r| r.id == "gc_pack_core") {
            draw_count += 1;
            r.triggered_count += 1;
        }
        if is_tool_dock_mode {
            // Put ALL starter tools directly into the persistent dock in exact authored order.
            draw_count = starter_deck_size.min(HAND_CAP);
        } else if encounter.tutorial.is_some() {
            draw_count = starter_deck_size.min(HAND_CAP);
        } else if effective_unlimited_ap {
            draw_count = draw_count.max(HAND_CAP);
        }
        zones.draw(draw_count);

        let (max_ap, mut start_ap) = if effective_unlimited_ap {
            (99, 99)
        } else {
            (encounter.meta.max_ap, encounter.meta.max_ap)
        };
        if !effective_unlimited_ap
            && let Some(r) = relics.iter_mut().find(|r| r.id == "default_branch_seal")
        {
            start_ap += 1;
            r.triggered_count += 1;
        }

        let snapshot = read_repo_snapshot(&yours_dir, "yours", 200, LayoutConfig::default())?;
        let assertions =
            evaluate_win_conditions(&sandbox_dir, &snapshot, &encounter.win_conditions);

        let effective_max_hp = max_hp.max(1);
        let effective_hp = hp.clamp(1, effective_max_hp);

        let mut engine = Self {
            sandbox_manager,
            sandbox_name,
            sandbox_dir,
            yours_dir,
            catalog,
            enemy_dialogue: encounter.meta.enemy_dialogue.clone(),
            max_hp: effective_max_hp,
            hp: effective_hp,
            max_ap,
            ap: start_ap,
            encounter,
            initial_seed: seed,
            initial_deck: deck.to_vec(),
            initial_relic_ids: relic_ids.to_vec(),
            initial_hp: effective_hp,
            turn: 1,
            pure_cli_mode,
            pure_cli_intact: true,
            outcome: "ongoing".to_string(),
            executed_enemy_turns: HashSet::new(),
            relics,
            zones,
            starter_deck_size,
            assertions,
            last_event_tags: vec!["encounter_started".to_string()],
            last_snapshot: snapshot,
            undo_stack: Vec::new(),
            undo_seq: 0,
            pre_commit_shield_used: false,
            alias_discount_used_this_turn: false,
            pending_free_hunk_stage: false,
            pending_free_interactive_rebase: false,
            unlimited_ap: effective_unlimited_ap,
            is_tool_dock_mode,
            steps_taken: 0,
            par_steps,
            active_trap_alert: None,
            origin_tip_before_last_push: None,
        };

        engine.sync_repo_derived_cards();
        engine.update_outcome_from_assertions();
        Ok(engine)
    }

    pub fn sandbox_dir(&self) -> &Path {
        &self.sandbox_dir
    }

    pub fn yours_dir(&self) -> &Path {
        &self.yours_dir
    }

    pub fn snapshot(&self) -> &RepoSnapshot {
        &self.last_snapshot
    }

    pub fn zones(&self) -> &DeckZones {
        &self.zones
    }

    pub fn starter_deck_size(&self) -> usize {
        self.starter_deck_size
    }

    pub fn battle_state(&self) -> BattleStateView {
        let next_intent = self.current_next_intent();
        let enemy_subtitle = self.compute_enemy_subtitle();
        let guidance = self.compute_guidance();
        let star_rating = compute_star_rating(self.steps_taken, self.par_steps);
        let gitignore_rules = read_gitignore_rules(&self.yours_dir);
        let can_undo = if self.is_tool_dock_mode {
            !self.undo_stack.is_empty()
        } else {
            !self.pure_cli_mode && !self.undo_stack.is_empty()
        };
        BattleStateView {
            encounter_id: self.encounter.meta.id.clone(),
            title: self.encounter.meta.title.clone(),
            act: self.encounter.meta.act,
            floor: self.encounter.meta.floor,
            turn: self.turn,
            par_turns: self.encounter.meta.par_turns,
            hp: self.hp,
            max_hp: self.max_hp,
            ap: self.ap,
            max_ap: self.max_ap,
            pure_cli_mode: self.pure_cli_mode,
            pure_cli_intact: self.pure_cli_intact,
            can_undo,
            outcome: self.outcome.clone(),
            enemy_name: self.encounter.meta.enemy_name.clone(),
            enemy_subtitle,
            enemy_dialogue: self.enemy_dialogue.clone(),
            next_intent,
            guidance,
            tutorial: self.encounter.tutorial.clone(),
            relics: self.relics.clone(),
            hand: self.zones.hand.clone(),
            draw_pile_count: self.zones.draw_pile.len(),
            discard_pile_count: self.zones.discard_pile.len(),
            exhaust_pile_count: self.zones.exhaust_pile.len(),
            assertions: self.assertions.clone(),
            last_event_tags: self.last_event_tags.clone(),
            puzzle: self.encounter.puzzle.clone(),
            is_tool_dock_mode: self.is_tool_dock_mode,
            steps_taken: self.steps_taken,
            par_steps: self.par_steps,
            star_rating,
            active_trap_alert: self.active_trap_alert.clone(),
            gitignore_rules,
        }
    }

    /// Cleanly resets the active encounter/puzzle sandbox from scratch without creating a new
    /// `BattleEngine`, clearing undo history, steps, and trap alerts.
    pub fn reset_current_encounter(&mut self) -> Result<(RepoSnapshot, BattleStateView), BattleError> {
        let (sandbox_dir, yours_dir) = initialize_encounter_sandbox(
            &self.sandbox_manager,
            &self.encounter,
            &self.sandbox_name,
        )?;
        self.sandbox_dir = sandbox_dir;
        self.yours_dir = yours_dir;

        let mut zones = if self.encounter.tutorial.is_some() || self.is_tool_dock_mode {
            DeckZones::from_ordered_run_deck(&self.initial_deck, &self.catalog, self.initial_seed)?
        } else {
            DeckZones::from_run_deck(&self.initial_deck, &self.catalog, self.initial_seed)?
        };
        let guaranteed_intro_cards: &[&str] = match self.encounter.meta.id.as_str() {
            "act1_01_first_snapshot" => &["add_all", "commit"],
            "act1_02_selective_hunk" => &["add_patch", "commit", "restore_wd"],
            "act1_03_unstage_mistake" => &["restore_staged", "commit"],
            "act1_04_restore_corrupted" => &["restore_wd", "commit"],
            _ => &[],
        };
        if !guaranteed_intro_cards.is_empty() {
            zones.guarantee_opening_cards(guaranteed_intro_cards);
        }

        let mut relics = Vec::with_capacity(self.initial_relic_ids.len());
        for relic_id in &self.initial_relic_ids {
            if let Ok(def) = self.catalog.relic(relic_id) {
                relics.push(RelicView {
                    id: def.id.clone(),
                    name: def.name.clone(),
                    config_hint: def.config_hint.clone(),
                    desc: def.desc.clone(),
                    triggered_count: 0,
                });
            }
        }

        let mut draw_count = DEFAULT_DRAW_COUNT;
        if let Some(r) = relics.iter_mut().find(|r| r.id == "diff_patience_lens") {
            draw_count += 1;
            r.triggered_count += 1;
        }
        if let Some(r) = relics.iter_mut().find(|r| r.id == "gc_pack_core") {
            draw_count += 1;
            r.triggered_count += 1;
        }
        if self.is_tool_dock_mode || self.encounter.tutorial.is_some() {
            draw_count = self.starter_deck_size.min(HAND_CAP);
        } else if self.unlimited_ap {
            draw_count = draw_count.max(HAND_CAP);
        }
        zones.draw(draw_count);

        let mut start_ap = if self.unlimited_ap {
            99
        } else {
            self.encounter.meta.max_ap
        };
        if !self.unlimited_ap
            && let Some(r) = relics.iter_mut().find(|r| r.id == "default_branch_seal")
        {
            start_ap += 1;
            r.triggered_count += 1;
        }

        self.turn = 1;
        self.hp = self.initial_hp;
        self.ap = start_ap;
        self.pure_cli_intact = true;
        self.outcome = "ongoing".to_string();
        self.enemy_dialogue = self.encounter.meta.enemy_dialogue.clone();
        self.executed_enemy_turns.clear();
        self.relics = relics;
        self.zones = zones;
        self.undo_stack.clear();
        self.undo_seq = 0;
        self.pre_commit_shield_used = false;
        self.alias_discount_used_this_turn = false;
        self.pending_free_hunk_stage = false;
        self.pending_free_interactive_rebase = false;
        self.steps_taken = 0;
        self.active_trap_alert = None;
        self.origin_tip_before_last_push = None;

        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();
        self.last_event_tags = vec!["encounter_reset".to_string()];
        self.sync_repo_derived_cards();
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        self.update_outcome_from_assertions();
        Ok((snap, self.battle_state()))
    }

    /// Safely appends a rule pattern to `yours/.gitignore`, pushes an undo checkpoint, increments
    /// `steps_taken` in puzzle mode, detects the classic `gitignore_tracked_trap` if a tracked file
    /// matches the new pattern, and refreshes snapshot + win conditions.
    pub fn append_gitignore_rule(
        &mut self,
        pattern: &str,
    ) -> Result<(PtyExecOutput, RepoSnapshot, BattleStateView), BattleError> {
        if self.outcome != "ongoing" {
            return Err(BattleError::BattleEnded(self.outcome.clone()));
        }
        self.push_undo_checkpoint()?;
        let command_output =
            self.sandbox_manager
                .append_gitignore_rule(&self.sandbox_dir, &self.yours_dir, pattern)?;
        if self.is_tool_dock_mode {
            self.steps_taken += 1;
        }

        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();
        self.last_event_tags = vec!["gitignore_rule_appended".to_string()];
        self.sync_repo_derived_cards();
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        self.active_trap_alert = self.detect_trap_alert(
            &command_output.command,
            command_output.exit_code,
            &command_output.screen_text,
            true,
        );
        self.update_outcome_from_assertions();
        Ok((command_output, snap, self.battle_state()))
    }

    /// Re-reads the real `.git` repo snapshot, syncs Conflict Curses / `rebase_continue` helper,
    /// and re-evaluates win conditions.
    pub fn refresh_from_repo(&mut self) -> Result<(RepoSnapshot, BattleStateView), BattleError> {
        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();
        self.last_event_tags.clear();
        self.sync_repo_derived_cards();
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        self.update_outcome_from_assertions();
        Ok((snap, self.battle_state()))
    }

    /// Computes live drag-targeting preview for a card in hand without mutating state.
    pub fn preview_card_target(&self, instance_id: u64, target_ref: &str) -> CardTargetPreview {
        let Some(card) = self.zones.hand.iter().find(|c| c.instance_id == instance_id) else {
            return CardTargetPreview {
                valid: false,
                command_preview: String::new(),
                ap_cost: 0,
                preview_mode: "none".to_string(),
                projected_commits: Vec::new(),
                reason: format!("card instance {instance_id} not in hand"),
            };
        };

        let cost = self.effective_card_cost(card);
        if card.unplayable || card.kind == "curse" {
            return CardTargetPreview {
                valid: false,
                command_preview: card.command_template.clone(),
                ap_cost: cost,
                preview_mode: card.preview_mode.clone(),
                projected_commits: Vec::new(),
                reason: "冲突诅咒不可打出，请先解决冲突并 git add".to_string(),
            };
        }

        if self.outcome != "ongoing" {
            return CardTargetPreview {
                valid: false,
                command_preview: card.command_template.clone(),
                ap_cost: cost,
                preview_mode: card.preview_mode.clone(),
                projected_commits: Vec::new(),
                reason: format!("战斗已结束 ({})", self.outcome),
            };
        }

        if self.ap < cost {
            return CardTargetPreview {
                valid: false,
                command_preview: card.command_template.clone(),
                ap_cost: cost,
                preview_mode: card.preview_mode.clone(),
                projected_commits: Vec::new(),
                reason: format!("AP 不足（需要 {cost}，当前 {}）", self.ap),
            };
        }

        let (resolved_target, target_oid, valid, reason) =
            self.validate_and_resolve_target(card, target_ref);

        let command_preview =
            render_card_command_template(card, &resolved_target);

        let mut projected_commits = Vec::new();
        if valid {
            match card.preview_mode.as_str() {
                "rebase_ghost" => {
                    if let Some(target_oid) = target_oid.as_deref()
                        && !self.last_snapshot.head.commit_oid.is_empty()
                    {
                        projected_commits = compute_rebase_replay_commits(
                            &self.yours_dir,
                            &self.last_snapshot.head.commit_oid,
                            target_oid,
                        )
                        .into_iter()
                        .map(|(oid, short_oid, summary)| ProjectedCommit {
                            oid,
                            short_oid,
                            summary,
                        })
                        .collect();
                    }
                }
                "cherry_ghost" => {
                    if let Some(target_oid) = target_oid.as_deref()
                        && let Some(c) = self
                            .last_snapshot
                            .commits
                            .iter()
                            .find(|c| c.oid == target_oid || c.short_oid == target_oid)
                    {
                        projected_commits.push(ProjectedCommit {
                            oid: c.oid.clone(),
                            short_oid: c.short_oid.clone(),
                            summary: c.summary.clone(),
                        });
                    }
                }
                "merge_ghost" => {
                    if card.card_id == "merge_octopus" {
                        for branch_name in resolved_target.split_whitespace() {
                            if let Some(r) = self
                                .last_snapshot
                                .refs
                                .iter()
                                .find(|r| r.short_name == branch_name)
                                && let Some(c) = self
                                    .last_snapshot
                                    .commits
                                    .iter()
                                    .find(|c| c.oid == r.target_oid)
                            {
                                projected_commits.push(ProjectedCommit {
                                    oid: c.oid.clone(),
                                    short_oid: c.short_oid.clone(),
                                    summary: format!("章鱼合入 {branch_name}: {}", c.summary),
                                });
                            }
                        }
                    } else if let Some(target_oid) = target_oid.as_deref()
                        && let Some(c) = self
                            .last_snapshot
                            .commits
                            .iter()
                            .find(|c| c.oid == target_oid || c.short_oid == target_oid)
                    {
                        let prefix = match card.card_id.as_str() {
                            "merge_ff" => "快进合并",
                            "merge_no_ff" => "双轨合并 (--no-ff)",
                            "merge_squash" => "压缩合并 (--squash)",
                            "merge_s_ours" => "历史锚定 (-s ours)",
                            "merge_x_ours" => "冲突偏向 (-X ours)",
                            _ => "合并",
                        };
                        projected_commits.push(ProjectedCommit {
                            oid: c.oid.clone(),
                            short_oid: c.short_oid.clone(),
                            summary: format!("{prefix} {}", c.summary),
                        });
                    }
                }
                "reset_ghost" => {
                    if let Some(target_oid) = target_oid.as_deref()
                        && let Some(c) = self
                            .last_snapshot
                            .commits
                            .iter()
                            .find(|c| c.oid == target_oid || c.short_oid == target_oid)
                    {
                        projected_commits.push(ProjectedCommit {
                            oid: c.oid.clone(),
                            short_oid: c.short_oid.clone(),
                            summary: format!("重置 -> {}", c.summary),
                        });
                    }
                }
                "revert_ghost" => {
                    if let Some(target_oid) = target_oid.as_deref()
                        && let Some(c) = self
                            .last_snapshot
                            .commits
                            .iter()
                            .find(|c| c.oid == target_oid || c.short_oid == target_oid)
                    {
                        projected_commits.push(ProjectedCommit {
                            oid: c.oid.clone(),
                            short_oid: c.short_oid.clone(),
                            summary: format!("逆转 {}", c.summary),
                        });
                    }
                }
                _ => {}
            }
        }
        let final_reason = if valid && reason.is_empty() {
            describe_card_preview_hint(card, &resolved_target)
        } else {
            reason
        };
        CardTargetPreview {
            valid,
            command_preview,
            ap_cost: cost,
            preview_mode: card.preview_mode.clone(),
            projected_commits,
            reason: final_reason,
        }
    }

    /// Plays a card from hand following card-game Pattern 1:
    /// 1. Validate AP, hand membership, playability, and legal target BEFORE mutating state.
    /// 2. Save undo checkpoint (when `!pure_cli_mode`).
    /// 3. Deduct AP, move card `hand -> limbo`, mark `pure_cli_intact = false`.
    /// 4. Run real Git command via `PtyRunner`.
    /// 5. Move card `limbo -> discard / exhaust`, re-read snapshot, sync curses & assertions.
    pub fn play_card(
        &mut self,
        instance_id: u64,
        target_ref: &str,
    ) -> Result<PlayCardOutcome, BattleError> {
        if self.outcome != "ongoing" {
            return Err(BattleError::BattleEnded(self.outcome.clone()));
        }

        let card = self
            .zones
            .hand
            .iter()
            .find(|c| c.instance_id == instance_id)
            .cloned()
            .ok_or(BattleError::CardNotInHand(instance_id))?;

        if card.unplayable || card.kind == "curse" {
            return Err(BattleError::CardUnplayable(card.name.clone()));
        }

        let cost = self.effective_card_cost(&card);
        if self.ap < cost {
            return Err(BattleError::InsufficientAp {
                need: cost,
                have: self.ap,
            });
        }

        let (resolved_target, _target_oid, valid, reason) =
            self.validate_and_resolve_target(&card, target_ref);
        if !valid {
            return Err(BattleError::InvalidTarget {
                card: card.card_id.clone(),
                target: target_ref.to_string(),
                reason,
            });
        }

        let mut command_line = render_card_command_template(&card, &resolved_target);

        // Interactive modal cards (`git add -p` / `git rebase -i` / `gitignore_editor`):
        let is_interactive_add_p = command_line.starts_with("git add -p");
        let is_interactive_rebase = command_line.starts_with("git rebase -i");
        let is_gitignore_editor = card.card_id == "gitignore_add"
            || matches!(
                card.ui_interceptor.as_str(),
                "gitignore_editor" | "gitignore_modal"
            );
        // `autostash_belt` relic automatically appends `--autostash` to non-interactive rebase when dirty.
        let mut used_autostash = false;
        if !is_interactive_rebase
            && card.card_id == "rebase"
            && self.has_relic("autostash_belt")
            && !command_line.contains("--autostash")
            && self.last_snapshot.files.iter().any(|f| {
                matches!(
                    f.status,
                    FileStatusKind::Modified
                        | FileStatusKind::Staged
                        | FileStatusKind::StagedAndModified
                )
            })
        {
            command_line = command_line.replacen("git rebase ", "git rebase --autostash ", 1);
            used_autostash = true;
        }

        // Snapshot remote origin branch tip BEFORE any push so we can detect force-push overwrites.
        let origin_branch_tip_before = self.capture_origin_branch_tip_for_push(&command_line);

        // Save checkpoint before mutating sandbox or battle state.
        self.push_undo_checkpoint()?;

        // Commit cost. In persistent Tool Dock mode, tools remain permanently in the dock (never discarded).
        if !self.unlimited_ap {
            self.ap -= cost;
            if cost < card.cost
                && matches!(
                    card.card_id.as_str(),
                    "rebase"
                        | "merge"
                        | "merge_ff"
                        | "merge_no_ff"
                        | "merge_squash"
                        | "merge_s_ours"
                        | "merge_x_ours"
                        | "merge_octopus"
                        | "rebase_onto"
                        | "rebase_onto_stacked"
                        | "rebase_update_refs"
                )
            {
                self.alias_discount_used_this_turn = true;
                self.increment_relic_trigger("alias_feather");
            } else if matches!(card.card_id.as_str(), "bisect_probe" | "bisect_first_parent")
                && cost < card.cost
            {
                self.increment_relic_trigger("bisect_automator");
            }
        }
        self.pure_cli_intact = false;
        if self.is_tool_dock_mode && !is_gitignore_editor {
            self.steps_taken += 1;
        }

        if !self.is_tool_dock_mode {
            let _ = self.zones.move_hand_to_limbo(instance_id);
        }

        let command_output = if is_gitignore_editor {
            if !self.is_tool_dock_mode {
                self.zones.finish_from_limbo(instance_id);
            }
            if !resolved_target.is_empty() {
                if self.is_tool_dock_mode {
                    self.steps_taken += 1;
                }
                self.sandbox_manager.append_gitignore_rule(
                    &self.sandbox_dir,
                    &self.yours_dir,
                    &resolved_target,
                )?
            } else {
                let msg = "已打开 .gitignore 规则编辑器，请在左侧输入或一键添加忽略规则。\n".to_string();
                PtyExecOutput {
                    command: command_line.clone(),
                    exit_code: 0,
                    raw_ansi: msg.clone(),
                    screen_text: msg,
                }
            }
        } else if is_interactive_add_p {
            self.pending_free_hunk_stage = true;
            if !self.is_tool_dock_mode {
                self.zones.finish_from_limbo(instance_id);
            }
            let msg = format!("$ {command_line}\nOpening Visual Hunk Stager for {resolved_target}...");
            PtyExecOutput {
                command: command_line.clone(),
                exit_code: 0,
                raw_ansi: msg.clone(),
                screen_text: msg,
            }
        } else if is_interactive_rebase {
            self.pending_free_interactive_rebase = true;
            if !self.is_tool_dock_mode {
                self.zones.finish_from_limbo(instance_id);
            }
            let msg = format!("$ {command_line}\nOpening Visual Interactive Rebase Sequence Editor...");
            PtyExecOutput {
                command: command_line.clone(),
                exit_code: 0,
                raw_ansi: msg.clone(),
                screen_text: msg,
            }
        } else {
            let runner = PtyRunner::new(self.sandbox_dir.clone(), self.yours_dir.clone());
            let cmd_result = runner.run_command_line(&command_line);
            // Always finish moving card out of limbo so zone invariant holds even on non-zero exit (e.g. conflict!).
            if !self.is_tool_dock_mode {
                self.zones.finish_from_limbo(instance_id);
            } else if card.is_ephemeral {
                self.zones.hand.retain(|c| c.instance_id != instance_id);
            }
            cmd_result?
        };

        self.origin_tip_before_last_push = origin_branch_tip_before;

        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();

        self.last_event_tags.clear();
        self.last_event_tags.push(format!("card_played:{}", card.card_id));
        if is_gitignore_editor && resolved_target.is_empty() {
            self.last_event_tags.push("open_gitignore_editor".to_string());
        }
        if is_interactive_add_p {
            self.last_event_tags.push(format!("open_hunk_modal:{resolved_target}"));
        }
        if is_interactive_rebase {
            self.last_event_tags.push(format!("open_rebase_modal:{resolved_target}"));
        }
        if used_autostash {
            self.increment_relic_trigger("autostash_belt");
        }
        if card.card_id == "reflog_eye" {
            self.increment_relic_trigger("reflog_watch");
        }

        self.sync_repo_derived_cards();
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        let wrote_gitignore = is_gitignore_editor && !resolved_target.is_empty();
        self.active_trap_alert = self.detect_trap_alert(
            &command_output.command,
            command_output.exit_code,
            &command_output.screen_text,
            wrote_gitignore,
        );
        if let Some(alert) = &self.active_trap_alert {
            self.last_event_tags.push(format!("trap_alert:{}", alert.id));
        }
        self.update_outcome_from_assertions();

        Ok(PlayCardOutcome {
            command_output,
            snapshot: snap,
            battle_state: self.battle_state(),
        })
    }

    /// Executes a real CLI command through `PtyRunner`, charging AP according to command semantics
    /// while preserving `pure_cli_intact = true`!
    pub fn run_cli_command(&mut self, command_line: &str) -> Result<CliCommandOutcome, BattleError> {
        let trimmed = command_line.trim();
        if trimmed.is_empty() {
            return Err(BattleError::Pty(PtyError::EmptyCommand));
        }
        let classified_cost = classify_cli_ap_cost(trimmed);
        let ap_cost = if self.unlimited_ap {
            0
        } else {
            classified_cost
        };

        if self.outcome != "ongoing" && classified_cost > 0 {
            return Err(BattleError::BattleEnded(self.outcome.clone()));
        }
        if ap_cost > self.ap {
            return Err(BattleError::InsufficientAp {
                need: ap_cost,
                have: self.ap,
            });
        }

        let is_mutating = classified_cost > 0 || is_mutating_zero_cost_command(trimmed);
        let origin_branch_tip_before = self.capture_origin_branch_tip_for_push(trimmed);

        // Save undo checkpoint for mutating commands (when allowed).
        if is_mutating {
            self.push_undo_checkpoint()?;
        }

        let runner = PtyRunner::new(self.sandbox_dir.clone(), self.yours_dir.clone());
        let command_output = runner.run_command_line(trimmed)?;

        // Charge AP on execution (even if git rebase hits a real conflict, it performed real mutation;
        // only skip AP charge if command was blocked before spawning, which returns Err above).
        if !self.unlimited_ap {
            self.ap = self.ap.saturating_sub(ap_cost);
        }
        if self.is_tool_dock_mode && is_mutating {
            self.steps_taken += 1;
        }
        self.origin_tip_before_last_push = origin_branch_tip_before;

        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();

        self.last_event_tags.clear();
        self.last_event_tags.push("cli_command".to_string());
        if trimmed.contains("reflog") {
            self.increment_relic_trigger("reflog_watch");
        }

        self.sync_repo_derived_cards();
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        self.active_trap_alert = self.detect_trap_alert(
            trimmed,
            command_output.exit_code,
            &command_output.screen_text,
            false,
        );
        if let Some(alert) = &self.active_trap_alert {
            self.last_event_tags.push(format!("trap_alert:{}", alert.id));
        }
        self.update_outcome_from_assertions();

        Ok(CliCommandOutcome {
            command_output,
            snapshot: snap,
            battle_state: self.battle_state(),
            ap_spent: ap_cost,
        })
    }

    /// Ends the current player turn:
    /// 1. Executes scheduled enemy turn script on `origin` (if present for current turn).
    /// 2. Applies unhandled intent damage (mitigated by `pre_commit_shield` relic once per fight).
    /// 3. Discards non-Retain hand, refills AP to `max_ap`, draws 5 cards, syncs curses.
    /// 4. Advances turn counter & re-evaluates win conditions / defeat.
    pub fn end_turn(&mut self) -> Result<(RepoSnapshot, BattleStateView), BattleError> {
        if self.outcome != "ongoing" {
            return Err(BattleError::BattleEnded(self.outcome.clone()));
        }

        self.push_undo_checkpoint()?;
        self.last_event_tags.clear();
        self.last_event_tags.push("turn_ended".to_string());

        let current_turn = self.turn;
        let scheduled = self
            .encounter
            .enemy_turns
            .iter()
            .find(|t| t.turn == current_turn)
            .cloned();

        if let Some(enemy_turn) = scheduled
            && !self.executed_enemy_turns.contains(&current_turn)
        {
            if !enemy_turn.script.trim().is_empty() {
                self.sandbox_manager.run_script(
                    &self.sandbox_dir,
                    &enemy_turn.repo,
                    &enemy_turn.script,
                )?;
                self.last_event_tags.push("enemy_pushed".to_string());
            }
            if !enemy_turn.dialogue.is_empty() {
                self.enemy_dialogue = enemy_turn.dialogue.clone();
            }
            self.executed_enemy_turns.insert(current_turn);

            // Evaluate assertions BEFORE applying damage; if player already fulfilled everything, no hit.
            let pre_snap =
                read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
            let pre_assertions = evaluate_win_conditions(
                &self.sandbox_dir,
                &pre_snap,
                &self.encounter.win_conditions,
            );
            let all_passed = !pre_assertions.is_empty() && pre_assertions.iter().all(|a| a.passed);

            if !all_passed && enemy_turn.damage_if_unhandled > 0 {
                let mut dmg = enemy_turn.damage_if_unhandled;
                if !self.pre_commit_shield_used && self.has_relic("pre_commit_shield") {
                    dmg = (dmg - 5).max(0);
                    self.pre_commit_shield_used = true;
                    self.increment_relic_trigger("pre_commit_shield");
                    self.last_event_tags.push("relic_pre_commit_shield".to_string());
                }
                if dmg > 0 {
                    self.hp = (self.hp - dmg).max(0);
                    self.last_event_tags.push(format!("player_damaged:{dmg}"));
                }
            }
        }

        self.turn += 1;
        self.ap = if self.unlimited_ap { 99 } else { self.max_ap };
        self.alias_discount_used_this_turn = false;
        self.pending_free_hunk_stage = false;
        self.pending_free_interactive_rebase = false;
        if !self.is_tool_dock_mode {
            self.zones.discard_non_retain_hand();
            let mut next_draw = DEFAULT_DRAW_COUNT;
            if self.has_relic("gc_pack_core") {
                next_draw += 1;
                self.increment_relic_trigger("gc_pack_core");
            }
            if self.unlimited_ap {
                next_draw = next_draw.max(HAND_CAP);
            }
            self.zones.draw(next_draw);
        }
        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();
        self.sync_repo_derived_cards();
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        self.update_outcome_from_assertions();

        Ok((snap, self.battle_state()))
    }

    /// Restores the previous sandbox directory tree and battle engine state.
    pub fn undo_step(&mut self) -> Result<(RepoSnapshot, BattleStateView), BattleError> {
        if self.pure_cli_mode && !self.is_tool_dock_mode {
            return Err(BattleError::UndoUnavailable);
        }
        let checkpoint = self.undo_stack.pop().ok_or(BattleError::UndoUnavailable)?;

        // Restore each repo folder present in checkpoint (upstream, origin, yours, etc.).
        for repo_name in self.encounter.repos.keys() {
            let src_repo = checkpoint.snapshot_dir.join(repo_name);
            let dst_repo = self.sandbox_dir.join(repo_name);
            if src_repo.exists() {
                self.sandbox_manager
                    .copy_dir_within_sandbox(&src_repo, &dst_repo)?;
            }
        }
        let _ = self.sandbox_manager.safe_remove(&checkpoint.snapshot_dir);

        self.turn = checkpoint.turn;
        self.hp = checkpoint.hp;
        self.ap = checkpoint.ap;
        self.pure_cli_intact = checkpoint.pure_cli_intact;
        self.outcome = checkpoint.outcome;
        self.enemy_dialogue = checkpoint.enemy_dialogue;
        self.executed_enemy_turns = checkpoint.executed_enemy_turns;
        self.relics = checkpoint.relics;
        self.zones = checkpoint.zones;
        self.pre_commit_shield_used = checkpoint.pre_commit_shield_used;
        self.alias_discount_used_this_turn = checkpoint.alias_discount_used_this_turn;
        self.pending_free_hunk_stage = checkpoint.pending_free_hunk_stage;
        self.pending_free_interactive_rebase = checkpoint.pending_free_interactive_rebase;
        self.steps_taken = checkpoint.steps_taken;
        self.active_trap_alert = checkpoint.active_trap_alert;
        self.origin_tip_before_last_push = checkpoint.origin_tip_before_last_push;
        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();
        self.last_event_tags = vec!["step_undone".to_string()];
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        Ok((snap, self.battle_state()))
    }

    /// Reads 3-way conflict blocks for a conflicted file inside `yours`.
    pub fn request_conflict_file(&self, rel_path: &str) -> Result<ConflictFileData, BattleError> {
        Ok(parse_conflict_file(&self.yours_dir, rel_path)?)
    }

    /// Writes clean resolved content for a conflicted file, optionally stages it via real `git add`
    /// (0 AP), purges its linked Conflict Curse card, and refreshes snapshot + battle state.
    pub fn resolve_conflict_file(
        &mut self,
        rel_path: &str,
        resolved_content: &str,
        stage_with_git_add: bool,
    ) -> Result<(Option<PtyExecOutput>, RepoSnapshot, BattleStateView), BattleError> {
        self.push_undo_checkpoint()?;

        apply_conflict_resolution(&self.yours_dir, rel_path, resolved_content)?;

        let mut cmd_out = None;
        if stage_with_git_add {
            let runner = PtyRunner::new(self.sandbox_dir.clone(), self.yours_dir.clone());
            let quoted = quote_if_needed(rel_path);
            let out = runner.run_command_line(&format!("git add {quoted}"))?;
            cmd_out = Some(out);
        }

        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();

        self.last_event_tags.clear();
        self.last_event_tags.push("conflict_resolved".to_string());
        if self.has_relic("rerere") {
            self.increment_relic_trigger("rerere");
        }

        self.sync_repo_derived_cards();
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        self.update_outcome_from_assertions();

        Ok((cmd_out, snap, self.battle_state()))
    }

    /// Reads pure-Rust unified diff hunks for a file inside `yours`.
    pub fn request_file_diff(&self, rel_path: &str) -> Result<FileDiffData, BattleError> {
        Ok(compute_file_hunks(&self.yours_dir, rel_path)?)
    }

    /// Stages only the selected diff hunks of `rel_path` into Git's real Index (`git add -p`).
    /// Costs 0 AP if invoked via an upgraded `add_patch+` card token, otherwise costs 1 AP.
    pub fn stage_selected_hunks(
        &mut self,
        rel_path: &str,
        selected_hunk_indices: &[usize],
    ) -> Result<(PtyExecOutput, RepoSnapshot, BattleStateView), BattleError> {
        if self.outcome != "ongoing" {
            return Err(BattleError::BattleEnded(self.outcome.clone()));
        }
        let ap_cost = if self.unlimited_ap || self.pending_free_hunk_stage {
            0
        } else {
            1
        };
        if self.ap < ap_cost {
            return Err(BattleError::InsufficientAp {
                need: ap_cost,
                have: self.ap,
            });
        }

        self.push_undo_checkpoint()?;
        let output = stage_selected_hunks(
            &self.sandbox_manager,
            &self.sandbox_dir,
            &self.yours_dir,
            rel_path,
            selected_hunk_indices,
        )?;

        if self.pending_free_hunk_stage {
            self.pending_free_hunk_stage = false;
        } else {
            self.ap = self.ap.saturating_sub(ap_cost);
        }
        if self.is_tool_dock_mode {
            self.steps_taken += 1;
        }

        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();
        self.last_event_tags = vec!["hunks_staged".to_string()];
        self.sync_repo_derived_cards();
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        self.update_outcome_from_assertions();

        Ok((output, snap, self.battle_state()))
    }

    /// Builds the chronological `base_ref..HEAD` interactive rebase commit plan via `gix`.
    pub fn request_rebase_plan(&self, base_ref: &str) -> Result<RebasePlan, BattleError> {
        Ok(build_rebase_plan(&self.yours_dir, base_ref)?)
    }

    /// Executes a REAL `git rebase -i <base_ref>` with deterministic sequence/message editor shims.
    /// Costs 0 AP if invoked via an upgraded `rebase+` card token, otherwise costs 2 AP (1 AP with
    /// unused `alias_feather` discount).
    pub fn execute_interactive_rebase(
        &mut self,
        base_ref: &str,
        ops: &[RebaseOp],
    ) -> Result<(PtyExecOutput, RepoSnapshot, BattleStateView), BattleError> {
        if self.outcome != "ongoing" {
            return Err(BattleError::BattleEnded(self.outcome.clone()));
        }
        let (ap_cost, used_alias_discount) = if self.unlimited_ap || self.pending_free_interactive_rebase {
            (0, false)
        } else if !self.alias_discount_used_this_turn && self.has_relic("alias_feather") {
            (1, true)
        } else {
            (2, false)
        };
        if self.ap < ap_cost {
            return Err(BattleError::InsufficientAp {
                need: ap_cost,
                have: self.ap,
            });
        }

        self.push_undo_checkpoint()?;
        let output = execute_interactive_rebase(
            &self.sandbox_manager,
            &self.sandbox_dir,
            &self.yours_dir,
            base_ref,
            ops,
        )?;

        if self.pending_free_interactive_rebase {
            self.pending_free_interactive_rebase = false;
        } else {
            self.ap = self.ap.saturating_sub(ap_cost);
            if used_alias_discount {
                self.alias_discount_used_this_turn = true;
                self.increment_relic_trigger("alias_feather");
            }
        }
        if self.is_tool_dock_mode {
            self.steps_taken += 1;
        }

        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();
        self.last_event_tags = vec!["interactive_rebase_executed".to_string()];
        self.sync_repo_derived_cards();
        self.assertions = evaluate_win_conditions(
            &self.sandbox_dir,
            &self.last_snapshot,
            &self.encounter.win_conditions,
        );
        self.update_outcome_from_assertions();

        Ok((output, snap, self.battle_state()))
    }

    /// Pure `gix` zero-fork Commit -> Tree -> Blob X-Ray object graph for the active sandbox repo.
    pub fn request_xray_graph(&self, max_commits: usize) -> Result<XRayGraph, BattleError> {
        Ok(read_xray_graph(&self.yours_dir, max_commits)?)
    }

    /// Pure `gix` + filesystem zero-fork bisect state snapshot for the active sandbox repo.
    pub fn request_bisect_state(&self) -> BisectState {
        read_bisect_state(&self.yours_dir)
    }

    fn effective_card_cost(&self, card: &CardInstance) -> u32 {
        if self.unlimited_ap {
            return 0;
        }
        if card.card_id == "bisect_probe" && self.has_relic("bisect_automator") {
            return card.cost / 2;
        }
        if !self.alias_discount_used_this_turn
            && self.has_relic("alias_feather")
            && card.cost >= 2
            && matches!(card.card_id.as_str(), "rebase" | "merge" | "merge_squash" | "rebase_onto")
        {
            card.cost - 1
        } else {
            card.cost
        }
    }

    fn has_relic(&self, id: &str) -> bool {
        self.relics.iter().any(|r| r.id == id)
    }

    fn increment_relic_trigger(&mut self, id: &str) {
        if let Some(relic) = self.relics.iter_mut().find(|r| r.id == id) {
            relic.triggered_count += 1;
        }
    }

    fn compute_enemy_subtitle(&self) -> String {
        if let Some(puzzle) = &self.encounter.puzzle {
            if !puzzle.open_source_origin.is_empty() {
                return puzzle.open_source_origin.clone();
            }
            return format!("第 {} 章 · 开源实战谜题", puzzle.chapter);
        }
        if self.encounter.meta.act == 0 && self.encounter.tutorial.is_some() {
            if self.encounter.enemy_turns.is_empty() {
                return "基础教学训练场 · 零惩罚练习".to_string();
            }
            return "实战演习 · 理解 AP 与回合意图".to_string();
        }
        let has_remote = self
            .last_snapshot
            .refs
            .iter()
            .any(|r| r.kind == RefKind::RemoteBranch);
        if has_remote {
            "并发修改远端分支".to_string()
        } else if self.encounter.meta.act == 1 {
            "本地三区状态异常".to_string()
        } else {
            "仓库历史拓扑异常".to_string()
        }
    }

    fn compute_intent_target_label(&self) -> String {
        let remote_branch = self
            .last_snapshot
            .refs
            .iter()
            .find(|r| r.kind == RefKind::RemoteBranch)
            .map(|r| r.short_name.clone());
        if let Some(remote) = remote_branch {
            return remote;
        }

        let dirty_files: Vec<&str> = self
            .last_snapshot
            .files
            .iter()
            .filter(|f| {
                !matches!(
                    f.status,
                    FileStatusKind::Clean | FileStatusKind::Ignored
                )
            })
            .map(|f| f.path.as_str())
            .take(2)
            .collect();
        if !dirty_files.is_empty() {
            return dirty_files.join(", ");
        }
        "本地工作区".to_string()
    }

    fn compute_guidance(&self) -> BattleGuidance {
        if self.outcome == "victory" {
            if let Some(puzzle) = &self.encounter.puzzle {
                let stars = compute_star_rating(self.steps_taken, self.par_steps);
                let star_str = "★".repeat(stars as usize);
                let detail = if puzzle.next_case_id.is_empty() {
                    format!(
                        "全部开源实战谜题已通关！本次用时 {} 步（标准 {} 步 · {star_str}）",
                        self.steps_taken, self.par_steps
                    )
                } else {
                    format!(
                        "用时 {} 步（标准 {} 步 · {star_str}），可点击【下一关】或重刷三星",
                        self.steps_taken, self.par_steps
                    )
                };
                return BattleGuidance {
                    step_index: 0,
                    total_steps: 0,
                    headline: format!("✓ 谜题通关 · {star_str}"),
                    detail,
                    recommended_card_id: String::new(),
                    highlight_zone: String::new(),
                };
            }
            if let Some(tut) = &self.encounter.tutorial {
                let detail = if tut.next_encounter_id.is_empty() {
                    "全部 6 课基础引导已毕业！点击下方按钮开启第一幕爬塔战役".to_string()
                } else {
                    format!(
                        "第 {}/{} 课已掌握！点击下方按钮进入下一课",
                        tut.lesson_number, tut.total_lessons
                    )
                };
                return BattleGuidance {
                    step_index: 0,
                    total_steps: 0,
                    headline: format!("✓ 已掌握：{}", tut.concept_title),
                    detail,
                    recommended_card_id: String::new(),
                    highlight_zone: String::new(),
                };
            }
            return BattleGuidance {
                step_index: 0,
                total_steps: 0,
                headline: "战斗胜利！所有击破条件已通过".to_string(),
                detail: "点击【继续爬塔】领取卡牌奖励".to_string(),
                recommended_card_id: String::new(),
                highlight_zone: String::new(),
            };
        }
        if self.outcome == "defeat" {
            return BattleGuidance {
                step_index: 0,
                total_steps: 0,
                headline: "仓库稳定度归零 · 挑战失败".to_string(),
                detail: "可返回主菜单开启新一轮爬塔，复盘刚才的 Git 操作链".to_string(),
                recommended_card_id: String::new(),
                highlight_zone: String::new(),
            };
        }

        let has_conflicts = self
            .last_snapshot
            .files
            .iter()
            .any(|f| f.status == FileStatusKind::Conflicted);
        if has_conflicts {
            return BattleGuidance {
                step_index: 0,
                total_steps: 0,
                headline: "检测到合并冲突！".to_string(),
                detail: "点击左侧红色【解决冲突】按钮合并代码并净化手牌中的冲突诅咒".to_string(),
                recommended_card_id: String::new(),
                highlight_zone: "conflict".to_string(),
            };
        }

        if self.last_snapshot.repo_state == RepoState::Rebasing {
            return BattleGuidance {
                step_index: 0,
                total_steps: 0,
                headline: "冲突已解决，继续完成变基".to_string(),
                detail: "点击左侧【继续变基 git rebase --continue】(0 AP) 完成线性重放".to_string(),
                recommended_card_id: "rebase_continue".to_string(),
                highlight_zone: "wd".to_string(),
            };
        }

        let staged_count = self
            .last_snapshot
            .files
            .iter()
            .filter(|f| {
                matches!(
                    f.status,
                    FileStatusKind::Staged | FileStatusKind::StagedAndModified
                )
            })
            .count();
        let dirty_wd_count = self
            .last_snapshot
            .files
            .iter()
            .filter(|f| {
                matches!(
                    f.status,
                    FileStatusKind::Modified
                        | FileStatusKind::Untracked
                        | FileStatusKind::StagedAndModified
                        | FileStatusKind::Deleted
                )
            })
            .count();

        match self.encounter.meta.id.as_str() {
            "tut_01_git_add" => {
                return BattleGuidance {
                    step_index: 1,
                    total_steps: 1,
                    headline: "第 1 步 / 共 1 步：认识 git add .（放入暂存区）".to_string(),
                    detail: "hello.ts 在工作区(WD ?)，点击底部唯一的卡牌【暂存变更 git add .】送进暂存区(IDX +)".to_string(),
                    recommended_card_id: "add_all".to_string(),
                    highlight_zone: "wd".to_string(),
                };
            }
            "tut_02_git_commit" => {
                return BattleGuidance {
                    step_index: 1,
                    total_steps: 1,
                    headline: "第 1 步 / 共 1 步：认识 git commit（固化历史快照）".to_string(),
                    detail: "feature.ts 已在暂存区(IDX +)就绪，点击【固化快照 git commit】生成永久提交节点".to_string(),
                    recommended_card_id: "commit".to_string(),
                    highlight_zone: "idx".to_string(),
                };
            }
            "tut_03_three_zones" => {
                if self.ap == 0 {
                    return BattleGuidance {
                        step_index: if staged_count > 0 { 2 } else { 1 },
                        total_steps: 2,
                        headline: "本回合行动点(AP)已用完".to_string(),
                        detail: "点击右下角橙色【结束回合】(或按 Space) 回复 AP 并重抽手牌".to_string(),
                        recommended_card_id: String::new(),
                        highlight_zone: "end_turn".to_string(),
                    };
                }
                if staged_count == 0 && dirty_wd_count > 0 {
                    return BattleGuidance {
                        step_index: 1,
                        total_steps: 2,
                        headline: "第 1 步 / 共 2 步：先暂存工作区改动 (WD → IDX)".to_string(),
                        detail: "app.ts 与 notes.md 还在工作区(WD)，先点击【暂存变更 git add .】把它们送进暂存区(IDX)".to_string(),
                        recommended_card_id: "add_all".to_string(),
                        highlight_zone: "wd".to_string(),
                    };
                }
                if staged_count > 0 {
                    return BattleGuidance {
                        step_index: 2,
                        total_steps: 2,
                        headline: "第 2 步 / 共 2 步：把暂存区固化进提交历史 (IDX → HD)".to_string(),
                        detail: "改动已进入暂存区(IDX +)！现在点击【固化快照 git commit】完成完整提交流程".to_string(),
                        recommended_card_id: "commit".to_string(),
                        highlight_zone: "idx".to_string(),
                    };
                }
            }
            "tut_04_git_restore" => {
                return BattleGuidance {
                    step_index: 1,
                    total_steps: 1,
                    headline: "第 1 步 / 共 1 步：用 git restore 撤销改坏的文件".to_string(),
                    detail: "config.ts 被改坏了！点击【回滚工作区 git restore】，再点击左侧高亮的 config.ts 恢复干净版本".to_string(),
                    recommended_card_id: "restore_wd".to_string(),
                    highlight_zone: "wd".to_string(),
                };
            }
            "tut_05_git_branch" => {
                if self.ap == 0 {
                    let step = if self.last_snapshot.head.target != "refs/heads/feat/patch" {
                        1
                    } else if staged_count > 0 {
                        3
                    } else {
                        2
                    };
                    return BattleGuidance {
                        step_index: step,
                        total_steps: 3,
                        headline: "本回合行动点(AP)已用完".to_string(),
                        detail: "点击右下角橙色【结束回合】(或按 Space) 回复 AP 并继续".to_string(),
                        recommended_card_id: String::new(),
                        highlight_zone: "end_turn".to_string(),
                    };
                }
                if self.last_snapshot.head.target != "refs/heads/feat/patch" {
                    return BattleGuidance {
                        step_index: 1,
                        total_steps: 3,
                        headline: "第 1 步 / 共 3 步：先开辟平行分支 feat/patch".to_string(),
                        detail: "先点击【开辟支线 git switch -c】建一条新分支 feat/patch，别直接污染 main 主干".to_string(),
                        recommended_card_id: "switch_create".to_string(),
                        highlight_zone: "dag".to_string(),
                    };
                }
                if staged_count == 0 && dirty_wd_count > 0 {
                    return BattleGuidance {
                        step_index: 2,
                        total_steps: 3,
                        headline: "第 2 步 / 共 3 步：把 patch.ts 放入暂存区".to_string(),
                        detail: "你已在 feat/patch 分支！点击【暂存变更 git add .】把 patch.ts 送入暂存区(IDX +)".to_string(),
                        recommended_card_id: "add_all".to_string(),
                        highlight_zone: "wd".to_string(),
                    };
                }
                if staged_count > 0 {
                    return BattleGuidance {
                        step_index: 3,
                        total_steps: 3,
                        headline: "第 3 步 / 共 3 步：在 feat/patch 分支提交快照".to_string(),
                        detail: "点击【固化快照 git commit】，观察中央 DAG 从 main 分叉出第二条分支轨道！".to_string(),
                        recommended_card_id: "commit".to_string(),
                        highlight_zone: "idx".to_string(),
                    };
                }
            }
            "tut_06_first_combat" => {
                let broken_still_bad = self.last_snapshot.files.iter().any(|f| {
                    f.path == "broken.ts"
                        && matches!(
                            f.status,
                            FileStatusKind::Modified | FileStatusKind::StagedAndModified
                        )
                }) || std::fs::read_to_string(self.yours_dir.join("broken.ts"))
                    .map(|c| c.contains("BROKEN"))
                    .unwrap_or(false);
                let feature_dirty = self.last_snapshot.files.iter().any(|f| {
                    f.path == "feature.ts"
                        && matches!(
                            f.status,
                            FileStatusKind::Untracked
                                | FileStatusKind::Modified
                                | FileStatusKind::StagedAndModified
                        )
                });
                if self.ap == 0 {
                    let step = if broken_still_bad {
                        1
                    } else if feature_dirty {
                        2
                    } else {
                        3
                    };
                    return BattleGuidance {
                        step_index: step,
                        total_steps: 3,
                        headline: "本回合行动点(AP)已用完".to_string(),
                        detail: "点击右下角橙色【结束回合】(或按 Space) 回满 AP 并重抽手牌（本关仅扣 6 点稳定度）".to_string(),
                        recommended_card_id: String::new(),
                        highlight_zone: "end_turn".to_string(),
                    };
                }
                if broken_still_bad {
                    let broken_staged = self.last_snapshot.files.iter().any(|f| {
                        f.path == "broken.ts" && f.status == FileStatusKind::Staged
                    });
                    if broken_staged {
                        return BattleGuidance {
                            step_index: 1,
                            total_steps: 3,
                            headline: "第 1 步 / 共 3 步：broken.ts 的坏代码被误暂存了".to_string(),
                            detail: "点击顶部【↺ 撤销】回到上一步，先用【回滚工作区】点选 broken.ts 丢弃坏代码".to_string(),
                            recommended_card_id: String::new(),
                            highlight_zone: "wd".to_string(),
                        };
                    }
                    return BattleGuidance {
                        step_index: 1,
                        total_steps: 3,
                        headline: "第 1 步 / 共 3 步：先丢弃 broken.ts 的坏代码".to_string(),
                        detail: "先点【回滚工作区】再点左侧 broken.ts 丢弃坏代码（消耗 1 AP）".to_string(),
                        recommended_card_id: "restore_wd".to_string(),
                        highlight_zone: "wd".to_string(),
                    };
                }
                if feature_dirty {
                    return BattleGuidance {
                        step_index: 2,
                        total_steps: 3,
                        headline: "第 2 步 / 共 3 步：暂存干净的新功能 feature.ts".to_string(),
                        detail: "broken.ts 已复原！现在点击【暂存变更 git add .】把 feature.ts 放进暂存区(IDX +)".to_string(),
                        recommended_card_id: "add_all".to_string(),
                        highlight_zone: "wd".to_string(),
                    };
                }
                if staged_count > 0 {
                    return BattleGuidance {
                        step_index: 3,
                        total_steps: 3,
                        headline: "第 3 步 / 共 3 步：提交快照拿下首胜".to_string(),
                        detail: "最后点【固化快照】在本回合直接赢下战斗，躲过敌方 -6 伤害！".to_string(),
                        recommended_card_id: "commit".to_string(),
                        highlight_zone: "idx".to_string(),
                    };
                }
            }
            "act1_01_first_snapshot" => {
                if self.last_snapshot.head.target != "refs/heads/main" {
                    return BattleGuidance {
                        step_index: 1,
                        total_steps: 2,
                        headline: "当前偏离了 main 分支".to_string(),
                        detail: "点击顶部【↺ 撤销】回到 main 分支，或切回 main".to_string(),
                        recommended_card_id: "switch_branch".to_string(),
                        highlight_zone: "dag".to_string(),
                    };
                }
                if self.ap == 0 {
                    return BattleGuidance {
                        step_index: if staged_count > 0 { 2 } else { 1 },
                        total_steps: 2,
                        headline: "本回合行动点(AP)已用完".to_string(),
                        detail: "点击右下角橙色【结束回合】(或按 Space) 补充 AP 并重抽 5 张手牌"
                            .to_string(),
                        recommended_card_id: String::new(),
                        highlight_zone: "end_turn".to_string(),
                    };
                }
                if staged_count == 0 && dirty_wd_count > 0 {
                    return BattleGuidance {
                        step_index: 1,
                        total_steps: 2,
                        headline: "第 1 步 / 共 2 步：把工作区(WD)文件送入暂存区(IDX)".to_string(),
                        detail: "左侧 app.ts、config.ts 处于未暂存状态 → 直接【点击】或【向上拖出】手牌【暂存变更 git add .】".to_string(),
                        recommended_card_id: "add_all".to_string(),
                        highlight_zone: "wd".to_string(),
                    };
                }
                if staged_count > 0 {
                    return BattleGuidance {
                        step_index: 2,
                        total_steps: 2,
                        headline: "第 2 步 / 共 2 步：把暂存区(IDX)固化成新提交(HD)".to_string(),
                        detail: "文件已进入暂存区(IDX +)！→ 【点击】或【向上拖出】手牌【固化快照 git commit】即可直接通关！".to_string(),
                        recommended_card_id: "commit".to_string(),
                        highlight_zone: "idx".to_string(),
                    };
                }
            }
            "act1_02_selective_hunk" => {
                let service_modified = self.last_snapshot.files.iter().any(|f| {
                    f.path == "service.ts"
                        && matches!(
                            f.status,
                            FileStatusKind::Modified | FileStatusKind::StagedAndModified
                        )
                });
                if self.ap == 0 {
                    return BattleGuidance {
                        step_index: if staged_count > 0 {
                            2
                        } else if service_modified {
                            1
                        } else {
                            3
                        },
                        total_steps: 3,
                        headline: "本回合行动点(AP)已用完".to_string(),
                        detail: "点击右下角橙色【结束回合】(或按 Space) 补充 AP 并重抽 5 张手牌"
                            .to_string(),
                        recommended_card_id: String::new(),
                        highlight_zone: "end_turn".to_string(),
                    };
                }
                if staged_count == 0 && service_modified {
                    let commit_count_ok = self
                        .assertions
                        .first()
                        .is_some_and(|a| a.passed);
                    if commit_count_ok {
                        return BattleGuidance {
                            step_index: 3,
                            total_steps: 3,
                            headline: "第 3 步 / 共 3 步：丢弃残留的调试日志改动".to_string(),
                            detail: "点击【回滚工作区 git restore】再点击左侧 service.ts 清空脏改动即可胜利！".to_string(),
                            recommended_card_id: "restore_wd".to_string(),
                            highlight_zone: "wd".to_string(),
                        };
                    }
                    return BattleGuidance {
                        step_index: 1,
                        total_steps: 3,
                        headline: "第 1 步 / 共 3 步：只暂存干净修复块，跳过调试日志".to_string(),
                        detail: "点击【精准手术刀 git add -p】再点击左侧 service.ts（或直接点左侧 service.ts 打开拆块弹窗）".to_string(),
                        recommended_card_id: "add_patch".to_string(),
                        highlight_zone: "wd".to_string(),
                    };
                }
                if staged_count > 0 {
                    return BattleGuidance {
                        step_index: 2,
                        total_steps: 3,
                        headline: "第 2 步 / 共 3 步：提交干净的代码块".to_string(),
                        detail: "点击【固化快照 git commit】把暂存区里的干净修复提交到历史"
                            .to_string(),
                        recommended_card_id: "commit".to_string(),
                        highlight_zone: "idx".to_string(),
                    };
                }
            }
            "act1_03_unstage_mistake" => {
                let env_staged = self.last_snapshot.files.iter().any(|f| {
                    f.path == ".env"
                        && matches!(
                            f.status,
                            FileStatusKind::Staged | FileStatusKind::StagedAndModified
                        )
                });
                let auth_staged = self.last_snapshot.files.iter().any(|f| {
                    f.path == "auth.ts"
                        && matches!(
                            f.status,
                            FileStatusKind::Staged | FileStatusKind::StagedAndModified
                        )
                });
                if env_staged {
                    return BattleGuidance {
                        step_index: 1,
                        total_steps: 2,
                        headline: "第 1 步 / 共 2 步：把误暂存的 .env 密钥撤出暂存区".to_string(),
                        detail: "点击【撤出暂存 git restore --staged】再点击左侧 .env（仅撤出暂存区，保留文件）".to_string(),
                        recommended_card_id: "restore_staged".to_string(),
                        highlight_zone: "idx".to_string(),
                    };
                }
                if auth_staged {
                    if self.ap == 0 {
                        return BattleGuidance {
                            step_index: 2,
                            total_steps: 2,
                            headline: "本回合行动点(AP)已用完".to_string(),
                            detail: "点击右下角橙色【结束回合】(或按 Space) 补充 AP 后提交 auth.ts"
                                .to_string(),
                            recommended_card_id: String::new(),
                            highlight_zone: "end_turn".to_string(),
                        };
                    }
                    return BattleGuidance {
                        step_index: 2,
                        total_steps: 2,
                        headline: "第 2 步 / 共 2 步：提交干净的 auth.ts".to_string(),
                        detail: "点击【固化快照 git commit】生成不含密钥的安全提交即可通关！"
                            .to_string(),
                        recommended_card_id: "commit".to_string(),
                        highlight_zone: "idx".to_string(),
                    };
                }
            }
            _ => {}
        }

        if self.ap == 0 {
            return BattleGuidance {
                step_index: 0,
                total_steps: 0,
                headline: "行动点耗尽 · 准备结束回合".to_string(),
                detail: "点击右下角【结束回合】回复 AP 并重抽手牌（未达成全部右侧条件时敌方意图会扣减稳定度）".to_string(),
                recommended_card_id: String::new(),
                highlight_zone: "end_turn".to_string(),
            };
        }

        if let Some(trap) = &self.active_trap_alert {
            return BattleGuidance {
                step_index: 0,
                total_steps: 0,
                headline: trap.title.clone(),
                detail: trap.explanation.clone(),
                recommended_card_id: String::new(),
                highlight_zone: "trap".to_string(),
            };
        }

        let first_failed = self.assertions.iter().find(|a| !a.passed);
        let headline = match first_failed {
            Some(a) => format!("当前目标：{}", a.label),
            None => "检查右侧击破条件以完成战斗".to_string(),
        };
        let detail = if self.is_tool_dock_mode {
            "下方为常驻章节工具栏（无限使用、免费撤销与重置）；也可直接在底部终端输入真实 Git 命令".to_string()
        } else {
            "点击卡牌即可打出（需目标的牌点击后再点左侧文件或中央提交节点）；达成右侧全部条件立即胜利".to_string()
        };
        BattleGuidance {
            step_index: 0,
            total_steps: 0,
            headline,
            detail,
            recommended_card_id: String::new(),
            highlight_zone: String::new(),
        }
    }

    fn current_next_intent(&self) -> Option<EnemyIntentView> {
        if (self.encounter.meta.act == 0 || self.is_tool_dock_mode)
            && self.encounter.enemy_turns.is_empty()
        {
            return None;
        }
        let target_label = self.compute_intent_target_label();
        // Show the current turn's intent if not yet executed, else the next upcoming turn's intent.
        if let Some(cur) = self.encounter.enemy_turns.iter().find(|t| t.turn == self.turn) {
            return Some(EnemyIntentView {
                turn: cur.turn,
                title: cur.intent_title.clone(),
                desc: cur.intent_desc.clone(),
                damage: cur.damage_if_unhandled,
                resolved: self.executed_enemy_turns.contains(&cur.turn),
                target_label,
            });
        }
        self.encounter
            .enemy_turns
            .iter()
            .find(|t| !self.executed_enemy_turns.contains(&t.turn))
            .map(|t| EnemyIntentView {
                turn: t.turn,
                title: t.intent_title.clone(),
                desc: t.intent_desc.clone(),
                damage: t.damage_if_unhandled,
                resolved: false,
                target_label,
            })
    }

    /// Synchronizes hand curses with live conflicted files in `.git/index` and inserts/removes
    /// the 0-AP `rebase_continue` card while a rebase is in progress with 0 remaining conflicts.
    fn sync_repo_derived_cards(&mut self) {
        let conflicted_files: Vec<String> = self
            .last_snapshot
            .files
            .iter()
            .filter(|f| f.status == FileStatusKind::Conflicted)
            .map(|f| f.path.clone())
            .collect();
        let conflicted_set: HashSet<&str> = conflicted_files.iter().map(String::as_str).collect();

        // 1. Purge Conflict Curses whose linked file is no longer conflicted.
        let mut purged_any = false;
        self.zones.hand.retain(|c| {
            if c.card_id == "conflict_curse" && c.is_ephemeral {
                let keep = conflicted_set.contains(c.linked_file.as_str());
                if !keep {
                    purged_any = true;
                }
                keep
            } else {
                true
            }
        });
        if purged_any {
            self.last_event_tags.push("curse_purged".to_string());
        }

        // 2. Inject Conflict Curse for every newly conflicted file not yet represented in hand.
        let mut injected_any = false;
        for file in &conflicted_files {
            let already_present = self
                .zones
                .hand
                .iter()
                .any(|c| c.card_id == "conflict_curse" && c.linked_file == *file);
            if !already_present {
                let curse_id = self.zones.alloc_id();
                let mut curse = if let Ok(def) = self.catalog.card("conflict_curse") {
                    CardInstance::from_def(curse_id, def, false)
                } else {
                    CardInstance {
                        instance_id: curse_id,
                        card_id: "conflict_curse".to_string(),
                        name: "冲突诅咒".to_string(),
                        kind: "curse".to_string(),
                        cost: 0,
                        command_template: "<<<<<< HEAD".to_string(),
                        target_types: vec!["none".to_string()],
                        preview_mode: "none".to_string(),
                        description: "解决冲突并 git add 后立即碎裂净化。".to_string(),
                        upgraded: false,
                        retain: true,
                        exhaust: false,
                        unplayable: true,
                        ui_interceptor: String::new(),
                        linked_file: String::new(),
                        is_ephemeral: true,
                    }
                };
                curse.linked_file = file.clone();
                curse.name = format!("冲突诅咒 · {file}");
                curse.is_ephemeral = true;
                self.zones.hand.push(curse);
                injected_any = true;
            }
        }
        if injected_any {
            self.last_event_tags.push("conflict_injected".to_string());
        }

        // 3. Manage temporary 0-AP `rebase_continue` card while Rebasing with 0 conflicts left.
        let should_have_continue =
            self.last_snapshot.repo_state == RepoState::Rebasing && conflicted_files.is_empty();
        let has_continue = self
            .zones
            .hand
            .iter()
            .any(|c| c.card_id == "rebase_continue" && c.is_ephemeral);

        if should_have_continue && !has_continue {
            let id = self.zones.alloc_id();
            let mut card = if let Ok(def) = self.catalog.card("rebase_continue") {
                CardInstance::from_def(id, def, false)
            } else {
                CardInstance {
                    instance_id: id,
                    card_id: "rebase_continue".to_string(),
                    name: "继续变基".to_string(),
                    kind: "skill".to_string(),
                    cost: 0,
                    command_template: "git rebase --continue".to_string(),
                    target_types: vec!["none".to_string()],
                    preview_mode: "none".to_string(),
                    description: "冲突已全部解决并暂存后，0 AP 继续执行剩余变基重放。".to_string(),
                    upgraded: false,
                    retain: true,
                    exhaust: false,
                    unplayable: false,
                    ui_interceptor: String::new(),
                    linked_file: String::new(),
                    is_ephemeral: true,
                }
            };
            card.is_ephemeral = true;
            self.zones.hand.push(card);
            self.last_event_tags.push("rebase_ready_continue".to_string());
        } else if !should_have_continue && has_continue {
            self.zones
                .hand
                .retain(|c| !(c.card_id == "rebase_continue" && c.is_ephemeral));
        }

        // Track `.gitignore` relic trigger if ignored files exist in snapshot.
        if self.has_relic(".gitignore")
            && self
                .last_snapshot
                .files
                .iter()
                .any(|f| f.status == FileStatusKind::Ignored)
            && self
                .relics
                .iter()
                .find(|r| r.id == ".gitignore")
                .is_some_and(|r| r.triggered_count == 0)
        {
            self.increment_relic_trigger(".gitignore");
        }
    }

    fn update_outcome_from_assertions(&mut self) {
        if self.outcome != "ongoing" {
            return;
        }
        if !self.assertions.is_empty() && self.assertions.iter().all(|a| a.passed) {
            self.outcome = "victory".to_string();
            self.last_event_tags.push("victory".to_string());
            if self.pure_cli_intact {
                self.last_event_tags.push("pure_cli_master".to_string());
            }
        } else if self.hp <= 0 {
            self.outcome = "defeat".to_string();
            self.last_event_tags.push("defeat".to_string());
        }
    }

    fn validate_and_resolve_target(
        &self,
        card: &CardInstance,
        raw_target: &str,
    ) -> (String, Option<String>, bool, String) {
        // Special handling for `.gitignore` rule editor card: accepts either empty target
        // (opens UI editor) or a direct pattern string (appends it immediately).
        if card.card_id == "gitignore_add"
            || matches!(
                card.ui_interceptor.as_str(),
                "gitignore_editor" | "gitignore_modal"
            )
        {
            return (raw_target.trim().to_string(), None, true, String::new());
        }

        // Special handling for Linux Kernel Octopus Merge card:
        // - Accepts space/comma-separated branch names (`"topic-a topic-b topic-c"`).
        // - If target is empty, auto-expands all unmerged non-HEAD local branches in deterministic order.
        if card.card_id == "merge_octopus" {
            if self
                .last_snapshot
                .files
                .iter()
                .any(|f| f.status == FileStatusKind::Conflicted)
            {
                return (
                    raw_target.trim().to_string(),
                    None,
                    false,
                    "存在未解决的冲突文件，请先解决冲突并 git add".to_string(),
                );
            }
            let target = raw_target.trim();
            if target.is_empty() {
                let head_short = self
                    .last_snapshot
                    .head
                    .target
                    .strip_prefix("refs/heads/")
                    .unwrap_or("");
                let gix_repo = gix::open(&self.yours_dir).ok();
                let head_oid = resolve_ref_oid(&self.yours_dir, "HEAD");
                let mut unmerged: Vec<String> = self
                    .last_snapshot
                    .refs
                    .iter()
                    .filter(|r| r.kind == RefKind::LocalBranch && r.short_name != head_short)
                    .filter(|r| {
                        // Only include branches not already merged into HEAD.
                        match (&gix_repo, head_oid, gix::ObjectId::from_hex(r.target_oid.as_bytes())) {
                            (Some(repo), Some(h_oid), Ok(b_oid)) => !is_ancestor(repo, b_oid, h_oid),
                            _ => true,
                        }
                    })
                    .map(|r| r.short_name.clone())
                    .collect();
                unmerged.sort();
                if unmerged.is_empty() {
                    return (
                        String::new(),
                        None,
                        false,
                        "当前没有待章鱼合并的未合并分支。".to_string(),
                    );
                }
                // Auto-select all conflict-free unmerged branches so clicking the Octopus tool card
                // merges clean subsystem branches into one N-parent commit (while passing explicit
                // branch lists including a conflicting branch triggers real Git Octopus abort + trap).
                let clean_branches: Vec<String> = unmerged
                    .iter()
                    .filter(|br| self.branch_merges_cleanly_into_head(br))
                    .cloned()
                    .collect();
                let chosen = if clean_branches.len() >= 2 {
                    clean_branches
                } else {
                    unmerged
                };
                let joined = chosen.join(" ");
                return (joined, None, true, String::new());
            }

            let tokens: Vec<String> = target
                .split(|c: char| c.is_whitespace() || c == ',')
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned)
                .collect();
            if tokens.is_empty() {
                return (
                    String::new(),
                    None,
                    false,
                    "请指定要章鱼合并的多条分支（以空格分隔，例如 topic-a topic-b topic-c）".to_string(),
                );
            }
            let mut resolved_names = Vec::with_capacity(tokens.len());
            for tok in tokens {
                if let Some(r) = self
                    .last_snapshot
                    .refs
                    .iter()
                    .find(|r| r.short_name == tok || r.full_name == tok)
                {
                    resolved_names.push(r.short_name.clone());
                } else if let Some(c) = self
                    .last_snapshot
                    .commits
                    .iter()
                    .find(|c| c.oid == tok || c.short_oid == tok || c.oid.starts_with(&tok))
                {
                    if let Some(r) = self
                        .last_snapshot
                        .refs
                        .iter()
                        .find(|r| r.target_oid == c.oid && r.kind == RefKind::LocalBranch)
                    {
                        resolved_names.push(r.short_name.clone());
                    } else {
                        resolved_names.push(c.short_oid.clone());
                    }
                } else {
                    return (
                        target.to_string(),
                        None,
                        false,
                        format!("未找到章鱼合并目标分支 '{tok}'"),
                    );
                }
            }
            return (resolved_names.join(" "), None, true, String::new());
        }

        let needs_target = card.command_template.contains("{target}");
        if !needs_target {
            if card.card_id == "commit" && !card.command_template.contains("--amend") {
                let has_staged = self.last_snapshot.files.iter().any(|f| {
                    matches!(
                        f.status,
                        FileStatusKind::Staged | FileStatusKind::StagedAndModified
                    ) || (f.in_head && !f.in_index)
                });
                let in_merge_or_cherry_resolution = matches!(
                    self.last_snapshot.repo_state,
                    RepoState::Merging | RepoState::CherryPicking | RepoState::Reverting
                ) && !self
                    .last_snapshot
                    .files
                    .iter()
                    .any(|f| f.status == FileStatusKind::Conflicted);
                if !has_staged && !in_merge_or_cherry_resolution {
                    return (
                        String::new(),
                        None,
                        false,
                        "暂存区(IDX)为空！请先打出【暂存变更 git add .】把改动送入暂存区，再提交快照。".to_string(),
                    );
                }
            } else if card.card_id == "add_all" {
                let has_worktree_changes = self.last_snapshot.files.iter().any(|f| {
                    matches!(
                        f.status,
                        FileStatusKind::Modified
                            | FileStatusKind::Untracked
                            | FileStatusKind::StagedAndModified
                            | FileStatusKind::Conflicted
                            | FileStatusKind::Deleted
                    )
                });
                if !has_worktree_changes {
                    return (
                        String::new(),
                        None,
                        false,
                        "工作区没有待暂存的改动，无需重复 git add .".to_string(),
                    );
                }
            } else if card.card_id == "restore_staged" {
                let has_staged = self.last_snapshot.files.iter().any(|f| {
                    matches!(
                        f.status,
                        FileStatusKind::Staged | FileStatusKind::StagedAndModified
                    ) || (f.in_head && !f.in_index)
                });
                if !has_staged {
                    return (
                        String::new(),
                        None,
                        false,
                        "暂存区(IDX)目前没有已暂存的改动可撤出。".to_string(),
                    );
                }
            }
            return (String::new(), None, true, String::new());
        }

        let target = raw_target.trim();
        if target.is_empty() {
            return (
                String::new(),
                None,
                false,
                "请点击或拖放至合法目标节点或文件".to_string(),
            );
        }

        // Block rebase/merge/switch if there are unresolved conflicts.
        if matches!(
            card.card_id.as_str(),
            "rebase"
                | "rebase_update_refs"
                | "rebase_onto"
                | "rebase_onto_stacked"
                | "merge"
                | "merge_ff"
                | "merge_no_ff"
                | "merge_squash"
                | "merge_s_ours"
                | "merge_x_ours"
                | "merge_octopus"
                | "switch_branch"
        ) && self
            .last_snapshot
            .files
            .iter()
            .any(|f| f.status == FileStatusKind::Conflicted)
        {
            return (
                target.to_string(),
                None,
                false,
                "存在未解决的冲突文件，请先解决冲突并 git add".to_string(),
            );
        }
        // File targeting (`add_patch`, `restore_wd`, `restore_staged`, `rm_cached`, `blame_lens`).
        if card.target_types.iter().any(|t| t == "file") {
            if let Some(file) = self.last_snapshot.files.iter().find(|f| f.path == target) {
                match card.card_id.as_str() {
                    "restore_staged" => {
                        let is_staged = matches!(
                            file.status,
                            FileStatusKind::Staged | FileStatusKind::StagedAndModified
                        ) || (file.in_head && !file.in_index);
                        if !is_staged {
                            return (
                                target.to_string(),
                                None,
                                false,
                                format!("文件 '{target}' 未进入暂存区(IDX)，无需撤出暂存。"),
                            );
                        }
                    }
                    "rm_cached" => {
                        if !file.in_index {
                            return (
                                target.to_string(),
                                None,
                                false,
                                format!("文件 '{target}' 不在暂存区/追踪索引中，无法剥离追踪。"),
                            );
                        }
                    }
                    "restore_wd" => {
                        let can_restore_wd = matches!(
                            file.status,
                            FileStatusKind::Modified
                                | FileStatusKind::StagedAndModified
                                | FileStatusKind::Deleted
                        ) || (card.upgraded && file.in_head && file.status != FileStatusKind::Clean);
                        if !can_restore_wd {
                            return (
                                target.to_string(),
                                None,
                                false,
                                format!("文件 '{target}' 在工作区没有可回滚的已追踪改动。"),
                            );
                        }
                    }
                    _ => {}
                }
                return (target.to_string(), None, true, String::new());
            }
            return (
                target.to_string(),
                None,
                false,
                format!("工作区未找到文件 '{target}'"),
            );
        }
        let allow_local = card.target_types.iter().any(|t| t == "branch");
        let allow_remote = card.target_types.iter().any(|t| t == "remote_branch");
        let allow_commit = card.target_types.iter().any(|t| t == "commit");

        // 1. Direct match against known refs (short_name or full_name).
        for r in &self.last_snapshot.refs {
            if r.short_name == target || r.full_name == target {
                let kind_ok = match r.kind {
                    RefKind::LocalBranch => allow_local || allow_commit,
                    RefKind::RemoteBranch => allow_remote || allow_commit,
                    RefKind::Tag => allow_commit,
                    RefKind::Stash => false,
                };
                if kind_ok {
                    return (
                        r.short_name.clone(),
                        Some(r.target_oid.clone()),
                        true,
                        String::new(),
                    );
                }
            }
        }

        // 2. Match against a commit OID (or short OID) in snapshot.
        // If a remote/local branch points to this OID and the card accepts branches, prefer the
        // readable branch name (`origin/main`) in the generated command so CLI echo is idiomatic!
        if let Some(commit) = self
            .last_snapshot
            .commits
            .iter()
            .find(|c| c.oid == target || c.short_oid == target || c.oid.starts_with(target))
        {
            // Prefer remote branch label if present & allowed, then local branch label.
            let mut preferred_ref: Option<String> = None;
            let mut ref_by_kind: HashMap<u8, String> = HashMap::new();
            for r in &self.last_snapshot.refs {
                if r.target_oid == commit.oid {
                    match r.kind {
                        RefKind::RemoteBranch if allow_remote => {
                            ref_by_kind.entry(0).or_insert_with(|| r.short_name.clone());
                        }
                        RefKind::LocalBranch if allow_local => {
                            ref_by_kind.entry(1).or_insert_with(|| r.short_name.clone());
                        }
                        _ => {}
                    }
                }
            }
            if let Some(name) = ref_by_kind.remove(&0).or_else(|| ref_by_kind.remove(&1)) {
                preferred_ref = Some(name);
            }

            if let Some(ref_name) = preferred_ref {
                return (ref_name, Some(commit.oid.clone()), true, String::new());
            }
            if allow_commit {
                return (
                    commit.short_oid.clone(),
                    Some(commit.oid.clone()),
                    true,
                    String::new(),
                );
            }
            return (
                target.to_string(),
                Some(commit.oid.clone()),
                false,
                format!("该卡牌需要分支目标，节点 {} 上无匹配分支", commit.short_oid),
            );
        }

        (
            target.to_string(),
            None,
            false,
            format!("未找到合法目标 '{target}'"),
        )
    }

    /// Checks via pure `gix` tree blob comparison against HEAD's merge-base whether merging
    /// `branch` into `HEAD` modifies any file path that `HEAD` also modified since their common
    /// ancestor. Used by `merge_octopus` auto-expansion to pick all conflict-free subsystem branches.
    fn branch_merges_cleanly_into_head(&self, branch: &str) -> bool {
        let Ok(repo) = gix::open(&self.yours_dir) else {
            return true;
        };
        let Some(head_oid) = resolve_ref_oid(&self.yours_dir, "HEAD") else {
            return true;
        };
        let Some(br_oid) = resolve_ref_oid(&self.yours_dir, branch) else {
            return true;
        };
        let Ok(head_commit) = repo.find_commit(head_oid) else {
            return true;
        };
        let Ok(br_commit) = repo.find_commit(br_oid) else {
            return true;
        };
        let Some(base_oid) = find_common_ancestor(&repo, head_oid, br_oid) else {
            return true;
        };
        let Ok(base_commit) = repo.find_commit(base_oid) else {
            return true;
        };
        let (Ok(base_tree), Ok(head_tree), Ok(br_tree)) =
            (base_commit.tree(), head_commit.tree(), br_commit.tree())
        else {
            return true;
        };
        let mut base_blobs = HashMap::new();
        let mut head_blobs = HashMap::new();
        let mut br_blobs = HashMap::new();
        collect_commit_tree_blobs(&repo, &base_tree, "", &mut base_blobs);
        collect_commit_tree_blobs(&repo, &head_tree, "", &mut head_blobs);
        collect_commit_tree_blobs(&repo, &br_tree, "", &mut br_blobs);

        for (path, br_blob) in &br_blobs {
            let base_blob = base_blobs.get(path);
            if base_blob != Some(br_blob) {
                let head_blob = head_blobs.get(path);
                if head_blob != base_blob && head_blob != Some(br_blob) {
                    return false;
                }
            }
        }
        true
    }

    fn push_undo_checkpoint(&mut self) -> Result<(), BattleError> {
        if self.pure_cli_mode && !self.is_tool_dock_mode {
            return Ok(());
        }
        self.undo_seq += 1;
        let undo_root = self.sandbox_dir.join(".undo_stack");
        let snap_dir = undo_root.join(format!("step_{}", self.undo_seq));
        for repo_name in self.encounter.repos.keys() {
            let src_repo = self.sandbox_dir.join(repo_name);
            if src_repo.exists() {
                self.sandbox_manager
                    .copy_dir_within_sandbox(&src_repo, &snap_dir.join(repo_name))?;
            }
        }
        self.undo_stack.push(EngineCheckpoint {
            snapshot_dir: snap_dir,
            turn: self.turn,
            hp: self.hp,
            ap: self.ap,
            pure_cli_intact: self.pure_cli_intact,
            outcome: self.outcome.clone(),
            enemy_dialogue: self.enemy_dialogue.clone(),
            executed_enemy_turns: self.executed_enemy_turns.clone(),
            relics: self.relics.clone(),
            zones: self.zones.clone(),
            pre_commit_shield_used: self.pre_commit_shield_used,
            alias_discount_used_this_turn: self.alias_discount_used_this_turn,
            pending_free_hunk_stage: self.pending_free_hunk_stage,
            pending_free_interactive_rebase: self.pending_free_interactive_rebase,
            steps_taken: self.steps_taken,
            active_trap_alert: self.active_trap_alert.clone(),
            origin_tip_before_last_push: self.origin_tip_before_last_push.clone(),
        });
        while self.undo_stack.len() > MAX_UNDO_DEPTH {
            let oldest = self.undo_stack.remove(0);
            let _ = self.sandbox_manager.safe_remove(&oldest.snapshot_dir);
        }
        Ok(())
    }

    /// Records `origin`'s current tip OID for the branch being pushed BEFORE running a push command,
    /// enabling precise detection of whether `--force` overwrote a teammate's commit on `origin`.
    fn capture_origin_branch_tip_for_push(&self, command_line: &str) -> Option<String> {
        let parts: Vec<&str> = command_line.split_whitespace().collect();
        if parts.len() < 2 || parts[0] != "git" || parts[1] != "push" {
            return None;
        }
        let origin_dir = self.sandbox_dir.join("origin");
        if !origin_dir.exists() {
            return None;
        }
        let head_branch = self
            .last_snapshot
            .head
            .target
            .strip_prefix("refs/heads/")
            .unwrap_or("main");
        // Check explicit non-flag refspec after `origin` if present, else fall back to current HEAD branch.
        let non_flags: Vec<&str> = parts[2..]
            .iter()
            .copied()
            .filter(|a| !a.starts_with('-'))
            .collect();
        let branch = match non_flags.get(1).copied() {
            Some("HEAD") | None => head_branch,
            Some(spec) => spec.split(':').next_back().unwrap_or(head_branch),
        };
        resolve_ref_oid(&origin_dir, branch).map(|oid| oid.to_hex().to_string())
    }

    /// Evaluates real-time **Classic Git & GitHub Trap Diagnostics** right after a command,
    /// card play, or `.gitignore` rule addition so players learn from stepping into famous pitfalls.
    fn detect_trap_alert(
        &self,
        command_line: &str,
        exit_code: i32,
        screen_text: &str,
        wrote_gitignore: bool,
    ) -> Option<TrapAlert> {
        let trap_rules: &[String] = self
            .encounter
            .puzzle
            .as_ref()
            .map(|p| p.trap_rules.as_slice())
            .unwrap_or(&[]);
        let has_rule = |id: &str| trap_rules.iter().any(|r| r == id);
        let cmd_lower = command_line.to_lowercase();
        let parts: Vec<&str> = command_line.split_whitespace().collect();

        // 1. `gitignore_tracked_trap`: `.gitignore` matches a file STILL tracked in Index/HEAD.
        // Always triggers when `wrote_gitignore == true` OR when `trap_rules` enables it.
        if wrote_gitignore || has_rule("gitignore_tracked_trap") {
            let tracked_matching: Vec<(String, String)> = self
                .last_snapshot
                .files
                .iter()
                .filter(|f| f.in_index && f.in_workdir)
                .filter_map(|f| {
                    match_gitignore_rule_in_repo(&self.yours_dir, &f.path)
                        .map(|rule| (f.path.clone(), rule))
                })
                .collect();
            if !tracked_matching.is_empty() {
                let names: Vec<String> = tracked_matching
                    .iter()
                    .map(|(p, r)| format!("{p}（匹配 {r}）"))
                    .collect();
                let first_file = &tracked_matching[0].0;
                return Some(TrapAlert {
                    id: "gitignore_tracked_trap".to_string(),
                    title: "经典陷阱：.gitignore 对已追踪文件无效！".to_string(),
                    explanation: format!(
                        ".gitignore 只拦截未追踪文件，已经进过仓库的文件必须用 `git rm --cached <文件>` 解除追踪！当前仍被追踪：{}",
                        names.join("、")
                    ),
                    suggested_fix: format!("git rm --cached {first_file}"),
                });
            }
        }

        // 2. `force_push_overwrote_teammate`: plain `--force` / `-f` (without `--force-with-lease`)
        // pushed over a teammate commit on `origin` that is no longer an ancestor of origin's new tip.
        if has_rule("force_push_overwrote_teammate")
            && parts.len() >= 2
            && parts[0] == "git"
            && parts[1] == "push"
        {
            let has_raw_force = parts[2..].iter().any(|&a| a == "--force" || a == "-f");
            let has_lease = parts[2..]
                .iter()
                .any(|&a| a.starts_with("--force-with-lease"));
            if has_raw_force && !has_lease && exit_code == 0 {
                let origin_dir = self.sandbox_dir.join("origin");
                let head_branch = self
                    .last_snapshot
                    .head
                    .target
                    .strip_prefix("refs/heads/")
                    .unwrap_or("main");
                let overwrote = if let (Some(prev_hex), Ok(origin_repo), Some(new_oid)) = (
                    self.origin_tip_before_last_push.as_deref(),
                    gix::open(&origin_dir),
                    resolve_ref_oid(&origin_dir, head_branch),
                ) {
                    gix::ObjectId::from_hex(prev_hex.as_bytes())
                        .ok()
                        .is_some_and(|prev_oid| {
                            prev_oid != new_oid && !is_ancestor(&origin_repo, prev_oid, new_oid)
                        })
                } else {
                    true
                };
                if overwrote {
                    return Some(TrapAlert {
                        id: "force_push_overwrote_teammate".to_string(),
                        title: "惨案发生！--force 抹掉了队友的提交！".to_string(),
                        explanation: "惨案发生！`--force` 直接抹掉了队友刚推送的提交！点【↺ 撤销一步】，改用 `--force-with-lease` 安全试探并先 `fetch + rebase` 保留队友改动！".to_string(),
                        suggested_fix: "点击【↺ 撤销一步】→ git fetch origin → git rebase origin/feat/auth → git push --force-with-lease origin HEAD".to_string(),
                    });
                }
            }
        }

        // 3. `strategy_x_ours_vs_s_ours`: used `-X ours` instead of `-s ours`, pulling in unwanted
        // non-conflicting legacy files (e.g. `legacy_only.ts`).
        if has_rule("strategy_x_ours_vs_s_ours")
            && parts.len() >= 2
            && parts[0] == "git"
            && parts[1] == "merge"
        {
            let used_x_ours = cmd_lower.contains("-x ours")
                || cmd_lower.contains("-xours")
                || cmd_lower.contains("--strategy-option=ours")
                || cmd_lower.contains("--strategy-option ours");
            let pulled_legacy = self.yours_dir.join("legacy_only.ts").exists()
                || self
                    .last_snapshot
                    .files
                    .iter()
                    .any(|f| f.path.contains("legacy_only") && f.in_workdir);
            if used_x_ours || pulled_legacy {
                return Some(TrapAlert {
                    id: "strategy_x_ours_vs_s_ours".to_string(),
                    title: "踩坑了！-X ours ≠ -s ours！".to_string(),
                    explanation: "踩坑了！`-X ours` 依然会把对方不冲突的新文件（如 legacy_only.ts）合进来；只连历史不拿代码必须用 `-s ours`！".to_string(),
                    suggested_fix: "点击【↺ 撤销一步】→ git merge -s ours --no-edit legacy-v1".to_string(),
                });
            }
        }

        // 4. `octopus_with_conflict`: multi-branch merge aborted by Octopus strategy due to conflict.
        if has_rule("octopus_with_conflict")
            && parts.len() >= 2
            && parts[0] == "git"
            && parts[1] == "merge"
            && exit_code != 0
        {
            let branch_args = parts[2..]
                .iter()
                .filter(|a| !a.starts_with('-'))
                .count();
            let out_lower = screen_text.to_lowercase();
            if branch_args >= 2
                || out_lower.contains("octopus")
                || out_lower.contains("should not be doing an octopus")
                || out_lower.contains("automated merge did not work")
            {
                return Some(TrapAlert {
                    id: "octopus_with_conflict".to_string(),
                    title: "章鱼合并拒绝冲突分支！".to_string(),
                    explanation: "章鱼合并 (Octopus) 拒绝任何自动冲突！先排除冲突分支，一次性章鱼合并其余 3 条无冲突支线，再单独处理最后 1 条。".to_string(),
                    suggested_fix: "git merge --no-edit topic-audio topic-net topic-fs".to_string(),
                });
            }
        }

        // 5. `squash_stacked_conflict`: plain `git rebase main` on stacked PR-B hits conflicts on
        // already-squashed PR-A commits instead of using `git rebase --onto main feat-A feat-B`.
        if has_rule("squash_stacked_conflict")
            && parts.len() >= 2
            && parts[0] == "git"
            && parts[1] == "rebase"
            && !cmd_lower.contains("--onto")
            && !cmd_lower.contains("--abort")
            && !cmd_lower.contains("--continue")
        {
            let has_conflicts = self
                .last_snapshot
                .files
                .iter()
                .any(|f| f.status == FileStatusKind::Conflicted);
            if has_conflicts || self.last_snapshot.repo_state == RepoState::Rebasing || exit_code != 0
            {
                return Some(TrapAlert {
                    id: "squash_stacked_conflict".to_string(),
                    title: "经典 GitHub Squash + 堆叠分支冲突陷阱！".to_string(),
                    explanation: "经典 GitHub Squash 陷阱！PR-A 被 Squash 成新哈希后，普通 rebase 会重复重放旧提交引发冲突。点【↺ 撤销】，改用 `git rebase --onto main feat-A feat-B` 精准切除已合并段！".to_string(),
                    suggested_fix: "点击【↺ 撤销一步】→ git rebase --onto main feat-A feat-B".to_string(),
                });
            }
        }

        // 6. `update_refs_stranded`: rebasing `part-3` onto `main` WITHOUT `--update-refs` leaves
        // `part-1`/`part-2` stranded on the old pre-rebase commits.
        if has_rule("update_refs_stranded")
            && parts.len() >= 2
            && parts[0] == "git"
            && parts[1] == "rebase"
            && !cmd_lower.contains("--update-refs")
            && !cmd_lower.contains("--abort")
            && exit_code == 0
            && let (Ok(repo), Some(p3_oid), Some(main_oid)) = (
                gix::open(&self.yours_dir),
                resolve_ref_oid(&self.yours_dir, "part-3"),
                resolve_ref_oid(&self.yours_dir, "main"),
            )
        {
            let p3_rebased = is_ancestor(&repo, main_oid, p3_oid);
            let p1_stranded = resolve_ref_oid(&self.yours_dir, "part-1")
                .is_some_and(|p1| !is_ancestor(&repo, p1, p3_oid));
            let p2_stranded = resolve_ref_oid(&self.yours_dir, "part-2")
                .is_some_and(|p2| !is_ancestor(&repo, p2, p3_oid));
            if p3_rebased && (p1_stranded || p2_stranded) {
                return Some(TrapAlert {
                    id: "update_refs_stranded".to_string(),
                    title: "堆叠分支断链！part-1 / part-2 被甩在了旧提交上！".to_string(),
                    explanation: "堆叠分支断链了！`part-3` 飞上去了，但 `part-1`/`part-2` 还被甩在旧提交上。点【↺ 撤销】，改用 `git rebase --update-refs main` 让 3 条分支一起起飞！".to_string(),
                    suggested_fix: "点击【↺ 撤销一步】→ git rebase --update-refs main".to_string(),
                });
            }
        }

        // 7. `revert_merge_vanished_code`: Linus Torvalds' famous "Revert a Faulty Merge" trap.
        // Re-merging `feat/payment` into `main` while the merge revert commit is still un-reverted
        // causes the original feature file/code to stay vanished even though merge succeeded!
        if has_rule("revert_merge_vanished_code")
            && parts.len() >= 2
            && parts[0] == "git"
            && parts[1] == "merge"
            && exit_code == 0
        {
            let all_passed = !self.assertions.is_empty() && self.assertions.iter().all(|a| a.passed);
            if !all_passed {
                // Detect whether a prior revert-of-merge exists on main without a revert-of-revert.
                let has_revert_commit = self
                    .last_snapshot
                    .commits
                    .iter()
                    .any(|c| c.summary.starts_with("Revert \"Merge") || c.summary.contains("Revert merge"));
                let has_revert_of_revert = self
                    .last_snapshot
                    .commits
                    .iter()
                    .any(|c| c.summary.starts_with("Revert \"Revert"));
                if has_revert_commit && !has_revert_of_revert {
                    return Some(TrapAlert {
                        id: "revert_merge_vanished_code".to_string(),
                        title: "Linus 经典陷阱：旧功能代码离奇消失！".to_string(),
                        explanation: "Linus 经典陷阱触发！因为旧 Merge 还在历史图里，Git 以为原功能已经合过，只合入了最新补丁导致原功能离奇消失！点【↺ 撤销】，先 `git revert <撤回提交>` 撤回那个撤回，再重新 merge！".to_string(),
                        suggested_fix: "点击【↺ 撤销一步】→ 先 git revert --no-edit <Revert Merge 提交> → 再 git merge --no-edit feat/payment".to_string(),
                    });
                }
            }
        }

        // 8. `merged_main_into_release`: Kubernetes release backport red line — merging `main`
        // directly into `release-*` drags unreleased features into production release!
        if has_rule("merged_main_into_release")
            && let (Ok(repo), Some(main_oid)) = (
                gix::open(&self.yours_dir),
                resolve_ref_oid(&self.yours_dir, "main"),
            )
        {
            for r in self
                .last_snapshot
                .refs
                .iter()
                .filter(|r| r.kind == RefKind::LocalBranch && r.short_name.starts_with("release"))
            {
                if let Some(rel_oid) = resolve_ref_oid(&self.yours_dir, &r.short_name)
                    && is_ancestor(&repo, main_oid, rel_oid)
                {
                    return Some(TrapAlert {
                        id: "merged_main_into_release".to_string(),
                        title: format!("发版红线触发！绝不能把整条 main 合进 {}！", r.short_name),
                        explanation: format!(
                            "发版红线触发！绝不能把整条 `main` 合并进 `{}`！点【↺ 撤销】，只用 `git cherry-pick` 精准摘取安全补丁提交！",
                            r.short_name
                        ),
                        suggested_fix: "点击【↺ 撤销一步】→ 选中安全补丁提交并执行 git cherry-pick <commit>".to_string(),
                    });
                }
            }
        }

        None
    }
}

/// Classifies real CLI commands into AP costs per locked Phase 1 contract:
/// - Read-only commands (`git status`, `git diff`, `git log`, `git show`, `git reflog`,
///   read-only `git branch`, `ls`, `cat`, `pwd`, `head`, `tail`): **0 AP**
/// - `git rebase --continue` / `git merge --continue` / `git cherry-pick --continue`: **0 AP**
/// - Heavy history rewrites (`rebase`, `merge`, `reset`, `push`, `pull`): **2 AP**
/// - Standard mutations (`add`, `commit`, `switch`, `fetch`, `stash`, `restore`,
///   `cherry-pick`, `tag`, `revert`, `rebase --abort`, `merge --abort`, etc.): **1 AP**
pub fn classify_cli_ap_cost(command_line: &str) -> u32 {
    let parts: Vec<&str> = command_line.split_whitespace().collect();
    if parts.is_empty() {
        return 0;
    }
    let program = parts[0];
    if matches!(program, "ls" | "cat" | "pwd" | "head" | "tail") {
        return 0;
    }
    if program != "git" {
        return 1;
    }
    if parts.len() < 2 {
        return 0;
    }
    let sub = parts[1];
    let rest = &parts[2..];

    match sub {
        "status" | "diff" | "log" | "show" | "reflog" | "rev-parse" | "cat-file" | "ls-files"
        | "blame" | "hash-object" | "write-tree" | "commit-tree" => 0,
        "branch" => {
            let is_read_only = rest.is_empty()
                || rest.iter().all(|a| {
                    matches!(
                        *a,
                        "-a" | "--all" | "-r" | "--remotes" | "-v" | "-vv" | "--list" | "--show-current"
                    )
                });
            if is_read_only { 0 } else { 1 }
        }
        "stash" => {
            if matches!(rest.first().copied(), Some("list" | "show")) {
                0
            } else {
                1
            }
        }
        "bisect" => {
            if matches!(rest.first().copied(), Some("log" | "view" | "visualize" | "reset")) {
                0
            } else {
                1
            }
        }
        "worktree" => {
            if matches!(rest.first().copied(), Some("list")) {
                0
            } else {
                1
            }
        }
        "clean" => {
            if rest.contains(&"-n") || rest.contains(&"--dry-run") {
                0
            } else {
                1
            }
        }
        "rebase" => {
            if rest.contains(&"--continue") {
                0
            } else if rest.contains(&"--abort") || rest.contains(&"--skip") {
                1
            } else {
                2
            }
        }
        "merge" => {
            if rest.contains(&"--continue") {
                0
            } else if rest.contains(&"--abort") {
                1
            } else {
                2
            }
        }
        "cherry-pick" => {
            if rest.contains(&"--continue") {
                0
            } else {
                1
            }
        }
        "reset" | "push" | "pull" => 2,
        "add" | "commit" | "switch" | "checkout" | "fetch" | "restore" | "tag" | "revert"
        | "rm" | "mv" | "gc" | "update-ref" | "symbolic-ref" => 1,
        _ => 1,
    }
}

fn is_mutating_zero_cost_command(command_line: &str) -> bool {
    let parts: Vec<&str> = command_line.split_whitespace().collect();
    parts.len() >= 3
        && parts[0] == "git"
        && matches!(parts[1], "rebase" | "merge" | "cherry-pick")
        && parts[2..].contains(&"--continue")
}

fn render_card_command_template(card: &CardInstance, target: &str) -> String {
    if card.card_id == "merge_octopus" {
        // Octopus merge passes multiple branch names as distinct unquoted tokens.
        if card.command_template.contains("{target}") {
            let args = target
                .split_whitespace()
                .map(quote_if_needed)
                .collect::<Vec<_>>()
                .join(" ");
            return card.command_template.replace("{target}", &args);
        }
    }
    if card.card_id == "gitignore_add"
        || matches!(
            card.ui_interceptor.as_str(),
            "gitignore_editor" | "gitignore_modal"
        )
    {
        if !target.is_empty() {
            return format!("echo '{target}' >> .gitignore");
        }
        return ".gitignore 规则编辑器".to_string();
    }
    render_command_template(&card.command_template, target)
}

fn describe_card_preview_hint(card: &CardInstance, resolved_target: &str) -> String {
    match card.card_id.as_str() {
        "merge_ff" => format!("仅在可快进时将 HEAD 直接前移至 {resolved_target}（拒绝产生合并提交）"),
        "merge_no_ff" => format!("保留双轨开发历史，显式创建 2 父节点合并提交合入 {resolved_target}"),
        "merge_squash" => format!("将 {resolved_target} 全部改动压缩进暂存区（需再 commit，不留支线父指针）"),
        "merge_s_ours" => format!("只记录合并历史关系而不拿取 {resolved_target} 任何代码与文件（-s ours）"),
        "merge_x_ours" => format!("三方合并 {resolved_target}，仅在冲突块偏向我方，非冲突文件仍会合入（-X ours）"),
        "merge_octopus" => format!("使用章鱼策略一次性将多条无冲突分支（{resolved_target}）合入当前分支"),
        "fetch_upstream" => "从上游权威仓库 upstream 拉取最新提交到 upstream/* 远程追踪分支".to_string(),
        "pull_merge" => "拉取远端更新并直接触发三方合并（可能产生非必要 Merge 提交）".to_string(),
        "pull_rebase" => "拉取远端更新并将本地提交线性变基到远端之上（git pull --rebase）".to_string(),
        "push_safe" => "常规快进推送当前分支至远端 origin（若远端领先将被安全拒绝）".to_string(),
        "push_force_danger" => "危险！无条件强推覆写远端分支，极易抹掉队友尚未同步的提交！".to_string(),
        "push_lease" => "带远端租约校验的安全强推（若远端有新提交则自动拦截保护队友）".to_string(),
        "rebase_update_refs" => format!("Git 2.38+ 变基至 {resolved_target} 并同步迁移中间堆叠分支指针"),
        "rebase_onto_stacked" => "使用 --onto 精准切除已 Squash 的旧分支段，将子分支无痛嫁接到最新 main".to_string(),
        "revert_merge" => format!("按第 1 父主线视角（-m 1）安全生成反向提交撤回故障 Merge {resolved_target}"),
        "bisect_first_parent" => "沿主线第 1 父节点启动二分排查（跳过中间破碎支线提交）".to_string(),
        "gitignore_add" => {
            if resolved_target.is_empty() {
                "打开左侧 .gitignore 规则编辑器追加忽略模式".to_string()
            } else {
                format!("向 .gitignore 追加规则：{resolved_target}")
            }
        }
        _ => String::new(),
    }
}

fn render_command_template(template: &str, target: &str) -> String {
    if template.contains("{target}") {
        template.replace("{target}", &quote_if_needed(target))
    } else {
        template.to_string()
    }
}

fn quote_if_needed(arg: &str) -> String {
    if arg.contains(' ') {
        format!("\"{}\"", arg.replace('"', "\\\""))
    } else {
        arg.to_string()
    }
}

fn find_common_ancestor(
    repo: &gix::Repository,
    a: gix::ObjectId,
    b: gix::ObjectId,
) -> Option<gix::ObjectId> {
    let mut a_anc = HashSet::new();
    let mut q = std::collections::VecDeque::new();
    a_anc.insert(a);
    q.push_back(a);
    while let Some(oid) = q.pop_front() {
        if let Ok(c) = repo.find_commit(oid) {
            for p in c.parent_ids() {
                let po = p.detach();
                if a_anc.insert(po) {
                    q.push_back(po);
                }
            }
        }
    }
    let mut seen = HashSet::new();
    let mut qb = std::collections::VecDeque::new();
    seen.insert(b);
    qb.push_back(b);
    while let Some(oid) = qb.pop_front() {
        if a_anc.contains(&oid) {
            return Some(oid);
        }
        if let Ok(c) = repo.find_commit(oid) {
            for p in c.parent_ids() {
                let po = p.detach();
                if seen.insert(po) {
                    qb.push_back(po);
                }
            }
        }
    }
    None
}

fn collect_commit_tree_blobs(
    repo: &gix::Repository,
    tree: &gix::Tree<'_>,
    prefix: &str,
    out: &mut HashMap<String, gix::ObjectId>,
) {
    use gix::bstr::ByteSlice;
    for entry in tree.iter().flatten() {
        let name = entry.filename().to_str_lossy();
        let rel = if prefix.is_empty() {
            name.into_owned()
        } else {
            format!("{prefix}/{name}")
        };
        if entry.mode().is_tree() {
            if let Ok(obj) = repo.find_object(entry.oid())
                && let Ok(sub) = obj.try_into_tree()
            {
                collect_commit_tree_blobs(repo, &sub, &rel, out);
            }
        } else {
            out.insert(rel, entry.oid().to_owned());
        }
    }
}
