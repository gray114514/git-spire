use std::fs;
use std::path::PathBuf;

use git_spire_core::{
    BattleEngine, ContentCatalog, FileStatusKind, LayoutConfig, PuzzleProgressStore, RebaseOp,
    SandboxManager, build_puzzle_chapters_catalog, read_repo_snapshot, record_puzzle_clear_atomic,
};
use tempfile::TempDir;

fn project_data_dir() -> PathBuf {
    let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    manifest_dir
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .join("godot-app")
        .join("data")
}

fn find_card_id(engine: &BattleEngine, card_id: &str) -> u64 {
    engine
        .zones()
        .hand
        .iter()
        .find(|c| c.card_id == card_id)
        .map(|c| c.instance_id)
        .unwrap_or_else(|| {
            panic!(
                "expected card '{card_id}' in tool dock, got {:?}",
                engine
                    .zones()
                    .hand
                    .iter()
                    .map(|c| c.card_id.as_str())
                    .collect::<Vec<_>>()
            )
        })
}

#[test]
fn gitignore_matcher_supports_globs_dirs_negation_rooted_and_reports_exact_rule() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let dir = sandbox.create_encounter_sandbox("gitignore_matrix").unwrap();
    let yours = dir.join("yours");

    sandbox.run_isolated_git(&dir, "yours", &["init", "-b", "main"]).unwrap();
    fs::write(yours.join("app.ts"), "export const ok = true;\n").unwrap();
    sandbox.run_isolated_git(&dir, "yours", &["add", "app.ts"]).unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "init"])
        .unwrap();

    // Rich .gitignore exercising comments, globs, negation, directory-only, rooted, bare, and `**`.
    fs::write(
        yours.join(".gitignore"),
        "# comment line\n*.log\n!keep.log\ndist/\n/secret.txt\n**/cache/*\nThumbs.db\n",
    )
    .unwrap();

    fs::write(yours.join("debug.log"), "trace\n").unwrap();
    fs::write(yours.join("keep.log"), "important\n").unwrap();
    fs::create_dir_all(yours.join("dist")).unwrap();
    fs::write(yours.join("dist/bundle.js"), "console.log(1)\n").unwrap();
    fs::write(yours.join("secret.txt"), "root secret\n").unwrap();
    fs::create_dir_all(yours.join("sub")).unwrap();
    fs::write(yours.join("sub/secret.txt"), "nested non-root\n").unwrap();
    fs::create_dir_all(yours.join("pkg/cache")).unwrap();
    fs::write(yours.join("pkg/cache/item.bin"), "cached\n").unwrap();
    fs::write(yours.join("sub/Thumbs.db"), "thumb\n").unwrap();

    let snap = read_repo_snapshot(&yours, "yours", 200, LayoutConfig::default()).unwrap();

    let status_of = |p: &str| {
        snap.files
            .iter()
            .find(|f| f.path == p)
            .unwrap_or_else(|| panic!("missing file {p} in snapshot"))
    };

    assert_eq!(status_of("debug.log").status, FileStatusKind::Ignored);
    assert_eq!(status_of("debug.log").ignored_rule, "*.log");

    // Negation `!keep.log` overrides `*.log` (last matching rule wins).
    assert_eq!(status_of("keep.log").status, FileStatusKind::Untracked);
    assert_eq!(status_of("keep.log").ignored_rule, "");

    // Directory rule `dist/` ignores files inside `dist/`.
    assert_eq!(status_of("dist/bundle.js").status, FileStatusKind::Ignored);
    assert_eq!(status_of("dist/bundle.js").ignored_rule, "dist/");

    // Rooted `/secret.txt` ignores root file only, NOT `sub/secret.txt`.
    assert_eq!(status_of("secret.txt").status, FileStatusKind::Ignored);
    assert_eq!(status_of("secret.txt").ignored_rule, "/secret.txt");
    assert_eq!(status_of("sub/secret.txt").status, FileStatusKind::Untracked);

    // Double-star `**/cache/*` and bare filename `Thumbs.db`.
    assert_eq!(status_of("pkg/cache/item.bin").status, FileStatusKind::Ignored);
    assert_eq!(status_of("pkg/cache/item.bin").ignored_rule, "**/cache/*");
    assert_eq!(status_of("sub/Thumbs.db").status, FileStatusKind::Ignored);
    assert_eq!(status_of("sub/Thumbs.db").ignored_rule, "Thumbs.db");
}

