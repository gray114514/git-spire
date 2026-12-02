use std::collections::HashSet;
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use thiserror::Error;

use crate::game::content::{CardDef, ContentCatalog, ContentError, EventDef, RelicDef};
use crate::game::engine::SplitMix64;
use crate::game::map::{SpireMap, act_title};

pub const CURRENT_SAVE_SCHEMA_VERSION: u32 = 1;
pub const SAVE_FILENAME: &str = "save_v1.json";
pub const DEFAULT_STARTING_HP: i32 = 80;
pub const DEFAULT_STARTING_TOKENS: u32 = 80;
pub const CAMPFIRE_HEAL_AMOUNT: i32 = 20;
pub const SHOP_REMOVE_CARD_PRICE: u32 = 50;

#[derive(Debug, Error)]
pub enum RunError {
    #[error("content error: {0}")]
    Content(#[from] ContentError),
    #[error("save/load io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("save serialization error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("save file uses unsupported newer schema_version {found} (max supported: {supported})")]
    NewerSchemaVersion { found: u32, supported: u32 },
    #[error("no valid save file found in {0}")]
    SaveNotFound(String),
    #[error("map node '{0}' not found")]
    NodeNotFound(String),
    #[error("map node '{0}' is not reachable from current position")]
    NodeNotReachable(String),
    #[error("invalid phase '{current}': expected '{expected}'")]
    InvalidPhase { current: String, expected: String },
    #[error("insufficient tokens: need {need}, have {have}")]
    InsufficientTokens { need: u32, have: u32 },
    #[error("item '{0}' not found or already claimed/sold")]
    ItemUnavailable(String),
    #[error("card instance {0} cannot be upgraded or removed")]
    InvalidCardAction(u64),
    #[error("invalid action '{0}'")]
    InvalidAction(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RunCardInstance {
    pub run_card_id: u64,
    pub card_id: String,
    pub upgraded: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RewardCardChoice {
    pub card_id: String,
    pub upgraded: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PendingReward {
    pub tokens_earned: u32,
    pub pure_cli_master: bool,
    pub pure_cli_bonus_upgrade: bool,
    #[serde(default)]
    pub pure_cli_upgraded_card: Option<String>,
    pub card_choices: Vec<RewardCardChoice>,
    pub card_claimed: bool,
    pub relic_choice: Option<String>,
    pub relic_claimed: bool,
    pub is_boss_reward: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActiveCampfire {
    pub heal_amount: i32,
    pub used: bool,
    #[serde(default)]
    pub last_action_summary: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ShopCardOffer {
    pub card_id: String,
    pub upgraded: bool,
    pub price: u32,
    pub sold: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ShopRelicOffer {
    pub relic_id: String,
    pub price: u32,
    pub sold: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActiveShop {
    pub cards: Vec<ShopCardOffer>,
    pub relics: Vec<ShopRelicOffer>,
    pub remove_price: u32,
    pub remove_used: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActiveEvent {
    pub event_id: String,
    pub resolved: bool,
    #[serde(default)]
    pub resolution_summary: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SelectNodeOutcome {
    StartBattle {
        encounter_id: String,
        battle_seed: u64,
        pure_cli_mode: bool,
    },
    NodeModalOpened {
        phase: String,
    },
}

/// Complete persistent roguelike run state (plain serializable data, versioned with `schema_version`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RunState {
    pub schema_version: u32,
    pub seed: u64,
    pub act: u32,
    pub hp: i32,
    pub max_hp: i32,
    pub tokens: u32,
    pub pure_cli_streak: u32,
    pub deck: Vec<RunCardInstance>,
    pub next_run_card_id: u64,
    pub relics: Vec<String>,
    pub map: SpireMap,
    pub head_node_id: Option<String>,
    /// `"map" | "battle" | "reward" | "campfire" | "shop" | "event" | "act_clear" | "victory" | "game_over"`
    pub phase: String,
    pub pending_reward: Option<PendingReward>,
    pub active_campfire: Option<ActiveCampfire>,
    pub active_shop: Option<ActiveShop>,
    pub active_event: Option<ActiveEvent>,
    pub active_encounter_id: Option<String>,
    #[serde(default)]
    pub active_node_kind: Option<String>,
    #[serde(default)]
    pub step_counter: u64,
}

impl RunState {
    /// Initializes a fresh seeded roguelike campaign run for `act` (`1..=3`).
    pub fn start_new(data_dir: &Path, act: u32, seed: u64) -> Result<Self, RunError> {
        let catalog = ContentCatalog::load_from_dir(data_dir)?;
        let encounters = ContentCatalog::load_all_encounters(data_dir)?;
        let act_clamped = act.clamp(1, 3);
        let map = SpireMap::generate(act_clamped, seed, &encounters);

        let preferred_starter = [
            "add_all",
            "add_all",
            "add_patch",
            "commit",
            "commit",
            "restore_wd",
            "restore_staged",
            "switch_branch",
            "switch_create",
            "stash",
        ];
        let mut deck = Vec::new();
        let mut next_id = 1u64;
        for id in preferred_starter {
            if catalog.cards.contains_key(id) {
                deck.push(RunCardInstance {
                    run_card_id: next_id,
                    card_id: id.to_string(),
                    upgraded: false,
                });
                next_id += 1;
            }
        }
        // Fallback if minimal test catalog doesn't have the full Act 1 deck.
        if deck.len() < 5 {
            for fallback in ["add_all", "add_patch", "commit", "stash", "fetch", "rebase"] {
                if catalog.cards.contains_key(fallback) {
                    deck.push(RunCardInstance {
                        run_card_id: next_id,
                        card_id: fallback.to_string(),
                        upgraded: false,
                    });
                    next_id += 1;
                }
            }
        }

        let mut relics = Vec::new();
        for rid in [".gitignore", "default_branch_seal"] {
            if catalog.relics.contains_key(rid) {
                relics.push(rid.to_string());
            }
        }
        if relics.is_empty()
            && let Some(first_relic) = catalog.relics.keys().next()
        {
            relics.push(first_relic.clone());
        }

        Ok(Self {
            schema_version: CURRENT_SAVE_SCHEMA_VERSION,
            seed,
            act: act_clamped,
            hp: DEFAULT_STARTING_HP,
            max_hp: DEFAULT_STARTING_HP,
            tokens: DEFAULT_STARTING_TOKENS,
            pure_cli_streak: 0,
            deck,
            next_run_card_id: next_id,
            relics,
            map,
            head_node_id: None,
            phase: "map".to_string(),
            pending_reward: None,
            active_campfire: None,
            active_shop: None,
            active_event: None,
            active_encounter_id: None,
            active_node_kind: None,
            step_counter: 0,
        })
    }

    /// Atomically persists the run save (`save_v1.json`) using temp-file + `.bak` rotation + rename
    /// so a crash mid-write can never corrupt the player's progress.
    pub fn save_atomic(&self, save_dir: &Path) -> Result<PathBuf, RunError> {
        fs::create_dir_all(save_dir)?;
        let primary = save_dir.join(SAVE_FILENAME);
        let tmp = save_dir.join(format!("{SAVE_FILENAME}.tmp"));
        let bak = save_dir.join(format!("{SAVE_FILENAME}.bak"));

        let payload = serde_json::to_vec_pretty(self)?;
        {
            let mut file = File::create(&tmp)?;
            file.write_all(&payload)?;
            file.sync_all()?;
        }

        if primary.exists() {
            // Keep last known good snapshot as `.bak` before replacing primary.
            let _ = fs::copy(&primary, &bak);
        }
        fs::rename(&tmp, &primary)?;
        Ok(primary)
    }

    /// Returns true if a loadable save (`save_v1.json` or fallback `.bak`) exists in `save_dir`.
    pub fn has_saved_run(save_dir: &Path) -> bool {
        let primary = save_dir.join(SAVE_FILENAME);
        let bak = save_dir.join(format!("{SAVE_FILENAME}.bak"));
        primary.is_file() || bak.is_file()
    }

    /// Loads `save_v1.json` with strict schema-version validation and automatic `.bak` fallback
    /// if the primary file was truncated/corrupted.
    pub fn load_atomic(save_dir: &Path) -> Result<Self, RunError> {
        let primary = save_dir.join(SAVE_FILENAME);
        let bak = save_dir.join(format!("{SAVE_FILENAME}.bak"));

        let mut last_err: Option<RunError> = None;
        for candidate in [&primary, &bak] {
            if !candidate.is_file() {
                continue;
            }
            match load_and_validate_save_file(candidate) {
                Ok(mut state) => {
                    let head = state.head_node_id.clone();
                    state.map.recompute_reachability(head.as_deref());
                    return Ok(state);
                }
                Err(err @ RunError::NewerSchemaVersion { .. }) => {
                    // Never fall back silently if primary is from a newer build.
                    return Err(err);
                }
                Err(err) => {
                    last_err = Some(err);
                }
            }
        }

        Err(last_err.unwrap_or_else(|| RunError::SaveNotFound(save_dir.display().to_string())))
    }

    /// Selects a reachable Spire map node, advancing `head_node_id` and entering battle or
    /// populating the campfire/shop/event payload.
    pub fn select_map_node(
        &mut self,
        catalog: &ContentCatalog,
        node_id: &str,
        pure_cli_mode: bool,
    ) -> Result<SelectNodeOutcome, RunError> {
        if self.phase != "map" {
            return Err(RunError::InvalidPhase {
                current: self.phase.clone(),
                expected: "map".to_string(),
            });
        }

        let node = self
            .map
            .find_node(node_id)
            .cloned()
            .ok_or_else(|| RunError::NodeNotFound(node_id.to_string()))?;

        if !node.reachable {
            return Err(RunError::NodeNotReachable(node_id.to_string()));
        }

        self.step_counter += 1;
        if let Some(mnode) = self.map.find_node_mut(node_id) {
            mnode.visited = true;
        }
        self.head_node_id = Some(node.id.clone());
        self.map.recompute_reachability(Some(&node.id));

        self.pending_reward = None;
        self.active_campfire = None;
        self.active_shop = None;
        self.active_event = None;
        self.active_encounter_id = None;
        self.active_node_kind = Some(node.kind.clone());

        match node.kind.as_str() {
            "battle" | "elite" | "boss" => {
                self.phase = "battle".to_string();
                self.active_encounter_id = Some(node.encounter_id.clone());
                let battle_seed = self.derive_step_seed(0xBA77_1E00);
                Ok(SelectNodeOutcome::StartBattle {
                    encounter_id: node.encounter_id,
                    battle_seed,
                    pure_cli_mode,
                })
            }
            "campfire" => {
                self.phase = "campfire".to_string();
                self.active_campfire = Some(ActiveCampfire {
                    heal_amount: CAMPFIRE_HEAL_AMOUNT,
                    used: false,
                    last_action_summary: String::new(),
                });
                Ok(SelectNodeOutcome::NodeModalOpened {
                    phase: self.phase.clone(),
                })
            }
            "shop" => {
                self.phase = "shop".to_string();
                self.active_shop = Some(self.generate_shop(catalog));
                Ok(SelectNodeOutcome::NodeModalOpened {
                    phase: self.phase.clone(),
                })
            }
            "event" => {
                self.phase = "event".to_string();
                let ev = self.pick_event(catalog);
                self.active_event = Some(ActiveEvent {
                    event_id: ev.id.clone(),
                    resolved: false,
                    resolution_summary: String::new(),
                });
                Ok(SelectNodeOutcome::NodeModalOpened {
                    phase: self.phase.clone(),
                })
            }
            other => Err(RunError::InvalidAction(format!(
                "unsupported map node kind '{other}'"
            ))),
        }
    }

    /// Concludes an active battle in the run: updates HP, tokens, Pure CLI streak, and generates
    /// deterministic card + relic rewards (or transitions to `"game_over"` on defeat).
    pub fn complete_battle(
        &mut self,
        catalog: &ContentCatalog,
        victory: bool,
        remaining_hp: i32,
        pure_cli_master: bool,
    ) -> Result<(), RunError> {
        self.hp = remaining_hp.clamp(0, self.max_hp);
        self.active_encounter_id = None;

        if !victory || self.hp <= 0 {
            self.hp = 0;
            self.phase = "game_over".to_string();
            self.pending_reward = None;
            return Ok(());
        }

        if pure_cli_master {
            self.pure_cli_streak += 1;
        } else {
            self.pure_cli_streak = 0;
        }

        let kind = self
            .active_node_kind
            .as_deref()
            .unwrap_or("battle")
            .to_string();
        let is_elite = kind == "elite";
        let is_boss = kind == "boss";

        let base_tokens = match kind.as_str() {
            "boss" => 100,
            "elite" => 65,
            _ => 35,
        };
        let tokens_earned = base_tokens + if pure_cli_master { 15 } else { 0 };
        self.tokens = self.tokens.saturating_add(tokens_earned);

        self.step_counter += 1;
        let mut rng = SplitMix64::new(self.derive_step_seed(0xAEBA_AD01));

        let card_choices = generate_reward_cards(catalog, &mut rng, is_elite || is_boss);
        let grant_relic = is_elite || is_boss || (pure_cli_master && self.pure_cli_streak.is_multiple_of(3));
        let relic_choice = if grant_relic {
            pick_unowned_relic(catalog, &self.relics, &mut rng)
        } else {
            None
        };

        // Pure CLI Master challenge reward: automatically upgrades 1 random unupgraded card in deck!
        let mut pure_cli_upgraded_card = None;
        if pure_cli_master {
            let upgradeable: Vec<usize> = self
                .deck
                .iter()
                .enumerate()
                .filter(|(_, c)| {
                    !c.upgraded
                        && catalog
                            .cards
                            .get(&c.card_id)
                            .and_then(|d| d.upgrade.as_ref())
                            .is_some()
                })
                .map(|(i, _)| i)
                .collect();
            if !upgradeable.is_empty() {
                let idx = upgradeable[rng.next_usize_inclusive(upgradeable.len() - 1)];
                self.deck[idx].upgraded = true;
                if let Some(def) = catalog.cards.get(&self.deck[idx].card_id) {
                    pure_cli_upgraded_card = Some(
                        def.upgrade
                            .as_ref()
                            .map(|u| u.name.clone())
                            .unwrap_or_else(|| format!("{}+", def.name)),
                    );
                }
            }
        }

        let relic_claimed = relic_choice.is_none();
        self.pending_reward = Some(PendingReward {
            tokens_earned,
            pure_cli_master,
            pure_cli_bonus_upgrade: pure_cli_master,
            pure_cli_upgraded_card,
            card_choices,
            card_claimed: false,
            relic_choice,
            relic_claimed,
            is_boss_reward: is_boss,
        });
        self.phase = "reward".to_string();
        Ok(())
    }

    /// Claims one of the offered reward cards (or skips when `card_id` is empty).
    pub fn claim_card_reward(
        &mut self,
        catalog: &ContentCatalog,
        card_id: &str,
    ) -> Result<(), RunError> {
        if self.phase != "reward" {
            return Err(RunError::InvalidPhase {
                current: self.phase.clone(),
                expected: "reward".to_string(),
            });
        }
        let Some(reward) = self.pending_reward.as_mut() else {
            return Err(RunError::ItemUnavailable("pending_reward".to_string()));
        };
        if reward.card_claimed {
            self.finish_reward_if_complete();
            return Ok(());
        }

        let trimmed = card_id.trim();
        if !trimmed.is_empty() {
            let upgraded = if let Some(choice) =
                reward.card_choices.iter().find(|c| c.card_id == trimmed)
            {
                choice.upgraded
            } else if catalog.cards.contains_key(trimmed) {
                false
            } else {
                return Err(RunError::ItemUnavailable(trimmed.to_string()));
            };
            let id = self.alloc_card_id();
            self.deck.push(RunCardInstance {
                run_card_id: id,
                card_id: trimmed.to_string(),
                upgraded,
            });
        }

        if let Some(r) = self.pending_reward.as_mut() {
            r.card_claimed = true;
        }
        self.finish_reward_if_complete();
        Ok(())
    }

    /// Claims the offered relic reward (or skips when `relic_id` is empty).
    pub fn claim_relic_reward(
        &mut self,
        catalog: &ContentCatalog,
        relic_id: &str,
    ) -> Result<(), RunError> {
        if self.phase != "reward" {
            return Err(RunError::InvalidPhase {
                current: self.phase.clone(),
                expected: "reward".to_string(),
            });
        }
        let Some(reward) = self.pending_reward.as_mut() else {
            return Err(RunError::ItemUnavailable("pending_reward".to_string()));
        };
        if reward.relic_claimed {
            self.finish_reward_if_complete();
            return Ok(());
        }

        let trimmed = relic_id.trim();
        if !trimmed.is_empty() {
            if !catalog.relics.contains_key(trimmed) {
                return Err(RunError::ItemUnavailable(trimmed.to_string()));
            }
            if !self.relics.iter().any(|r| r == trimmed) {
                self.relics.push(trimmed.to_string());
            }
        }

        if let Some(r) = self.pending_reward.as_mut() {
            r.relic_claimed = true;
        }
        self.finish_reward_if_complete();
        Ok(())
    }

    /// Executes a campfire action: `"upgrade"`, `"remove"`, `"rest"`, or `"leave"`.
    pub fn campfire_action(
        &mut self,
        catalog: &ContentCatalog,
        action: &str,
        card_instance_id: u64,
    ) -> Result<(), RunError> {
        if self.phase != "campfire" {
            return Err(RunError::InvalidPhase {
                current: self.phase.clone(),
                expected: "campfire".to_string(),
            });
        }
        let act_lc = action.trim().to_ascii_lowercase();
        match act_lc.as_str() {
            "rest" => {
                self.hp = (self.hp + CAMPFIRE_HEAL_AMOUNT).min(self.max_hp);
                self.active_campfire = None;
                self.phase = "map".to_string();
                Ok(())
            }
            "upgrade" => {
                let card = self
                    .deck
                    .iter_mut()
                    .find(|c| c.run_card_id == card_instance_id)
                    .ok_or(RunError::InvalidCardAction(card_instance_id))?;
                let can_up = !card.upgraded
                    && catalog
                        .cards
                        .get(&card.card_id)
                        .and_then(|d| d.upgrade.as_ref())
                        .is_some();
                if !can_up {
                    return Err(RunError::InvalidCardAction(card_instance_id));
                }
                card.upgraded = true;
                self.active_campfire = None;
                self.phase = "map".to_string();
                Ok(())
            }
            "remove" => {
                if self.deck.len() <= 4 {
                    return Err(RunError::InvalidCardAction(card_instance_id));
                }
                let pos = self
                    .deck
                    .iter()
                    .position(|c| c.run_card_id == card_instance_id)
                    .ok_or(RunError::InvalidCardAction(card_instance_id))?;
                self.deck.remove(pos);
                self.active_campfire = None;
                self.phase = "map".to_string();
                Ok(())
            }
            "leave" | "skip" => {
                self.active_campfire = None;
                self.phase = "map".to_string();
                Ok(())
            }
            other => Err(RunError::InvalidAction(other.to_string())),
        }
    }

    /// Executes a shop transaction: `"card"`, `"relic"`, `"remove_card"`, or `"leave"`.
    pub fn shop_buy(
        &mut self,
        catalog: &ContentCatalog,
        kind: &str,
        item_id: &str,
    ) -> Result<(), RunError> {
        if self.phase != "shop" {
            return Err(RunError::InvalidPhase {
                current: self.phase.clone(),
                expected: "shop".to_string(),
            });
        }
        let kind_lc = kind.trim().to_ascii_lowercase();
        let trimmed = item_id.trim();

        match kind_lc.as_str() {
            "leave" | "exit" | "close" => {
                self.active_shop = None;
                self.phase = "map".to_string();
                Ok(())
            }
            "card" => {
                let shop = self
                    .active_shop
                    .as_mut()
                    .ok_or_else(|| RunError::ItemUnavailable("active_shop".to_string()))?;
                let offer = shop
                    .cards
                    .iter_mut()
                    .find(|c| c.card_id == trimmed && !c.sold)
                    .ok_or_else(|| RunError::ItemUnavailable(trimmed.to_string()))?;
                if self.tokens < offer.price {
                    return Err(RunError::InsufficientTokens {
                        need: offer.price,
                        have: self.tokens,
                    });
                }
                if !catalog.cards.contains_key(&offer.card_id) {
                    return Err(RunError::ItemUnavailable(trimmed.to_string()));
                }
                let price = offer.price;
                let card_id = offer.card_id.clone();
                let upgraded = offer.upgraded;
                offer.sold = true;
                self.tokens -= price;
                let id = self.alloc_card_id();
                self.deck.push(RunCardInstance {
                    run_card_id: id,
                    card_id,
                    upgraded,
                });
                Ok(())
            }
            "relic" => {
                let shop = self
                    .active_shop
                    .as_mut()
                    .ok_or_else(|| RunError::ItemUnavailable("active_shop".to_string()))?;
                let offer = shop
                    .relics
                    .iter_mut()
                    .find(|r| r.relic_id == trimmed && !r.sold)
                    .ok_or_else(|| RunError::ItemUnavailable(trimmed.to_string()))?;
                if self.tokens < offer.price {
                    return Err(RunError::InsufficientTokens {
                        need: offer.price,
                        have: self.tokens,
                    });
                }
                if !catalog.relics.contains_key(&offer.relic_id) {
                    return Err(RunError::ItemUnavailable(trimmed.to_string()));
                }
                let price = offer.price;
                let relic_id = offer.relic_id.clone();
                offer.sold = true;
                self.tokens -= price;
                if !self.relics.iter().any(|r| r == &relic_id) {
                    self.relics.push(relic_id);
                }
                Ok(())
            }
            "remove_card" => {
                let target_id: u64 = trimmed
                    .parse()
                    .map_err(|_| RunError::ItemUnavailable(trimmed.to_string()))?;
                let shop = self
                    .active_shop
                    .as_mut()
                    .ok_or_else(|| RunError::ItemUnavailable("active_shop".to_string()))?;
                if shop.remove_used {
                    return Err(RunError::ItemUnavailable("remove_card".to_string()));
                }
                if self.tokens < shop.remove_price {
                    return Err(RunError::InsufficientTokens {
                        need: shop.remove_price,
                        have: self.tokens,
                    });
                }
                if self.deck.len() <= 4 {
                    return Err(RunError::InvalidCardAction(target_id));
                }
                let pos = self
                    .deck
                    .iter()
                    .position(|c| c.run_card_id == target_id)
                    .ok_or(RunError::InvalidCardAction(target_id))?;
                let price = shop.remove_price;
                shop.remove_used = true;
                self.tokens -= price;
                self.deck.remove(pos);
                Ok(())
            }
            other => Err(RunError::InvalidAction(other.to_string())),
        }
    }

    /// Resolves a tech-dilemma event option and returns to `"map"` (or `"game_over"` if HP hits 0).
    pub fn choose_event_option(
        &mut self,
        catalog: &ContentCatalog,
        option_id: &str,
    ) -> Result<(), RunError> {
        if self.phase != "event" {
            return Err(RunError::InvalidPhase {
                current: self.phase.clone(),
                expected: "event".to_string(),
            });
        }
        let active = self
            .active_event
            .as_ref()
            .ok_or_else(|| RunError::ItemUnavailable("active_event".to_string()))?;
        let event_def = catalog
            .event(&active.event_id)
            .ok_or_else(|| RunError::ItemUnavailable(active.event_id.clone()))?;
        let opt = event_def
            .options
            .iter()
            .find(|o| o.id == option_id.trim())
            .ok_or_else(|| RunError::ItemUnavailable(option_id.to_string()))?
            .clone();

        // Apply HP delta.
        self.hp = (self.hp + opt.hp_delta).clamp(0, self.max_hp);

        // Apply token delta.
        if opt.token_delta >= 0 {
            self.tokens = self.tokens.saturating_add(opt.token_delta as u32);
        } else {
            self.tokens = self.tokens.saturating_sub(opt.token_delta.unsigned_abs());
        }

        // Optional card gain.
        if !opt.add_card.trim().is_empty() && catalog.cards.contains_key(opt.add_card.trim()) {
            let id = self.alloc_card_id();
            self.deck.push(RunCardInstance {
                run_card_id: id,
                card_id: opt.add_card.trim().to_string(),
                upgraded: false,
            });
        }

        // Optional relic gain.
        if !opt.add_relic.trim().is_empty()
            && catalog.relics.contains_key(opt.add_relic.trim())
            && !self.relics.iter().any(|r| r == opt.add_relic.trim())
        {
            self.relics.push(opt.add_relic.trim().to_string());
        }

        self.step_counter += 1;
        let mut rng = SplitMix64::new(self.derive_step_seed(0xE0E7_0001));

        // Optional random card upgrade(s).
        for _ in 0..opt.upgrade_random {
            let upgradeable: Vec<usize> = self
                .deck
                .iter()
                .enumerate()
                .filter(|(_, c)| {
                    !c.upgraded
                        && catalog
                            .cards
                            .get(&c.card_id)
                            .and_then(|d| d.upgrade.as_ref())
                            .is_some()
                })
                .map(|(i, _)| i)
                .collect();
            if upgradeable.is_empty() {
                break;
            }
            let idx = upgradeable[rng.next_usize_inclusive(upgradeable.len() - 1)];
            self.deck[idx].upgraded = true;
        }

        // Optional card removal (prefer removing curses or unupgraded common cards).
        if opt.remove_card && self.deck.len() > 4 {
            let curse_pos = self.deck.iter().position(|c| {
                catalog
                    .cards
                    .get(&c.card_id)
                    .is_some_and(|d| d.kind == "curse")
            });
            let pos = curse_pos.unwrap_or_else(|| rng.next_usize_inclusive(self.deck.len() - 1));
            self.deck.remove(pos);
        }

        self.active_event = None;
        if self.hp <= 0 {
            self.phase = "game_over".to_string();
        } else {
            self.phase = "map".to_string();
        }
        Ok(())
    }

    /// Transitions Act 1 -> Act 2 -> Act 3 keeping deck, relics, tokens, and HP (+20 rest heal).
    pub fn advance_to_next_act(&mut self, data_dir: &Path) -> Result<(), RunError> {
        if self.act >= 3 {
            self.phase = "victory".to_string();
            return Ok(());
        }
        let encounters = ContentCatalog::load_all_encounters(data_dir)?;
        self.act += 1;
        self.map = SpireMap::generate(self.act, self.seed, &encounters);
        self.head_node_id = None;
        self.hp = (self.hp + CAMPFIRE_HEAL_AMOUNT).min(self.max_hp);
        self.pending_reward = None;
        self.active_campfire = None;
        self.active_shop = None;
        self.active_event = None;
        self.active_encounter_id = None;
        self.active_node_kind = None;
        self.phase = "map".to_string();
        Ok(())
    }

    /// Renders an enriched JSON payload combining `RunState` with full `ContentCatalog` metadata
    /// for Godot's Spire Map, Reward, Campfire, Shop, and Event views.
    pub fn to_enriched_json(&self, catalog: &ContentCatalog) -> Value {
        let deck_views: Vec<Value> = self
            .deck
            .iter()
            .filter_map(|inst| {
                catalog
                    .cards
                    .get(&inst.card_id)
                    .map(|def| build_deck_card_json(inst, def))
            })
            .collect();

        let relic_views: Vec<Value> = self
            .relics
            .iter()
            .filter_map(|rid| {
                catalog.relics.get(rid).map(|r| {
                    json!({
                        "id": r.id,
                        "name": r.name,
                        "desc": r.desc,
                        "config_hint": r.config_hint,
                    })
                })
            })
            .collect();

        let pending_reward_json = self
            .pending_reward
            .as_ref()
            .map(|r| build_reward_json(r, catalog));
        let active_campfire_json = self
            .active_campfire
            .as_ref()
            .map(|c| build_campfire_json(c, &self.deck, catalog));
        let active_shop_json = self
            .active_shop
            .as_ref()
            .map(|s| build_shop_json(s, catalog));
        let active_event_json = self
            .active_event
            .as_ref()
            .and_then(|e| build_event_json(e, catalog));

        let active_node_payload = match self.phase.as_str() {
            "reward" => pending_reward_json.clone().unwrap_or_else(|| json!({})),
            "campfire" => active_campfire_json.clone().unwrap_or_else(|| json!({})),
            "shop" => active_shop_json.clone().unwrap_or_else(|| json!({})),
            "event" => active_event_json.clone().unwrap_or_else(|| json!({})),
            _ => json!({}),
        };

        json!({
            "schema_version": self.schema_version,
            "seed": self.seed,
            "seed_hex": format!("#{:06X}", self.seed & 0xFF_FFFF),
            "act": self.act,
            "act_title": act_title(self.act),
            "hp": self.hp,
            "max_hp": self.max_hp,
            "tokens": self.tokens,
            "pure_cli_streak": self.pure_cli_streak,
            "deck": deck_views,
            "relics": relic_views,
            "relic_ids": self.relics,
            "map": self.map,
            "head_node_id": self.head_node_id,
            "phase": self.phase,
            "active_encounter_id": self.active_encounter_id,
            "pending_reward": pending_reward_json,
            "active_campfire": active_campfire_json,
            "active_shop": active_shop_json,
            "active_event": active_event_json,
            "active_node_payload": active_node_payload,
        })
    }

    fn alloc_card_id(&mut self) -> u64 {
        let id = self.next_run_card_id;
        self.next_run_card_id += 1;
        id
    }

    fn derive_step_seed(&self, salt: u64) -> u64 {
        let mut mix = SplitMix64::new(
            self.seed
                ^ (self.act as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15)
                ^ self.step_counter.wrapping_mul(0xBF58_476D_1CE4_E5B9)
                ^ salt,
        );
        mix.next_u64()
    }

    fn finish_reward_if_complete(&mut self) {
        let done = self
            .pending_reward
            .as_ref()
            .is_some_and(|r| r.card_claimed && r.relic_claimed);
        if done {
            let is_boss = self
                .pending_reward
                .as_ref()
                .is_some_and(|r| r.is_boss_reward);
            self.pending_reward = None;
            if is_boss {
                if self.act >= 3 {
                    self.phase = "victory".to_string();
                } else {
                    self.phase = "act_clear".to_string();
                }
            } else {
                self.phase = "map".to_string();
            }
        }
    }

    fn generate_shop(&self, catalog: &ContentCatalog) -> ActiveShop {
        let mut rng = SplitMix64::new(self.derive_step_seed(0x540B_0001));
        let mut pool: Vec<&CardDef> = catalog
            .cards
            .values()
            .filter(|c| is_rewardable_card(c))
            .collect();
        pool.sort_by(|a, b| a.id.cmp(&b.id));
        rng.shuffle(&mut pool);

        let cards: Vec<ShopCardOffer> = pool
            .into_iter()
            .take(4)
            .map(|c| {
                let price = match c.rarity.as_str() {
                    "rare" => 80,
                    "uncommon" => 55,
                    _ => 40,
                };
                ShopCardOffer {
                    card_id: c.id.clone(),
                    upgraded: false,
                    price,
                    sold: false,
                }
            })
            .collect();

        let owned: HashSet<&str> = self.relics.iter().map(String::as_str).collect();
        let mut relic_pool: Vec<&RelicDef> = catalog
            .relics
            .values()
            .filter(|r| !owned.contains(r.id.as_str()))
            .collect();
        relic_pool.sort_by(|a, b| a.id.cmp(&b.id));
        rng.shuffle(&mut relic_pool);

        let relics: Vec<ShopRelicOffer> = relic_pool
            .into_iter()
            .take(2)
            .enumerate()
            .map(|(idx, r)| ShopRelicOffer {
                relic_id: r.id.clone(),
                price: if idx == 0 { 90 } else { 110 },
                sold: false,
            })
            .collect();

        ActiveShop {
            cards,
            relics,
            remove_price: SHOP_REMOVE_CARD_PRICE,
            remove_used: false,
        }
    }

    fn pick_event<'a>(&self, catalog: &'a ContentCatalog) -> &'a EventDef {
        let mut rng = SplitMix64::new(self.derive_step_seed(0xE0E7_9999));
        let matching: Vec<&EventDef> = catalog
            .events
            .iter()
            .filter(|e| e.act_min <= self.act && self.act <= e.act_max)
            .collect();
        if !matching.is_empty() {
            let idx = rng.next_usize_inclusive(matching.len() - 1);
            return matching[idx];
        }
        &catalog.events[0]
    }
}

fn load_and_validate_save_file(path: &Path) -> Result<RunState, RunError> {
    let raw = fs::read_to_string(path)?;
    let value: Value = serde_json::from_str(&raw)?;
    let version = value
        .get("schema_version")
        .and_then(Value::as_u64)
        .unwrap_or(1) as u32;
    if version > CURRENT_SAVE_SCHEMA_VERSION {
        return Err(RunError::NewerSchemaVersion {
            found: version,
            supported: CURRENT_SAVE_SCHEMA_VERSION,
        });
    }
    let state: RunState = serde_json::from_value(value)?;
    Ok(state)
}

fn is_rewardable_card(c: &CardDef) -> bool {
    !c.unplayable
        && c.kind != "curse"
        && c.rarity != "curse"
        && c.rarity != "special"
        && c.id != "init_repo"
}

fn generate_reward_cards(
    catalog: &ContentCatalog,
    rng: &mut SplitMix64,
    high_tier: bool,
) -> Vec<RewardCardChoice> {
    let mut pool: Vec<&CardDef> = catalog
        .cards
        .values()
        .filter(|c| is_rewardable_card(c))
        .collect();
    pool.sort_by(|a, b| a.id.cmp(&b.id));

    let mut chosen = Vec::new();
    let mut used_ids: HashSet<String> = HashSet::new();

    for _ in 0..3 {
        let candidates: Vec<&CardDef> = pool
            .iter()
            .copied()
            .filter(|c| !used_ids.contains(&c.id))
            .collect();
        if candidates.is_empty() {
            break;
        }
        // Weighted pick: elites/bosses favor uncommon & rare cards.
        let mut weighted: Vec<&CardDef> = Vec::new();
        for c in candidates {
            let weight = match (c.rarity.as_str(), high_tier) {
                ("rare", true) => 4,
                ("uncommon", true) => 4,
                ("common", true) => 2,
                ("rare", false) => 2,
                ("uncommon", false) => 3,
                _ => 4,
            };
            for _ in 0..weight {
                weighted.push(c);
            }
        }
        let pick = weighted[rng.next_usize_inclusive(weighted.len() - 1)];
        let upgraded = high_tier && pick.upgrade.is_some() && rng.next_usize_inclusive(2) == 0;
        used_ids.insert(pick.id.clone());
        chosen.push(RewardCardChoice {
            card_id: pick.id.clone(),
            upgraded,
        });
    }
    chosen
}

fn pick_unowned_relic(
    catalog: &ContentCatalog,
    owned: &[String],
    rng: &mut SplitMix64,
) -> Option<String> {
    let owned_set: HashSet<&str> = owned.iter().map(String::as_str).collect();
    let mut pool: Vec<&String> = catalog
        .relics
        .keys()
        .filter(|id| !owned_set.contains(id.as_str()))
        .collect();
    pool.sort();
    if pool.is_empty() {
        return None;
    }
    let idx = rng.next_usize_inclusive(pool.len() - 1);
    Some(pool[idx].clone())
}

fn build_deck_card_json(inst: &RunCardInstance, def: &CardDef) -> Value {
    let (name, cost, cmd, desc) = if inst.upgraded
        && let Some(up) = &def.upgrade
    {
        (
            up.name.clone(),
            up.cost,
            up.command_template.clone(),
            up.description.clone(),
        )
    } else {
        (
            def.name.clone(),
            def.cost,
            def.command_template.clone(),
            def.description.clone(),
        )
    };
    let can_upgrade = !inst.upgraded && def.upgrade.is_some();
    let (up_name, up_cost, up_desc) = match &def.upgrade {
        Some(up) => (up.name.clone(), up.cost, up.description.clone()),
        None => (String::new(), def.cost, String::new()),
    };

    json!({
        "instance_id": inst.run_card_id,
        "run_card_id": inst.run_card_id,
        "card_id": inst.card_id,
        "name": name,
        "kind": def.kind,
        "rarity": def.rarity,
        "cost": cost,
        "command_template": cmd,
        "description": desc,
        "upgraded": inst.upgraded,
        "can_upgrade": can_upgrade,
        "upgrade_name": up_name,
        "upgrade_cost": up_cost,
        "upgrade_description": up_desc,
    })
}

fn build_reward_json(reward: &PendingReward, catalog: &ContentCatalog) -> Value {
    let reward_cards: Vec<Value> = reward
        .card_choices
        .iter()
        .filter_map(|ch| {
            let def = catalog.cards.get(&ch.card_id)?;
            let (name, cost, cmd, desc) = if ch.upgraded
                && let Some(up) = &def.upgrade
            {
                (&up.name, up.cost, &up.command_template, &up.description)
            } else {
                (&def.name, def.cost, &def.command_template, &def.description)
            };
            Some(json!({
                "card_id": def.id,
                "name": name,
                "kind": def.kind,
                "rarity": def.rarity,
                "cost": cost,
                "command_template": cmd,
                "description": desc,
                "upgraded": ch.upgraded,
            }))
        })
        .collect();

    let reward_relic = reward
        .relic_choice
        .as_deref()
        .and_then(|rid| catalog.relics.get(rid))
        .map(|r| {
            json!({
                "id": r.id,
                "name": r.name,
                "desc": r.desc,
                "config_hint": r.config_hint,
            })
        });

    json!({
        "tokens_earned": reward.tokens_earned,
        "tokens_gained": reward.tokens_earned,
        "pure_cli_master": reward.pure_cli_master,
        "pure_cli_bonus_upgrade": reward.pure_cli_bonus_upgrade,
        "pure_cli_upgraded_card": reward.pure_cli_upgraded_card,
        "reward_cards": reward_cards,
        "card_choices": reward_cards,
        "card_claimed": reward.card_claimed,
        "reward_relic": reward_relic,
        "relic_choice": reward_relic,
        "relic_claimed": reward.relic_claimed,
        "is_boss_reward": reward.is_boss_reward,
    })
}

fn build_campfire_json(
    campfire: &ActiveCampfire,
    deck: &[RunCardInstance],
    catalog: &ContentCatalog,
) -> Value {
    let all_cards: Vec<Value> = deck
        .iter()
        .filter_map(|inst| {
            catalog
                .cards
                .get(&inst.card_id)
                .map(|def| build_deck_card_json(inst, def))
        })
        .collect();

    let upgradeable: Vec<Value> = deck
        .iter()
        .filter_map(|inst| {
            let def = catalog.cards.get(&inst.card_id)?;
            if !inst.upgraded && def.upgrade.is_some() {
                Some(build_deck_card_json(inst, def))
            } else {
                None
            }
        })
        .collect();

    json!({
        "heal_amount": campfire.heal_amount,
        "campfire_cards": all_cards,
        "upgradeable_cards": upgradeable,
        "removable_cards": all_cards,
        "used": campfire.used,
        "last_action_summary": campfire.last_action_summary,
    })
}

fn build_shop_json(shop: &ActiveShop, catalog: &ContentCatalog) -> Value {
    let shop_cards: Vec<Value> = shop
        .cards
        .iter()
        .filter_map(|offer| {
            let def = catalog.cards.get(&offer.card_id)?;
            Some(json!({
                "card_id": def.id,
                "name": def.name,
                "kind": def.kind,
                "rarity": def.rarity,
                "cost": def.cost,
                "command_template": def.command_template,
                "description": def.description,
                "price": offer.price,
                "sold": offer.sold,
            }))
        })
        .collect();

    let shop_relics: Vec<Value> = shop
        .relics
        .iter()
        .filter_map(|offer| {
            let r = catalog.relics.get(&offer.relic_id)?;
            Some(json!({
                "id": r.id,
                "relic_id": r.id,
                "name": r.name,
                "desc": r.desc,
                "config_hint": r.config_hint,
                "price": offer.price,
                "sold": offer.sold,
            }))
        })
        .collect();

    json!({
        "shop_cards": shop_cards,
        "cards": shop_cards,
        "shop_relics": shop_relics,
        "relics": shop_relics,
        "remove_price": shop.remove_price,
        "remove_card_price": shop.remove_price,
        "remove_used": shop.remove_used,
        "remove_card_used": shop.remove_used,
    })
}

fn build_event_json(active: &ActiveEvent, catalog: &ContentCatalog) -> Option<Value> {
    let def = catalog.event(&active.event_id)?;
    let options: Vec<Value> = def
        .options
        .iter()
        .map(|o| {
            json!({
                "id": o.id,
                "label": o.label,
                "preview": o.hint,
                "hint": o.hint,
                "hp_delta": o.hp_delta,
                "token_delta": o.token_delta,
                "add_card": o.add_card,
                "add_relic": o.add_relic,
                "upgrade_random": o.upgrade_random,
                "remove_card": o.remove_card,
            })
        })
        .collect();

    Some(json!({
        "id": def.id,
        "title": def.title,
        "subtitle": def.subtitle,
        "prompt": def.description,
        "description": def.description,
        "options": options,
        "resolved": active.resolved,
        "resolution_summary": active.resolution_summary,
    }))
}
