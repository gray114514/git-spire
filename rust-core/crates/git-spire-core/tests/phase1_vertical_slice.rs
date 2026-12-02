use std::collections::HashMap;
use std::path::PathBuf;
use std::time::Instant;

use git_spire_core::{
    BattleEngine, BattleError, ContentCatalog, DEFAULT_DRAW_COUNT, DeckZones, FileStatusKind,
    RepoState, SplitMix64, classify_cli_ap_cost, complete_input, compute_unified_hunks,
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

/// Helper to draw through turns until a specific `card_id` is in hand (for deterministic testing).
fn ensure_card_in_hand(engine: &mut BattleEngine, card_id: &str) -> u64 {
    for _ in 0..8 {
        if let Some(card) = engine.zones().hand.iter().find(|c| c.card_id == card_id) {
            return card.instance_id;
        }
        engine.end_turn().expect("end_turn should succeed");
    }
    panic!("card '{card_id}' never appeared in hand within 8 turns");
}

#[test]
fn end_to_end_card_playthrough_victory_on_act2_hotfix_beast() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    // Seed 42: deterministic deck shuffle.
    let mut engine = BattleEngine::start_encounter(
        tmp.path(),
        &data_dir,
        "act2_hotfix_beast",
        42,
        false,
    )
    .expect("start_encounter failed");

    let initial_state = engine.battle_state();
    assert_eq!(initial_state.encounter_id, "act2_hotfix_beast");
    assert_eq!(initial_state.outcome, "ongoing");
    assert_eq!(initial_state.hp, 80);
    assert_eq!(initial_state.ap, 3);
    assert!(initial_state.pure_cli_intact);
    assert_eq!(initial_state.hand.len(), 5);
    assert_eq!(initial_state.assertions.len(), 2);
    assert!(!initial_state.assertions[0].passed);
    assert!(!initial_state.assertions[1].passed);

    // 1. Clean the dirty worktree (`ui.ts`, `.gitignore`) by playing `stash` (or `add_all` + `commit`).
    let stash_id = ensure_card_in_hand(&mut engine, "stash");
    let stash_out = engine
        .play_card(stash_id, "")
        .expect("playing stash card failed");
    assert_eq!(stash_out.command_output.exit_code, 0);
    assert!(
        !stash_out.battle_state.pure_cli_intact,
        "playing a card must clear pure_cli_intact"
    );

    // 2. Make sure Turn 1 enemy push (`urgent hotfix` modifying auth.ts on origin/main) has executed.
    // Note: if `ensure_card_in_hand` already ended Turn 1, origin already has `urgent hotfix`;
    // otherwise end Turn 1 now so enemy pushes `urgent hotfix` and applies intent damage (mitigated by pre_commit_shield).
    if engine.battle_state().turn == 1 {
        let (_snap, st) = engine.end_turn().expect("end_turn 1 failed");
        assert!(
            st.last_event_tags.iter().any(|t| t == "enemy_pushed"),
            "enemy Turn 1 should push urgent hotfix, tags={:?}",
            st.last_event_tags
        );
        // 15 damage - 5 from pre_commit_shield = 10 damage -> 70 HP.
        assert_eq!(st.hp, 70, "pre_commit_shield should reduce 15 dmg to 10");
    }

    // 3. Play `fetch` card to pull origin/main updates (including urgent hotfix!).
    let fetch_id = ensure_card_in_hand(&mut engine, "fetch");
    let fetch_out = engine
        .play_card(fetch_id, "")
        .expect("playing fetch card failed");
    assert_eq!(fetch_out.command_output.exit_code, 0);
    assert!(
        fetch_out.battle_state.assertions[0].passed,
        "assertion 0 (fetched origin/main) must pass after fetch"
    );

    // 4. Ensure origin/main is synced and we have `rebase` in hand with >= 2 AP.
    let rebase_id = loop {
        if !engine.battle_state().assertions[0].passed {
            if engine.battle_state().ap < 1 {
                engine.end_turn().unwrap();
            }
            let f_id = ensure_card_in_hand(&mut engine, "fetch");
            if engine.battle_state().ap < 1 {
                engine.end_turn().unwrap();
                continue;
            }
            let _ = engine.play_card(f_id, "").unwrap();
            continue;
        }
        let r_id = ensure_card_in_hand(&mut engine, "rebase");
        if !engine.battle_state().assertions[0].passed {
            continue;
        }
        if engine.battle_state().ap < 2 {
            engine.end_turn().unwrap();
            continue;
        }
        break r_id;
    };

    let preview = engine.preview_card_target(rebase_id, "origin/main");
    assert!(preview.valid, "rebase preview must be valid: {:?}", preview);
    assert_eq!(preview.command_preview, "git rebase origin/main");
    assert_eq!(preview.preview_mode, "rebase_ghost");
    assert_eq!(
        preview.projected_commits.len(),
        2,
        "should preview the 2 commits on feat/auth (`add oauth`, `token guard`)"
    );
    assert_eq!(preview.projected_commits[0].summary, "add oauth");
    assert_eq!(preview.projected_commits[1].summary, "token guard");

    // 5. Play `rebase` targeting `origin/main` -> hits REAL conflict on `auth.ts`!
    let rebase_out = engine
        .play_card(rebase_id, "origin/main")
        .expect("play_card(rebase) should execute cleanly even on conflict");
    assert_ne!(
        rebase_out.command_output.exit_code, 0,
        "git rebase origin/main should stop with non-zero conflict exit code"
    );
    assert_eq!(rebase_out.snapshot.repo_state, RepoState::Rebasing);
    assert!(
        rebase_out
            .snapshot
            .files
            .iter()
            .any(|f| f.path == "auth.ts" && f.status == FileStatusKind::Conflicted),
        "auth.ts must be detected as Conflicted in gix snapshot"
    );
    assert!(
        rebase_out
            .battle_state
            .hand
            .iter()
            .any(|c| c.card_id == "conflict_curse" && c.linked_file == "auth.ts"),
        "Conflict Curse linked to auth.ts must be injected into hand"
    );
    assert!(
        rebase_out
            .battle_state
            .last_event_tags
            .iter()
            .any(|t| t == "conflict_injected")
    );

    // 6. Attempting to play the Conflict Curse must fail with CardUnplayable.
    let curse_id = rebase_out
        .battle_state
        .hand
        .iter()
        .find(|c| c.card_id == "conflict_curse")
        .unwrap()
        .instance_id;
    let err = engine.play_card(curse_id, "").unwrap_err();
    assert!(matches!(err, BattleError::CardUnplayable(_)));

    // 7. Parse 3-way conflict blocks in `auth.ts` (diff3 style enabled in sandbox gitconfig).
    let conflict_data = engine
        .request_conflict_file("auth.ts")
        .expect("parse_conflict_file failed");
    assert_eq!(conflict_data.path, "auth.ts");
    assert_eq!(conflict_data.blocks.len(), 1);
    let block = &conflict_data.blocks[0];
    assert!(
        block.current_lines.iter().any(|l| l.contains("hotfix-patch")),
        "HEAD side during rebase should contain hotfix-patch: {:?}",
        block
    );
    assert!(
        block.incoming_lines.iter().any(|l| l.contains("oauth2")),
        "Incoming commit side should contain oauth2: {:?}",
        block
    );
    assert!(
        block.base_lines.iter().any(|l| l.contains("v1")),
        "diff3 base section should contain v1: {:?}",
        block
    );

    // 8. Resolve conflict & stage with `git add auth.ts` (0 AP) -> verify Curse purged and `rebase_continue` card appears!
    let resolved_step1 = "export const auth = \"oauth2+hotfix\";\n";
    let (add_out, snap_after_add, state_after_add) = engine
        .resolve_conflict_file("auth.ts", resolved_step1, true)
        .expect("resolve_conflict_file failed");
    assert_eq!(add_out.unwrap().exit_code, 0);
    assert!(
        !snap_after_add
            .files
            .iter()
            .any(|f| f.status == FileStatusKind::Conflicted)
    );
    assert!(
        !state_after_add
            .hand
            .iter()
            .any(|c| c.card_id == "conflict_curse"),
        "Conflict Curse must be purged after resolving & staging auth.ts"
    );
    assert!(
        state_after_add
            .last_event_tags
            .iter()
            .any(|t| t == "curse_purged")
    );

    // 9. Play 0-AP `rebase_continue` card(s) until rebase finishes (note: 2nd commit `token guard`
    // may also touch auth.ts and conflict or apply cleanly — handle any subsequent conflict cleanly).
    for _ in 0..4 {
        let st = engine.battle_state();
        if st.outcome == "victory" {
            break;
        }
        if let Some(curse) = st.hand.iter().find(|c| c.card_id == "conflict_curse") {
            let file = curse.linked_file.clone();
            engine
                .resolve_conflict_file(
                    &file,
                    "export const auth = \"oauth2+hotfix\";\nexport const guard = true;\n",
                    true,
                )
                .expect("resolve subsequent conflict failed");
            continue;
        }
        if let Some(cont) = st.hand.iter().find(|c| c.card_id == "rebase_continue") {
            let cont_id = cont.instance_id;
            let _ = engine
                .play_card(cont_id, "")
                .expect("rebase_continue card failed");
        }
    }

    let final_state = engine.battle_state();
    assert_eq!(
        engine.snapshot().repo_state,
        RepoState::Clean,
        "repo must return to Clean state after rebase finishes"
    );
    assert!(
        final_state.assertions.iter().all(|a| a.passed),
        "all win conditions must pass: {:?}",
        final_state.assertions
    );
    assert_eq!(final_state.outcome, "victory");
    assert!(!final_state.pure_cli_intact);
    engine
        .zones()
        .verify_zone_invariant(engine.starter_deck_size())
        .expect("zone invariant must hold at victory");
}

