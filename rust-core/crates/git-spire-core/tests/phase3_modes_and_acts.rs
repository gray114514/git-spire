use std::collections::HashSet;
use std::fs;
use std::path::PathBuf;

use git_spire_core::{
    BattleEngine, ContentCatalog, EncounterDef, LayoutConfig, PtyRunner, RepoState, SandboxManager,
    SpireMap, build_free_sandbox_encounter, enrich_free_sandbox_from_catalog,
    generate_daily_encounter, initialize_encounter_sandbox, inspect_local_repo_readonly,
    load_workshop_encounter, read_bisect_state, read_repo_snapshot, scan_workshop_packs,
};
use tempfile::TempDir;

fn repo_root_dir() -> PathBuf {
    let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    manifest_dir
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .to_path_buf()
}

fn project_data_dir() -> PathBuf {
    repo_root_dir().join("godot-app").join("data")
}

#[test]
fn full_three_act_catalog_integrity_and_maps_for_acts_1_2_3() {
    let data_dir = project_data_dir();
    let catalog = ContentCatalog::load_from_dir(&data_dir).expect("load real catalog failed");

    assert!(
        catalog.cards.len() >= 34,
        "expected >= 34 cards in Phase 3 cards.toml, got {}",
        catalog.cards.len()
    );
    assert!(
        catalog.relics.len() >= 12,
        "expected >= 12 relics in Phase 3 relics.toml, got {}",
        catalog.relics.len()
    );
    assert!(
        catalog.events.len() >= 10,
        "expected >= 10 events in Phase 3 events.toml, got {}",
        catalog.events.len()
    );

    let encounters =
        ContentCatalog::load_all_encounters(&data_dir).expect("load_all_encounters failed");
    assert!(
        encounters.len() >= 36,
        "expected >= 36 total encounters across 3 acts, got {}",
        encounters.len()
    );

    let summaries =
        ContentCatalog::list_all_encounters(&data_dir).expect("list_all_encounters failed");
    assert_eq!(summaries.len(), encounters.len());

    let act1: Vec<&EncounterDef> = encounters.iter().filter(|e| e.meta.act == 1).collect();
    let act2: Vec<&EncounterDef> = encounters.iter().filter(|e| e.meta.act == 2).collect();
    let act3: Vec<&EncounterDef> = encounters.iter().filter(|e| e.meta.act == 3).collect();
    assert!(act1.len() >= 12, "expected >= 12 Act 1 encounters, got {}", act1.len());
    assert!(act2.len() >= 12, "expected >= 12 Act 2 encounters, got {}", act2.len());
    assert!(act3.len() >= 12, "expected >= 12 Act 3 encounters, got {}", act3.len());

    // Every single encounter across all 3 acts must reference valid cards and relics.
    let mut seen_ids = HashSet::new();
    for enc in &encounters {
        assert!(
            seen_ids.insert(enc.meta.id.clone()),
            "duplicate encounter id {}",
            enc.meta.id
        );
        for cid in &enc.meta.starter_deck {
            assert!(
                catalog.cards.contains_key(cid),
                "encounter {} references missing card '{}'",
                enc.meta.id,
                cid
            );
        }
        for rid in &enc.meta.starting_relics {
            assert!(
                catalog.relics.contains_key(rid),
                "encounter {} references missing relic '{}'",
                enc.meta.id,
                rid
            );
        }
    }

    // Verify SpireMap generates valid, invariant-preserving, act-isolated maps for Acts 1, 2, AND 3!
    let act_sets: [(u32, HashSet<&str>, &str); 3] = [
        (
            1,
            act1.iter().map(|e| e.meta.id.as_str()).collect(),
            "act1_12_dirty_slime_boss",
        ),
        (
            2,
            act2.iter().map(|e| e.meta.id.as_str()).collect(),
            "act2_12_fork_behemoth_boss",
        ),
        (
            3,
            act3.iter().map(|e| e.meta.id.as_str()).collect(),
            "act3_12_thousand_ghosts_boss",
        ),
    ];

    for (act, valid_ids, expected_boss) in &act_sets {
        for seed in 1..=25u64 {
            let map = SpireMap::generate(*act, seed, &encounters);
            map.verify_invariants()
                .unwrap_or_else(|e| panic!("act {act} seed {seed} violated invariants: {e}"));
            assert_eq!(map.act, *act);
            for node in &map.nodes {
                if matches!(node.kind.as_str(), "battle" | "elite" | "boss") {
                    assert!(
                        valid_ids.contains(node.encounter_id.as_str()),
                        "act {act} seed {seed} node {} assigned wrong-act encounter '{}'",
                        node.id,
                        node.encounter_id
                    );
                }
                if node.kind == "boss" {
                    assert_eq!(node.encounter_id, *expected_boss);
                }
            }
        }
    }

    // Smoke-initialize representative Act 2 & Act 3 encounters (including Act 2 & Act 3 bosses!)
    // inside real isolated sandboxes and verify valid initial RepoSnapshots.
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let smoke_ids = [
        "act2_01_fast_forward",
        "act2_04_linear_rebase",
        "act2_hotfix_beast",
        "act2_12_fork_behemoth_boss",
        "act3_01_bisect_regression",
        "act3_06_worktree_hotfix",
        "act3_08_plumbing_blob_tree",
        "act3_09_symbolic_ref_repair",
        "act3_12_thousand_ghosts_boss",
    ];
    for id in smoke_ids {
        let enc = ContentCatalog::load_encounter(&data_dir, id)
            .unwrap_or_else(|e| panic!("failed to load {id}: {e}"));
        let (_sdir, ydir) = initialize_encounter_sandbox(&sandbox, &enc, id)
            .unwrap_or_else(|e| panic!("failed to initialize sandbox for {id}: {e}"));
        let snap = read_repo_snapshot(&ydir, "yours", 100, LayoutConfig::default())
            .unwrap_or_else(|e| panic!("failed to read snapshot for {id}: {e}"));
        assert!(
            !snap.commits.is_empty(),
            "encounter {id} should initialize with at least 1 commit"
        );
    }
}

