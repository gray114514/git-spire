use std::collections::HashSet;
use std::fs;
use std::path::PathBuf;

use git_spire_core::{
    BattleEngine, ContentCatalog, EncounterDef, FileStatusKind, LayoutConfig, RebaseOp,
    RunCardInstance, RunError, RunState, SAVE_FILENAME, SandboxManager, SelectNodeOutcome,
    SpireMap, WinConditionCheck, WinConditionDef, build_rebase_plan, compute_file_hunks,
    evaluate_win_conditions, execute_interactive_rebase, initialize_encounter_sandbox,
    read_repo_snapshot, read_xray_graph, stage_selected_hunks,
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

#[test]
fn selective_hunk_staging_stages_only_chosen_hunks_and_keeps_secret_in_workdir() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let dir = sandbox.create_encounter_sandbox("hunk_stage_test").unwrap();
    let yours = dir.join("yours");

    sandbox
        .run_isolated_git(&dir, "yours", &["init", "-b", "main"])
        .unwrap();

    // Create a file with plenty of context separation so 3 distinct unified hunks are produced.
    let base_content = [
        "export function bindSubmit(btn: Button) {",
        "  btn.onClick(submitForm);",
        "}",
        "// line 04",
        "// line 05",
        "// line 06",
        "// line 07",
        "// line 08",
        "// line 09",
        "// line 10",
        "async function fetchProfile(id: string) {",
        "  return api.get(`/users/${id}`);",
        "}",
        "// line 14",
        "// line 15",
        "// line 16",
        "// line 17",
        "// line 18",
        "// line 19",
        "// line 20",
        "export function renderList(items: string[]) {",
        "  return renderRows(items);",
        "}",
    ]
    .join("\n")
        + "\n";

    fs::write(yours.join("ui.ts"), &base_content).unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "ui.ts"])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "feat: initial ui"])
        .unwrap();

    // Modify 3 separated regions:
    // - Hunk 0: clean debounce logic (WANT TO STAGE)
    // - Hunk 1: dirty debug secret key (MUST NOT STAGE)
    // - Hunk 2: clean empty-state skeleton (WANT TO STAGE)
    let dirty_content = [
        "export function bindSubmit(btn: Button) {",
        "  const guard = createDebounce(180);",
        "  btn.onClick(() => guard.run(submitForm));",
        "}",
        "// line 04",
        "// line 05",
        "// line 06",
        "// line 07",
        "// line 08",
        "// line 09",
        "// line 10",
        "async function fetchProfile(id: string) {",
        "  console.log(\"DEBUG\", DEV_SECRET_KEY);",
        "  return api.get(`/users/${id}`);",
        "}",
        "// line 14",
        "// line 15",
        "// line 16",
        "// line 17",
        "// line 18",
        "// line 19",
        "// line 20",
        "export function renderList(items: string[]) {",
        "  if (!items.length) return renderSkeletonGrid(4);",
        "  return renderRows(items);",
        "}",
    ]
    .join("\n")
        + "\n";

    fs::write(yours.join("ui.ts"), &dirty_content).unwrap();

    let diff = compute_file_hunks(&yours, "ui.ts").expect("compute_file_hunks failed");
    assert_eq!(diff.hunks.len(), 3, "expected exactly 3 separated hunks");

    // Stage ONLY hunks 0 and 2 (skipping middle dirty secret hunk 1).
    let out = stage_selected_hunks(&sandbox, &dir, &yours, "ui.ts", &[0, 2])
        .expect("stage_selected_hunks failed");
    assert_eq!(out.exit_code, 0);
    assert!(
        out.command.contains("git add -p ui.ts (y, n, y)"),
        "expected git add -p echo, got: {}",
        out.command
    );

    // Inspect real Git Index (`git show :ui.ts`).
    let index_content = sandbox
        .run_isolated_git(&dir, "yours", &["show", ":ui.ts"])
        .unwrap();
    assert!(
        index_content.contains("createDebounce(180)"),
        "hunk 0 must be staged in Index"
    );
    assert!(
        index_content.contains("renderSkeletonGrid(4)"),
        "hunk 2 must be staged in Index"
    );
    assert!(
        !index_content.contains("DEV_SECRET_KEY"),
        "hunk 1 secret MUST NOT be in Index!\nIndex:\n{index_content}"
    );

    // Inspect remaining unstaged Workdir diff (`git diff ui.ts`).
    let unstaged_diff = sandbox
        .run_isolated_git(&dir, "yours", &["diff", "ui.ts"])
        .unwrap();
    assert!(
        unstaged_diff.contains("DEV_SECRET_KEY"),
        "hunk 1 secret must remain ONLY in Workdir diff:\n{unstaged_diff}"
    );
    assert!(
        !unstaged_diff.contains("createDebounce"),
        "hunk 0 should no longer appear in unstaged diff"
    );
    assert!(
        !unstaged_diff.contains("renderSkeletonGrid"),
        "hunk 2 should no longer appear in unstaged diff"
    );

    // Verify gix snapshot reports `StagedAndModified`!
    let snap = read_repo_snapshot(&yours, "yours", 50, LayoutConfig::default()).unwrap();
    let ui_status = snap.files.iter().find(|f| f.path == "ui.ts").unwrap();
    assert_eq!(ui_status.status, FileStatusKind::StagedAndModified);
}