#[test]
fn all_25_puzzle_cases_deserialize_initialize_sandboxes_and_build_4_chapter_catalog() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();
    let save_dir = tmp.path().join("save");

    let catalog = ContentCatalog::load_from_dir(&data_dir).expect("load cards/relics/events");
    let puzzles = ContentCatalog::load_all_puzzles(&data_dir).expect("load all 25 puzzles");
    assert_eq!(puzzles.len(), 25, "expected exact 25 puzzle TOMLs");

    let chapters_catalog =
        build_puzzle_chapters_catalog(&data_dir, &save_dir).expect("build 4-chapter catalog");
    assert_eq!(chapters_catalog.total_cases, 25);
    assert_eq!(chapters_catalog.max_stars, 75);
    assert_eq!(chapters_catalog.completed_cases, 0);
    assert_eq!(chapters_catalog.chapters.len(), 4);
    assert_eq!(chapters_catalog.chapters[0].cases.len(), 5);
    assert_eq!(chapters_catalog.chapters[1].cases.len(), 6);
    assert_eq!(chapters_catalog.chapters[2].cases.len(), 7);
    assert_eq!(chapters_catalog.chapters[3].cases.len(), 7);

    // Verify EVERY single puzzle TOML references valid cards, initializes cleanly in real Git,
    // and starts in persistent tool-dock mode with 0 random draw frustration.
    for enc in &puzzles {
        let meta = enc
            .puzzle
            .as_ref()
            .unwrap_or_else(|| panic!("puzzle '{}' missing [puzzle] section", enc.meta.id));
        assert!(meta.chapter >= 1 && meta.chapter <= 4);
        assert!(meta.par_steps >= 1);
        assert!(meta.tool_mode, "puzzle '{}' should default to tool_mode", enc.meta.id);
        for card_id in &enc.meta.starter_deck {
            assert!(
                catalog.cards.contains_key(card_id),
                "puzzle '{}' references unknown card '{}'",
                enc.meta.id,
                card_id
            );
        }

        let engine = BattleEngine::start_puzzle_case(tmp.path(), &data_dir, &enc.meta.id, false)
            .unwrap_or_else(|e| panic!("failed to start puzzle '{}': {e}", enc.meta.id));
        let state = engine.battle_state();
        assert_eq!(state.outcome, "ongoing", "puzzle '{}' must not start already won", enc.meta.id);
        assert!(state.is_tool_dock_mode);
        assert_eq!(state.ap, 99);
        assert_eq!(state.hand.len(), enc.meta.starter_deck.len());
        assert_eq!(state.draw_pile_count, 0);
        // Verify preview_card_target doesn't panic for any card in dock.
        for c in &state.hand {
            let _ = engine.preview_card_target(c.instance_id, "");
        }
    }

    // Verify atomic puzzle progress persistence & star aggregation.
    record_puzzle_clear_atomic(&save_dir, "ch1_01_git_add", 1, 3, true).unwrap();
    record_puzzle_clear_atomic(&save_dir, "ch1_01_git_add", 4, 2, false).unwrap();
    let store = PuzzleProgressStore::load_or_default(&save_dir);
    let rec = store.cases.get("ch1_01_git_add").unwrap();
    assert!(rec.completed);
    assert_eq!(rec.best_stars, 3, "best_stars must never downgrade");
    assert_eq!(rec.best_steps, 1, "best_steps must keep lowest steps");
    assert!(rec.pure_cli_cleared, "pure_cli_cleared must remain true");

    let updated = build_puzzle_chapters_catalog(&data_dir, &save_dir).unwrap();
    assert_eq!(updated.completed_cases, 1);
    assert_eq!(updated.total_stars, 3);
}

