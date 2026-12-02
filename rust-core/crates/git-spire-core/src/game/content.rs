use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum ContentError {
    #[error("failed to read content file {0}: {1}")]
    Io(String, #[source] std::io::Error),
    #[error("failed to parse TOML file {0}: {1}")]
    Toml(String, #[source] toml::de::Error),
    #[error("missing card definition '{0}'")]
    MissingCard(String),
    #[error("missing relic definition '{0}'")]
    MissingRelic(String),
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct CardUpgradeDef {
    pub name: String,
    pub cost: u32,
    pub command_template: String,
    pub description: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct CardDef {
    pub id: String,
    pub name: String,
    /// `"attack" | "skill" | "power" | "curse"`
    pub kind: String,
    #[serde(default = "default_rarity")]
    pub rarity: String,
    #[serde(default)]
    pub cost: u32,
    pub command_template: String,
    #[serde(default)]
    pub target_types: Vec<String>,
    #[serde(default = "default_none")]
    pub preview_mode: String,
    #[serde(default)]
    pub retain: bool,
    #[serde(default)]
    pub exhaust: bool,
    #[serde(default)]
    pub unplayable: bool,
    pub description: String,
    #[serde(default)]
    pub upgrade: Option<CardUpgradeDef>,
}

#[derive(Debug, Clone, Deserialize)]
struct CardsFile {
    card: Vec<CardDef>,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct RelicDef {
    pub id: String,
    pub name: String,
    pub config_hint: String,
    pub desc: String,
}

#[derive(Debug, Clone, Deserialize)]
struct RelicsFile {
    relic: Vec<RelicDef>,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct EncounterMeta {
    pub id: String,
    pub act: u32,
    #[serde(default = "default_floor")]
    pub floor: u32,
    pub kind: String,
    pub title: String,
    pub enemy_name: String,
    #[serde(default)]
    pub enemy_dialogue: String,
    #[serde(default = "default_par_turns")]
    pub par_turns: u32,
    #[serde(default = "default_max_hp")]
    pub max_hp: i32,
    #[serde(default = "default_max_ap")]
    pub max_ap: u32,
    #[serde(default)]
    pub starter_deck: Vec<String>,
    #[serde(default)]
    pub starting_relics: Vec<String>,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct RepoSetupDef {
    #[serde(default)]
    pub clone_from: Option<String>,
    #[serde(default)]
    pub init_script: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct EnemyTurnDef {
    pub turn: u32,
    pub intent_title: String,
    pub intent_desc: String,
    #[serde(default)]
    pub dialogue: String,
    #[serde(default)]
    pub damage_if_unhandled: i32,
    #[serde(default = "default_origin")]
    pub repo: String,
    #[serde(default)]
    pub script: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum WinConditionCheck {
    RefExists {
        #[serde(default = "default_yours")]
        repo: String,
        #[serde(alias = "ref")]
        ref_name: String,
    },
    RefMatchesRemote {
        #[serde(default = "default_yours")]
        repo: String,
        #[serde(alias = "ref")]
        ref_name: String,
        #[serde(default = "default_origin")]
        remote_repo: String,
        #[serde(default = "default_main_ref")]
        remote_ref: String,
        #[serde(default)]
        require_ahead_of: Option<String>,
    },
    IsLinearDescendant {
        #[serde(default = "default_yours")]
        repo: String,
        branch: String,
        ancestor: String,
        #[serde(default)]
        clean_worktree: bool,
        #[serde(default = "default_true")]
        no_conflicts: bool,
        #[serde(default = "default_true")]
        no_in_progress_op: bool,
    },
    BranchExists {
        #[serde(default = "default_yours")]
        repo: String,
        branch: String,
    },
    CleanWorktree {
        #[serde(default = "default_yours")]
        repo: String,
    },
    CommitCountOnBranch {
        #[serde(default = "default_yours")]
        repo: String,
        branch: String,
        min_commits: usize,
        #[serde(default)]
        max_commits: Option<usize>,
    },
    NoFileMatching {
        #[serde(default = "default_yours")]
        repo: String,
        pattern: String,
    },
    HeadOnBranch {
        #[serde(default = "default_yours")]
        repo: String,
        branch: String,
    },
    TagExists {
        #[serde(default = "default_yours")]
        repo: String,
        tag: String,
    },
    FileContains {
        #[serde(default = "default_yours")]
        repo: String,
        path: String,
        substring: String,
    },
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct WinConditionDef {
    pub label: String,
    pub check: WinConditionCheck,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct EncounterDef {
    pub meta: EncounterMeta,
    pub repos: BTreeMap<String, RepoSetupDef>,
    #[serde(default)]
    pub enemy_turns: Vec<EnemyTurnDef>,
    #[serde(default)]
    pub win_conditions: Vec<WinConditionDef>,
}

#[derive(Debug, Clone)]
pub struct ContentCatalog {
    pub cards: BTreeMap<String, CardDef>,
    pub relics: BTreeMap<String, RelicDef>,
}

impl ContentCatalog {
    pub fn load_from_dir(data_dir: &Path) -> Result<Self, ContentError> {
        let cards_path = data_dir.join("cards.toml");
        let cards_raw = fs::read_to_string(&cards_path)
            .map_err(|e| ContentError::Io(cards_path.display().to_string(), e))?;
        let cards_file: CardsFile = toml::from_str(&cards_raw)
            .map_err(|e| ContentError::Toml(cards_path.display().to_string(), e))?;

        let relics_path = data_dir.join("relics.toml");
        let relics_raw = fs::read_to_string(&relics_path)
            .map_err(|e| ContentError::Io(relics_path.display().to_string(), e))?;
        let relics_file: RelicsFile = toml::from_str(&relics_raw)
            .map_err(|e| ContentError::Toml(relics_path.display().to_string(), e))?;

        let cards = cards_file
            .card
            .into_iter()
            .map(|c| (c.id.clone(), c))
            .collect();
        let relics = relics_file
            .relic
            .into_iter()
            .map(|r| (r.id.clone(), r))
            .collect();

        Ok(Self { cards, relics })
    }

    pub fn load_encounter(data_dir: &Path, encounter_id: &str) -> Result<EncounterDef, ContentError> {
        let path = data_dir
            .join("encounters")
            .join(format!("{encounter_id}.toml"));
        let raw = fs::read_to_string(&path)
            .map_err(|e| ContentError::Io(path.display().to_string(), e))?;
        let def: EncounterDef = toml::from_str(&raw)
            .map_err(|e| ContentError::Toml(path.display().to_string(), e))?;
        Ok(def)
    }

    pub fn card(&self, id: &str) -> Result<&CardDef, ContentError> {
        self.cards
            .get(id)
            .ok_or_else(|| ContentError::MissingCard(id.to_string()))
    }

    pub fn relic(&self, id: &str) -> Result<&RelicDef, ContentError> {
        self.relics
            .get(id)
            .ok_or_else(|| ContentError::MissingRelic(id.to_string()))
    }
}

fn default_rarity() -> String {
    "common".to_string()
}

fn default_none() -> String {
    "none".to_string()
}

fn default_floor() -> u32 {
    1
}

fn default_par_turns() -> u32 {
    4
}

fn default_max_hp() -> i32 {
    80
}

fn default_max_ap() -> u32 {
    3
}

fn default_origin() -> String {
    "origin".to_string()
}

fn default_yours() -> String {
    "yours".to_string()
}

fn default_main_ref() -> String {
    "refs/heads/main".to_string()
}

fn default_true() -> bool {
    true
}