#[test]
fn interactive_rebase_pick_squash_drop_reword_collapses_real_git_history() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let dir = sandbox.create_encounter_sandbox("rebase_i_test").unwrap();
    let yours = dir.join("yours");

    sandbox
        .run_isolated_git(&dir, "yours", &["init", "-b", "main"])
        .unwrap();
    fs::write(yours.join("base.ts"), "export const base = true;\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "."])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "chore: base"])
        .unwrap();

    // Branch off main and create 4 commits.
    sandbox
        .run_isolated_git(&dir, "yours", &["switch", "-c", "feat/oauth"])
        .unwrap();

    // Commit 1 (will pick)
    fs::write(yours.join("auth.ts"), "export const oauth = true;\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "."])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "feat(auth): add oauth2"])
        .unwrap();

    // Commit 2 (will squash into Commit 1)
    fs::write(
        yours.join("auth.ts"),
        "export const oauth = true;\nexport const guard = true;\n",
    )
    .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "."])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "fix: token guard"])
        .unwrap();

    // Commit 3 (will drop — leaked secret file!)
    fs::write(yours.join("leaked_secret.env"), "SECRET=oops\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "."])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "wip: temp .env secret"])
        .unwrap();

    // Commit 4 (will reword)
    fs::write(yours.join("README.md"), "# OAuth Callback Spec\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "."])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "fix typo"])
        .unwrap();

    // 1. Build plan via pure gix.
    let plan = build_rebase_plan(&yours, "main").expect("build_rebase_plan failed");
    assert_eq!(plan.base_ref, "main");
    assert_eq!(plan.base_summary, "chore: base");
    assert_eq!(plan.commits.len(), 4);
    assert_eq!(plan.commits[0].summary, "feat(auth): add oauth2");
    assert_eq!(plan.commits[1].summary, "fix: token guard");
    assert_eq!(plan.commits[2].summary, "wip: temp .env secret");
    assert_eq!(plan.commits[3].summary, "fix typo");

    // 2. Execute real `git rebase -i main` with pick / squash / drop / reword.
    let ops = vec![
        RebaseOp {
            oid: plan.commits[0].oid.clone(),
            short_oid: plan.commits[0].short_oid.clone(),
            action: "pick".to_string(),
            new_message: String::new(),
        },
        RebaseOp {
            oid: plan.commits[1].oid.clone(),
            short_oid: plan.commits[1].short_oid.clone(),
            action: "squash".to_string(),
            new_message: "feat(auth): oauth2 + token guard".to_string(),
        },
        RebaseOp {
            oid: plan.commits[2].oid.clone(),
            short_oid: plan.commits[2].short_oid.clone(),
            action: "drop".to_string(),
            new_message: String::new(),
        },
        RebaseOp {
            oid: plan.commits[3].oid.clone(),
            short_oid: plan.commits[3].short_oid.clone(),
            action: "reword".to_string(),
            new_message: "docs: update oauth callback spec".to_string(),
        },
    ];

    let out = execute_interactive_rebase(&sandbox, &dir, &yours, "main", &ops)
        .expect("execute_interactive_rebase failed");
    assert_eq!(
        out.exit_code, 0,
        "interactive rebase should exit 0, output:\n{}",
        out.screen_text
    );

    // 3. Verify real Git history collapsed from 4 commits above main to 2 atomic commits!
    let log = sandbox
        .run_isolated_git(&dir, "yours", &["log", "main..HEAD", "--format=%s"])
        .unwrap();
    let subjects: Vec<&str> = log.lines().filter(|l| !l.trim().is_empty()).collect();
    assert_eq!(
        subjects,
        vec![
            "docs: update oauth callback spec",
            "feat(auth): oauth2 + token guard",
        ],
        "expected 2 atomic commits with reworded + squashed messages"
    );

    // Dropped secret file must be gone from working tree AND HEAD history.
    assert!(!yours.join("leaked_secret.env").exists());
    let auth_text = fs::read_to_string(yours.join("auth.ts")).unwrap();
    assert!(auth_text.contains("oauth = true"));
    assert!(auth_text.contains("guard = true"));
    assert!(yours.join("README.md").exists());
}

#[test]
fn xray_object_graph_deduplicates_unmodified_blobs_across_commits() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let dir = sandbox.create_encounter_sandbox("xray_test").unwrap();
    let yours = dir.join("yours");

    sandbox
        .run_isolated_git(&dir, "yours", &["init", "-b", "main"])
        .unwrap();

    // Commit 1: `shared.ts` + `changing.ts`
    fs::write(
        yours.join("shared.ts"),
        "export const IMMUTABLE_SHARED_MODULE = 42;\n",
    )
    .unwrap();
    fs::write(yours.join("changing.ts"), "export const version = 1;\n").unwrap();
    fs::create_dir_all(yours.join("sub")).unwrap();
    fs::write(yours.join("sub/nested.ts"), "export const nested = true;\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "."])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "commit 1"])
        .unwrap();

    // Commit 2: modify ONLY `changing.ts`; leave `shared.ts` and `sub/nested.ts` untouched!
    fs::write(yours.join("changing.ts"), "export const version = 2;\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "."])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "commit 2"])
        .unwrap();

    let graph = read_xray_graph(&yours, 16).expect("read_xray_graph failed");
    assert_eq!(graph.commits.len(), 2);
    assert!(
        graph.trees.len() >= 3,
        "expected 2 root trees + 1 deduplicated `sub` tree, got {}",
        graph.trees.len()
    );

    // Find the blob for `shared.ts` and prove it deduplicated to 1 node with ref_count == 2!
    let shared_blobs: Vec<_> = graph
        .blobs
        .iter()
        .filter(|b| b.preview_line.contains("IMMUTABLE_SHARED_MODULE"))
        .collect();
    assert_eq!(
        shared_blobs.len(),
        1,
        "unmodified shared.ts must deduplicate to a SINGLE blob object"
    );
    assert!(
        shared_blobs[0].ref_count >= 2,
        "shared.ts blob must have ref_count >= 2 across 2 commits, got {}",
        shared_blobs[0].ref_count
    );

    // Nested unchanged file inside unchanged subtree must also reflect ref_count >= 2.
    let nested_blobs: Vec<_> = graph
        .blobs
        .iter()
        .filter(|b| b.preview_line.contains("nested = true"))
        .collect();
    assert_eq!(nested_blobs.len(), 1);
    assert!(
        nested_blobs[0].ref_count >= 2,
        "nested unchanged blob should have ref_count >= 2, got {}",
        nested_blobs[0].ref_count
    );

    // `changing.ts` should have 2 distinct blobs, each referenced once.
    let changing_blobs: Vec<_> = graph
        .blobs
        .iter()
        .filter(|b| b.preview_line.contains("export const version"))
        .collect();
    assert_eq!(changing_blobs.len(), 2);
    assert!(changing_blobs.iter().all(|b| b.ref_count == 1));
}

#[test]
fn real_catalog_loads_all_phase2_cards_relics_events_and_13_encounters() {
    let data_dir = project_data_dir();
    let catalog = ContentCatalog::load_from_dir(&data_dir).expect("load real catalog failed");

    assert!(
        catalog.cards.len() >= 24,
        "expected >= 24 cards in cards.toml, got {}",
        catalog.cards.len()
    );
    assert!(
        catalog.relics.len() >= 8,
        "expected >= 8 relics in relics.toml, got {}",
        catalog.relics.len()
    );
    assert!(
        catalog.events.len() >= 6,
        "expected >= 6 events in events.toml, got {}",
        catalog.events.len()
    );

    let encounters =
        ContentCatalog::load_all_encounters(&data_dir).expect("load_all_encounters failed");
    assert!(
        encounters.len() >= 13,
        "expected 12 Act 1 + 1 Act 2 = 13 encounters, got {}",
        encounters.len()
    );

    let act1_encounters: Vec<&EncounterDef> =
        encounters.iter().filter(|e| e.meta.act == 1).collect();
    assert_eq!(act1_encounters.len(), 12, "expected exactly 12 Act 1 encounters");

    // Verify every single encounter's cards/relics exist in catalog and sandbox initializes cleanly!
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    for enc in &encounters {
        for cid in &enc.meta.starter_deck {
            assert!(
                catalog.cards.contains_key(cid),
                "encounter {} references missing card {}",
                enc.meta.id,
                cid
            );
        }
        for rid in &enc.meta.starting_relics {
            assert!(
                catalog.relics.contains_key(rid),
                "encounter {} references missing relic {}",
                enc.meta.id,
                rid
            );
        }
        let (_sdir, ydir) = initialize_encounter_sandbox(&sandbox, enc, &enc.meta.id)
            .unwrap_or_else(|e| panic!("failed to initialize {}: {e}", enc.meta.id));
        let snap = read_repo_snapshot(&ydir, "yours", 100, LayoutConfig::default())
            .unwrap_or_else(|e| panic!("failed to snapshot {}: {e}", enc.meta.id));
        assert!(
            !snap.commits.is_empty(),
            "encounter {} should start with at least 1 commit",
            enc.meta.id
        );
    }

    // Verify Act 1 SpireMap assigns REAL Act 1 encounters everywhere and Boss = act1_12_dirty_slime_boss!
    let act1_ids: HashSet<&str> = act1_encounters.iter().map(|e| e.meta.id.as_str()).collect();
    for seed in 1..=100u64 {
        let map = SpireMap::generate(1, seed, &encounters);
        map.verify_invariants()
            .unwrap_or_else(|e| panic!("seed {seed} violated map invariants: {e}"));
        for node in &map.nodes {
            if matches!(node.kind.as_str(), "battle" | "elite" | "boss") {
                assert!(
                    act1_ids.contains(node.encounter_id.as_str()),
                    "seed {seed} node {} assigned non-Act-1 encounter '{}'",
                    node.id,
                    node.encounter_id
                );
            }
            if node.kind == "boss" {
                assert_eq!(node.encounter_id, "act1_12_dirty_slime_boss");
            }
        }
    }
}

#[test]
fn roguelike_run_loop_atomic_save_backup_and_upgraded_battle_deck() {
    let tmp = TempDir::new().unwrap();
    let save_dir = tmp.path().join("save");
    let data_dir = project_data_dir();
    let catalog = ContentCatalog::load_from_dir(&data_dir).unwrap();

    // 1. Determinism check: identical seed produces byte-identical map.
    let run_a = RunState::start_new(&data_dir, 1, 0x7A4F2C).unwrap();
    let run_b = RunState::start_new(&data_dir, 1, 0x7A4F2C).unwrap();
    assert_eq!(run_a.map, run_b.map);
    run_a.map.verify_invariants().unwrap();

    let mut run = run_a;
    assert_eq!(run.act, 1);
    assert_eq!(run.hp, 80);
    assert_eq!(run.tokens, 80);
    assert_eq!(run.phase, "map");

    // 2. Atomic save #1 (hp=80).
    run.save_atomic(&save_dir).unwrap();
    assert!(RunState::has_saved_run(&save_dir));

    // 3. Select a reachable FL.01 battle node.
    let fl1_id = run
        .map
        .nodes
        .iter()
        .find(|n| n.layer == 1 && n.reachable)
        .unwrap()
        .id
        .clone();
    let outcome = run.select_map_node(&catalog, &fl1_id, true).unwrap();
    let (enc_id, b_seed) = match outcome {
        SelectNodeOutcome::StartBattle {
            encounter_id,
            battle_seed,
            pure_cli_mode,
        } => {
            assert!(pure_cli_mode);
            (encounter_id, battle_seed)
        }
        other => panic!("expected StartBattle, got {other:?}"),
    };
    assert_eq!(run.phase, "battle");

    // 4. Launch BattleEngine with run deck (upgraded card + Turn 1 relics!).
    let mut upgraded_deck = run.deck.clone();
    if let Some(c) = upgraded_deck.iter_mut().find(|c| c.card_id == "add_patch") {
        c.upgraded = true;
    }
    let test_relics = vec![
        ".gitignore".to_string(),
        "default_branch_seal".to_string(),
        "diff_patience_lens".to_string(),
    ];
    let engine = BattleEngine::start_encounter_with_run_deck(
        &tmp.path().join("sandboxes"),
        &data_dir,
        &enc_id,
        b_seed,
        false,
        &upgraded_deck,
        &test_relics,
        72,
        80,
    )
    .expect("start_encounter_with_run_deck failed");
    let st = engine.battle_state();
    assert_eq!(st.hp, 72);
    assert_eq!(st.ap, 4, "default_branch_seal must grant +1 AP on turn 1");
    assert_eq!(
        st.hand.len(),
        6,
        "diff_patience_lens must draw +1 card on turn 1"
    );
    let all_battle_cards: Vec<_> = engine
        .zones()
        .hand
        .iter()
        .chain(engine.zones().draw_pile.iter())
        .collect();
    assert!(
        all_battle_cards
            .iter()
            .any(|c| c.card_id == "add_patch" && c.upgraded && c.command_template.contains("add -p")),
        "upgraded add_patch+ must carry its [card.upgrade] command_template into BattleEngine"
    );

    // 5. Complete battle with Pure CLI Master -> tokens + card reward + auto-upgrade!
    let prev_tokens = run.tokens;
    let prev_upgraded_cnt = run.deck.iter().filter(|c| c.upgraded).count();
    run.complete_battle(&catalog, true, 64, true).unwrap();
    assert_eq!(run.phase, "reward");
    assert_eq!(run.hp, 64);
    assert!(run.tokens > prev_tokens);
    assert_eq!(run.pure_cli_streak, 1);
    assert_eq!(
        run.deck.iter().filter(|c| c.upgraded).count(),
        prev_upgraded_cnt + 1,
        "Pure CLI victory must auto-upgrade 1 deck card"
    );

    let reward_card = run.pending_reward.as_ref().unwrap().card_choices[0]
        .card_id
        .clone();
    let deck_len_before = run.deck.len();
    run.claim_card_reward(&catalog, &reward_card).unwrap();
    assert_eq!(run.deck.len(), deck_len_before + 1);
    assert_eq!(run.phase, "map");

    // 6. Atomic save #2 (hp=64), verify exact round-trip!
    run.save_atomic(&save_dir).unwrap();
    let loaded = RunState::load_atomic(&save_dir).unwrap();
    assert_eq!(loaded.hp, 64);
    assert_eq!(loaded.tokens, run.tokens);
    assert_eq!(loaded.deck, run.deck);
    assert_eq!(loaded.relics, run.relics);
    assert_eq!(loaded.head_node_id, Some(fl1_id));

    // 7. Corrupt primary save file -> verify automatic `.bak` recovery!
    fs::write(save_dir.join(SAVE_FILENAME), "{ \"schema_version\": 1, truncated").unwrap();
    let recovered = RunState::load_atomic(&save_dir).expect("should fall back to .bak");
    assert_eq!(
        recovered.hp, 80,
        "recovered .bak should hold previous good save (hp=80)"
    );

    // 8. Newer schema_version must be rejected cleanly (not half-loaded).
    fs::write(
        save_dir.join(SAVE_FILENAME),
        r#"{"schema_version": 999, "seed": 1}"#,
    )
    .unwrap();
    let err = RunState::load_atomic(&save_dir).unwrap_err();
    assert!(matches!(err, RunError::NewerSchemaVersion { found: 999, .. }));

    // 9. Test Campfire upgrade + rest, Shop buy + remove + leave, Event option, and Act transition.
    run.phase = "campfire".to_string();
    run.active_campfire = Some(git_spire_core::ActiveCampfire {
        heal_amount: 20,
        used: false,
        last_action_summary: String::new(),
    });
    let up_id = run
        .deck
        .iter()
        .find(|c| {
            !c.upgraded
                && catalog
                    .cards
                    .get(&c.card_id)
                    .and_then(|d| d.upgrade.as_ref())
                    .is_some()
        })
        .unwrap()
        .run_card_id;
    run.campfire_action(&catalog, "upgrade", up_id).unwrap();
    assert!(run.deck.iter().find(|c| c.run_card_id == up_id).unwrap().upgraded);
    assert_eq!(run.phase, "map");

    run.phase = "campfire".to_string();
    run.active_campfire = Some(git_spire_core::ActiveCampfire {
        heal_amount: 20,
        used: false,
        last_action_summary: String::new(),
    });
    run.campfire_action(&catalog, "rest", 0).unwrap();
    assert_eq!(run.hp, 80, "64 + 20 clamped to max_hp 80");

    // Walk to a shop node (simulate direct shop visit to verify buy/remove/leave).
    run.tokens = 250;
    let shop_node = run
        .map
        .nodes
        .iter()
        .find(|n| n.kind == "shop")
        .unwrap()
        .id
        .clone();
    if let Some(n) = run.map.find_node_mut(&shop_node) {
        n.reachable = true;
    }
    run.select_map_node(&catalog, &shop_node, false).unwrap();
    assert_eq!(run.phase, "shop");
    let buy_card_id = run.active_shop.as_ref().unwrap().cards[0].card_id.clone();
    let deck_before_shop = run.deck.len();
    run.shop_buy(&catalog, "card", &buy_card_id).unwrap();
    assert_eq!(run.deck.len(), deck_before_shop + 1);
    let remove_id = run.deck.last().unwrap().run_card_id.to_string();
    run.shop_buy(&catalog, "remove_card", &remove_id).unwrap();
    assert_eq!(run.deck.len(), deck_before_shop);
    run.shop_buy(&catalog, "leave", "").unwrap();
    assert_eq!(run.phase, "map");

    // Event node resolution.
    let event_node = run
        .map
        .nodes
        .iter()
        .find(|n| n.kind == "event")
        .unwrap()
        .id
        .clone();
    if let Some(n) = run.map.find_node_mut(&event_node) {
        n.reachable = true;
    }
    run.select_map_node(&catalog, &event_node, false).unwrap();
    assert_eq!(run.phase, "event");
    let ev_id = run.active_event.as_ref().unwrap().event_id.clone();
    let opt_id = catalog.event(&ev_id).unwrap().options[0].id.clone();
    run.choose_event_option(&catalog, &opt_id).unwrap();
    assert_eq!(run.phase, "map");

    // Verify enriched JSON matches UI contract keys!
    let enriched = run.to_enriched_json(&catalog);
    assert_eq!(enriched["schema_version"], 1);
    assert!(enriched["deck"].is_array());
    assert!(enriched["relics"].is_array());
    assert!(enriched["map"]["nodes"].is_array());

    // Advance Act 1 -> Act 2 preserving deck & relics.
    let saved_deck = run.deck.clone();
    let saved_relics = run.relics.clone();
    run.advance_to_next_act(&data_dir).unwrap();
    assert_eq!(run.act, 2);
    assert_eq!(run.phase, "map");
    assert_eq!(run.deck, saved_deck);
    assert_eq!(run.relics, saved_relics);
    assert!(run.head_node_id.is_none());
}

#[test]
fn extended_phase2_win_condition_checks_evaluate_accurately() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let dir = sandbox.create_encounter_sandbox("win_checks_p2").unwrap();
    let yours = dir.join("yours");

    sandbox
        .run_isolated_git(&dir, "yours", &["init", "-b", "main"])
        .unwrap();
    fs::write(yours.join("clean.ts"), "export const ok = true;\n").unwrap();
    fs::write(yours.join("secret.env"), "SECRET=1\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "."])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "feat: initial release"])
        .unwrap();

    // Create feature branch and merge into main.
    sandbox
        .run_isolated_git(&dir, "yours", &["switch", "-c", "feat/x"])
        .unwrap();
    fs::write(yours.join("x.ts"), "export const x = 1;\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "x.ts"])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["commit", "-m", "feat: add x"])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["switch", "main"])
        .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["merge", "--no-ff", "feat/x", "-m", "merge feat/x"])
        .unwrap();

    // Create a stash entry.
    fs::write(yours.join("wip.ts"), "export const wip = true;\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["stash", "-u"])
        .unwrap();

    // Remove secret.env from index (keeping file or deleting it), stage staged.ts.
    sandbox
        .run_isolated_git(&dir, "yours", &["rm", "--cached", "secret.env"])
        .unwrap();
    fs::write(yours.join(".gitignore"), "secret.env\n").unwrap();
    fs::write(yours.join("staged.ts"), "export const s = 1;\n").unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "staged.ts", ".gitignore"])
        .unwrap();

    let snap = read_repo_snapshot(&yours, "yours", 50, LayoutConfig::default()).unwrap();
    let checks = vec![
        WinConditionDef {
            label: "file_staged".to_string(),
            check: WinConditionCheck::FileStaged {
                repo: "yours".to_string(),
                path: "staged.ts".to_string(),
            },
        },
        WinConditionDef {
            label: "file_clean".to_string(),
            check: WinConditionCheck::FileClean {
                repo: "yours".to_string(),
                path: "clean.ts".to_string(),
            },
        },
        WinConditionDef {
            label: "stash_count".to_string(),
            check: WinConditionCheck::StashCountAtLeast {
                repo: "yours".to_string(),
                min_count: 1,
            },
        },
        WinConditionDef {
            label: "commit_count".to_string(),
            check: WinConditionCheck::CommitCountAtLeast {
                repo: "yours".to_string(),
                branch: Some("main".to_string()),
                min_commits: 2,
            },
        },
        WinConditionDef {
            label: "commit_msg".to_string(),
            check: WinConditionCheck::CommitMessageContains {
                repo: "yours".to_string(),
                branch: None,
                substring: "merge feat/x".to_string(),
            },
        },
        WinConditionDef {
            label: "no_untracked".to_string(),
            check: WinConditionCheck::NoUntrackedFiles {
                repo: "yours".to_string(),
            },
        },
        WinConditionDef {
            label: "branch_merged".to_string(),
            check: WinConditionCheck::BranchMergedInto {
                repo: "yours".to_string(),
                branch: "feat/x".to_string(),
                into: "main".to_string(),
            },
        },
        WinConditionDef {
            label: "head_not_detached".to_string(),
            check: WinConditionCheck::HeadDetached {
                repo: "yours".to_string(),
                expected: false,
            },
        },
        WinConditionDef {
            label: "file_not_in_index".to_string(),
            check: WinConditionCheck::FileNotInIndex {
                repo: "yours".to_string(),
                path: "secret.env".to_string(),
            },
        },
    ];

    let results = evaluate_win_conditions(&dir, &snap, &checks);
    for res in &results {
        assert!(res.passed, "expected win condition '{}' to pass", res.label);
    }

    // Also test BattleEngine with RunCardInstance upgraded card `add_patch+` -> 0 AP hunk stage!
    let data_dir = project_data_dir();
    let run_deck = vec![
        RunCardInstance {
            run_card_id: 1,
            card_id: "add_patch".to_string(),
            upgraded: true,
        },
        RunCardInstance {
            run_card_id: 2,
            card_id: "commit".to_string(),
            upgraded: false,
        },
    ];
    let mut engine = BattleEngine::start_encounter_with_run_deck(
        &tmp.path().join("battle_hunk"),
        &data_dir,
        "act1_02_selective_hunk",
        99,
        false,
        &run_deck,
        &[".gitignore".to_string()],
        80,
        80,
    )
    .unwrap();
    let add_p_id = engine
        .zones()
        .hand
        .iter()
        .find(|c| c.card_id == "add_patch" && c.upgraded)
        .unwrap()
        .instance_id;
    let play_out = engine.play_card(add_p_id, "service.ts").unwrap();
    assert_eq!(play_out.battle_state.ap, 2);
    assert!(
        play_out
            .battle_state
            .last_event_tags
            .iter()
            .any(|t| t == "open_hunk_modal:service.ts")
    );
    // Consuming the pending free hunk stage token should cost 0 AP (ap stays 2)!
    let (hunk_out, _snap, st_after) = engine.stage_selected_hunks("service.ts", &[0]).unwrap();
    assert_eq!(hunk_out.exit_code, 0);
    assert_eq!(
        st_after.ap, 2,
        "staging hunks immediately after playing add_patch+ must cost 0 extra AP"
    );
}

#[test]
fn ftue_act1_fl01_pins_first_snapshot_and_guarantees_turn1_playable_win_flow() {
    let data_dir = project_data_dir();
    let encounters = ContentCatalog::load_all_encounters(&data_dir).unwrap();

    // 1. Across 20 distinct seeds, EVERY Act 1 FL.01 node MUST be `act1_01_first_snapshot`,
    //    and Layer-2 battle nodes must stick to floor-2 encounters (`act1_02` / `act1_03`).
    for seed in 1..=20u64 {
        let map = SpireMap::generate(1, seed, &encounters);
        map.verify_invariants()
            .unwrap_or_else(|e| panic!("seed {seed} violated map invariants: {e}"));
        let fl1_nodes: Vec<_> = map.nodes.iter().filter(|n| n.layer == 1).collect();
        assert_eq!(fl1_nodes.len(), 3, "seed {seed}: expected 3 FL.01 starter nodes");
        for node in fl1_nodes {
            assert_eq!(
                node.encounter_id, "act1_01_first_snapshot",
                "seed {seed} FL.01 node {} must start on act1_01_first_snapshot, got {}",
                node.id, node.encounter_id
            );
        }
        for node in map.nodes.iter().filter(|n| n.layer == 2 && n.kind == "battle") {
            assert!(
                matches!(
                    node.encounter_id.as_str(),
                    "act1_02_selective_hunk" | "act1_03_unstage_mistake"
                ),
                "seed {seed} FL.02 battle node {} got unexpected encounter {}",
                node.id,
                node.encounter_id
            );
        }
    }

    // 2. Across 20 distinct seeds with the real RunState starter deck, `act1_01_first_snapshot`
    //    Turn-1 opening hand MUST ALWAYS contain both `add_all` and `commit`.
    let tmp = TempDir::new().unwrap();
    let starter_run = RunState::start_new(&data_dir, 1, 777).unwrap();
    for seed in 1..=20u64 {
        let engine = BattleEngine::start_encounter_with_run_deck(
            &tmp.path().join(format!("hand_seed_{seed}")),
            &data_dir,
            "act1_01_first_snapshot",
            seed,
            false,
            &starter_run.deck,
            &starter_run.relics,
            starter_run.hp,
            starter_run.max_hp,
        )
        .unwrap_or_else(|e| panic!("start_encounter failed for seed {seed}: {e}"));
        let st = engine.battle_state();
        assert!(
            st.hand.iter().any(|c| c.card_id == "add_all"),
            "seed {seed}: Turn-1 hand missing add_all: {:?}",
            st.hand.iter().map(|c| &c.card_id).collect::<Vec<_>>()
        );
        assert!(
            st.hand.iter().any(|c| c.card_id == "commit"),
            "seed {seed}: Turn-1 hand missing commit: {:?}",
            st.hand.iter().map(|c| &c.card_id).collect::<Vec<_>>()
        );
        assert_eq!(st.enemy_subtitle, "本地三区状态异常");
        let intent = st.next_intent.as_ref().expect("expected Turn-1 intent");
        assert!(
            !intent.target_label.is_empty() && !intent.target_label.contains("origin/main"),
            "Act 1 local encounter intent target must not mention origin/main, got: {}",
            intent.target_label
        );
    }

    // 3. Full Turn-1 FTUE walkthrough on `act1_01_first_snapshot`:
    //    - Playing `commit` while Index is empty rejects with Chinese error, 0 AP spent, card kept in hand.
    //    - `preview_card_target` mirrors the same rejection.
    //    - Live `guidance` progresses Step 1 (`add_all`) -> Step 2 (`commit`) -> Turn-1 Victory!
    let mut engine = BattleEngine::start_encounter_with_run_deck(
        &tmp.path().join("walkthrough"),
        &data_dir,
        "act1_01_first_snapshot",
        42,
        false,
        &starter_run.deck,
        &starter_run.relics,
        starter_run.hp,
        starter_run.max_hp,
    )
    .unwrap();

    let st0 = engine.battle_state();
    assert_eq!(st0.guidance.step_index, 1);
    assert_eq!(st0.guidance.total_steps, 2);
    assert_eq!(st0.guidance.recommended_card_id, "add_all");
    assert_eq!(st0.guidance.highlight_zone, "wd");

    let commit_id = st0
        .hand
        .iter()
        .find(|c| c.card_id == "commit")
        .unwrap()
        .instance_id;
    let add_all_id = st0
        .hand
        .iter()
        .find(|c| c.card_id == "add_all")
        .unwrap()
        .instance_id;
    let ap_before = st0.ap;
    let hand_len_before = st0.hand.len();

    let commit_preview = engine.preview_card_target(commit_id, "");
    assert!(!commit_preview.valid, "commit preview must be invalid when IDX is empty");
    assert!(
        commit_preview.reason.contains("暂存区(IDX)为空"),
        "unexpected preview reason: {}",
        commit_preview.reason
    );

    let err = engine
        .play_card(commit_id, "")
        .expect_err("playing commit with empty IDX must be rejected");
    assert!(
        err.to_string().contains("暂存区(IDX)为空"),
        "unexpected commit error message: {err}"
    );
    assert_eq!(
        engine.battle_state().ap,
        ap_before,
        "rejected commit must consume 0 AP"
    );
    assert_eq!(
        engine.battle_state().hand.len(),
        hand_len_before,
        "rejected commit must stay in hand"
    );
    assert!(
        engine
            .battle_state()
            .hand
            .iter()
            .any(|c| c.instance_id == commit_id),
        "rejected commit card instance must remain in hand"
    );

    // Step 1: Play `add_all` -> stages app.ts + config.ts -> guidance transitions to Step 2 (`commit`).
    let add_out = engine
        .play_card(add_all_id, "")
        .expect("playing add_all should succeed");
    assert_eq!(add_out.command_output.exit_code, 0);
    assert_eq!(add_out.battle_state.ap, ap_before - 1);
    assert_eq!(add_out.battle_state.guidance.step_index, 2);
    assert_eq!(add_out.battle_state.guidance.total_steps, 2);
    assert_eq!(add_out.battle_state.guidance.recommended_card_id, "commit");
    assert_eq!(add_out.battle_state.guidance.highlight_zone, "idx");

    // Playing a second `add_all` on an already-staged clean worktree must be rejected without spending AP.
    if let Some(extra_add) = add_out
        .battle_state
        .hand
        .iter()
        .find(|c| c.card_id == "add_all")
    {
        let extra_id = extra_add.instance_id;
        let ap_mid = engine.battle_state().ap;
        let dup_err = engine
            .play_card(extra_id, "")
            .expect_err("duplicate add_all with clean WD must be rejected");
        assert!(dup_err.to_string().contains("没有待暂存的改动"));
        assert_eq!(engine.battle_state().ap, ap_mid);
    }

    // Step 2: Play `commit` -> commits snapshot -> Turn-1 Victory!
    let commit_preview_ok = engine.preview_card_target(commit_id, "");
    assert!(
        commit_preview_ok.valid,
        "commit preview must be valid once IDX has staged changes: {:?}",
        commit_preview_ok
    );
    let commit_out = engine
        .play_card(commit_id, "")
        .expect("playing commit after add_all should succeed");
    assert_eq!(commit_out.command_output.exit_code, 0);
    assert_eq!(commit_out.battle_state.turn, 1);
    assert_eq!(commit_out.battle_state.outcome, "victory");
    assert!(
        commit_out.battle_state.guidance.headline.contains("胜利"),
        "victory guidance headline unexpected: {}",
        commit_out.battle_state.guidance.headline
    );
    engine
        .zones()
        .verify_zone_invariant(engine.starter_deck_size())
        .expect("zone invariant must hold after Turn-1 victory");
}
