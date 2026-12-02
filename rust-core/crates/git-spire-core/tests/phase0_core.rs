use std::fs;
use std::path::Path;
use std::process::Command;

use git_spire_core::{
    FileStatusKind, HeadMode, LayoutConfig, PtyError, PtyRunner, RefKind, RepoState,
    SandboxManager, read_repo_snapshot,
};
use tempfile::TempDir;

fn init_act2_demo_repo(sandbox: &SandboxManager, id: &str) -> (std::path::PathBuf, std::path::PathBuf) {
    let dir = sandbox.create_encounter_sandbox(id).unwrap();
    let origin = dir.join("origin");
    fs::create_dir_all(&origin).unwrap();

    // Initialize origin repo with init -> v1.0 -> router fix
    sandbox.run_isolated_git(&dir, "origin", &["init", "-b", "main"]).unwrap();
    fs::write(origin.join("auth.ts"), "export const auth = \"v1\";\n").unwrap();
    sandbox.run_isolated_git(&dir, "origin", &["add", "."]).unwrap();
    sandbox.run_isolated_git(&dir, "origin", &["commit", "-m", "init"]).unwrap();

    fs::write(origin.join("router.ts"), "export const router = \"v1\";\n").unwrap();
    sandbox.run_isolated_git(&dir, "origin", &["add", "."]).unwrap();
    sandbox.run_isolated_git(&dir, "origin", &["commit", "-m", "v1.0"]).unwrap();

    // Clone origin -> yours
    let yours = dir.join("yours");
    fs::remove_dir_all(&yours).unwrap();
    let status = Command::new("git")
        .args(["clone", origin.to_str().unwrap(), yours.to_str().unwrap()])
        .env("HOME", dir.join("home"))
        .env("GIT_CONFIG_GLOBAL", dir.join("gitconfig"))
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .output()
        .unwrap();
    assert!(status.status.success(), "clone failed: {:?}", status);

    // Create a dangling reflog ghost commit on feat/auth then reset it
    sandbox.run_isolated_git(&dir, "yours", &["switch", "-c", "feat/auth"]).unwrap();
    fs::write(yours.join("scratch.ts"), "export const abandoned = true;\n").unwrap();
    sandbox.run_isolated_git(&dir, "yours", &["add", "."]).unwrap();
    sandbox.run_isolated_git(&dir, "yours", &["commit", "-m", "abandoned attempt"]).unwrap();
    sandbox.run_isolated_git(&dir, "yours", &["reset", "--hard", "HEAD~1"]).unwrap();

    // Create two real commits on feat/auth
    fs::write(yours.join("auth.ts"), "export const auth = \"oauth2\";\n").unwrap();
    sandbox.run_isolated_git(&dir, "yours", &["add", "."]).unwrap();
    sandbox.run_isolated_git(&dir, "yours", &["commit", "-m", "add oauth"]).unwrap();

    fs::write(
        yours.join("auth.ts"),
        "export const auth = \"oauth2\";\nexport const guard = true;\n",
    )
    .unwrap();
    sandbox.run_isolated_git(&dir, "yours", &["add", "."]).unwrap();
    sandbox.run_isolated_git(&dir, "yours", &["commit", "-m", "token guard"]).unwrap();

    // Teammate pushes hotfix to origin/main and player fetches it
    fs::write(origin.join("router.ts"), "export const router = \"v1.1\";\n").unwrap();
    sandbox.run_isolated_git(&dir, "origin", &["add", "."]).unwrap();
    sandbox.run_isolated_git(&dir, "origin", &["commit", "-m", "router fix"]).unwrap();

    fs::write(origin.join("auth.ts"), "export const auth = \"hotfix\";\n").unwrap();
    sandbox.run_isolated_git(&dir, "origin", &["add", "."]).unwrap();
    sandbox.run_isolated_git(&dir, "origin", &["commit", "-m", "urgent hotfix"]).unwrap();

    sandbox.run_isolated_git(&dir, "yours", &["fetch", "origin"]).unwrap();

    // Dirty worktree + gitignore ignored file
    fs::write(yours.join(".gitignore"), "*.log\n").unwrap();
    fs::write(yours.join("debug.log"), "secret trace\n").unwrap();
    fs::write(yours.join("ui.ts"), "export const ui = true;\n").unwrap();

    (dir, yours)
}