#[test]
fn ch1_04_gitignore_trap_triggers_diagnostic_and_clears_with_rm_cached() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine =
        BattleEngine::start_puzzle_case(tmp.path(), &data_dir, "ch1_04_gitignore_trap", false)
            .unwrap();

    // Add rules via `append_gitignore_rule`.
    let (_, snap1, _) = engine.append_gitignore_rule("*.log").unwrap();
    let dbg = snap1.files.iter().find(|f| f.path == "debug.log").unwrap();
    assert_eq!(dbg.status, FileStatusKind::Ignored);
    assert_eq!(dbg.ignored_rule, "*.log");

    let (_, snap2, _) = engine.append_gitignore_rule("*.tmp").unwrap();
    let cache = snap2.files.iter().find(|f| f.path == "cache.tmp").unwrap();
    assert_eq!(cache.status, FileStatusKind::Ignored);
    assert_eq!(cache.ignored_rule, "*.tmp");

    // Adding `.env` while `.env` is STILL tracked MUST trigger `gitignore_tracked_trap`!
    let (_, _, st3) = engine.append_gitignore_rule(".env").unwrap();
    let alert = st3
        .active_trap_alert
        .as_ref()
        .expect("expected gitignore_tracked_trap alert when adding .env for tracked file");
    assert_eq!(alert.id, "gitignore_tracked_trap");
    assert!(alert.explanation.contains("git rm --cached"));
    assert_eq!(st3.gitignore_rules, vec!["*.log", "*.tmp", ".env"]);

    // Now untrack `.env` using `rm_cached` tool card (stays in dock after playing!).
    let rm_id = find_card_id(&engine, "rm_cached");
    let out_rm = engine.play_card(rm_id, ".env").unwrap();
    assert_eq!(out_rm.command_output.exit_code, 0);
    assert!(
        out_rm.battle_state.hand.iter().any(|c| c.card_id == "rm_cached"),
        "tool cards must persist in the tool dock"
    );

    // Stage `.gitignore` and commit.
    let add_id = find_card_id(&engine, "add_all");
    engine.play_card(add_id, "").unwrap();
    let commit_id = find_card_id(&engine, "commit");
    let final_out = engine.play_card(commit_id, "").unwrap();
    assert_eq!(final_out.battle_state.outcome, "victory");
    assert!(final_out.battle_state.active_trap_alert.is_none());
    // `.env` stays safely on disk and is now Ignored with rule `.env`!
    let env_file = final_out
        .snapshot
        .files
        .iter()
        .find(|f| f.path == ".env")
        .unwrap();
    assert_eq!(env_file.status, FileStatusKind::Ignored);
    assert_eq!(env_file.ignored_rule, ".env");

    // Verify `reset_current_encounter` restores clean initial state.
    let (_, reset_state) = engine.reset_current_encounter().unwrap();
    assert_eq!(reset_state.outcome, "ongoing");
    assert_eq!(reset_state.steps_taken, 0);
    assert!(reset_state.gitignore_rules.is_empty());
}

#[test]
fn ch2_05_ours_strategy_trap_detects_x_ours_and_clears_with_s_ours() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine =
        BattleEngine::start_puzzle_case(tmp.path(), &data_dir, "ch2_05_ours_strategy_trap", false)
            .unwrap();

    // 1. Step into the trap: play `-X ours` -> pulls in `legacy_only.ts` and triggers alert!
    let x_ours_id = find_card_id(&engine, "merge_x_ours");
    let trap_out = engine.play_card(x_ours_id, "legacy-v1").unwrap();
    assert_eq!(trap_out.command_output.exit_code, 0);
    assert_eq!(trap_out.battle_state.outcome, "ongoing");
    let alert = trap_out
        .battle_state
        .active_trap_alert
        .as_ref()
        .expect("expected strategy_x_ours_vs_s_ours trap alert");
    assert_eq!(alert.id, "strategy_x_ours_vs_s_ours");

    // 2. Free Undo restores pre-merge state cleanly.
    let (_, undone_state) = engine.undo_step().unwrap();
    assert!(undone_state.active_trap_alert.is_none());
    assert_eq!(undone_state.steps_taken, 0);

    // 3. Play `-s ours` -> links history cleanly WITHOUT bringing `legacy_only.ts` -> 3-star victory!
    let s_ours_id = find_card_id(&engine, "merge_s_ours");
    let win_out = engine.play_card(s_ours_id, "legacy-v1").unwrap();
    assert_eq!(win_out.command_output.exit_code, 0);
    assert_eq!(win_out.battle_state.outcome, "victory");
    assert_eq!(win_out.battle_state.star_rating, 3);
}