#[test]
fn bisect_state_reader_tracks_real_git_bisect_narrowing_to_single_culprit() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let dir = sandbox.create_encounter_sandbox("bisect_reader_test").unwrap();
    let yours = dir.join("yours");

    sandbox
        .run_isolated_git(&dir, "yours", &["init", "-b", "main"])
        .unwrap();

    // Build 6 commits where commit #3 (0-based index 3) introduces the regression!
    let mut commit_oids: Vec<String> = Vec::new();
    for i in 0..6 {
        let content = if i < 3 {
            format!("export const ok = true;\nexport const step = {i};\n")
        } else {
            format!("export const ok = false;\nexport const step = {i};\n")
        };
        fs::write(yours.join("service.ts"), content).unwrap();
        sandbox
            .run_isolated_git(&dir, "yours", &["add", "service.ts"])
            .unwrap();
        sandbox
            .run_isolated_git(&dir, "yours", &["commit", "-m", &format!("step {i}")])
            .unwrap();
        let oid = sandbox
            .run_isolated_git(&dir, "yours", &["rev-parse", "HEAD"])
            .unwrap()
            .trim()
            .to_string();
        commit_oids.push(oid);
    }
    let expected_culprit = commit_oids[3].clone();

    // Before bisect: inactive.
    let idle = read_bisect_state(&yours);
    assert!(!idle.active);
    assert_eq!(idle.remaining_candidates, 0);
    assert!(idle.culprit_oid.is_empty());

    // Start real `git bisect start HEAD HEAD~5` via PtyRunner (also verifies PTY allows bisect + HEAD~5!).
    let runner = PtyRunner::new(dir.clone(), yours.clone());
    let start_out = runner.run_command_line("git bisect start HEAD HEAD~5").unwrap();
    assert_eq!(start_out.exit_code, 0, "bisect start failed: {}", start_out.screen_text);

    let snap = read_repo_snapshot(&yours, "yours", 50, LayoutConfig::default()).unwrap();
    assert_eq!(snap.repo_state, RepoState::Bisecting);

    let mut state = read_bisect_state(&yours);
    assert!(state.active);
    assert_eq!(state.good_oids.len(), 1);
    assert_eq!(state.bad_oids.len(), 1);
    assert_eq!(state.good_oids[0], commit_oids[0]);
    assert_eq!(state.bad_oids[0], commit_oids[5]);
    assert!(!state.current_oid.is_empty());
    let initial_candidates = state.remaining_candidates;
    assert_eq!(
        initial_candidates, 5,
        "commits 1..=5 should be the 5 initial candidates between commit 0 (good) and commit 5 (bad)"
    );

    // Step through real `git bisect good` / `git bisect bad` until culprit is isolated!
    for _ in 0..5 {
        if !state.culprit_oid.is_empty() {
            break;
        }
        let prev_remaining = state.remaining_candidates;
        let file_text = fs::read_to_string(yours.join("service.ts")).unwrap();
        let cmd = if file_text.contains("ok = true") {
            "git bisect good"
        } else {
            "git bisect bad"
        };
        let step_out = runner.run_command_line(cmd).unwrap();
        assert_eq!(step_out.exit_code, 0, "{cmd} failed: {}", step_out.screen_text);

        state = read_bisect_state(&yours);
        assert!(state.active);
        assert!(
            state.remaining_candidates < prev_remaining,
            "remaining_candidates must strictly shrink: {} -> {}",
            prev_remaining,
            state.remaining_candidates
        );
    }

    assert_eq!(state.remaining_candidates, 1);
    assert_eq!(state.culprit_oid, expected_culprit);

    // Finish bisect and verify clean exit back to main.
    let reset_out = runner.run_command_line("git bisect reset").unwrap();
    assert_eq!(reset_out.exit_code, 0);
    let after = read_bisect_state(&yours);
    assert!(!after.active);
    assert_eq!(after.remaining_candidates, 0);
}