#[test]
fn end_to_end_pure_cli_victory_on_act2_hotfix_beast() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    let mut engine = BattleEngine::start_encounter(
        tmp.path(),
        &data_dir,
        "act2_hotfix_beast",
        99,
        true, // Pure CLI challenge mode enabled!
    )
    .expect("start_encounter failed");

    assert!(engine.battle_state().pure_cli_mode);
    assert!(engine.battle_state().pure_cli_intact);
    assert!(!engine.battle_state().can_undo);

    // Read-only CLI commands cost 0 AP.
    assert_eq!(classify_cli_ap_cost("git status -sb"), 0);
    assert_eq!(classify_cli_ap_cost("git log --oneline -n 5"), 0);
    assert_eq!(classify_cli_ap_cost("git branch -a"), 0);
    assert_eq!(classify_cli_ap_cost("git rebase --continue"), 0);
    assert_eq!(classify_cli_ap_cost("git fetch origin"), 1);
    assert_eq!(classify_cli_ap_cost("git rebase origin/main"), 2);

    let status_out = engine.run_cli_command("git status -sb").unwrap();
    assert_eq!(status_out.ap_spent, 0);
    assert_eq!(status_out.battle_state.ap, 3);
    assert!(status_out.battle_state.pure_cli_intact);

    // Clean worktree with `git stash -u` (1 AP).
    let stash_out = engine.run_cli_command("git stash -u").unwrap();
    assert_eq!(stash_out.ap_spent, 1);
    assert_eq!(stash_out.battle_state.ap, 2);

    // End Turn 1 -> AI teammate pushes `urgent hotfix` to origin/main.
    let (_snap, st_turn2) = engine.end_turn().unwrap();
    assert_eq!(st_turn2.turn, 2);
    assert_eq!(st_turn2.ap, 3);
    assert!(st_turn2.pure_cli_intact);

    // Fetch origin (1 AP) + rebase origin/main (2 AP) = 3 AP total in Turn 2!
    let fetch_out = engine.run_cli_command("git fetch origin").unwrap();
    assert_eq!(fetch_out.ap_spent, 1);
    assert_eq!(fetch_out.battle_state.ap, 2);
    assert!(fetch_out.battle_state.assertions[0].passed);

    let rebase_out = engine.run_cli_command("git rebase origin/main").unwrap();
    assert_eq!(rebase_out.ap_spent, 2);
    assert_eq!(rebase_out.battle_state.ap, 0);
    assert_eq!(rebase_out.snapshot.repo_state, RepoState::Rebasing);
    assert!(rebase_out.battle_state.pure_cli_intact);

    // Resolve conflicts via file resolver (0 AP) + `git rebase --continue` (0 AP even at 0 AP remaining!).
    for _ in 0..4 {
        if engine.battle_state().outcome == "victory" {
            break;
        }
        let conflicted: Vec<String> = engine
            .snapshot()
            .files
            .iter()
            .filter(|f| f.status == FileStatusKind::Conflicted)
            .map(|f| f.path.clone())
            .collect();
        for rel in conflicted {
            engine
                .resolve_conflict_file(
                    &rel,
                    "export const auth = \"oauth2+hotfix\";\nexport const guard = true;\n",
                    true,
                )
                .unwrap();
        }
        if engine.snapshot().repo_state == RepoState::Rebasing {
            let cont = engine.run_cli_command("git rebase --continue").unwrap();
            assert_eq!(cont.ap_spent, 0);
        }
    }

    let final_state = engine.battle_state();
    assert_eq!(final_state.outcome, "victory");
    assert!(
        final_state.pure_cli_intact,
        "pure_cli_intact MUST remain true on pure CLI victory"
    );
    assert!(
        final_state
            .last_event_tags
            .iter()
            .any(|t| t == "pure_cli_master"),
        "Pure CLI victory must emit pure_cli_master badge tag"
    );
}