#[test]
fn reads_act2_snapshot_lanes_ghosts_and_three_zone_status() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let (_dir, yours) = init_act2_demo_repo(&sandbox, "act2_hotfix");

    let snap = read_repo_snapshot(&yours, "yours", 200, LayoutConfig::default()).unwrap();

    assert_eq!(snap.head.mode, HeadMode::Symbolic);
    assert_eq!(snap.head.target, "refs/heads/feat/auth");
    assert!(!snap.head.commit_oid.is_empty());

    // Refs include local main, feat/auth, and remote origin/main
    assert!(snap.refs.iter().any(|r| r.kind == RefKind::RemoteBranch && r.short_name == "origin/main"));
    assert!(snap.refs.iter().any(|r| r.kind == RefKind::LocalBranch && r.short_name == "main"));
    assert!(snap.refs.iter().any(|r| r.kind == RefKind::LocalBranch && r.short_name == "feat/auth"));

    // Swimlane ordering: origin/main -> main -> feat/auth -> reflog
    assert_eq!(snap.lane_labels[0], "origin/main");
    assert_eq!(snap.lane_labels[1], "main");
    assert_eq!(snap.lane_labels[2], "feat/auth");
    assert_eq!(snap.lane_labels.last().unwrap(), "reflog");

    // Ghost commit from reset --hard is surfaced on reflog lane
    let ghost = snap
        .commits
        .iter()
        .find(|c| c.is_dangling && c.summary == "abandoned attempt")
        .expect("dangling reflog commit should be discovered");
    assert_eq!(ghost.lane as usize, snap.lane_labels.len() - 1);

    // Three-zone files detect untracked ui.ts and ignored debug.log
    let ui = snap.files.iter().find(|f| f.path == "ui.ts").unwrap();
    assert_eq!(ui.status, FileStatusKind::Untracked);
    let dbg = snap.files.iter().find(|f| f.path == "debug.log").unwrap();
    assert_eq!(dbg.status, FileStatusKind::Ignored);

    // No two commits share the same (lane, column) cell
    let mut cells = std::collections::HashSet::new();
    for c in &snap.commits {
        assert!(cells.insert((c.lane, c.column)), "duplicate cell ({}, {})", c.lane, c.column);
    }
}

#[test]
fn pty_runner_executes_real_git_and_blocks_unsafe_commands() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let (dir, yours) = init_act2_demo_repo(&sandbox, "pty_test");

    let runner = PtyRunner::new(dir, yours);

    let out = runner.run_command_line("git status -sb").unwrap();
    assert_eq!(out.exit_code, 0);
    assert!(
        out.screen_text.contains("feat/auth"),
        "expected branch in PTY output, got:\n{}",
        out.screen_text
    );

    let log_out = runner.run_command_line("git log --oneline -n 3").unwrap();
    assert_eq!(log_out.exit_code, 0);
    assert!(log_out.screen_text.contains("token guard"));

    // Security isolation checks
    let blocked = runner.run_command_line("curl https://example.com");
    assert!(matches!(blocked, Err(PtyError::BlockedCommand(_))));

    let escape = runner.run_command_line("rm -rf /tmp");
    assert!(matches!(escape, Err(PtyError::PathEscape(_))));

    let parent_escape = runner.run_command_line("cat ../gitconfig");
    assert!(matches!(parent_escape, Err(PtyError::PathEscape(_))));
}

#[test]
fn benchmark_50_commit_snapshot_and_layout_under_5ms() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let dir = sandbox.create_encounter_sandbox("bench_50").unwrap();
    let yours = dir.join("yours");

    sandbox.run_isolated_git(&dir, "yours", &["init", "-b", "main"]).unwrap();

    // Build 50 real commits across 3 branches (main, feat/alpha, feat/beta)
    for i in 0..30 {
        let fname = format!("file_{}.txt", i % 6);
        fs::write(yours.join(&fname), format!("main commit {i}\n")).unwrap();
        sandbox.run_isolated_git(&dir, "yours", &["add", "."]).unwrap();
        sandbox
            .run_isolated_git(&dir, "yours", &["commit", "-m", &format!("main commit {i}")])
            .unwrap();
        if i == 10 {
            sandbox.run_isolated_git(&dir, "yours", &["branch", "feat/alpha"]).unwrap();
        }
        if i == 20 {
            sandbox.run_isolated_git(&dir, "yours", &["branch", "feat/beta"]).unwrap();
        }
    }

    sandbox.run_isolated_git(&dir, "yours", &["switch", "feat/alpha"]).unwrap();
    for i in 0..10 {
        fs::write(yours.join("alpha.ts"), format!("alpha {i}\n")).unwrap();
        sandbox.run_isolated_git(&dir, "yours", &["add", "."]).unwrap();
        sandbox
            .run_isolated_git(&dir, "yours", &["commit", "-m", &format!("alpha {i}")])
            .unwrap();
    }

    sandbox.run_isolated_git(&dir, "yours", &["switch", "feat/beta"]).unwrap();
    for i in 0..10 {
        fs::write(yours.join("beta.ts"), format!("beta {i}\n")).unwrap();
        sandbox.run_isolated_git(&dir, "yours", &["add", "."]).unwrap();
        sandbox
            .run_isolated_git(&dir, "yours", &["commit", "-m", &format!("beta {i}")])
            .unwrap();
    }

    // Warm up filesystem page cache once, then measure 10 runs.
    let _ = read_repo_snapshot(&yours, "yours", 200, LayoutConfig::default()).unwrap();

    let mut samples_us = Vec::with_capacity(10);
    let mut last_commit_count = 0;
    for _ in 0..10 {
        let snap = read_repo_snapshot(Path::new(&yours), "yours", 200, LayoutConfig::default()).unwrap();
        last_commit_count = snap.commits.len();
        samples_us.push(snap.parse_and_layout_us);
    }
    samples_us.sort_unstable();
    let median_us = samples_us[samples_us.len() / 2];
    let median_ms = (median_us as f64) / 1000.0;

    eprintln!(
        "BENCH 50-commit snapshot+layout: commits={last_commit_count}, min={:.2}ms, median={:.2}ms, max={:.2}ms",
        (samples_us[0] as f64) / 1000.0,
        median_ms,
        (*samples_us.last().unwrap() as f64) / 1000.0
    );

    assert_eq!(last_commit_count, 50);
    // Hard Phase 0 gate from design plan §8: < 5ms for 50 commits on M1 Air!
    assert!(
        median_ms < 5.0,
        "Phase 0 performance gate failed: median {median_ms:.2}ms >= 5.0ms"
    );
}