#[test]
fn daily_production_emergency_is_deterministic_and_initializes_all_three_archetypes() {
    let data_dir = project_data_dir();
    let tmp = TempDir::new().unwrap();

    // 3 consecutive seeds cover all 3 archetypes (date_seed % 3 == 0, 1, 2).
    let seeds = [20261201u64, 20261202u64, 20261203u64];
    let mut titles = HashSet::new();

    for &seed in &seeds {
        let enc_a = generate_daily_encounter(seed);
        let enc_b = generate_daily_encounter(seed);

        // Determinism: identical seed -> byte-for-byte identical EncounterDef JSON.
        assert_eq!(
            serde_json::to_string(&enc_a).unwrap(),
            serde_json::to_string(&enc_b).unwrap(),
            "daily generator must be deterministic for seed {seed}"
        );
        assert_eq!(enc_a.meta.id, format!("daily_{seed}"));
        assert!(!enc_a.win_conditions.is_empty());
        assert!(!enc_a.enemy_turns.is_empty());
        titles.insert(enc_a.meta.title.clone());

        // Start a real BattleEngine for each archetype and verify clean sandbox & initial snapshot!
        let engine = BattleEngine::start_custom_encounter(
            &tmp.path().join(format!("daily_sb_{seed}")),
            &data_dir,
            enc_a,
            seed,
            false,
            false,
        )
        .unwrap_or_else(|e| panic!("failed to start daily emergency for seed {seed}: {e}"));

        let snap = engine.snapshot();
        let state = engine.battle_state();
        assert!(!snap.commits.is_empty(), "daily seed {seed} must have commits");
        assert_eq!(state.encounter_id, format!("daily_{seed}"));
        assert_eq!(state.outcome, "ongoing", "daily seed {seed} must not be pre-solved");
        assert!(!state.hand.is_empty());
    }

    assert_eq!(titles.len(), 3, "3 consecutive date seeds should exercise all 3 distinct archetypes");
}

#[test]
fn free_sandbox_runs_with_unlimited_ap_and_supports_worktree_and_plumbing_commands() {
    let data_dir = project_data_dir();
    let tmp = TempDir::new().unwrap();

    let catalog = ContentCatalog::load_from_dir(&data_dir).unwrap();
    let mut encounter = build_free_sandbox_encounter();
    enrich_free_sandbox_from_catalog(&mut encounter, &catalog);

    let mut engine = BattleEngine::start_custom_encounter(
        &tmp.path().join("free_sandbox"),
        &data_dir,
        encounter,
        42,
        false,
        true,
    )
    .expect("start free sandbox failed");

    let initial = engine.battle_state();
    assert_eq!(initial.ap, 99);
    assert_eq!(initial.max_ap, 99);
    assert_eq!(initial.outcome, "ongoing");

    // Verify plumbing commands (`git cat-file -p HEAD`, `git blame`, `git worktree add ../wt_hotfix -b hotfix main`)
    // execute cleanly with 0 AP deducted in unlimited AP sandbox mode!
    let cat_out = engine.run_cli_command("git cat-file -p HEAD").unwrap();
    assert_eq!(cat_out.command_output.exit_code, 0);
    assert!(cat_out.command_output.screen_text.contains("tree "));
    assert_eq!(cat_out.battle_state.ap, 99);

    let wt_out = engine
        .run_cli_command("git worktree add ../wt_hotfix -b hotfix/sandbox main")
        .unwrap();
    assert_eq!(
        wt_out.command_output.exit_code, 0,
        "git worktree add failed: {}",
        wt_out.command_output.screen_text
    );
    assert_eq!(wt_out.battle_state.ap, 99);

    let wt_list = engine.run_cli_command("git worktree list").unwrap();
    assert_eq!(wt_list.command_output.exit_code, 0);
    assert!(wt_list.command_output.screen_text.contains("wt_hotfix"));

    // Even a heavy card/command does not reduce AP below 99 in Free Sandbox mode.
    let tag_out = engine.run_cli_command("git tag v-sandbox-test").unwrap();
    assert_eq!(tag_out.command_output.exit_code, 0);
    assert_eq!(tag_out.battle_state.ap, 99);
}