#[test]
fn ch2_06_linux_octopus_merge_traps_on_conflict_then_creates_4_parent_commit_and_wins() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine =
        BattleEngine::start_puzzle_case(tmp.path(), &data_dir, "ch2_06_linux_octopus_merge", false)
            .unwrap();

    // 1. Trying Octopus merge INCLUDING the conflicting branch triggers `octopus_with_conflict`!
    let bad_out = engine
        .run_cli_command("git merge --no-edit topic-audio topic-net topic-fs topic-conflict")
        .unwrap();
    assert_ne!(bad_out.command_output.exit_code, 0);
    let alert = bad_out
        .battle_state
        .active_trap_alert
        .as_ref()
        .expect("expected octopus_with_conflict trap alert");
    assert_eq!(alert.id, "octopus_with_conflict");

    // 2. Undo and play `merge_octopus` tool card (auto-expands the 3 clean branches!).
    engine.undo_step().unwrap();
    let oct_id = find_card_id(&engine, "merge_octopus");
    let oct_out = engine.play_card(oct_id, "").unwrap();
    assert_eq!(oct_out.command_output.exit_code, 0);

    // Verify 4-parent octopus commit exists at HEAD!
    let head_commit = oct_out
        .snapshot
        .commits
        .iter()
        .find(|c| c.oid == oct_out.snapshot.head.commit_oid)
        .unwrap();
    assert_eq!(
        head_commit.parents.len(),
        4,
        "expected 4-parent octopus merge commit"
    );

    // 3. Merge `topic-conflict`, resolve `driver.ts`, and commit -> victory!
    let merge_id = find_card_id(&engine, "merge_no_ff");
    let conf_out = engine.play_card(merge_id, "topic-conflict").unwrap();
    assert_ne!(conf_out.command_output.exit_code, 0);
    assert!(
        conf_out
            .snapshot
            .files
            .iter()
            .any(|f| f.path == "driver.ts" && f.status == FileStatusKind::Conflicted)
    );

    engine
        .resolve_conflict_file(
            "driver.ts",
            "export const driverCore = \"v2-dma-safe-threaded\";\nexport const dmaGuard = true;\nexport const irqMode = \"threaded\";\n",
            true,
        )
        .unwrap();

    let commit_id = find_card_id(&engine, "commit");
    let win_out = engine.play_card(commit_id, "").unwrap();
    assert_eq!(win_out.command_output.exit_code, 0);
    assert_eq!(win_out.battle_state.outcome, "victory");
}

#[test]
fn ch3_03_force_with_lease_detects_force_overwrite_trap_and_clears_safely() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine = BattleEngine::start_puzzle_case(
        tmp.path(),
        &data_dir,
        "ch3_03_force_with_lease_race",
        false,
    )
    .unwrap();

    // 1. Dangerous `--force` succeeds in wiping teammate's `security audit fix` and fires red trap alert!
    let force_id = find_card_id(&engine, "push_force_danger");
    let disaster = engine.play_card(force_id, "").unwrap();
    assert_eq!(disaster.command_output.exit_code, 0);
    assert_eq!(disaster.battle_state.outcome, "ongoing");
    let alert = disaster
        .battle_state
        .active_trap_alert
        .as_ref()
        .expect("expected force_push_overwrote_teammate alert");
    assert_eq!(alert.id, "force_push_overwrote_teammate");

    // 2. Undo restores origin's teammate commit too!
    engine.undo_step().unwrap();

    // 3. `--force-with-lease` before fetch rejects the push safely!
    let lease_id = find_card_id(&engine, "push_lease");
    let rejected = engine.play_card(lease_id, "").unwrap();
    assert_ne!(
        rejected.command_output.exit_code, 0,
        "force-with-lease must reject stale remote tip"
    );
    assert!(rejected.battle_state.active_trap_alert.is_none());

    // 4. Fetch -> Rebase onto `origin/feat/auth` -> Push `--force-with-lease` -> Victory!
    let fetch_id = find_card_id(&engine, "fetch");
    engine.play_card(fetch_id, "").unwrap();

    let rebase_id = find_card_id(&engine, "rebase");
    let reb_out = engine.play_card(rebase_id, "origin/feat/auth").unwrap();
    assert_eq!(reb_out.command_output.exit_code, 0);

    let win_out = engine.play_card(lease_id, "").unwrap();
    assert_eq!(win_out.command_output.exit_code, 0);
    assert_eq!(win_out.battle_state.outcome, "victory");
}