#[test]
fn card_zone_invariant_1000_random_turns_and_shuffle_uniformity() {
    let data_dir = project_data_dir();
    let catalog = ContentCatalog::load_from_dir(&data_dir).unwrap();
    let encounter = ContentCatalog::load_encounter(&data_dir, "act2_hotfix_beast").unwrap();
    let deck_size = encounter.meta.starter_deck.len();

    // 1. Determinism check: identical seed yields identical draw sequence.
    let mut d1 = DeckZones::from_starter_deck(&encounter.meta.starter_deck, &catalog, 1337).unwrap();
    let mut d2 = DeckZones::from_starter_deck(&encounter.meta.starter_deck, &catalog, 1337).unwrap();
    d1.draw(DEFAULT_DRAW_COUNT);
    d2.draw(DEFAULT_DRAW_COUNT);
    let ids1: Vec<u64> = d1.hand.iter().map(|c| c.instance_id).collect();
    let ids2: Vec<u64> = d2.hand.iter().map(|c| c.instance_id).collect();
    assert_eq!(ids1, ids2, "same seed must produce identical opening hand");

    // 2. 1,000 random turns simulating play -> limbo -> discard/exhaust -> end-of-turn -> redraw.
    let mut zones =
        DeckZones::from_starter_deck(&encounter.meta.starter_deck, &catalog, 2026).unwrap();
    let mut bot_rng = SplitMix64::new(777);
    zones.draw(DEFAULT_DRAW_COUNT);
    zones.verify_zone_invariant(deck_size).unwrap();

    for _turn in 0..1000 {
        let plays = bot_rng.next_usize_inclusive(3);
        for _ in 0..plays {
            let playable: Vec<u64> = zones
                .hand
                .iter()
                .filter(|c| !c.unplayable)
                .map(|c| c.instance_id)
                .collect();
            if playable.is_empty() {
                break;
            }
            let pick = playable[bot_rng.next_usize_inclusive(playable.len() - 1)];
            let _ = zones.move_hand_to_limbo(pick).unwrap();
            zones.verify_zone_invariant(deck_size).unwrap();
            zones.finish_from_limbo(pick);
            zones.verify_zone_invariant(deck_size).unwrap();
        }
        zones.discard_non_retain_hand();
        zones.verify_zone_invariant(deck_size).unwrap();
        zones.draw(DEFAULT_DRAW_COUNT);
        zones.verify_zone_invariant(deck_size).unwrap();
    }

    // 3. Shuffle uniformity chi-square test (card-game skill §6):
    // 4-card deck shuffled 24,000 times -> 24 permutations, expected 1,000 each; chi2 < 41.6 (p < 0.01).
    let mut rng = SplitMix64::new(424242);
    let mut counts: HashMap<[u8; 4], usize> = HashMap::new();
    for _ in 0..24_000 {
        let mut arr = [0u8, 1, 2, 3];
        rng.shuffle(&mut arr);
        *counts.entry(arr).or_insert(0) += 1;
    }
    assert_eq!(counts.len(), 24, "all 24 permutations must appear");
    let chi_sq: f64 = counts
        .values()
        .map(|&obs| {
            let diff = obs as f64 - 1000.0;
            diff * diff / 1000.0
        })
        .sum();
    assert!(
        chi_sq < 41.6,
        "Fisher-Yates chi-square too high (biased shuffle?): {chi_sq:.2}"
    );
}