#[test]
fn readonly_local_repo_inspector_inspects_this_repo_without_mutating_git_dir() {
    let root = repo_root_dir();
    let git_head_path = root.join(".git").join("HEAD");
    let head_before = fs::read(&git_head_path).expect("failed to read .git/HEAD before inspect");
    let head_mtime_before = fs::metadata(&git_head_path).unwrap().modified().unwrap();

    let (snap, xray) = inspect_local_repo_readonly(&root, 32)
        .expect("inspect_local_repo_readonly failed on git-spire repo");

    assert!(!snap.commits.is_empty(), "expected commits from real git-spire repo");
    assert!(!snap.refs.is_empty(), "expected refs from real git-spire repo");
    assert!(!snap.lane_labels.is_empty(), "expected swimlane labels");
    assert!(!xray.commits.is_empty(), "expected X-Ray commits");
    assert!(!xray.trees.is_empty(), "expected X-Ray trees");
    assert!(!xray.blobs.is_empty(), "expected X-Ray blobs");

    // Heavy directories like `target/` or `.godot/` must be skipped in read-only host mode.
    assert!(
        !snap
            .files
            .iter()
            .any(|f| f.path.starts_with("rust-core/target/") || f.path.contains("/target/")),
        "read-only inspector should skip heavy target/ directory"
    );

    // Verify `.git/HEAD` bytes and mtime are untouched (zero writes).
    let head_after = fs::read(&git_head_path).unwrap();
    let head_mtime_after = fs::metadata(&git_head_path).unwrap().modified().unwrap();
    assert_eq!(head_before, head_after);
    assert_eq!(head_mtime_before, head_mtime_after);
}

#[test]
fn workshop_scans_valid_and_invalid_packs_and_runs_custom_encounter_in_battle_engine() {
    let data_dir = project_data_dir();
    let tmp = TempDir::new().unwrap();
    let workshop_dir = tmp.path().join("workshop");
    let pack_dir = workshop_dir.join("team_onboarding");
    fs::create_dir_all(&pack_dir).unwrap();

    fs::write(
        pack_dir.join("pack.toml"),
        r#"
id = "team_onboarding"
title = "团队入职训练包"
author = "Platform Team"
"#,
    )
    .unwrap();

    let custom_toml_path = pack_dir.join("custom_tag_drill.toml");
    fs::write(
        &custom_toml_path,
        r##"
[meta]
id = "custom_tag_drill"
act = 1
floor = 1
kind = "normal"
title = "工坊自定义 · 发布标签演练"
enemy_name = "发布检查机器人"
enemy_dialogue = "请为 main 分支打上 v-workshop 标签！"
par_turns = 3
max_hp = 80
max_ap = 3
starter_deck = ["add_all", "commit", "tag_release"]
starting_relics = [".gitignore"]

[repos.yours]
init_script = '''
write README.md "# Custom Workshop Drill\n"
git add .
git commit -m "chore: custom init"
'''

[[win_conditions]]
label = "已创建发布标签 v-workshop"
[win_conditions.check]
type = "tag_exists"
repo = "yours"
tag = "v-workshop"
"##,
    )
    .unwrap();

    // Also drop a malformed TOML file to verify scanner reports error safely without crashing!
    fs::write(pack_dir.join("broken_syntax.toml"), "this is = [not valid toml").unwrap();

    let packs = scan_workshop_packs(&workshop_dir);
    assert_eq!(packs.len(), 1);
    assert_eq!(packs[0].id, "team_onboarding");
    assert_eq!(packs[0].title, "团队入职训练包");
    assert_eq!(packs[0].author, "Platform Team");
    assert_eq!(packs[0].encounter_count, 1);
    assert_eq!(packs[0].encounter_ids, vec!["custom_tag_drill".to_string()]);
    assert_eq!(packs[0].errors.len(), 1, "broken_syntax.toml should be reported cleanly in errors");

    // Load & run the custom workshop encounter inside a real BattleEngine and beat it!
    let enc = load_workshop_encounter(&custom_toml_path).expect("load_workshop_encounter failed");
    let mut engine = BattleEngine::start_custom_encounter(
        &tmp.path().join("workshop_sandbox"),
        &data_dir,
        enc,
        777,
        false,
        false,
    )
    .expect("start workshop encounter failed");

    assert_eq!(engine.battle_state().outcome, "ongoing");
    let outcome = engine.run_cli_command("git tag v-workshop").unwrap();
    assert_eq!(outcome.command_output.exit_code, 0);
    assert_eq!(outcome.battle_state.outcome, "victory");
}