#[test]
fn ch3_04_fork_triangle_3_repo_upstream_origin_local_syncs_cleanly() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine =
        BattleEngine::start_puzzle_case(tmp.path(), &data_dir, "ch3_04_fork_triangle_sync", false)
            .unwrap();

    let fetch_up = find_card_id(&engine, "fetch_upstream");
    let sw = find_card_id(&engine, "switch_branch");
    let ff = find_card_id(&engine, "merge_ff");
    let push = find_card_id(&engine, "push_safe");
    let reb = find_card_id(&engine, "rebase");

    assert_eq!(engine.play_card(fetch_up, "").unwrap().command_output.exit_code, 0);
    assert_eq!(engine.play_card(sw, "main").unwrap().command_output.exit_code, 0);
    assert_eq!(engine.play_card(ff, "upstream/main").unwrap().command_output.exit_code, 0);
    assert_eq!(engine.play_card(push, "").unwrap().command_output.exit_code, 0);
    assert_eq!(engine.play_card(sw, "feat/pr").unwrap().command_output.exit_code, 0);
    let win = engine.play_card(reb, "upstream/main").unwrap();
    assert_eq!(win.command_output.exit_code, 0);
    assert_eq!(win.battle_state.outcome, "victory");
    assert_eq!(win.battle_state.star_rating, 3);
}

#[test]
fn ch3_05_k8s_cherry_pick_traps_on_merge_main_and_wins_with_cherry_pick() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine = BattleEngine::start_puzzle_case(
        tmp.path(),
        &data_dir,
        "ch3_05_k8s_cherry_pick_backport",
        false,
    )
    .unwrap();

    let sw = find_card_id(&engine, "switch_branch");
    let merge = find_card_id(&engine, "merge_no_ff");
    let cp = find_card_id(&engine, "cherry_pick");

    // Find the CVE commit OID on main.
    let cve_oid = engine
        .snapshot()
        .commits
        .iter()
        .find(|c| c.summary.contains("cve-2026"))
        .expect("cve-2026 commit")
        .oid
        .clone();

    // 1. Stepping on red line: merging `main` into `release-1.27` triggers `merged_main_into_release`!
    engine.play_card(sw, "release-1.27").unwrap();
    let trap_out = engine.play_card(merge, "main").unwrap();
    let alert = trap_out
        .battle_state
        .active_trap_alert
        .as_ref()
        .expect("expected merged_main_into_release trap alert");
    assert_eq!(alert.id, "merged_main_into_release");

    // 2. Undo and cherry-pick onto both release-1.27 and release-1.26 -> victory!
    engine.undo_step().unwrap();
    assert_eq!(engine.play_card(cp, &cve_oid).unwrap().command_output.exit_code, 0);
    engine.play_card(sw, "release-1.26").unwrap();
    let win = engine.play_card(cp, &cve_oid).unwrap();
    assert_eq!(win.command_output.exit_code, 0);
    assert_eq!(win.battle_state.outcome, "victory");
}

#[test]
fn ch3_06_update_refs_detects_stranded_branches_and_clears_with_update_refs() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine = BattleEngine::start_puzzle_case(
        tmp.path(),
        &data_dir,
        "ch3_06_stacked_pr_update_refs",
        false,
    )
    .unwrap();

    // 1. Plain rebase leaves part-1 and part-2 stranded -> triggers `update_refs_stranded`!
    let plain_reb = find_card_id(&engine, "rebase");
    let trap = engine.play_card(plain_reb, "main").unwrap();
    assert_eq!(trap.command_output.exit_code, 0);
    assert_eq!(trap.battle_state.outcome, "ongoing");
    let alert = trap
        .battle_state
        .active_trap_alert
        .as_ref()
        .expect("expected update_refs_stranded alert");
    assert_eq!(alert.id, "update_refs_stranded");

    // 2. Undo and use `rebase_update_refs` -> 1-step 3-star victory!
    engine.undo_step().unwrap();
    let up_reb = find_card_id(&engine, "rebase_update_refs");
    let win = engine.play_card(up_reb, "main").unwrap();
    assert_eq!(win.command_output.exit_code, 0);
    assert_eq!(win.battle_state.outcome, "victory");
    assert_eq!(win.battle_state.star_rating, 3);
}

