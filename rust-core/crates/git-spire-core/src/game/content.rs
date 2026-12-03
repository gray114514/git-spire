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
    pub ui_interceptor: String,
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
pub struct EventOptionDef {
    pub id: String,
    pub label: String,
    #[serde(default)]
    pub hint: String,
    #[serde(default)]
    pub hp_delta: i32,
    #[serde(default)]
    pub token_delta: i32,
    #[serde(default)]
    pub add_card: String,
    #[serde(default)]
    pub add_relic: String,
    #[serde(default)]
    pub upgrade_random: u32,
    #[serde(default)]
    pub remove_card: bool,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct EventDef {
    pub id: String,
    #[serde(default = "default_act_min")]
    pub act_min: u32,
    #[serde(default = "default_act_max")]
    pub act_max: u32,
    pub title: String,
    #[serde(default)]
    pub subtitle: String,
    pub description: String,
    #[serde(default)]
    pub options: Vec<EventOptionDef>,
}

#[derive(Debug, Clone, Deserialize)]
struct EventsFile {
    event: Vec<EventDef>,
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
    #[serde(default)]
    pub post_clone_script: String,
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
    FileStaged {
        #[serde(default = "default_yours")]
        repo: String,
        path: String,
    },
    FileClean {
        #[serde(default = "default_yours")]
        repo: String,
        path: String,
    },
    StashCountAtLeast {
        #[serde(default = "default_yours")]
        repo: String,
        min_count: usize,
    },
    CommitCountAtLeast {
        #[serde(default = "default_yours")]
        repo: String,
        #[serde(default)]
        branch: Option<String>,
        min_commits: usize,
    },
    CommitMessageContains {
        #[serde(default = "default_yours")]
        repo: String,
        #[serde(default)]
        branch: Option<String>,
        substring: String,
    },
    NoUntrackedFiles {
        #[serde(default = "default_yours")]
        repo: String,
    },
    BranchMergedInto {
        #[serde(default = "default_yours")]
        repo: String,
        branch: String,
        into: String,
    },
    HeadDetached {
        #[serde(default = "default_yours")]
        repo: String,
        #[serde(default = "default_true")]
        expected: bool,
    },
    FileNotInIndex {
        #[serde(default = "default_yours")]
        repo: String,
        path: String,
    },
    CommitParentCountAtLeast {
        #[serde(default = "default_yours")]
        repo: String,
        #[serde(default = "default_main_branch")]
        branch: String,
        min_parents: u32,
    },
    RefEqualsRef {
        #[serde(default = "default_yours")]
        repo: String,
        ref_a: String,
        ref_b: String,
    },
    BranchIsAncestorOf {
        #[serde(default = "default_yours")]
        repo: String,
        ancestor: String,
        descendant: String,
    },
    FileIgnored {
        #[serde(default = "default_yours")]
        repo: String,
        path: String,
    },
    FileNotExists {
        #[serde(default = "default_yours")]
        repo: String,
        path: String,
    },
    RemoteContainsMessage {
        #[serde(default = "default_origin")]
        repo: String,
        #[serde(default = "default_main_branch")]
        branch: String,
        substring: String,
    },
    CommitMessageNotInHistory {
        #[serde(default = "default_yours")]
        repo: String,
        #[serde(default = "default_main_branch")]
        branch: String,
        substring: String,
    },
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct WinConditionDef {
    pub label: String,
    pub check: WinConditionCheck,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct TutorialMeta {
    pub lesson_number: u32,
    pub total_lessons: u32,
    #[serde(default)]
    pub next_encounter_id: String,
    #[serde(default)]
    pub concept_badge: String,
    #[serde(default)]
    pub concept_title: String,
    #[serde(default)]
    pub why_play_cards: String,
    #[serde(default)]
    pub command_explained: String,
    #[serde(default)]
    pub watch_for: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PuzzleMeta {
    #[serde(default)]
    pub chapter: u32,
    #[serde(default)]
    pub order_in_chapter: u32,
    #[serde(default)]
    pub next_case_id: String,
    #[serde(default = "default_par_steps")]
    pub par_steps: u32,
    #[serde(default = "default_true")]
    pub tool_mode: bool,
    #[serde(default)]
    pub open_source_origin: String,
    #[serde(default)]
    pub real_world_story: String,
    #[serde(default)]
    pub source_url: String,
    #[serde(default)]
    pub branch_protections: Vec<String>,
    #[serde(default)]
    pub trap_rules: Vec<String>,
    #[serde(default)]
    pub concepts: Vec<String>,
}

impl Default for PuzzleMeta {
    fn default() -> Self {
        Self {
            chapter: 0,
            order_in_chapter: 0,
            next_case_id: String::new(),
            par_steps: default_par_steps(),
            tool_mode: true,
            open_source_origin: String::new(),
            real_world_story: String::new(),
            source_url: String::new(),
            branch_protections: Vec::new(),
            trap_rules: Vec::new(),
            concepts: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrapAlert {
    pub id: String,
    pub title: String,
    pub explanation: String,
    pub suggested_fix: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct EncounterDef {
    pub meta: EncounterMeta,
    #[serde(default)]
    pub tutorial: Option<TutorialMeta>,
    #[serde(default)]
    pub puzzle: Option<PuzzleMeta>,
    pub repos: BTreeMap<String, RepoSetupDef>,
    #[serde(default)]
    pub enemy_turns: Vec<EnemyTurnDef>,
    #[serde(default)]
    pub win_conditions: Vec<WinConditionDef>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EncounterSummary {
    pub id: String,
    pub act: u32,
    pub floor: u32,
    pub kind: String,
    pub title: String,
    pub enemy_name: String,
    pub par_turns: u32,
}

#[derive(Debug, Clone)]
pub struct ContentCatalog {
    pub cards: BTreeMap<String, CardDef>,
    pub relics: BTreeMap<String, RelicDef>,
    pub events: Vec<EventDef>,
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

        let events_path = data_dir.join("events.toml");
        let events = if events_path.exists() {
            let events_raw = fs::read_to_string(&events_path)
                .map_err(|e| ContentError::Io(events_path.display().to_string(), e))?;
            let events_file: EventsFile = toml::from_str(&events_raw)
                .map_err(|e| ContentError::Toml(events_path.display().to_string(), e))?;
            events_file.event
        } else {
            default_fallback_events()
        };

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

        Ok(Self {
            cards,
            relics,
            events,
        })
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

    /// Scans `data_dir/encounters/*.toml` in deterministic lexicographical order.
    pub fn load_all_encounters(data_dir: &Path) -> Result<Vec<EncounterDef>, ContentError> {
        let enc_dir = data_dir.join("encounters");
        let mut paths = Vec::new();
        if enc_dir.exists() {
            let entries = fs::read_dir(&enc_dir)
                .map_err(|e| ContentError::Io(enc_dir.display().to_string(), e))?;
            for entry in entries {
                let entry = entry.map_err(|e| ContentError::Io(enc_dir.display().to_string(), e))?;
                let path = entry.path();
                if path.extension().and_then(|s| s.to_str()) == Some("toml") {
                    paths.push(path);
                }
            }
        }
        paths.sort();
        let mut out = Vec::with_capacity(paths.len());
        for path in paths {
            let raw = fs::read_to_string(&path)
                .map_err(|e| ContentError::Io(path.display().to_string(), e))?;
            let def: EncounterDef = toml::from_str(&raw)
                .map_err(|e| ContentError::Toml(path.display().to_string(), e))?;
            out.push(def);
        }
        Ok(out)
    }

    /// Loads a single puzzle case TOML from `data_dir/puzzles/{case_id}.toml`.
    pub fn load_puzzle_case(data_dir: &Path, case_id: &str) -> Result<EncounterDef, ContentError> {
        let path = data_dir.join("puzzles").join(format!("{case_id}.toml"));
        let raw = fs::read_to_string(&path)
            .map_err(|e| ContentError::Io(path.display().to_string(), e))?;
        let def: EncounterDef = toml::from_str(&raw)
            .map_err(|e| ContentError::Toml(path.display().to_string(), e))?;
        Ok(def)
    }

    /// Scans `data_dir/puzzles/*.toml` sorted by `(chapter, order_in_chapter, id)`.
    pub fn load_all_puzzles(data_dir: &Path) -> Result<Vec<EncounterDef>, ContentError> {
        let puzzle_dir = data_dir.join("puzzles");
        let mut paths = Vec::new();
        if puzzle_dir.exists() {
            let entries = fs::read_dir(&puzzle_dir)
                .map_err(|e| ContentError::Io(puzzle_dir.display().to_string(), e))?;
            for entry in entries {
                let entry =
                    entry.map_err(|e| ContentError::Io(puzzle_dir.display().to_string(), e))?;
                let path = entry.path();
                if path.extension().and_then(|s| s.to_str()) == Some("toml") {
                    paths.push(path);
                }
            }
        }
        paths.sort();
        let mut out = Vec::with_capacity(paths.len());
        for path in paths {
            let raw = fs::read_to_string(&path)
                .map_err(|e| ContentError::Io(path.display().to_string(), e))?;
            let def: EncounterDef = toml::from_str(&raw)
                .map_err(|e| ContentError::Toml(path.display().to_string(), e))?;
            out.push(def);
        }
        out.sort_by(|a, b| {
            let pa = a.puzzle.as_ref();
            let pb = b.puzzle.as_ref();
            let ca = pa.map(|p| p.chapter).unwrap_or(u32::MAX);
            let cb = pb.map(|p| p.chapter).unwrap_or(u32::MAX);
            let oa = pa.map(|p| p.order_in_chapter).unwrap_or(u32::MAX);
            let ob = pb.map(|p| p.order_in_chapter).unwrap_or(u32::MAX);
            ca.cmp(&cb)
                .then_with(|| oa.cmp(&ob))
                .then_with(|| a.meta.id.cmp(&b.meta.id))
        });
        Ok(out)
    }

    /// Lists compact metadata summaries for every authored encounter across Acts 1–3,
    /// sorted by `(act, floor, id)`.
    pub fn list_all_encounters(data_dir: &Path) -> Result<Vec<EncounterSummary>, ContentError> {
        let mut encounters = Self::load_all_encounters(data_dir)?;
        encounters.sort_by(|a, b| {
            a.meta
                .act
                .cmp(&b.meta.act)
                .then_with(|| a.meta.floor.cmp(&b.meta.floor))
                .then_with(|| a.meta.id.cmp(&b.meta.id))
        });
        Ok(encounters
            .into_iter()
            .map(|e| EncounterSummary {
                id: e.meta.id,
                act: e.meta.act,
                floor: e.meta.floor,
                kind: e.meta.kind,
                title: e.meta.title,
                enemy_name: e.meta.enemy_name,
                par_turns: e.meta.par_turns,
            })
            .collect())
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

    pub fn event(&self, id: &str) -> Option<&EventDef> {
        self.events.iter().find(|e| e.id == id)
    }
}

fn default_fallback_events() -> Vec<EventDef> {
    vec![
        EventDef {
            id: "legacy_checkout_scroll".to_string(),
            act_min: 1,
            act_max: 3,
            title: "遗留 checkout 卷轴".to_string(),
            subtitle: "现代 Git 命令迁移抉择".to_string(),
            description: "发现一份旧时代的 git checkout 笔记。重构为现代工作流可强化一张卡牌，或归档换取代币。".to_string(),
            options: vec![
                EventOptionDef {
                    id: "modernize_upgrade".to_string(),
                    label: "重构升级（随机升级 1 张卡牌）".to_string(),
                    hint: "强化卡组中一张未升级卡牌".to_string(),
                    hp_delta: 0,
                    token_delta: 0,
                    add_card: String::new(),
                    add_relic: String::new(),
                    upgrade_random: 1,
                    remove_card: false,
                },
                EventOptionDef {
                    id: "archive_sell".to_string(),
                    label: "打包归档（+60 代币）".to_string(),
                    hint: "扩充商店配置预算".to_string(),
                    hp_delta: 0,
                    token_delta: 60,
                    add_card: String::new(),
                    add_relic: String::new(),
                    upgrade_random: 0,
                    remove_card: false,
                },
            ],
        },
        EventDef {
            id: "monorepo_gc_cleanup".to_string(),
            act_min: 1,
            act_max: 3,
            title: "Monorepo 垃圾回收站".to_string(),
            subtitle: "git gc --prune=now".to_string(),
            description: "压缩对象库可精简卡组并恢复仓库稳定度。".to_string(),
            options: vec![
                EventOptionDef {
                    id: "prune_and_heal".to_string(),
                    label: "深度瘦身（移除 1 张牌，+12 稳定度）".to_string(),
                    hint: "精简卡组循环".to_string(),
                    hp_delta: 12,
                    token_delta: 0,
                    add_card: String::new(),
                    add_relic: String::new(),
                    upgrade_random: 0,
                    remove_card: true,
                },
                EventOptionDef {
                    id: "full_rest".to_string(),
                    label: "静默维护（+20 稳定度）".to_string(),
                    hint: "恢复仓库健康度".to_string(),
                    hp_delta: 20,
                    token_delta: 0,
                    add_card: String::new(),
                    add_relic: String::new(),
                    upgrade_random: 0,
                    remove_card: false,
                },
            ],
        },
    ]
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

fn default_main_branch() -> String {
    "main".to_string()
}

fn default_par_steps() -> u32 {
    3
}

fn default_true() -> bool {
    true
}

fn default_act_min() -> u32 {
    1
}

fn default_act_max() -> u32 {
    3
}
