use std::fs;
use std::path::PathBuf;

use git_spire_core::{
    BattleEngine, BattleError, ContentCatalog, FileStatusKind, SpireMap,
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
                "expected card '{card_id}' in hand, got {:?}",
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
fn act0_tutorial_metadata_chain_and_map_isolation() {
    let data_dir = project_data_dir();
    let expected_chain = [
        ("tut_01_git_add", 1u32, "tut_02_git_commit"),
        ("tut_02_git_commit", 2u32, "tut_03_three_zones"),
        ("tut_03_three_zones", 3u32, "tut_04_git_restore"),
        ("tut_04_git_restore", 4u32, "tut_05_git_branch"),
        ("tut_05_git_branch", 5u32, "tut_06_first_combat"),
        ("tut_06_first_combat", 6u32, ""),
    ];

    for (id, expected_num, expected_next) in expected_chain {
        let def = ContentCatalog::load_encounter(&data_dir, id)
            .unwrap_or_else(|e| panic!("failed to load tutorial lesson {id}: {e}"));
        assert_eq!(def.meta.act, 0, "{id} must belong to act 0");
        assert_eq!(def.meta.floor, expected_num, "{id} floor must match lesson_number");
        let tut = def
            .tutorial
            .as_ref()
            .unwrap_or_else(|| panic!("{id} must define [tutorial] metadata"));
        assert_eq!(tut.lesson_number, expected_num);
        assert_eq!(tut.total_lessons, 6);
        assert_eq!(tut.next_encounter_id, expected_next);
        assert!(!tut.concept_badge.is_empty());
        assert!(!tut.concept_title.is_empty());
        assert!(!tut.why_play_cards.is_empty());
        assert!(!tut.command_explained.is_empty());
        assert!(!tut.watch_for.is_empty());
    }

    // Verify list_all_encounters sorts Act 0 cleanly first and keeps all 36 Acts 1–3 encounters intact.
    let summaries = ContentCatalog::list_all_encounters(&data_dir).unwrap();
    assert!(summaries.len() >= 42, "expected 6 tutorial + >=36 campaign encounters, got {}", summaries.len());
    for (idx, (id, _, _)) in expected_chain.iter().enumerate() {
        assert_eq!(summaries[idx].act, 0);
        assert_eq!(summaries[idx].id, *id);
    }

    // Verify SpireMap NEVER leaks Act 0 tutorial lessons into Acts 1–3 maps!
    let all_encounters = ContentCatalog::load_all_encounters(&data_dir).unwrap();
    for act in 1..=3 {
        for seed in 1..=20u64 {
            let map = SpireMap::generate(act, seed, &all_encounters);
            for node in &map.nodes {
                assert!(
                    !node.encounter_id.starts_with("tut_"),
                    "Act {act} seed {seed} node {} leaked tutorial encounter '{}'",
                    node.id,
                    node.encounter_id
                );
            }
        }
    }
}

#[test]
fn act0_full_six_lesson_interactive_tutorial_playthrough() {
    let tmp = TempDir::new().unwrap();
    let data_dir = project_data_dir();

    // ==================== LESSON 1: git add ====================
    let mut l1 = BattleEngine::start_tutorial_lesson(tmp.path(), &data_dir, "tut_01_git_add")
        .expect("start tut_01_git_add failed");
    let st1 = l1.battle_state();
    assert_eq!(st1.act, 0);
    assert_eq!(st1.outcome, "ongoing");
    assert_eq!(st1.enemy_subtitle, "基础教学训练场 · 零惩罚练习");
    assert!(
        st1.next_intent.is_none(),
        "Lesson 1 must NOT show enemy damage intent"
    );
    assert_eq!(st1.hand.len(), 1, "Lesson 1 must have ONLY 1 card in hand");
    assert_eq!(st1.hand[0].card_id, "add_all");
    assert_eq!(st1.draw_pile_count, 0);
    assert_eq!(st1.guidance.step_index, 1);
    assert_eq!(st1.guidance.total_steps, 1);
    assert_eq!(st1.guidance.recommended_card_id, "add_all");
    assert_eq!(st1.guidance.highlight_zone, "wd");
    let tut1 = st1.tutorial.as_ref().expect("Lesson 1 tutorial metadata missing");
    assert_eq!(tut1.lesson_number, 1);
    assert_eq!(tut1.next_encounter_id, "tut_02_git_commit");

    let add_id = find_card_id(&l1, "add_all");
    let out1 = l1.play_card(add_id, "").expect("Lesson 1 add_all failed");
    assert_eq!(out1.command_output.exit_code, 0);
    assert_eq!(out1.battle_state.outcome, "victory");
    assert!(
        out1.snapshot
            .files
            .iter()
            .any(|f| f.path == "hello.ts" && f.status == FileStatusKind::Staged),
        "hello.ts must be staged after Lesson 1 add_all"
    );
    let next_id = tut1.next_encounter_id.clone();

    // ==================== LESSON 2: git commit ====================
    let mut l2 = BattleEngine::start_tutorial_lesson(tmp.path(), &data_dir, &next_id)
        .expect("start tut_02_git_commit failed");
    let st2 = l2.battle_state();
    assert_eq!(st2.encounter_id, "tut_02_git_commit");
    assert_eq!(st2.enemy_subtitle, "基础教学训练场 · 零惩罚练习");
    assert!(st2.next_intent.is_none());
    assert_eq!(st2.hand.len(), 1, "Lesson 2 must have ONLY 1 card in hand");
    assert_eq!(st2.hand[0].card_id, "commit");
    assert_eq!(st2.guidance.step_index, 1);
    assert_eq!(st2.guidance.total_steps, 1);
    assert_eq!(st2.guidance.recommended_card_id, "commit");
    assert_eq!(st2.guidance.highlight_zone, "idx");
    let tut2 = st2.tutorial.as_ref().expect("Lesson 2 tutorial metadata missing");
    assert_eq!(tut2.lesson_number, 2);
    assert_eq!(tut2.next_encounter_id, "tut_03_three_zones");

    let commit_id = find_card_id(&l2, "commit");
    let out2 = l2.play_card(commit_id, "").expect("Lesson 2 commit failed");
    assert_eq!(out2.command_output.exit_code, 0);
    assert_eq!(out2.battle_state.outcome, "victory");
    let next_id = tut2.next_encounter_id.clone();

    // ==================== LESSON 3: WD -> IDX -> HD ====================
    let mut l3 = BattleEngine::start_tutorial_lesson(tmp.path(), &data_dir, &next_id)
        .expect("start tut_03_three_zones failed");
    let st3 = l3.battle_state();
    assert_eq!(st3.encounter_id, "tut_03_three_zones");
    assert!(st3.next_intent.is_none());
    assert_eq!(
        st3.hand.iter().map(|c| c.card_id.as_str()).collect::<Vec<_>>(),
        vec!["add_all", "commit"],
        "Lesson 3 must deal [add_all, commit] in exact pedagogical order"
    );
    assert_eq!(st3.guidance.step_index, 1);
    assert_eq!(st3.guidance.total_steps, 2);
    assert_eq!(st3.guidance.recommended_card_id, "add_all");
    let tut3 = st3.tutorial.as_ref().expect("Lesson 3 tutorial metadata missing");
    assert_eq!(tut3.lesson_number, 3);
    assert_eq!(tut3.next_encounter_id, "tut_04_git_restore");

    // Premature commit before add_all must be rejected with 0 AP lost!
    let premature_commit_id = find_card_id(&l3, "commit");
    let ap_before = l3.battle_state().ap;
    let err = l3
        .play_card(premature_commit_id, "")
        .expect_err("premature commit before staging must be rejected");
    assert!(
        matches!(err, BattleError::InvalidTarget { .. }),
        "expected InvalidTarget error, got {err:?}"
    );
    assert_eq!(
        l3.battle_state().ap,
        ap_before,
        "rejected premature commit must cost 0 AP"
    );

    // Step 1: add_all -> advances guidance to Step 2/2 (commit)
    let add_id = find_card_id(&l3, "add_all");
    let out3a = l3.play_card(add_id, "").expect("Lesson 3 add_all failed");
    assert_eq!(out3a.battle_state.outcome, "ongoing");
    assert_eq!(out3a.battle_state.guidance.step_index, 2);
    assert_eq!(out3a.battle_state.guidance.total_steps, 2);
    assert_eq!(out3a.battle_state.guidance.recommended_card_id, "commit");
    assert_eq!(out3a.battle_state.guidance.highlight_zone, "idx");

    // Step 2: commit -> immediate victory
    let commit_id = find_card_id(&l3, "commit");
    let out3b = l3.play_card(commit_id, "").expect("Lesson 3 commit failed");
    assert_eq!(out3b.battle_state.outcome, "victory");
    let next_id = tut3.next_encounter_id.clone();

    // ==================== LESSON 4: git restore <file> ====================
    let mut l4 = BattleEngine::start_tutorial_lesson(tmp.path(), &data_dir, &next_id)
        .expect("start tut_04_git_restore failed");
    let st4 = l4.battle_state();
    assert_eq!(st4.encounter_id, "tut_04_git_restore");
    assert!(st4.next_intent.is_none());
    assert_eq!(st4.hand.len(), 1);
    assert_eq!(st4.hand[0].card_id, "restore_wd");
    assert_eq!(st4.guidance.step_index, 1);
    assert_eq!(st4.guidance.total_steps, 1);
    assert_eq!(st4.guidance.recommended_card_id, "restore_wd");
    assert_eq!(st4.guidance.highlight_zone, "wd");
    let tut4 = st4.tutorial.as_ref().expect("Lesson 4 tutorial metadata missing");
    assert_eq!(tut4.lesson_number, 4);
    assert_eq!(tut4.next_encounter_id, "tut_05_git_branch");

    let restore_id = find_card_id(&l4, "restore_wd");
    let out4 = l4
        .play_card(restore_id, "config.ts")
        .expect("Lesson 4 restore_wd(config.ts) failed");
    assert_eq!(out4.command_output.exit_code, 0);
    assert_eq!(out4.battle_state.outcome, "victory");
    let restored_config = fs::read_to_string(l4.yours_dir().join("config.ts")).unwrap();
    assert!(
        restored_config.contains("timeout = 3000"),
        "config.ts must be restored to timeout = 3000, got: {restored_config}"
    );
    let next_id = tut4.next_encounter_id.clone();

    // ==================== LESSON 5: git switch -c + add + commit ====================
    let mut l5 = BattleEngine::start_tutorial_lesson(tmp.path(), &data_dir, &next_id)
        .expect("start tut_05_git_branch failed");
    let st5 = l5.battle_state();
    assert_eq!(st5.encounter_id, "tut_05_git_branch");
    assert!(st5.next_intent.is_none());
    assert_eq!(
        st5.hand.iter().map(|c| c.card_id.as_str()).collect::<Vec<_>>(),
        vec!["switch_create", "add_all", "commit"],
        "Lesson 5 must preserve exact left-to-right card order"
    );
    assert_eq!(st5.guidance.step_index, 1);
    assert_eq!(st5.guidance.total_steps, 3);
    assert_eq!(st5.guidance.recommended_card_id, "switch_create");
    assert_eq!(st5.guidance.highlight_zone, "dag");
    let tut5 = st5.tutorial.as_ref().expect("Lesson 5 tutorial metadata missing");
    assert_eq!(tut5.lesson_number, 5);
    assert_eq!(tut5.next_encounter_id, "tut_06_first_combat");

    // Step 1: switch_create -> creates & switches to feat/patch
    let sw_id = find_card_id(&l5, "switch_create");
    let out5a = l5.play_card(sw_id, "").expect("Lesson 5 switch_create failed");
    assert_eq!(out5a.battle_state.outcome, "ongoing");
    assert_eq!(out5a.snapshot.head.target, "refs/heads/feat/patch");
    assert_eq!(out5a.battle_state.guidance.step_index, 2);
    assert_eq!(out5a.battle_state.guidance.recommended_card_id, "add_all");
    assert_eq!(out5a.battle_state.guidance.highlight_zone, "wd");

    // Step 2: add_all -> stages patch.ts
    let add_id = find_card_id(&l5, "add_all");
    let out5b = l5.play_card(add_id, "").expect("Lesson 5 add_all failed");
    assert_eq!(out5b.battle_state.outcome, "ongoing");
    assert_eq!(out5b.battle_state.guidance.step_index, 3);
    assert_eq!(out5b.battle_state.guidance.recommended_card_id, "commit");
    assert_eq!(out5b.battle_state.guidance.highlight_zone, "idx");

    // Step 3: commit -> commits on feat/patch and wins
    let commit_id = find_card_id(&l5, "commit");
    let out5c = l5.play_card(commit_id, "").expect("Lesson 5 commit failed");
    assert_eq!(out5c.battle_state.outcome, "victory");
    let next_id = tut5.next_encounter_id.clone();

    // ==================== LESSON 6: First Real Combat Drill ====================
    let mut l6 = BattleEngine::start_tutorial_lesson(tmp.path(), &data_dir, &next_id)
        .expect("start tut_06_first_combat failed");
    let st6 = l6.battle_state();
    assert_eq!(st6.encounter_id, "tut_06_first_combat");
    assert_eq!(st6.enemy_subtitle, "实战演习 · 理解 AP 与回合意图");
    let intent6 = st6
        .next_intent
        .as_ref()
        .expect("Lesson 6 must show Turn 1 enemy intent (-6 damage)");
    assert_eq!(intent6.damage, 6);
    assert_eq!(st6.hp, 80);
    assert_eq!(st6.ap, 3);
    assert_eq!(st6.guidance.step_index, 1);
    assert_eq!(st6.guidance.total_steps, 3);
    assert_eq!(st6.guidance.recommended_card_id, "restore_wd");
    assert_eq!(st6.guidance.highlight_zone, "wd");
    let tut6 = st6.tutorial.as_ref().expect("Lesson 6 tutorial metadata missing");
    assert_eq!(tut6.lesson_number, 6);
    assert_eq!(tut6.total_lessons, 6);
    assert!(tut6.next_encounter_id.is_empty());

    // Step 1: restore_wd("broken.ts")
    let restore_id = find_card_id(&l6, "restore_wd");
    let out6a = l6
        .play_card(restore_id, "broken.ts")
        .expect("Lesson 6 restore_wd(broken.ts) failed");
    assert_eq!(out6a.battle_state.outcome, "ongoing");
    assert_eq!(out6a.battle_state.ap, 2);
    assert_eq!(out6a.battle_state.guidance.step_index, 2);
    assert_eq!(out6a.battle_state.guidance.recommended_card_id, "add_all");
    assert_eq!(out6a.battle_state.guidance.highlight_zone, "wd");

    // Step 2: add_all
    let add_id = find_card_id(&l6, "add_all");
    let out6b = l6.play_card(add_id, "").expect("Lesson 6 add_all failed");
    assert_eq!(out6b.battle_state.outcome, "ongoing");
    assert_eq!(out6b.battle_state.ap, 1);
    assert_eq!(out6b.battle_state.guidance.step_index, 3);
    assert_eq!(out6b.battle_state.guidance.recommended_card_id, "commit");
    assert_eq!(out6b.battle_state.guidance.highlight_zone, "idx");

    // Step 3: commit -> Turn 1 flawless victory with 0 damage taken!
    let commit_id = find_card_id(&l6, "commit");
    let out6c = l6.play_card(commit_id, "").expect("Lesson 6 commit failed");
    assert_eq!(out6c.battle_state.outcome, "victory");
    assert_eq!(out6c.battle_state.turn, 1);
    assert_eq!(out6c.battle_state.hp, 80, "winning on Turn 1 must avoid the -6 enemy damage");
}