#[test]
fn ch3_07_github_squash_onto_detects_duplicate_conflict_and_clears_with_onto() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine = BattleEngine::start_puzzle_case(
        tmp.path(),
        &data_dir,
        "ch3_07_github_squash_onto_trap",
        false,
    )
    .unwrap();

    // 1. Plain `git rebase main` hits conflict on already-squashed feat-A -> `squash_stacked_conflict`!
    let plain_reb = find_card_id(&engine, "rebase");
    let trap = engine.play_card(plain_reb, "main").unwrap();
    assert_ne!(trap.command_output.exit_code, 0);
    let alert = trap
        .battle_state
        .active_trap_alert
        .as_ref()
        .expect("expected squash_stacked_conflict alert");
    assert_eq!(alert.id, "squash_stacked_conflict");

    // 2. Undo and play `rebase_onto_stacked` -> 0-conflict 1-step 3-star victory!
    engine.undo_step().unwrap();
    let onto = find_card_id(&engine, "rebase_onto_stacked");
    let win = engine.play_card(onto, "").unwrap();
    assert_eq!(win.command_output.exit_code, 0);
    assert_eq!(win.battle_state.outcome, "victory");
    assert_eq!(win.battle_state.star_rating, 3);
}

#[test]
fn ch4_01_linus_revert_merge_trap_detects_vanished_code_and_clears_via_revert_the_revert() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine = BattleEngine::start_puzzle_case(
        tmp.path(),
        &data_dir,
        "ch4_01_linus_revert_merge_trap",
        false,
    )
    .unwrap();

    let merge_id = find_card_id(&engine, "merge_no_ff");
    let revert_id = find_card_id(&engine, "revert");

    // Locate the Revert-of-Merge commit W at current main HEAD.
    let revert_merge_oid = engine.snapshot().head.commit_oid.clone();

    // 1. Naive re-merge of `feat/payment` silently loses `engine.ts` -> fires Linus trap alert!
    let trap = engine.play_card(merge_id, "feat/payment").unwrap();
    assert_eq!(trap.command_output.exit_code, 0);
    assert!(!engine.yours_dir().join("engine.ts").exists());
    assert_eq!(trap.battle_state.outcome, "ongoing");
    let alert = trap
        .battle_state
        .active_trap_alert
        .as_ref()
        .expect("expected revert_merge_vanished_code alert");
    assert_eq!(alert.id, "revert_merge_vanished_code");

    // 2. Undo -> Revert the Revert (W) -> Re-merge `feat/payment` -> 3-star victory with both files!
    engine.undo_step().unwrap();
    let rev_out = engine.play_card(revert_id, &revert_merge_oid).unwrap();
    assert_eq!(rev_out.command_output.exit_code, 0);
    assert!(engine.yours_dir().join("engine.ts").exists());

    let win = engine.play_card(merge_id, "feat/payment").unwrap();
    assert_eq!(win.command_output.exit_code, 0);
    assert!(engine.yours_dir().join("engine.ts").exists());
    assert!(engine.yours_dir().join("gateway_fix.ts").exists());
    assert_eq!(win.battle_state.outcome, "victory");
    assert_eq!(win.battle_state.star_rating, 3);
}

#[test]
fn ch4_06_rebase_i_secret_purge_drops_leaked_secret_commit_from_history() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine = BattleEngine::start_puzzle_case(
        tmp.path(),
        &data_dir,
        "ch4_06_rebase_i_secret_purge",
        false,
    )
    .unwrap();

    let plan = engine.request_rebase_plan("main").unwrap();
    assert_eq!(plan.commits.len(), 3);
    let ops: Vec<RebaseOp> = plan
        .commits
        .iter()
        .map(|c| RebaseOp {
            action: if c.summary.contains("leak secrets.key") {
                "drop".to_string()
            } else {
                "pick".to_string()
            },
            oid: c.oid.clone(),
            short_oid: c.short_oid.clone(),
            new_message: String::new(),
        })
        .collect();
    let (out, _, state) = engine.execute_interactive_rebase("main", &ops).unwrap();
    assert_eq!(out.exit_code, 0);
    assert_eq!(state.outcome, "victory");
    assert!(!engine.yours_dir().join("secrets.key").exists());
}