#[test]
fn tab_completion_accuracy_and_sub_millisecond_latency() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();
    let engine =
        BattleEngine::start_encounter(tmp.path(), &data_dir, "act2_hotfix_beast", 7, false)
            .unwrap();
    let snap = engine.snapshot();

    let started = Instant::now();
    let items = complete_input("git rebase ori", Some(snap));
    let elapsed_us = started.elapsed().as_micros();

    assert!(
        elapsed_us < 1000,
        "tab completion took {elapsed_us}us, exceeding 1ms budget"
    );
    assert!(
        items.iter().any(|i| i.label == "origin/main" && i.insert_text == "git rebase origin/main"),
        "expected origin/main completion, got: {:?}",
        items
    );

    let add_items = complete_input("git add u", Some(snap));
    assert!(
        add_items.iter().any(|i| i.label == "ui.ts"),
        "expected dirty file ui.ts completion, got: {:?}",
        add_items
    );

    let sub_items = complete_input("git reb", Some(snap));
    assert!(
        sub_items.iter().any(|i| i.label == "rebase"),
        "expected subcommand rebase completion, got: {:?}",
        sub_items
    );
}

#[test]
fn undo_step_restores_commit_graph_and_battle_state() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();
    let mut engine =
        BattleEngine::start_encounter(tmp.path(), &data_dir, "act2_hotfix_beast", 11, false)
            .unwrap();

    let before_head = engine.snapshot().head.commit_oid.clone();
    let before_ap = engine.battle_state().ap;
    let before_commit_count = engine.snapshot().commits.len();
    assert!(!engine.battle_state().can_undo);

    // Stage and commit ui.ts via CLI (costs 1 + 1 = 2 AP).
    engine.run_cli_command("git add ui.ts").unwrap();
    engine.run_cli_command("git commit -m \"temp ui\"").unwrap();

    assert_ne!(engine.snapshot().head.commit_oid, before_head);
    assert_eq!(engine.battle_state().ap, before_ap - 2);
    assert!(engine.battle_state().can_undo);
    assert_eq!(engine.snapshot().commits.len(), before_commit_count + 1);

    // Undo commit step -> HEAD returns to before_head, AP returns to before_ap - 1.
    let (snap1, st1) = engine.undo_step().unwrap();
    assert_eq!(snap1.head.commit_oid, before_head);
    assert_eq!(st1.ap, before_ap - 1);

    // Undo add step -> AP returns to full before_ap, ui.ts is untracked again.
    let (snap2, st2) = engine.undo_step().unwrap();
    assert_eq!(st2.ap, before_ap);
    assert!(
        snap2
            .files
            .iter()
            .any(|f| f.path == "ui.ts" && f.status == FileStatusKind::Untracked)
    );
    assert!(!st2.can_undo);
}

