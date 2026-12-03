use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::game::content::{
    ContentCatalog, EncounterDef, EncounterMeta, RepoSetupDef,
};

#[derive(Debug, Error)]
pub enum WorkshopError {
    #[error("workshop path '{0}' does not exist or is not a .toml file")]
    InvalidTomlPath(String),
    #[error("failed to read workshop file '{0}': {1}")]
    Io(String, #[source] std::io::Error),
    #[error("failed to parse workshop encounter '{0}': {1}")]
    Toml(String, #[source] toml::de::Error),
    #[error("workshop encounter '{0}' is invalid: {1}")]
    Validation(String, String),
}

#[derive(Debug, Clone, Deserialize)]
struct PackManifest {
    #[serde(default)]
    id: String,
    #[serde(default)]
    title: String,
    #[serde(default)]
    author: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkshopEncounterEntry {
    pub id: String,
    pub title: String,
    pub act: u32,
    pub kind: String,
    pub enemy_name: String,
    pub par_turns: u32,
    pub toml_path: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkshopPackSummary {
    pub id: String,
    pub title: String,
    pub author: String,
    pub encounter_count: usize,
    pub encounter_ids: Vec<String>,
    pub source_path: String,
    pub encounters: Vec<WorkshopEncounterEntry>,
    pub errors: Vec<String>,
}

/// Builds a rich multi-branch `origin` + `yours` Free Sandbox encounter (`par_turns = 99`)
/// featuring `main`, `feat/lab`, a reflog ghost commit, `.gitignore`, and a clean starter toolkit
/// for unrestricted Git experimentation.
pub fn build_free_sandbox_encounter() -> EncounterDef {
    let origin_script = concat!(
        "write .gitignore \"*.log\\n*.tmp\\n\"\n",
        "write README.md \"# Git Spire Free Sandbox\\nExperiment freely with real Git commands!\\n\"\n",
        "write core.ts \"export const version = \\\"1.0.0\\\";\\n\"\n",
        "git add .\n",
        "git commit -m \"chore: sandbox root\"\n",
        "write router.ts \"export const route = \\\"/api/v1\\\";\\n\"\n",
        "git add router.ts\n",
        "git commit -m \"feat: add router baseline\"\n",
    )
    .to_string();

    let yours_script = concat!(
        "git switch -c feat/lab\n",
        "write ghost.ts \"export const ghost = \\\"saved in reflog\\\";\\n\"\n",
        "git add ghost.ts\n",
        "git commit -m \"wip: experimental ghost commit\"\n",
        "git reset --hard HEAD~1\n",
        "write lab.ts \"export const lab = \\\"experiment-1\\\";\\n\"\n",
        "git add lab.ts\n",
        "git commit -m \"feat(lab): first sandbox experiment\"\n",
        "write lab.ts \"export const lab = \\\"experiment-2\\\";\\nexport const ready = true;\\n\"\n",
        "git add lab.ts\n",
        "git commit -m \"feat(lab): second sandbox experiment\"\n",
        "write scratch.log \"ignored sandbox log\\n\"\n",
        "write notes.txt \"Free sandbox scratchpad — try git add -p, rebase -i, bisect, worktree!\\n\"\n",
    )
    .to_string();

    let mut repos = BTreeMap::new();
    repos.insert(
        "origin".to_string(),
        RepoSetupDef {
            clone_from: None,
            init_script: origin_script,
            post_clone_script: String::new(),
        },
    );
    repos.insert(
        "yours".to_string(),
        RepoSetupDef {
            clone_from: Some("origin".to_string()),
            init_script: yours_script,
            post_clone_script: String::new(),
        },
    );

    EncounterDef {
        meta: EncounterMeta {
            id: "free_sandbox".to_string(),
            act: 0,
            floor: 0,
            kind: "sandbox".to_string(),
            title: "自由沙盒实验室 · Free Sandbox".to_string(),
            enemy_name: "无限制实验舱".to_string(),
            enemy_dialogue:
                "无限 AP（99/99）与真实 origin + yours 双仓库环境。自由实验 rebase / cherry-pick / bisect / worktree / plumbing！".to_string(),
            par_turns: 99,
            max_hp: 99,
            max_ap: 99,
            starter_deck: vec![
                "add_all".to_string(),
                "add_patch".to_string(),
                "commit".to_string(),
                "commit_amend".to_string(),
                "switch_branch".to_string(),
                "switch_create".to_string(),
                "stash".to_string(),
                "stash_pop".to_string(),
                "restore_wd".to_string(),
                "restore_staged".to_string(),
                "fetch".to_string(),
                "rebase".to_string(),
                "merge".to_string(),
                "cherry_pick".to_string(),
                "reset_soft".to_string(),
                "reset_mixed".to_string(),
                "reflog_eye".to_string(),
                "push_lease".to_string(),
            ],
            starting_relics: vec![
                ".gitignore".to_string(),
                "rerere".to_string(),
                "reflog_watch".to_string(),
                "autostash_belt".to_string(),
            ],
        },
        tutorial: None,
        puzzle: None,
        repos,
        enemy_turns: Vec::new(),
        win_conditions: Vec::new(),
    }
}

/// Expands a Free Sandbox encounter's deck with every playable non-curse, non-special card
/// currently present in `catalog` (including Act 3 cards like `bisect`, `revert`, `worktree`, etc.).
pub fn enrich_free_sandbox_from_catalog(encounter: &mut EncounterDef, catalog: &ContentCatalog) {
    let mut playable_ids: Vec<String> = catalog
        .cards
        .values()
        .filter(|c| {
            !c.unplayable
                && c.kind != "curse"
                && c.rarity != "curse"
                && c.rarity != "special"
                && c.id != "init_repo"
        })
        .map(|c| c.id.clone())
        .collect();
    playable_ids.sort();
    if !playable_ids.is_empty() {
        encounter.meta.starter_deck = playable_ids;
    }
}

/// Safely loads and validates a single custom external `.toml` encounter file.
pub fn load_workshop_encounter(toml_path: &Path) -> Result<EncounterDef, WorkshopError> {
    let canonical = fs::canonicalize(toml_path)
        .map_err(|_| WorkshopError::InvalidTomlPath(toml_path.display().to_string()))?;
    if !canonical.is_file() || canonical.extension().and_then(|e| e.to_str()) != Some("toml") {
        return Err(WorkshopError::InvalidTomlPath(
            canonical.display().to_string(),
        ));
    }

    let raw = fs::read_to_string(&canonical)
        .map_err(|e| WorkshopError::Io(canonical.display().to_string(), e))?;
    let def: EncounterDef = toml::from_str(&raw)
        .map_err(|e| WorkshopError::Toml(canonical.display().to_string(), e))?;

    validate_encounter_def(&def, &canonical)?;
    Ok(def)
}

/// Recursively scans `workshop_dir` for custom TOML encounter packs and loose encounter `.toml` files.
///
/// - Each subdirectory containing `.toml` files (and an optional `pack.toml` manifest) becomes its
///   own `WorkshopPackSummary`.
/// - Loose `.toml` encounter files placed directly inside `workshop_dir` are grouped into a
///   default `"local_workshop"` pack.
/// - Invalid/malformed TOML files are recorded in `errors` and skipped without crashing!
pub fn scan_workshop_packs(workshop_dir: &Path) -> Vec<WorkshopPackSummary> {
    if !workshop_dir.exists() || !workshop_dir.is_dir() {
        return Vec::new();
    }

    let Ok(canonical_root) = fs::canonicalize(workshop_dir) else {
        return Vec::new();
    };

    // Group discovered `.toml` files by their parent pack directory (direct child dir or root).
    let mut grouped_files: BTreeMap<PathBuf, Vec<PathBuf>> = BTreeMap::new();
    collect_toml_files_recursive(&canonical_root, &canonical_root, &mut grouped_files, 0);

    let mut packs = Vec::new();

    for (pack_dir, mut files) in grouped_files {
        files.sort();
        let manifest_path = pack_dir.join("pack.toml");
        let manifest: Option<PackManifest> = if manifest_path.is_file() {
            fs::read_to_string(&manifest_path)
                .ok()
                .and_then(|s| toml::from_str(&s).ok())
        } else {
            None
        };

        let mut encounters = Vec::new();
        let mut encounter_ids = Vec::new();
        let mut errors = Vec::new();

        for file_path in files {
            if file_path.file_name().and_then(|n| n.to_str()) == Some("pack.toml") {
                continue;
            }
            match load_workshop_encounter(&file_path) {
                Ok(def) => {
                    encounter_ids.push(def.meta.id.clone());
                    encounters.push(WorkshopEncounterEntry {
                        id: def.meta.id,
                        title: def.meta.title,
                        act: def.meta.act,
                        kind: def.meta.kind,
                        enemy_name: def.meta.enemy_name,
                        par_turns: def.meta.par_turns,
                        toml_path: file_path.display().to_string(),
                    });
                }
                Err(err) => {
                    errors.push(err.to_string());
                }
            }
        }

        if encounters.is_empty() && errors.is_empty() {
            continue;
        }

        let is_root = pack_dir == canonical_root;
        let dir_name = pack_dir
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("local_workshop");

        let default_id = if is_root {
            "local_workshop".to_string()
        } else {
            sanitize_pack_id(dir_name)
        };
        let default_title = if is_root {
            "本地自定义关卡".to_string()
        } else {
            dir_name.to_string()
        };

        let id = manifest
            .as_ref()
            .filter(|m| !m.id.trim().is_empty())
            .map(|m| m.id.trim().to_string())
            .unwrap_or(default_id);
        let title = manifest
            .as_ref()
            .filter(|m| !m.title.trim().is_empty())
            .map(|m| m.title.trim().to_string())
            .unwrap_or(default_title);
        let author = manifest
            .as_ref()
            .filter(|m| !m.author.trim().is_empty())
            .map(|m| m.author.trim().to_string())
            .unwrap_or_else(|| "Community".to_string());

        packs.push(WorkshopPackSummary {
            id,
            title,
            author,
            encounter_count: encounters.len(),
            encounter_ids,
            source_path: pack_dir.display().to_string(),
            encounters,
            errors,
        });
    }

    packs.sort_by(|a, b| a.id.cmp(&b.id).then_with(|| a.source_path.cmp(&b.source_path)));
    packs
}

fn collect_toml_files_recursive(
    root: &Path,
    dir: &Path,
    grouped: &mut BTreeMap<PathBuf, Vec<PathBuf>>,
    depth: usize,
) {
    if depth > 6 {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(ft) = entry.file_type() else {
            continue;
        };
        if ft.is_dir() {
            let name = entry.file_name();
            if name == ".git" || name == "target" || name == "node_modules" {
                continue;
            }
            collect_toml_files_recursive(root, &path, grouped, depth + 1);
        } else if ft.is_file() && path.extension().and_then(|e| e.to_str()) == Some("toml") {
            let pack_key = resolve_pack_dir(root, &path);
            grouped.entry(pack_key).or_default().push(path);
        }
    }
}

fn resolve_pack_dir(root: &Path, file_path: &Path) -> PathBuf {
    let Ok(rel) = file_path.strip_prefix(root) else {
        return root.to_path_buf();
    };
    let mut comps = rel.components();
    if let Some(first) = comps.next()
        && comps.next().is_some()
    {
        return root.join(first);
    }
    root.to_path_buf()
}

fn sanitize_pack_id(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '_' || c == '-' {
                c.to_ascii_lowercase()
            } else {
                '_'
            }
        })
        .collect();
    if cleaned.is_empty() {
        "workshop_pack".to_string()
    } else {
        cleaned
    }
}

fn validate_encounter_def(def: &EncounterDef, path: &Path) -> Result<(), WorkshopError> {
    if def.meta.id.trim().is_empty() {
        return Err(WorkshopError::Validation(
            path.display().to_string(),
            "meta.id must not be empty".to_string(),
        ));
    }
    if !def.repos.contains_key("yours") {
        return Err(WorkshopError::Validation(
            path.display().to_string(),
            "repos table must define a 'yours' repository".to_string(),
        ));
    }
    Ok(())
}