#[test]
fn ch4_07_midnight_release_crisis_grand_finale_clears_end_to_end() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine = BattleEngine::start_puzzle_case(
        tmp.path(),
        &data_dir,
        "ch4_07_midnight_release_crisis",
        false,
    )
    .unwrap();

    let fetch_up = find_card_id(&engine, "fetch_upstream");
    let ff = find_card_id(&engine, "merge_ff");
    let merge_no_ff = find_card_id(&engine, "merge_no_ff");
    let cp = find_card_id(&engine, "cherry_pick");
    let commit_id = find_card_id(&engine, "commit");
    let tag_id = find_card_id(&engine, "tag_release");

    // Locate the aes-256-gcm commit on legacy/patch.
    let cipher_oid = engine
        .snapshot()
        .commits
        .iter()
        .find(|c| c.summary.contains("aes-256-gcm"))
        .expect("aes-256-gcm commit")
        .oid
        .clone();

    // 1. Fetch upstream & FF release-2.0 to upstream/main.
    assert_eq!(engine.play_card(fetch_up, "").unwrap().command_output.exit_code, 0);
    assert_eq!(engine.play_card(ff, "upstream/main").unwrap().command_output.exit_code, 0);

    // 2. Merge feat/checkout (triggers conflict in checkout.ts), resolve keeping both, commit.
    let conf = engine.play_card(merge_no_ff, "feat/checkout").unwrap();
    assert_ne!(conf.command_output.exit_code, 0);
    engine
        .resolve_conflict_file(
            "checkout.ts",
            "export const currency = \"USD-STRICT\";\nexport const auditGuard = true;\nexport const taxEngine = \"v2\";\n",
            true,
        )
        .unwrap();
    assert_eq!(engine.play_card(commit_id, "").unwrap().command_output.exit_code, 0);

    // 3. Cherry-pick ONLY the aes-256-gcm commit (never bringing legacy_junk.ts!).
    assert_eq!(engine.play_card(cp, &cipher_oid).unwrap().command_output.exit_code, 0);
    assert!(!engine.yours_dir().join("legacy_junk.ts").exists());

    // 4. Tag v2.0.0 -> grand finale victory!
    let win = engine.play_card(tag_id, "").unwrap();
    assert_eq!(win.command_output.exit_code, 0);
    assert_eq!(win.battle_state.outcome, "victory");
}

#[test]
fn ch4_04_linux_bisect_first_parent_locates_culprit_pr_and_reverts_cleanly() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine = BattleEngine::start_puzzle_case(
        tmp.path(),
        &data_dir,
        "ch4_04_linux_bisect_first_parent",
        false,
    )
    .unwrap();

    // Start real `git bisect start --first-parent HEAD main~6` via tool card!
    let bisect_id = find_card_id(&engine, "bisect_first_parent");
    let started = engine.play_card(bisect_id, "").unwrap();
    assert_eq!(started.command_output.exit_code, 0);
    let bisect_state = engine.request_bisect_state();
    assert!(bisect_state.active);

    // Drive real git bisect to completion by checking `QUANTUM = 0` at each step.
    for _ in 0..6 {
        let content = fs::read_to_string(engine.yours_dir().join("scheduler.ts")).unwrap();
        let cmd = if content.contains("QUANTUM = 0") {
            "git bisect bad"
        } else {
            "git bisect good"
        };
        let out = engine.run_cli_command(cmd).unwrap();
        if out.command_output.screen_text.contains("is the first bad commit") {
            break;
        }
    }
    let reset = engine.run_cli_command("git bisect reset").unwrap();
    assert_eq!(reset.command_output.exit_code, 0);

    // Revert the culprit PR merge commit with `revert_merge` (`git revert -m 1 --no-edit <oid>`).
    let culprit_oid = engine
        .snapshot()
        .commits
        .iter()
        .find(|c| c.summary.contains("pr-3-sched") && c.parents.len() >= 2)
        .expect("Merge branch 'pr-3-sched' commit")
        .oid
        .clone();
    let rev_merge_id = find_card_id(&engine, "revert_merge");
    let win = engine.play_card(rev_merge_id, &culprit_oid).unwrap();
    assert_eq!(win.command_output.exit_code, 0);
    assert_eq!(win.battle_state.outcome, "victory");
}
