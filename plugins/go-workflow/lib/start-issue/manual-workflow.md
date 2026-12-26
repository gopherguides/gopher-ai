# Start-Issue — Manual Workflow (`--no-agents` fallback)

Loaded by `skills/start-issue/SKILL.md` when `NO_AGENTS=true`. Single-session
flow for simple issues where subagent overhead is not justified.

## Bug Fix (Manual)

1. **Check for duplicates** (same as orchestrated Step 1, including its
   standalone-or-embedded structured result contract)
2. **Create branch** (skip if worktree): `git -C "$WORKTREE_PATH" checkout -b "fix/$ISSUE_NUM-<short-desc>"`
3. **Find the root cause** and state it before changing code
4. **TDD Red**: write a test that reproduces the bug and confirm it fails because of the bug. A test that already passes does not cover it.
5. **TDD Green**: implement the smallest fix that passes it.
6. **Verify**: `go -C "$WORKTREE_PATH" build ./...` + `go -C "$WORKTREE_PATH" test ./...` + `(cd "$WORKTREE_PATH" && golangci-lint run)` (if installed)
7. **Coverage**: Read `<PLUGIN_ROOT>/lib/coverage/coverage-verification.md`, follow Steps A-F
8. **Security review**: `(cd "$WORKTREE_PATH" && govulncheck ./...)`, scan for secrets/injection/traversal
9. **Submit**: commit with `git -C "$WORKTREE_PATH"`, push that explicit head, and create the PR with `gh pr create --repo "$REPO_SLUG" --head "$(git -C "$WORKTREE_PATH" branch --show-current)"` using the template from orchestrated Step 11
10. **Watch CI**: follow `<PLUGIN_ROOT>/lib/start-issue/ci-monitoring.md`, fix failures

## Feature (Manual)

1. **Understand requirements**: read the issue and comments. Resolve technical ambiguity from repository evidence. If materially different product behavior or acceptance criteria remain unspecified, follow the shared missing-intent gate and stop before implementation.
2. **Explore codebase**: find similar implementations, patterns, integration points
3. **Design approach**: choose an approach from requirements, repository patterns, reversibility, and risk. State `Decision`, `Evidence`, and `Rationale`. Use the missing-intent gate only when the approaches imply materially different unspecified product behavior.
4. **Create branch** (skip if worktree): `git -C "$WORKTREE_PATH" checkout -b "feat/$ISSUE_NUM-<short-desc>"`
5. **TDD Red**: write tests for the required behavior, including edge and error cases, and confirm they fail because the behavior is missing.
6. **TDD Green**: implement the smallest change that passes them.
7. **Verify**: `go -C "$WORKTREE_PATH" build ./...` + `go -C "$WORKTREE_PATH" test ./...` + `(cd "$WORKTREE_PATH" && golangci-lint run)` (if installed)
8. **Coverage**: Read `<PLUGIN_ROOT>/lib/coverage/coverage-verification.md`, follow Steps A-F
9. **Security review**: `(cd "$WORKTREE_PATH" && govulncheck ./...)`, scan for secrets/injection/traversal
10. **Submit**: commit with `git -C "$WORKTREE_PATH"`, push that explicit head, and create the PR with `gh pr create --repo "$REPO_SLUG" --head "$(git -C "$WORKTREE_PATH" branch --show-current)"` using the template from orchestrated Step 11
11. **Watch CI**: follow `<PLUGIN_ROOT>/lib/start-issue/ci-monitoring.md`, fix failures
