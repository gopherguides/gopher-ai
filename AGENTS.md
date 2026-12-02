# AGENTS.md

Project instructions for OpenAI Codex CLI.

## Project Overview

gopher-ai is a Go-focused development toolkit distributed as both Claude Code plugins and Codex plugins. Each plugin bundles related skills that activate automatically or can be invoked explicitly.

The Codex plugin set currently includes `go-workflow`, `go-dev`, `gopher-guides`, `llm-tools`, `go-web`, and `tailwind`. The repo's `productivity` module is currently Claude-only.

## Plugins

| Plugin | Description | Skills |
|--------|-------------|--------|
| `go-workflow` | Issue-to-PR workflow automation | start-issue, worktree, cancel-loop, commit, create-pr, ship, address-review, review-deep, complete-issue, e2e-verify, tmux-start |
| `go-dev` | Go development tools and best practices | bench, build-fix, explain, go, go-profiling-optimization, lint-fix, profile, refactor-clean, test-gen, validate-skills, verify |
| `gopher-guides` | Gopher Guides training materials | clear-cache, gopher-guides |
| `llm-tools` | Multi-LLM second opinions and delegation | agy, gemini, gemini-image, ollama, second-opinion |
| `go-web` | Go web scaffolding (Templ + HTMX) | create-go-project, convert-to-go-project, goilerplate, templui, htmx |
| `tailwind` | Tailwind CSS v4 tools | audit, init, migrate, optimize, tailwind-best-practices |

## Workflow Skills (go-workflow plugin)

Invoke explicitly with `$go-workflow:<skill-name>`. Codex does not resolve bare
skill names as aliases.

| Skill | Description |
|-------|-------------|
| `$go-workflow:start-issue <number>` | Full issue-to-PR workflow: fetch, branch, TDD, verify, submit |
| `$go-workflow:worktree create <number>` | Create isolated git worktree for an issue or PR |
| `$go-workflow:commit` | Auto-generate conventional commit message |
| `$go-workflow:create-pr` | Create PR following repo template |
| `$go-workflow:cancel-loop [loop-name]` | Cancel active persistent workflow state |
| `$go-workflow:ship` | Ship a PR: verify, push, create PR, watch CI, merge |
| `$go-workflow:worktree remove` | Interactively remove a single worktree |
| `$go-workflow:worktree prune` | Batch cleanup of completed worktrees |
| `$go-workflow:review-deep [PR]` | Deep code review with full PR/issue context, then fix findings |

### Example Workflow

```
$go-workflow:start-issue 42
# Codex fetches the issue, creates a worktree, detects bug vs feature,
# guides you through TDD implementation, verifies, and creates a PR.

$go-workflow:ship
# Verifies build/tests/lint, pushes, watches CI, and merges.

$go-workflow:worktree prune
# Cleans up worktrees for closed issues.
```

## Project Creation and Conversion Skills (go-web plugin)

In Codex, invoke the project workflows with their qualified plugin names:

```text
$go-web:create-go-project <project-name>
$go-web:convert-to-go-project [target-directory]
```

Codex does not resolve bare go-web skill names as aliases.

## Installation

### Repository-Backed

This repo includes `.agents/plugins/marketplace.json` as a plugin catalog. The
catalog does not enable plugins based on the working directory. To stage the
plugins in your own repo and activate all six from that source. For a new
target catalog named `gopher-ai`:

```bash
./scripts/install-codex.sh --repo /path/to/your-repo
codex plugin marketplace add /path/to/your-repo
codex plugin add go-dev@gopher-ai
codex plugin add go-web@gopher-ai
codex plugin add go-workflow@gopher-ai
codex plugin add gopher-guides@gopher-ai
codex plugin add llm-tools@gopher-ai
codex plugin add tailwind@gopher-ai
```

The activation commands enable plugins throughout the active `CODEX_HOME`.
If the target already has a named catalog, use the commands printed by the
installer; they preserve and use that catalog name instead of `gopher-ai`.
Do not combine this repository-backed source with `--user` in the same home;
use a dedicated `CODEX_HOME` when repository isolation is required. Use
`/plugins` to browse the activated plugins.

### Global (Personal) Use

For Codex, "global" means installing plugins through the Codex marketplace cache so they load in every Codex session, regardless of the working directory. This is what `install-all.sh` uses for the curl one-liner.

```bash
./scripts/install-codex.sh --user
```

`--user` registers or upgrades the marketplace and runs `codex plugin add` for each Codex-capable plugin. Codex owns config updates and publishes immutable versioned roots. The installer refuses to refresh while any Codex process is active and retains prior roots until explicit pruning.

The universal installer handles every detected platform in one step:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/gopherguides/gopher-ai/main/scripts/install-all.sh)"
```

It builds, installs Claude Code and Gemini, runs `install-codex.sh --user` for Codex, and cleans up after itself. Restart Codex after running it; use `/plugins` to verify.

After all Codex sessions have exited, stale marketplace cache roots can be removed explicitly:

```bash
./scripts/install-codex.sh --prune-cache
```

Do not prune while a Codex session is active. Running sessions retain absolute hook and skill paths into their original cache roots. The prune command keeps the current plugin version.

### Migration

Two earlier states are auto-handled by the SessionStart hook + `--user`:

- Flat skills at `~/.codex/skills/<name>/` from the original (broken) `--user` mode that double-loaded against the marketplace.
- Unmarked plugin directories at `~/.codex/plugins/<name>/` from when the README said "manually copy `dist/codex/plugins/` to `~/.codex/plugins/`".

To migrate manually: `./scripts/install-codex.sh --user` (refresh the marketplace install) or `./scripts/install-codex.sh --cleanup` (remove leftover skills only).

## Architecture

```
.agents/plugins/
  marketplace.json       # Codex plugin discovery

.claude-plugin/
  marketplace.json       # Claude Code plugin discovery

plugins/
  <plugin-name>/
    .claude-plugin/
      plugin.json        # Claude Code manifest
    .codex-plugin/
      plugin.json        # Codex manifest when the plugin is packaged for Codex
    commands/            # Claude Code slash commands
    skills/              # Skills (shared by both platforms)
    agents/              # Claude Code agent definitions
```

## Requirements

- GitHub CLI (`gh`) installed and authenticated
- Git with worktree support
- `golangci-lint` (optional, for lint checks)
- `jq` for `./scripts/install-codex.sh`

## Links

- [Gopher Guides](https://gopherguides.com) - Official Go training
- [GitHub Repository](https://github.com/gopherguides/gopher-ai)
