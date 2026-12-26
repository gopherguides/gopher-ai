---
argument-hint: "[--tier flex|standard|priority] <prompt>"
description: "Delegate a task to Google Gemini CLI"
allowed-tools: ["Bash(gemini:*)", "Bash(npm:*)", "Bash(which:*)", "Bash(cat:*)", "Bash(git:*)", "Bash(echo:*)", "Read", "AskUserQuestion"]
---

# Delegate to Gemini

**If `$ARGUMENTS` is empty or not provided:**

Display usage information and ask for input:

This command delegates tasks to Google Gemini CLI for analysis and code review.

**Usage:** `/gemini <prompt>`

**Examples:**

| Command | Description |
|---------|-------------|
| `/gemini review the auth implementation` | Code review |
| `/gemini explain this error handling pattern` | Code explanation |
| `/gemini suggest improvements for this function` | Refactoring advice |
| `/gemini what are the security implications here` | Security analysis |

**Available Gemini Routing:**

| Option | Behavior |
|--------|----------|
| Auto (recommended) | Let the Gemini CLI route to the best current model |
| Custom model ID | Ask for an exact model ID and pass it with `-m` |

Ask the user: "What would you like Gemini to analyze?"

---

**If `$ARGUMENTS` is provided:**

Run a task using Google Gemini CLI with the prompt: $ARGUMENTS

## 1. Check Prerequisites

First, verify Gemini CLI is installed:

```bash
which gemini
```

If not found, inform the user:

> Gemini CLI is not installed. Install it with:
> ```bash
> npm install -g @google/gemini-cli
> ```
> Then set `GEMINI_API_KEY` to a paid API key. Google ended personal-account sign-in for Gemini CLI in June 2026; without a paid key, use `/llm-tools:agy` instead.

Then ask if they want to proceed after installation or use a different LLM (`/llm-tools:agy`, `/codex`, or `/ollama`).

## 2. Select Model

Ask the user how Gemini should choose a model:

| Option | Description |
|--------|-------------|
| Auto (recommended) | Use Gemini CLI Auto routing; pass no `-m` flag |
| Custom model ID | Ask for an exact Gemini model ID; pass it with `-m` |

Default: `Auto`

If the user chooses Custom model ID, ask for the model ID and store it as `MODEL`. Otherwise leave `MODEL` unset or empty.

## 3. Include Context (Optional)

Ask the user: "Do you want to include additional context?"

| Option | Description |
|--------|-------------|
| No | Run with prompt only |
| File context | Include contents of specific file(s) |
| Diff context | Include git diff output |
| Session context | Include summary of current Claude session |

Default: `No`

**If "File context":**
- Ask which file(s) to include
- Read file contents and include in prompt

**If "Diff context":**
- Ask for diff scope: uncommitted, vs branch, or specific commits
- Run appropriate git diff command and include output

**If "Session context":**
- Generate summary of current Claude session (~100 words)
- Include goal, decisions made, files discussed

## 4. Review Fix Detection

Before running Gemini, detect if the prompt is addressing review feedback (e.g., contains phrases like "fix review comment", "address feedback", "fix the issue from review", or originates from an `/address-review` context). If a review-fix prompt is detected:

Append to the Gemini prompt:

```text

---

For every testable fix, write a corresponding test. A fix is testable if it changes observable behavior (return values, errors, side effects, HTTP responses). Skip tests for cosmetic changes (comments, formatting, renames, log changes). Add cases to existing table-driven tests when possible, or create new table-driven tests following the package's conventions.
```

## 4.5. Service Tier (Future)

If `--tier` was provided in `$ARGUMENTS`, parse and validate the value (must be `flex`, `standard`, or `priority`). Strip `--tier <value>` from the prompt text and store the cleaned result as `CLEAN_PROMPT`:

```bash
CLEAN_PROMPT=$(echo "$ARGUMENTS" | sed 's/--tier  *[^ ]*//g' | sed 's/^  *//;s/  *$//')
```

**Current limitation:** The Gemini CLI (`gemini` command) does not support a `serviceTier` parameter. If `--tier` is specified, display this warning:

> **Note:** `--tier` was specified but the Gemini CLI does not yet support service tiers. The tier setting will be ignored. To use service tiers now, use `/gemini-image` which calls the REST API directly. Track [gemini-cli](https://github.com/google-gemini/gemini-cli) for updates.

Proceed with the normal Gemini CLI invocation using `CLEAN_PROMPT` (without tier).

## 5. Run Gemini

**IMPORTANT:** In all commands below, `<prompt>` refers to `CLEAN_PROMPT` — the user's prompt with `--tier <value>` stripped (from Step 4.5). If `--tier` was not provided, `CLEAN_PROMPT` equals the original `$ARGUMENTS`.

Only include a model argument when the user explicitly selected Custom model ID:

```bash
GEMINI_MODEL_ARGS=()
if [ -n "${MODEL:-}" ]; then
  GEMINI_MODEL_ARGS=(-m "$MODEL")
fi
```

**Without context:**

```bash
gemini "$CLEAN_PROMPT" "${GEMINI_MODEL_ARGS[@]}"
```

**With file context:**

```bash
cat <file> | gemini "Given this code, $CLEAN_PROMPT" "${GEMINI_MODEL_ARGS[@]}"
```

**With diff context:**

```bash
git diff <scope> | gemini "Review these changes: $CLEAN_PROMPT" "${GEMINI_MODEL_ARGS[@]}"
```

**With session context:**

```bash
gemini "$(cat <<'EOF'
## Context

[Session context summary]

---

## Task

$CLEAN_PROMPT
EOF
)" "${GEMINI_MODEL_ARGS[@]}"
```

## 6. Report Results

After execution completes:

- Display the response to the user
- Ask if they want a follow-up question or different perspective
- Offer to try `/codex` or `/ollama` for comparison

### Review Fix Fallback

After Gemini completes, check if its response includes test code (look for `func Test` or `_test.go` content). If the response contains a fix but no tests for testable changes, Claude generates the missing tests using the same guidelines.

## Error Handling

- If Gemini CLI exits with error, display the error message
- If API quota exceeded, suggest waiting or using `/ollama` (local, no quota)
- If authentication fails, guide user to run `gemini auth login`

## Notes

- Gemini CLI requires `GEMINI_API_KEY` environment variable or OAuth login (run `gemini` to authenticate)
- Install with: `npm install -g @google/gemini-cli`
- For private/sensitive code, consider `/ollama` which keeps data local
- The `--tier` flag is accepted but currently ignored — the Gemini CLI does not support `serviceTier`. Use `/gemini-image` (REST API) for immediate tier support. Track [gemini-cli](https://github.com/google-gemini/gemini-cli) for CLI updates.
