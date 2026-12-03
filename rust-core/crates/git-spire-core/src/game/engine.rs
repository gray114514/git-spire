use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::game::content::{CardDef, ContentCatalog, ContentError, EncounterDef, TutorialMeta};
use crate::game::encounter::{
    AssertionResult, EncounterError, compute_rebase_replay_commits, evaluate_win_conditions,
    initialize_encounter_sandbox,
};
use crate::game::run::RunCardInstance;
use crate::git::bisect::{BisectState, read_bisect_state};
use crate::git::diff::{
    ConflictFileData, DiffError, FileDiffData, apply_conflict_resolution, compute_file_hunks,
    parse_conflict_file, stage_selected_hunks,
};
use crate::git::layout::LayoutConfig;
use crate::git::reader::{GitReadError, read_repo_snapshot};
use crate::git::rebase::{
    RebaseError, RebaseOp, RebasePlan, build_rebase_plan, execute_interactive_rebase,
};
use crate::git::sandbox::{SandboxError, SandboxManager};
use crate::git::xray::{XRayGraph, read_xray_graph};
use crate::snapshot::{FileStatusKind, RefKind, RepoSnapshot, RepoState};
use crate::terminal::pty::{PtyError, PtyExecOutput, PtyRunner};
pub const HAND_CAP: usize = 10;
pub const DEFAULT_DRAW_COUNT: usize = 5;
const MAX_UNDO_DEPTH: usize = 12;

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
    sandbox_dir: PathBuf,
    yours_dir: PathBuf,
    catalog: ContentCatalog,
    encounter: EncounterDef,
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

        let mut zones = if encounter.tutorial.is_some() {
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
        if encounter.tutorial.is_some() {
            draw_count = starter_deck_size.min(HAND_CAP);
        } else if unlimited_ap {
            draw_count = draw_count.max(HAND_CAP);
        }
        zones.draw(draw_count);

        let (max_ap, mut start_ap) = if unlimited_ap {
            (99, 99)
        } else {
            (encounter.meta.max_ap, encounter.meta.max_ap)
        };
        if !unlimited_ap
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
            sandbox_dir,
            yours_dir,
            catalog,
            enemy_dialogue: encounter.meta.enemy_dialogue.clone(),
            max_hp: effective_max_hp,
            hp: effective_hp,
            max_ap,
            ap: start_ap,
            encounter,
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
            unlimited_ap,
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
            can_undo: !self.pure_cli_mode && !self.undo_stack.is_empty(),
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
        }
    }

    /// Re-reads the real `.git` repo snapshot, syncs Conflict Curses / `rebase_continue` helper,
    /// and re-evaluates win conditions.
    pub fn refresh_from_repo(&mut self) -> Result<(RepoSnapshot, BattleStateView), BattleError> {
        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();
        self.last_event_tags.clear();
        self.sync_repo_derived_cards();
        self.assertions =
            evaluate_win_conditions(&self.sandbox_dir, &self.last_snapshot, &self.encounter.win_conditions);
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

        let command_preview = render_command_template(&card.command_template, &resolved_target);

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
                            summary: format!("merge {}", c.summary),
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
                            summary: format!("reset -> {}", c.summary),
                        });
                    }
                }
                _ => {}
            }
        }
        CardTargetPreview {
            valid,
            command_preview,
            ap_cost: cost,
            preview_mode: card.preview_mode.clone(),
            projected_commits,
            reason,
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

        let mut command_line = render_command_template(&card.command_template, &resolved_target);

        // Interactive modal cards (`git add -p` / `git rebase -i`): grant a 0-AP execution token
        // and instruct Godot UI to open the visual modal rather than spawning a blocking TTY editor!
        let is_interactive_add_p = command_line.starts_with("git add -p");
        let is_interactive_rebase = command_line.starts_with("git rebase -i");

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

        // Save checkpoint before mutating sandbox or battle state.
        self.push_undo_checkpoint()?;

        // Commit cost and move hand -> limbo.
        if !self.unlimited_ap {
            self.ap -= cost;
            if cost < card.cost
                && matches!(
                    card.card_id.as_str(),
                    "rebase" | "merge" | "merge_squash" | "rebase_onto"
                )
            {
                self.alias_discount_used_this_turn = true;
                self.increment_relic_trigger("alias_feather");
            } else if card.card_id == "bisect_probe" && cost < card.cost {
                self.increment_relic_trigger("bisect_automator");
            }
        }
        self.pure_cli_intact = false;
        let _ = self.zones.move_hand_to_limbo(instance_id);

        let command_output = if is_interactive_add_p {
            self.pending_free_hunk_stage = true;
            self.zones.finish_from_limbo(instance_id);
            let msg = format!("$ {command_line}\nOpening Visual Hunk Stager for {resolved_target}...");
            PtyExecOutput {
                command: command_line,
                exit_code: 0,
                raw_ansi: msg.clone(),
                screen_text: msg,
            }
        } else if is_interactive_rebase {
            self.pending_free_interactive_rebase = true;
            self.zones.finish_from_limbo(instance_id);
            let msg = format!("$ {command_line}\nOpening Visual Interactive Rebase Sequence Editor...");
            PtyExecOutput {
                command: command_line,
                exit_code: 0,
                raw_ansi: msg.clone(),
                screen_text: msg,
            }
        } else {
            let runner = PtyRunner::new(self.sandbox_dir.clone(), self.yours_dir.clone());
            let cmd_result = runner.run_command_line(&command_line);
            // Always finish moving card out of limbo so zone invariant holds even on non-zero exit (e.g. conflict!).
            self.zones.finish_from_limbo(instance_id);
            cmd_result?
        };

        let snap = read_repo_snapshot(&self.yours_dir, "yours", 200, LayoutConfig::default())?;
        self.last_snapshot = snap.clone();

        self.last_event_tags.clear();
        self.last_event_tags.push(format!("card_played:{}", card.card_id));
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
        let ap_cost = if self.unlimited_ap {
            0
        } else {
            classify_cli_ap_cost(trimmed)
        };

        if self.outcome != "ongoing" && ap_cost > 0 {
            return Err(BattleError::BattleEnded(self.outcome.clone()));
        }
        if ap_cost > self.ap {
            return Err(BattleError::InsufficientAp {
                need: ap_cost,
                have: self.ap,
            });
        }
        // Save undo checkpoint for mutating commands (when allowed).
        if ap_cost > 0 || is_mutating_zero_cost_command(trimmed) {
            self.push_undo_checkpoint()?;
        }

        let runner = PtyRunner::new(self.sandbox_dir.clone(), self.yours_dir.clone());
        let command_output = runner.run_command_line(trimmed)?;

        // Charge AP on execution (even if git rebase hits a real conflict, it performed real mutation;
        // only skip AP charge if command was blocked before spawning, which returns Err above).
        if !self.unlimited_ap {
            self.ap = self.ap.saturating_sub(ap_cost);
        }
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
        if self.pure_cli_mode {
            return Err(BattleError::UndoUnavailable);
        }
        let checkpoint = self.undo_stack.pop().ok_or(BattleError::UndoUnavailable)?;

        // Restore each repo folder present in checkpoint (origin, yours, etc.).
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

        let first_failed = self.assertions.iter().find(|a| !a.passed);
        let headline = match first_failed {
            Some(a) => format!("当前目标：{}", a.label),
            None => "检查右侧击破条件以完成战斗".to_string(),
        };
        BattleGuidance {
            step_index: 0,
            total_steps: 0,
            headline,
            detail: "点击卡牌即可打出（需目标的牌点击后再点左侧文件或中央提交节点）；达成右侧全部条件立即胜利".to_string(),
            recommended_card_id: String::new(),
            highlight_zone: String::new(),
        }
    }

    fn current_next_intent(&self) -> Option<EnemyIntentView> {
        if self.encounter.meta.act == 0 && self.encounter.enemy_turns.is_empty() {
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
        if matches!(card.card_id.as_str(), "rebase" | "merge" | "switch_branch")
            && self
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

    fn push_undo_checkpoint(&mut self) -> Result<(), BattleError> {
        if self.pure_cli_mode {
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
        });
        while self.undo_stack.len() > MAX_UNDO_DEPTH {
            let oldest = self.undo_stack.remove(0);
            let _ = self.sandbox_manager.safe_remove(&oldest.snapshot_dir);
        }
        Ok(())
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
