use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::game::content::{ContentCatalog, ContentError};

pub const PUZZLE_PROGRESS_SCHEMA_VERSION: u32 = 1;
pub const PUZZLE_PROGRESS_FILENAME: &str = "puzzle_progress_v1.json";

#[derive(Debug, Error)]
pub enum PuzzleStoreError {
    #[error("content error: {0}")]
    Content(#[from] ContentError),
    #[error("puzzle store I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("puzzle store JSON error: {0}")]
    Json(#[from] serde_json::Error),
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct PuzzleCaseProgress {
    #[serde(default)]
    pub completed: bool,
    #[serde(default)]
    pub best_stars: u32,
    #[serde(default)]
    pub best_steps: u32,
    #[serde(default)]
    pub pure_cli_cleared: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PuzzleProgressStore {
    #[serde(default = "default_schema_version")]
    pub schema_version: u32,
    #[serde(default)]
    pub cases: BTreeMap<String, PuzzleCaseProgress>,
}

impl Default for PuzzleProgressStore {
    fn default() -> Self {
        Self {
            schema_version: PUZZLE_PROGRESS_SCHEMA_VERSION,
            cases: BTreeMap::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PuzzleCaseSummary {
    pub id: String,
    pub chapter: u32,
    pub order: u32,
    pub title: String,
    pub open_source_origin: String,
    pub par_steps: u32,
    pub concepts: Vec<String>,
    pub completed: bool,
    pub best_stars: u32,
    pub best_steps: u32,
    pub pure_cli_cleared: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PuzzleChapterView {
    pub chapter: u32,
    pub title: String,
    pub subtitle: String,
    pub cases: Vec<PuzzleCaseSummary>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PuzzleChaptersCatalog {
    pub total_cases: usize,
    pub completed_cases: usize,
    pub total_stars: u32,
    pub max_stars: u32,
    pub chapters: Vec<PuzzleChapterView>,
}

impl PuzzleProgressStore {
    pub fn load_or_default(save_dir: &Path) -> Self {
        let primary = save_dir.join(PUZZLE_PROGRESS_FILENAME);
        let backup = backup_path(&primary);
        if let Ok(store) = read_store_file(&primary) {
            return store;
        }
        if let Ok(store) = read_store_file(&backup) {
            return store;
        }
        Self::default()
    }

    pub fn save_atomic(&self, save_dir: &Path) -> Result<PathBuf, PuzzleStoreError> {
        fs::create_dir_all(save_dir)?;
        let target = save_dir.join(PUZZLE_PROGRESS_FILENAME);
        let tmp = save_dir.join(format!("{PUZZLE_PROGRESS_FILENAME}.tmp"));
        let bak = backup_path(&target);

        let payload = serde_json::to_vec_pretty(self)?;
        {
            let mut f = File::create(&tmp)?;
            f.write_all(&payload)?;
            f.sync_all()?;
        }

        if target.exists() {
            let _ = fs::copy(&target, &bak);
        }
        fs::rename(&tmp, &target)?;
        Ok(target)
    }

    pub fn record_clear(
        &mut self,
        case_id: &str,
        steps: u32,
        stars: u32,
        pure_cli: bool,
    ) -> &PuzzleCaseProgress {
        let clamped_stars = stars.clamp(1, 3);
        let entry = self.cases.entry(case_id.to_string()).or_default();
        entry.completed = true;
        if clamped_stars > entry.best_stars {
            entry.best_stars = clamped_stars;
        }
        if steps > 0 && (entry.best_steps == 0 || steps < entry.best_steps) {
            entry.best_steps = steps;
        }
        if pure_cli {
            entry.pure_cli_cleared = true;
        }
        entry
    }
}

/// Computes the 1–3 star rating for a completed puzzle given `steps_taken` and `par_steps`.
pub fn compute_star_rating(steps_taken: u32, par_steps: u32) -> u32 {
    let effective_par = par_steps.max(1);
    if steps_taken <= effective_par {
        3
    } else if steps_taken <= effective_par.saturating_add(2) {
        2
    } else {
        1
    }
}

pub fn chapter_header(chapter: u32) -> (&'static str, &'static str) {
    match chapter {
        1 => (
            "第 1 章 · 三区、忽略与分支直觉",
            "Working Tree · Index · HEAD · .gitignore · Branch",
        ),
        2 => (
            "第 2 章 · 全策略合并与冲突解剖",
            "FF-Only · No-FF · Squash · 3-Way Conflict · -s/-X ours · Octopus",
        ),
        3 => (
            "第 3 章 · GitHub 多分支协作与同步",
            "Fetch/Pull · Force-with-Lease · Fork Triangle · Cherry-Pick · Update-Refs · Rebase --onto",
        ),
        4 => (
            "第 4 章 · 开源史诗级故障救援",
            "Revert Merge · Rerere · Reflog · Bisect --first-parent · Worktree · Secret Purge",
        ),
        _ => ("扩展章节 · 开源实战谜题", "Git & GitHub Real-World Cases"),
    }
}

/// Scans `data_dir/puzzles/*.toml`, joins with `save_dir/puzzle_progress_v1.json`, and returns
/// the structured 4-chapter catalog ready for serialization.
pub fn build_puzzle_chapters_catalog(
    data_dir: &Path,
    save_dir: &Path,
) -> Result<PuzzleChaptersCatalog, PuzzleStoreError> {
    let puzzles = ContentCatalog::load_all_puzzles(data_dir)?;
    let store = PuzzleProgressStore::load_or_default(save_dir);

    let mut grouped: BTreeMap<u32, Vec<PuzzleCaseSummary>> = BTreeMap::new();
    let mut completed_cases = 0usize;
    let mut total_stars = 0u32;

    for enc in &puzzles {
        let meta = enc.puzzle.as_ref();
        let chapter = meta.map(|p| p.chapter).unwrap_or(1);
        let order = meta.map(|p| p.order_in_chapter).unwrap_or(enc.meta.floor);
        let par_steps = meta.map(|p| p.par_steps).unwrap_or(enc.meta.par_turns);
        let open_source_origin = meta
            .map(|p| p.open_source_origin.clone())
            .unwrap_or_default();
        let concepts = meta.map(|p| p.concepts.clone()).unwrap_or_default();
        let progress = store.cases.get(&enc.meta.id).cloned().unwrap_or_default();

        if progress.completed {
            completed_cases += 1;
        }
        total_stars += progress.best_stars;

        grouped.entry(chapter).or_default().push(PuzzleCaseSummary {
            id: enc.meta.id.clone(),
            chapter,
            order,
            title: enc.meta.title.clone(),
            open_source_origin,
            par_steps,
            concepts,
            completed: progress.completed,
            best_stars: progress.best_stars,
            best_steps: progress.best_steps,
            pure_cli_cleared: progress.pure_cli_cleared,
        });
    }

    let mut chapters = Vec::with_capacity(grouped.len());
    for (chapter_num, mut cases) in grouped {
        cases.sort_by(|a, b| a.order.cmp(&b.order).then_with(|| a.id.cmp(&b.id)));
        let (title, subtitle) = chapter_header(chapter_num);
        chapters.push(PuzzleChapterView {
            chapter: chapter_num,
            title: title.to_string(),
            subtitle: subtitle.to_string(),
            cases,
        });
    }

    let total_cases = puzzles.len();
    let max_stars = (total_cases as u32) * 3;

    Ok(PuzzleChaptersCatalog {
        total_cases,
        completed_cases,
        total_stars,
        max_stars,
        chapters,
    })
}

/// Atomically records a puzzle clear in `save_dir/puzzle_progress_v1.json` and returns the updated store.
pub fn record_puzzle_clear_atomic(
    save_dir: &Path,
    case_id: &str,
    steps: u32,
    stars: u32,
    pure_cli: bool,
) -> Result<PuzzleProgressStore, PuzzleStoreError> {
    let mut store = PuzzleProgressStore::load_or_default(save_dir);
    store.record_clear(case_id, steps, stars, pure_cli);
    store.save_atomic(save_dir)?;
    Ok(store)
}

fn read_store_file(path: &Path) -> Result<PuzzleProgressStore, PuzzleStoreError> {
    let raw = fs::read_to_string(path)?;
    let parsed: PuzzleProgressStore = serde_json::from_str(&raw)?;
    Ok(parsed)
}

fn backup_path(target: &Path) -> PathBuf {
    let name = target
        .file_name()
        .map(|n| format!("{}.bak", n.to_string_lossy()))
        .unwrap_or_else(|| format!("{PUZZLE_PROGRESS_FILENAME}.bak"));
    target.with_file_name(name)
}

fn default_schema_version() -> u32 {
    PUZZLE_PROGRESS_SCHEMA_VERSION
}
