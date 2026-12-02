---
argument-hint: "[--model <id>] [--effort low|medium|high|xhigh|max] [--write] <prompt>"
description: "Delegate a task or read-only code review to Antigravity CLI (agy)"
allowed-tools: ["Bash(agy:*)", "Bash(command:*)", "Bash(cat:*)", "Bash(git:*)", "Bash(mktemp:*)", "Bash(rm:*)", "Bash(echo:*)", "Bash(printf:*)", "Bash(sed:*)", "Bash(jq:*)", "Read", "AskUserQuestion"]
---

# Delegate to Antigravity CLI (`agy`)

**If `$ARGUMENTS` is empty or not provided:**

Display usage information and ask for input:

This command delegates code reviews, second opinions, and implementation tasks to the Antigravity CLI (`agy`). By default it runs in **isolated read-only mode** so the caller's working tree cannot be modified. Pass `--write` to explicitly authorize implementation edits.

**Usage:** `/llm-tools:agy [--model <id>] [--effort low|medium|high|xhigh|max] [--write] <prompt>`

**Examples:**

| Command | Description |
|---------|-------------|
| `/llm-tools:agy review the auth changes` | Read-only code review (isolated worktree) |
| `/llm-tools:agy --model gemini-4-neon-high --effort high review this diff` | Read-only review with Antigravity Neon |
| `/llm-tools:agy explain the retry state machine` | Read-only code explanation |
| `/llm-tools:agy --write --model gemini-4-neon-high refactor token parsing` | Implementation delegation (explicit opt-in) |

**Model & Effort Selection:**

Run `agy models` to list currently available model IDs (for example `gemini-4-neon-high`, `gemini-4-neon-xhigh`, `gemini-4-carbon-high`, `claude-opus-5-5-high`). Effort levels accepted by `--effort`: `low`, `medium`, `high`, `xhigh`, `max`.

Ask the user: "What would you like Antigravity (`agy`) to do?"

---

**If `$ARGUMENTS` is provided:**

## 0. Parse Flags

Extract optional leading flags from `$ARGUMENTS` without evaluating the prompt text:

- `--model <id>` → `AGY_MODEL` (optional; omit to use the CLI default)
- `--effort <low|medium|high|xhigh|max>` → `AGY_EFFORT` (optional; omit to use the model default)
- `--write` → `WRITE_MODE=true` (default `false`; read-only review/analysis when omitted)
- Remaining text → `CLEAN_PROMPT`

If `CLEAN_PROMPT` is empty after stripping flags, fall back to the empty-arguments usage prompt above.

## 1. Check Prerequisites

Verify `agy` is installed:

```bash
command -v agy >/dev/null 2>&1
```

If not found, inform the user that Antigravity CLI (`agy`) is not on `PATH`, show how to verify/install it (`agy install` once installed), and ask whether to retry, switch to another provider (`/codex`, `/gemini`, `/ollama`), or abort.

## 2. Select Model & Effort (if not provided by flags)

If `AGY_MODEL` was not passed via `--model`, ask the user via `AskUserQuestion`:

| Option | Description |
|--------|-------------|
| Antigravity Neon (`gemini-4-neon-high`) (Recommended) | Strong cross-model reasoning and code review |
| Provider default | Omit `--model` and use the configured `agy` default |
| Custom model ID | Run `agy models` and choose an exact model ID |

If `AGY_EFFORT` was not passed via `--effort`, default to the model's built-in effort (omit `--effort`) unless the user requests `low`, `medium`, `high`, `xhigh`, or `max`.

## 3. Include Context (Optional)

Ask the user: "Do you want to include additional context?"

| Option | Description |
|--------|-------------|
| No (default) | Run with prompt only |
| File context | Include contents of specific file(s) |
| Diff context | Include `git diff` output (uncommitted, vs branch, or commit range) |
| Session context | Include a ~100-word summary of the current session |

Disclose that Antigravity (`agy`) sends prompts and any selected context to cloud models, and never include secrets or unrelated files.

## 4. Review-Fix Detection

If `CLEAN_PROMPT` addresses review feedback (e.g., "fix review comment", "address feedback", or originates from `/address-review`), append:

```text

---

For every testable fix, write a corresponding test. A fix is testable if it changes observable behavior (return values, errors, side effects, HTTP responses). Skip tests for cosmetic changes (comments, formatting, renames, log changes). Add cases to existing table-driven tests when possible, or create new table-driven tests following the package's conventions.
```

## 5. Run `agy`