#[test]
fn file_diff_hunks_parse_accurately() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();
    let engine =
        BattleEngine::start_encounter(tmp.path(), &data_dir, "act2_hotfix_beast", 5, false)
            .unwrap();

    // Modify auth.ts in workdir to test `request_file_diff`.
    let auth_path = engine.yours_dir().join("auth.ts");
    std::fs::write(
        &auth_path,
        "export const auth = \"oauth2\";\nexport const guard = false;\nexport const audit = 1;\n",
    )
    .unwrap();

    let diff = engine.request_file_diff("auth.ts").unwrap();
    assert_eq!(diff.path, "auth.ts");
    assert_eq!(diff.status, FileStatusKind::Modified);
    assert_eq!(diff.hunks.len(), 1);
    let hunk = &diff.hunks[0];
    assert!(hunk.header.starts_with("@@ -"));
    assert!(hunk.lines.iter().any(|l| l.kind == "-" && l.text.contains("guard = true")));
    assert!(hunk.lines.iter().any(|l| l.kind == "+" && l.text.contains("guard = false")));
    assert!(hunk.lines.iter().any(|l| l.kind == "+" && l.text.contains("audit = 1")));

    // Standalone pure hunk helper sanity check.
    let hunks = compute_unified_hunks("a\nb\nc\n", "a\nB\nc\nd\n", 1);
    assert_eq!(hunks.len(), 1);
}