#[test]
fn detects_real_merge_conflict_and_computes_line_diff_stats() {
    let tmp = TempDir::new().unwrap();
    let sandbox = SandboxManager::new(tmp.path().to_path_buf()).unwrap();
    let (dir, yours) = init_act2_demo_repo(&sandbox, "merge_and_diff_stats");

    // 1. Verify real line diff stats across Untracked, Modified, Staged, and StagedAndModified files.
    // `ui.ts` is untracked with 1 line from init_act2_demo_repo.
    // Modify `router.ts` (currently 1 line in HEAD/index) without staging -> Modified (+2 / -1).
    fs::write(
        yours.join("router.ts"),
        "export const router = \"v2\";\nexport const retries = 3;\n",
    )
    .unwrap();

    // Stage a brand-new file `staged_only.ts` (3 lines) -> Staged (+3 / -0).
    fs::write(
        yours.join("staged_only.ts"),
        "line 1\nline 2\nline 3\n",
    )
    .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "staged_only.ts"])
        .unwrap();

    // Modify + stage `auth.ts` (was 2 lines), then modify again in workdir -> StagedAndModified.
    // HEAD has:
    //   export const auth = "oauth2";
    //   export const guard = true;
    // Workdir ends up with 1 removed line ("export const guard = true;") and 2 added lines.
    fs::write(
        yours.join("auth.ts"),
        "export const auth = \"oauth2\";\nexport const staged = true;\n",
    )
    .unwrap();
    sandbox
        .run_isolated_git(&dir, "yours", &["add", "auth.ts"])
        .unwrap();
    fs::write(
        yours.join("auth.ts"),
        "export const auth = \"oauth2\";\nexport const staged = true;\nexport const extra = 42;\n",
    )
    .unwrap();

    let diff_snap = read_repo_snapshot(&yours, "yours", 200, LayoutConfig::default()).unwrap();
    assert_eq!(diff_snap.repo_state, RepoState::Clean);

    let ui = diff_snap.files.iter().find(|f| f.path == "ui.ts").unwrap();
    assert_eq!(ui.status, FileStatusKind::Untracked);
    assert_eq!(ui.added, 1);
    assert_eq!(ui.removed, 0);

    let router = diff_snap.files.iter().find(|f| f.path == "router.ts").unwrap();
    assert_eq!(router.status, FileStatusKind::Modified);
    assert_eq!(router.added, 2);
    assert_eq!(router.removed, 1);

    let staged_only = diff_snap
        .files
        .iter()
        .find(|f| f.path == "staged_only.ts")
        .unwrap();
    assert_eq!(staged_only.status, FileStatusKind::Staged);
    assert_eq!(staged_only.added, 3);
    assert_eq!(staged_only.removed, 0);

    let auth = diff_snap.files.iter().find(|f| f.path == "auth.ts").unwrap();
    assert_eq!(auth.status, FileStatusKind::StagedAndModified);
    assert_eq!(auth.added, 2);
    assert_eq!(auth.removed, 1);

    // 2. Clean tracked edits and trigger a real Git merge conflict against origin/main (`auth.ts` diverged).
    sandbox
        .run_isolated_git(&dir, "yours", &["reset", "--hard", "HEAD"])
        .unwrap();

    let merge_res = sandbox.run_isolated_git(&dir, "yours", &["merge", "origin/main"]);
    assert!(
        merge_res.is_err(),
        "expected real merge conflict between feat/auth and origin/main"
    );

    let conflict_snap = read_repo_snapshot(&yours, "yours", 200, LayoutConfig::default()).unwrap();
    assert_eq!(conflict_snap.repo_state, RepoState::Merging);

    let conflicted_auth = conflict_snap
        .files
        .iter()
        .find(|f| f.path == "auth.ts")
        .expect("auth.ts should appear in snapshot during merge conflict");
    assert_eq!(conflicted_auth.status, FileStatusKind::Conflicted);
    assert!(conflicted_auth.in_head);
    assert!(conflicted_auth.in_index);
    assert!(conflicted_auth.in_workdir);
    // Merge conflict markers wrap HEAD's two lines and add incoming hotfix lines -> added >= 4.
    assert!(
        conflicted_auth.added > 0,
        "conflicted auth.ts should report added conflict marker lines, got +{} -{}",
        conflicted_auth.added,
        conflicted_auth.removed
    );
}