Build optional model/effort arguments:

```bash
AGY_ARGS=(--disable-slash-commands)
if [ -n "${AGY_MODEL:-}" ]; then
  AGY_ARGS+=(--model "$AGY_MODEL")
fi
if [ -n "${AGY_EFFORT:-}" ]; then
  AGY_ARGS+=(--effort "$AGY_EFFORT")
fi
```

**Important CLI contract:**
- `--print` (`-p`) takes the prompt as its flag argument (`--print "$PROMPT"`). Passing `--print -` passes literal `"-"` and does NOT read stdin; read large prompts from a temp file via `--print "$(cat "$PROMPT_FILE")"`.
- `--mode plan` has no effect when `--disable-slash-commands` is enabled, so read-only safety relies on `--sandbox`, omitting `--dangerously-skip-permissions`, explicit read-only instructions, and running inside an isolated directory or detached temp worktree.

### Mode A: Read-Only Review / Analysis (default, `WRITE_MODE=false`)

Isolate `agy` from the caller's working tree. Inside a git repository, create a detached temporary worktree at `HEAD` and clean it up on exit; outside a git repository, run from an empty temp directory. Pass any uncommitted diff or file contents inside `$PROMPT_FILE`.

```bash
PROMPT_FILE=$(mktemp "${TMPDIR:-/tmp}/agy-prompt-XXXXXX")
cat > "$PROMPT_FILE" <<'EOF'
READ-ONLY REVIEW MODE: Do NOT edit, create, or delete any files, and do NOT run mutating commands. Provide your analysis or review in text only.

<ASSEMBLED_PROMPT>
EOF

if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  TMP_WT=$(mktemp -d "${TMPDIR:-/tmp}/agy-readonly-wt-XXXXXX")
  git worktree add --detach "$TMP_WT" HEAD >/dev/null
  trap 'git worktree remove --force "$TMP_WT" >/dev/null 2>&1 || true; rm -f "$PROMPT_FILE"' EXIT
  (cd "$TMP_WT" && agy "${AGY_ARGS[@]}" --sandbox --print-timeout 600s --print "$(cat "$PROMPT_FILE")")
else
  TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/agy-readonly-dir-XXXXXX")
  trap 'rm -rf "$TMP_DIR" "$PROMPT_FILE"' EXIT
  (cd "$TMP_DIR" && agy "${AGY_ARGS[@]}" --sandbox --print-timeout 600s --print "$(cat "$PROMPT_FILE")")
fi
```

### Mode B: Implementation Delegation (`WRITE_MODE=true`)

Only run in write mode when the user explicitly passed `--write` (or confirmed edits). Ask for confirmation before passing `--dangerously-skip-permissions` for unattended edits; otherwise use `--mode accept-edits` without `--disable-slash-commands` or run interactively with `--prompt-interactive`.

```bash
PROMPT_FILE=$(mktemp "${TMPDIR:-/tmp}/agy-exec-prompt-XXXXXX")
trap 'rm -f "$PROMPT_FILE"' EXIT
cat > "$PROMPT_FILE" <<'EOF'
<ASSEMBLED_PROMPT>
EOF

# Unattended implementation delegation (only after explicit user confirmation):
agy "${AGY_ARGS[@]}" --dangerously-skip-permissions --print-timeout 900s --print "$(cat "$PROMPT_FILE")"
```

For structured JSON output (e.g., scripted reviews), add `--output-format json --json-schema <schema.json>` and extract the validated payload with `jq -c '.structured_output // empty'`.

## 6. Report Results

- Display the response to the user (and, in `--write` mode, summarize `git status --short` / `git diff --stat`).
- If review-fix detection was active and the response omitted tests for testable behavior changes, generate the missing tests.
- Offer follow-up options or a cross-model comparison (`/codex`, `/gemini`, `/ollama`).

## Error Handling

- If `agy` exits non-zero, display the exit code and stderr; never silently fail.
- If a model ID is rejected, run `agy models` and let the user pick a valid model ID.
- If quota or rate limits are hit, check `agy usage` or suggest another provider (`/ollama` for local execution).

## Terms of Service Compliance

This workflow invokes the unmodified official `agy` CLI in headless print mode (`--print` / `-p`) as a delegated tool/reviewer, which is permitted under Antigravity Additional Terms of Service (Section 6). Never extract or replay Antigravity credentials/OAuth tokens outside the official `agy` binary, never repurpose `agy` as a raw model proxy for another backend, and never pool individual consumer subscriptions.
