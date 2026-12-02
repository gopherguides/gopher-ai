#!/bin/bash
set -euo pipefail

export COPYFILE_DISABLE=1
export COPY_EXTENDED_ATTRIBUTES_DISABLE=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"

VERSION=$(jq -r '.metadata.version' "$ROOT_DIR/.claude-plugin/marketplace.json")
CODEX_SKILL_WARN_BYTES=6000
CODEX_SKILL_MAX_BYTES=8000

echo "Building universal distribution for gopher-ai v$VERSION"
echo "======================================================="

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

validate_codex_skill_sizes() {
    local codex_dir="$1"
    local skill_file
    local relative_path
    local skill_bytes
    local failed=false

    for skill_file in "$codex_dir"/plugins/*/skills/*/SKILL.md; do
        [[ -f "$skill_file" ]] || continue
        relative_path=${skill_file#"$codex_dir"/}
        skill_bytes=$(wc -c < "$skill_file" | tr -d '[:space:]')

        if (( skill_bytes >= CODEX_SKILL_MAX_BYTES )); then
            echo "ERROR: Codex skill $relative_path is $skill_bytes bytes; must be under $CODEX_SKILL_MAX_BYTES bytes because Codex hard-truncates plugin skill bodies without a continuation pointer." >&2
            failed=true
        elif (( skill_bytes >= CODEX_SKILL_WARN_BYTES )); then
            echo "WARNING: Codex skill $relative_path is $skill_bytes bytes; consider moving detail into supporting files before the $CODEX_SKILL_MAX_BYTES-byte hard limit." >&2
        fi
    done

    [[ "$failed" == false ]]
}

build_codex() {
    echo ""
    echo "Building Codex plugins..."
    echo "-------------------------"

    local codex_dir="$DIST_DIR/codex"
    mkdir -p "$codex_dir/plugins"

    # Build Codex plugin packages for plugins with .codex-plugin/plugin.json
    for plugin_dir in "$ROOT_DIR"/plugins/*; do
        [[ -d "$plugin_dir" ]] || continue
        plugin_name=$(basename "$plugin_dir")
        if [[ -f "$plugin_dir/.codex-plugin/plugin.json" ]]; then
            echo "  - Building plugin: $plugin_name"
            local dest="$codex_dir/plugins/$plugin_name"
            mkdir -p "$dest"
            cp -R "$plugin_dir"/. "$dest/"
            rm -rf "$dest/.claude-plugin"
        fi
    done

    validate_codex_skill_sizes "$codex_dir"

    echo "  - Generating marketplace.json"
    generate_codex_marketplace > "$codex_dir/plugins/marketplace.json"

    echo "  - Generating AGENTS.md"
    generate_agents_md > "$codex_dir/AGENTS.md"

    echo "  Done: $codex_dir"
}

generate_codex_marketplace() {
    local first=true
    echo '{'
    echo '  "name": "gopher-ai",'
    echo '  "interface": {'
    echo '    "displayName": "Gopher AI"'
    echo '  },'
    echo '  "plugins": ['
    for plugin_dir in "$ROOT_DIR"/plugins/*/; do
        plugin_name=$(basename "$plugin_dir")
        if [[ -f "${plugin_dir}.codex-plugin/plugin.json" ]]; then
            if [[ "$first" == true ]]; then
                first=false
            else
                echo ','
            fi
            local category="Development"
            if [[ "$plugin_name" == "llm-tools" ]]; then
                category="Productivity"
            fi
            printf '    {\n      "name": "%s",\n      "source": { "source": "local", "path": "./.codex/plugins/%s" },\n      "policy": { "installation": "AVAILABLE", "authentication": "ON_USE" },\n      "category": "%s"\n    }' "$plugin_name" "$plugin_name" "$category"
        fi
    done
    echo ''
    echo '  ]'
    echo '}'
}

generate_agents_md() {
    if [[ -f "$ROOT_DIR/AGENTS.md" ]]; then
        cat "$ROOT_DIR/AGENTS.md"
    else
        cat << 'EOF'
# AGENTS.md

Project instructions for OpenAI Codex CLI.

## Project Overview

gopher-ai is a Go-focused development toolkit distributed as both Claude Code plugins and Codex plugins. Each plugin bundles related skills that activate automatically or can be invoked explicitly.

## Plugins

| Plugin | Description | Skills |
|--------|-------------|--------|
| `go-workflow` | Issue-to-PR workflow automation | start-issue, create-worktree, commit, create-pr, ship, remove-worktree, prune-worktree, address-review |
| `go-dev` | Go development tools and best practices | bench, build-fix, explain, go, go-profiling-optimization, lint-fix, profile, refactor-clean, test-gen, validate-skills, verify |
| `gopher-guides` | Gopher Guides training materials | gopher-guides |
| `llm-tools` | Multi-LLM second opinions and delegation | agy, gemini, gemini-image, ollama, second-opinion |
| `go-web` | Go web scaffolding (Templ + HTMX) | create-go-project, convert-to-go-project, templui, htmx |
| `tailwind` | Tailwind CSS v4 tools | tailwind-best-practices |

## Workflow Skills (go-workflow plugin)

Invoke explicitly with `$skill-name`:

| Skill | Description |
|-------|-------------|
| `$start-issue <number>` | Full issue-to-PR workflow: fetch, branch, TDD, verify, submit |
| `$create-worktree <number>` | Create isolated git worktree for an issue or PR |
| `$commit` | Auto-generate conventional commit message |
| `$create-pr` | Create PR following repo template |
| `$ship` | Ship a PR: verify, push, create PR, watch CI, merge |
| `$remove-worktree` | Interactively remove a single worktree |
| `$prune-worktree` | Batch cleanup of completed worktrees |

### Example Workflow

```
$start-issue 42
# Codex fetches the issue, creates a worktree, detects bug vs feature,
# guides you through TDD implementation, verifies, and creates a PR.

$ship
# Verifies build/tests/lint, pushes, watches CI, and merges.

$prune-worktree
# Cleans up worktrees for closed issues.
```

## Installation

### Repository-Backed

This repo includes `.agents/plugins/marketplace.json` as a plugin catalog. The
catalog does not enable plugins based on the working directory. To stage the
plugins in another repo and activate all six from that source. For a new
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

For Codex, "global" means installing plugins through the public Codex plugin CLI so they load in every session, regardless of the working directory.

```bash
./scripts/install-codex.sh --user
```

`--user` registers or upgrades the gopher-ai marketplace and runs `codex plugin add` for each Codex-capable plugin. Codex owns config updates and versioned cache publication.

Install and refresh refuse to run while any Codex process is active because running sessions retain absolute hook and skill paths into their original versioned roots.

After all Codex sessions have exited, stale version roots can be removed explicitly:

```bash
./scripts/install-codex.sh --prune-cache
```

Do not prune while a Codex session is active. Restart Codex after installation and use `/plugins` to verify.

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
      plugin.json        # Codex manifest
    commands/            # Claude Code slash commands
    skills/              # Skills shared by both platforms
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
EOF
    fi
}

build_gemini() {
    echo ""
    echo "Building Gemini extensions..."
    echo "-----------------------------"

    local gemini_dir="$DIST_DIR/gemini"
    mkdir -p "$gemini_dir"

    for plugin_dir in "$ROOT_DIR"/plugins/*/; do
        plugin_name=$(basename "$plugin_dir")
        local ext_dir="$gemini_dir/gopher-ai-$plugin_name"
        mkdir -p "$ext_dir/skills" "$ext_dir/commands"

        echo "  Building extension: gopher-ai-$plugin_name"

        generate_gemini_extension_json "$plugin_name" > "$ext_dir/gemini-extension.json"

        generate_gemini_md "$plugin_name" > "$ext_dir/GEMINI.md"

        if [[ -d "${plugin_dir}skills/" ]]; then
            for skill_dir in "${plugin_dir}skills/"*/; do
                if [[ -f "${skill_dir}SKILL.md" ]]; then
                    if grep -Fq 'lib/codex-command-adapter.md' "${skill_dir}SKILL.md"; then
                        continue
                    fi
                    skill_name=$(basename "$skill_dir")
                    mkdir -p "$ext_dir/skills/$skill_name"
                    cp "${skill_dir}"*.md "$ext_dir/skills/$skill_name/"
                    if [[ -d "${skill_dir}references" ]]; then
                        cp -R "${skill_dir}references" "$ext_dir/skills/$skill_name/"
                    fi
                fi
            done
        fi

        if [[ -d "${plugin_dir}agents/" ]]; then
            mkdir -p "$ext_dir/agents"
            for agent_file in "${plugin_dir}agents/"*.md; do
                if [[ -f "$agent_file" ]]; then
                    cp "$agent_file" "$ext_dir/agents/"
                fi
            done
        fi

        copy_gemini_runtime_assets "$plugin_dir" "$ext_dir"

        if [[ -d "${plugin_dir}commands/" ]]; then
            for cmd_file in "${plugin_dir}commands/"*.md; do
                if [[ -f "$cmd_file" ]]; then
                    cmd_name=$(basename "$cmd_file" .md)
                    cp "$cmd_file" "$ext_dir/commands/"
                    convert_command_to_toml "$cmd_file" "$cmd_name" > "$ext_dir/commands/${cmd_name}.toml"
                fi
            done
        fi

        rewrite_gemini_plugin_paths "$ext_dir" "gopher-ai-$plugin_name"
    done

    "$ROOT_DIR/scripts/validate-gemini-extensions.sh" "$gemini_dir"

    echo "  Done: $gemini_dir"
}

OPENCODE_HOME_TOKEN="__GOPHER_AI_OPENCODE_HOME__"
AGY_PLUGIN_ROOT_TOKEN="__GOPHER_AI_AGY_PLUGIN_ROOT__"

build_agy() {
    echo ""
    echo "Building Antigravity (agy) plugins..."
    echo "-------------------------------------"

    local agy_dir="$DIST_DIR/agy"
    local plugins_out="$agy_dir/plugins"
    mkdir -p "$plugins_out"

    for plugin_dir in "$ROOT_DIR"/plugins/*/; do
        plugin_name=$(basename "$plugin_dir")
        local dest="$plugins_out/gopher-ai-$plugin_name"
        mkdir -p "$dest/skills"

        echo "  Building Antigravity plugin: gopher-ai-$plugin_name"

        generate_agy_plugin_json "$plugin_name" > "$dest/plugin.json"

        # Copy runtime assets (scripts, lib, templates, references, prompts, schemas, assets)
        copy_gemini_runtime_assets "$plugin_dir" "$dest"

        # Ensure every plugin has a logo icon for clean agy plugin validate output
        if [[ ! -f "$dest/assets/icon.svg" && -f "$ROOT_DIR/plugins/go-workflow/assets/icon.svg" ]]; then
            mkdir -p "$dest/assets"
            cp "$ROOT_DIR/plugins/go-workflow/assets/icon.svg" "$dest/assets/icon.svg"
        fi

        # Copy native skills (skip Codex-only command adapters)
        if [[ -d "${plugin_dir}skills/" ]]; then
            for skill_dir in "${plugin_dir}skills/"*/; do
                [[ -f "${skill_dir}SKILL.md" ]] || continue
                if grep -Fq 'lib/codex-command-adapter.md' "${skill_dir}SKILL.md"; then
                    continue
                fi
                skill_name=$(basename "$skill_dir")
                mkdir -p "$dest/skills/$skill_name"
                cp -R "${skill_dir}." "$dest/skills/$skill_name/"
                strip_agy_skill_frontmatter "$dest/skills/$skill_name/SKILL.md"
            done
        fi

        # Convert command-only markdown files into agy skills (plugins do not load commands/)
        if [[ -d "${plugin_dir}commands/" ]]; then
            for cmd_file in "${plugin_dir}commands/"*.md; do
                [[ -f "$cmd_file" ]] || continue
                cmd_name=$(basename "$cmd_file" .md)
                # Avoid duplicate cancel-loop skill across plugins (go-workflow owns it)
                if [[ "$cmd_name" == "cancel-loop" && "$plugin_name" != "go-workflow" ]]; then
                    continue
                fi
                if [[ -f "$dest/skills/$cmd_name/SKILL.md" ]]; then
                    continue
                fi
                mkdir -p "$dest/skills/$cmd_name"
                convert_command_to_agy_skill "$cmd_file" "$cmd_name" > "$dest/skills/$cmd_name/SKILL.md"
            done
        fi

        # Copy agents and map Claude model tiers to Antigravity tiers
        if [[ -d "${plugin_dir}agents/" ]]; then
            mkdir -p "$dest/agents"
            for agent_file in "${plugin_dir}agents/"*.md; do
                [[ -f "$agent_file" ]] || continue
                convert_agent_to_agy "$agent_file" > "$dest/agents/$(basename "$agent_file")"
            done
        fi

        # Copy hook scripts and generate native root hooks.json for agy
        if [[ -f "${plugin_dir}hooks/hooks.json" ]]; then
            mkdir -p "$dest/hooks"
            for hook_file in "${plugin_dir}hooks/"*; do
                [[ -f "$hook_file" ]] || continue
                local hook_base
                hook_base=$(basename "$hook_file")
                case "$hook_base" in
                    hooks.json|codex-cleanup-on-start.sh|legacy-skill-hashes.txt)
                        continue
                        ;;
                esac
                cp -p "$hook_file" "$dest/hooks/$hook_base"
            done
            generate_agy_hooks_json "$plugin_name" > "$dest/hooks.json"
        fi

        # Copy MCP config if present
        if [[ -f "${plugin_dir}.mcp.json" ]]; then
            cp "${plugin_dir}.mcp.json" "$dest/mcp_config.json"
        fi

        rewrite_agy_plugin_paths "$dest"
    done

    printf '%s\n' "$VERSION" > "$agy_dir/VERSION"

    echo "  Done: $agy_dir"
}

generate_agy_plugin_json() {
    local plugin_name="$1"
    local plugin_json="$ROOT_DIR/plugins/$plugin_name/.claude-plugin/plugin.json"
    local description=""
    if [[ -f "$plugin_json" ]]; then
        description=$(jq -r '.description // ""' "$plugin_json")
    fi

    jq -n \
        --arg name "gopher-ai-$plugin_name" \
        --arg version "$VERSION" \
        --arg description "$description" \
        '{
            name: $name,
            version: $version,
            description: $description,
            author: {
                name: "Gopher Guides",
                url: "https://gopherguides.com"
            },
            homepage: "https://gopherguides.com",
            repository: "https://github.com/gopherguides/gopher-ai",
            logo: "assets/icon.svg"
        }'
}

generate_agy_hooks_json() {
    local plugin_name="$1"
    jq -n --arg hook_name "gopher-ai-$plugin_name" '
        {
            ($hook_name): {
                PreToolUse: [
                    {
                        matcher: "run_command|read_file|edit_file|write_file",
                        hooks: [
                            {
                                type: "command",
                                command: "./hooks/pre-tool-use.sh",
                                timeout: 15
                            }
                        ]
                    }
                ],
                PostToolUse: [
                    {
                        matcher: "run_command|search_web",
                        hooks: [
                            {
                                type: "command",
                                command: "./hooks/post-tool-use.sh",
                                timeout: 15
                            }
                        ]
                    }
                ],
                Stop: [
                    {
                        type: "command",
                        command: "./hooks/stop-hook.sh",
                        timeout: 30
                    }
                ]
            }
        }
    '
}

strip_agy_skill_frontmatter() {
    local skill_file="$1"
    awk '
        NR == 1 && $0 == "---" { in_fm = 1; print; next }
        in_fm && $0 == "---" { in_fm = 0; print; next }
        in_fm && /^disable-model-invocation:/ { next }
        { print }
    ' "$skill_file" > "$skill_file.agy-tmp"
    mv "$skill_file.agy-tmp" "$skill_file"
}

convert_agent_to_agy() {
    awk '
        NR == 1 && $0 == "---" { in_frontmatter = 1; print; next }
        in_frontmatter && $0 == "---" { in_frontmatter = 0; print; next }
        in_frontmatter && /^model:[[:space:]]*haiku[[:space:]]*$/ { print "model: flash"; next }
        in_frontmatter && /^model:[[:space:]]*sonnet[[:space:]]*$/ { print "model: inherit"; next }
        in_frontmatter && /^model:[[:space:]]*opus[[:space:]]*$/ { print "model: pro"; next }
        { print }
    ' "$1"
}

convert_command_to_agy_skill() {
    local cmd_file="$1"
    local cmd_name="$2"
    awk -v name="$cmd_name" '
        BEGIN {
            in_fm = 0
            saw_fm = 0
            has_name = 0
            has_desc = 0
        }
        NR == 1 && $0 == "---" {
            in_fm = 1
            saw_fm = 1
            print
            next
        }
        in_fm && $0 == "---" {
            if (!has_name) {
                print "name: " name
            }
            if (!has_desc) {
                print "description: \"Run the " name " workflow.\""
            }
            in_fm = 0
            print
            next
        }
        in_fm {
            if ($0 ~ /^name:[[:space:]]*/) { has_name = 1 }
            if ($0 ~ /^description:[[:space:]]*/) { has_desc = 1 }
            if ($0 ~ /^(allowed-tools|model|effort):/) { next }
            print
            next
        }
        !saw_fm && NR == 1 {
            print "---"
            print "name: " name
            print "description: \"Run the " name " workflow.\""
            print "---"
            print ""
        }
        { print }
    ' "$cmd_file"
}

rewrite_agy_plugin_paths() {
    local dest="$1"
    local file

    while IFS= read -r -d '' file; do
        if ! grep -qE '\$\{?CLAUDE_PLUGIN_ROOT\}?|<PLUGIN_ROOT>' "$file" 2>/dev/null; then
            continue
        fi

        GOPHER_AI_PLUGIN_ROOT="$AGY_PLUGIN_ROOT_TOKEN" awk '
            BEGIN {
                root = ENVIRON["GOPHER_AI_PLUGIN_ROOT"]
                count = split("${CLAUDE_PLUGIN_ROOT:-}|${CLAUDE_PLUGIN_ROOT}|$CLAUDE_PLUGIN_ROOT|<PLUGIN_ROOT>", tokens, "|")
            }
            {
                line = $0
                for (t = 1; t <= count; t++) {
                    out = ""
                    while ((i = index(line, tokens[t])) > 0) {
                        out = out substr(line, 1, i - 1) root
                        line = substr(line, i + length(tokens[t]))
                    }
                    line = out line
                }
                print line
            }
        ' "$file" > "$file.agy-tmp"
        cat "$file.agy-tmp" > "$file"
        rm -f "$file.agy-tmp"
    done < <(find "$dest" -type f -print0 2>/dev/null)
}

build_opencode() {
    echo ""
    echo "Building OpenCode bundle..."
    echo "---------------------------"

    local opencode_dir="$DIST_DIR/opencode"
    mkdir -p "$opencode_dir/skills/gopher-ai" "$opencode_dir/commands" "$opencode_dir/agents" "$opencode_dir/gopher-ai/plugins"

    for plugin_dir in "$ROOT_DIR"/plugins/*/; do
        plugin_name=$(basename "$plugin_dir")
        local plugin_root="$opencode_dir/gopher-ai/plugins/$plugin_name"

        echo "  Building OpenCode plugin: $plugin_name"

        mkdir -p "$plugin_root"
        cp -R "${plugin_dir}." "$plugin_root/"
        rm -rf "$plugin_root/.claude-plugin" "$plugin_root/.codex-plugin" "$plugin_root/.mcp.json"

        if [[ -d "${plugin_dir}skills/" ]]; then
            for skill_dir in "${plugin_dir}skills/"*/; do
                [[ -f "${skill_dir}SKILL.md" ]] || continue
                if grep -Fq 'lib/codex-command-adapter.md' "${skill_dir}SKILL.md"; then
                    continue
                fi
                skill_name=$(basename "$skill_dir")
                mkdir -p "$opencode_dir/skills/gopher-ai/$plugin_name/$skill_name"
                cp -R "${skill_dir}." "$opencode_dir/skills/gopher-ai/$plugin_name/$skill_name/"
            done
        fi

        if [[ -d "${plugin_dir}commands/" ]]; then
            for cmd_file in "${plugin_dir}commands/"*.md; do
                [[ -f "$cmd_file" ]] || continue
                mkdir -p "$opencode_dir/commands/$plugin_name"
                convert_command_to_opencode "$cmd_file" > "$opencode_dir/commands/$plugin_name/$(basename "$cmd_file")"
            done
        fi

        if [[ -d "${plugin_dir}agents/" ]]; then
            for agent_file in "${plugin_dir}agents/"*.md; do
                [[ -f "$agent_file" ]] || continue
                mkdir -p "$opencode_dir/agents/$plugin_name"
                convert_agent_to_opencode "$agent_file" > "$opencode_dir/agents/$plugin_name/$(basename "$agent_file")"
            done
        fi

        rewrite_opencode_plugin_paths "$opencode_dir" "$plugin_name"
    done

    printf '%s\n' "$VERSION" > "$opencode_dir/gopher-ai/VERSION"

    echo "  Done: $opencode_dir"
}

convert_command_to_opencode() {
    awk '
        NR == 1 && $0 == "---" { in_frontmatter = 1; print; next }
        in_frontmatter && $0 == "---" { in_frontmatter = 0; print; next }
        in_frontmatter && /^(allowed-tools|argument-hint|model|effort):/ { next }
        !in_frontmatter && /!`[^`]*\$(ARGUMENTS|[1-9])/ {
            gsub(/!`/, "`")
            print "Run this command with your shell tool, quoting the command arguments safely:"
            print
            next
        }
        { print }
    ' "$1"
}

convert_agent_to_opencode() {
    awk '
        NR == 1 && $0 == "---" { in_frontmatter = 1; print; next }
        in_frontmatter && $0 == "---" { in_frontmatter = 0; print "mode: subagent"; print; next }
        in_frontmatter && /^(name|model|tools|mode):/ { next }
        { print }
    ' "$1"
}

rewrite_opencode_plugin_paths() {
    local opencode_dir="$1"
    local plugin_name="$2"
    local plugin_root="$OPENCODE_HOME_TOKEN/plugins/$plugin_name"
    local file

    while IFS= read -r -d '' file; do
        if ! grep -qE '\$\{?CLAUDE_PLUGIN_ROOT\}?|<PLUGIN_ROOT>' "$file" 2>/dev/null; then
            continue
        fi

        GOPHER_AI_PLUGIN_ROOT="$plugin_root" awk '
            BEGIN {
                root = ENVIRON["GOPHER_AI_PLUGIN_ROOT"]
                count = split("${CLAUDE_PLUGIN_ROOT:-}|${CLAUDE_PLUGIN_ROOT}|$CLAUDE_PLUGIN_ROOT|<PLUGIN_ROOT>", tokens, "|")
            }
            {
                line = $0
                for (t = 1; t <= count; t++) {
                    out = ""
                    while ((i = index(line, tokens[t])) > 0) {
                        out = out substr(line, 1, i - 1) root
                        line = substr(line, i + length(tokens[t]))
                    }
                    line = out line
                }
                print line
            }
        ' "$file" > "$file.opencode-tmp"
        cat "$file.opencode-tmp" > "$file"
        rm -f "$file.opencode-tmp"
    done < <(find "$opencode_dir/gopher-ai/plugins/$plugin_name" "$opencode_dir/skills/gopher-ai/$plugin_name" "$opencode_dir/commands/$plugin_name" "$opencode_dir/agents/$plugin_name" -type f -print0 2>/dev/null)
}

copy_gemini_runtime_assets() {
    local plugin_dir="$1"
    local ext_dir="$2"
    local runtime_dir

    for runtime_dir in scripts lib templates references prompts schemas assets; do
        if [[ -d "${plugin_dir}${runtime_dir}" ]]; then
            cp -R "${plugin_dir}${runtime_dir}" "$ext_dir/"
        fi
    done
}

rewrite_gemini_plugin_paths() {
    local ext_dir="$1"
    local extension_name="$2"
    local gemini_root="\$HOME/.gemini/extensions/$extension_name"
    local file
    local content

    while IFS= read -r -d '' file; do
        if ! grep -qE '\$\{?CLAUDE_PLUGIN_ROOT\}?|<PLUGIN_ROOT>' "$file" 2>/dev/null; then
            continue
        fi

        content=$(cat "$file"; printf '\037')
        content=${content%$'\037'}
        content=${content//\$\{CLAUDE_PLUGIN_ROOT:-\}/$gemini_root}
        content=${content//\$\{CLAUDE_PLUGIN_ROOT\}/$gemini_root}
        content=${content//\$CLAUDE_PLUGIN_ROOT/$gemini_root}
        content=${content//<PLUGIN_ROOT>/$gemini_root}
        printf '%s' "$content" > "$file"
    done < <(find "$ext_dir" -type f -print0)
}

generate_gemini_extension_json() {
    local plugin_name="$1"
    local plugin_json="$ROOT_DIR/plugins/$plugin_name/.claude-plugin/plugin.json"
    local mcp_json="$ROOT_DIR/plugins/$plugin_name/.mcp.json"

    local description=""
    local mcp_servers="{}"
    if [[ -f "$plugin_json" ]]; then
        description=$(jq -r '.description // ""' "$plugin_json")
    fi
    if [[ -f "$mcp_json" ]]; then
        mcp_servers=$(jq -c '.' "$mcp_json")
    fi

    printf '%s\n' \
        '{' \
        "  \"name\": \"gopher-ai-$plugin_name\"," \
        "  \"version\": \"$VERSION\"," \
        "  \"description\": \"$description\"," \
        '  "contextFileName": "GEMINI.md",' \
        "  \"mcpServers\": $mcp_servers," \
        '  "excludeTools": [],' \
        '  "settings": []' \
        '}'
}

generate_gemini_md() {
    local plugin_name="$1"
    local marketplace_desc=""

    marketplace_desc=$(jq -r --arg name "$plugin_name" '.plugins[] | select(.name == $name) | .description // ""' "$ROOT_DIR/.claude-plugin/marketplace.json")

    printf '# Gopher AI: %s\n\n' "$plugin_name"
    printf '%s\n\n' "$marketplace_desc"
    printf '%s\n' \
        '## About' \
        '' \
        'This extension is part of the gopher-ai toolkit for Go developers, created by [Gopher Guides](https://gopherguides.com).' \
        '' \
        '## Skills' \
        '' \
        "Skills in this extension activate automatically based on context. Check the \`skills/\` directory for available skills." \
        '' \
        '## Commands' \
        '' \
        "Commands are available in the \`commands/\` directory. Each command is defined as a TOML file." \
        '' \
        '## Links' \
        '' \
        '- [Gopher Guides Training](https://gopherguides.com)' \
        '- [GitHub Repository](https://github.com/gopherguides/gopher-ai)'
}

convert_command_to_toml() {
    local cmd_file="$1"
    local cmd_name="$2"

    local description=""
    local in_frontmatter=false
    local frontmatter=""
    local body=""

    while IFS= read -r line; do
        if [[ "$line" == "---" ]]; then
            if [[ "$in_frontmatter" == false ]]; then
                in_frontmatter=true
                continue
            else
                break
            fi
        fi
        if [[ "$in_frontmatter" == true ]]; then
            frontmatter+="$line"$'\n'
        fi
    done < "$cmd_file"

    description=$(extract_frontmatter_value "$frontmatter" "description")
    description=$(strip_wrapping_quotes "$description")
    description=$(toml_escape_basic_string "$description")
    body=$(extract_markdown_body "$cmd_file")
    body=${body//\$ARGUMENTS/\{\{args\}\}}
    body=$(convert_gemini_prompt_body "$body")

    printf '# Generated from %s.md\n# gopher-ai v%s\ndescription = "%s"\n' \
        "$cmd_name" "$VERSION" "$description"

    emit_toml_multiline_string "prompt" "$body"
}

extract_frontmatter_value() {
    local frontmatter="$1"
    local key="$2"

    printf '%s\n' "$frontmatter" | awk -v key="$key" '
        !found && index($0, key ":") == 1 {
            sub("^[^:]*:[[:space:]]*", "")
            print
            found = 1
        }
    '
}

strip_wrapping_quotes() {
    local value="$1"

    if [[ "$value" == \"*\" && "$value" == *\" ]]; then
        value="${value#\"}"
        value="${value%\"}"
    fi

    printf '%s' "$value"
}

toml_escape_basic_string() {
    local value="$1"

    value=${value//\\/\\\\}
    value=${value//\"/\\\"}

    printf '%s' "$value"
}

extract_markdown_body() {
    local file="$1"

    awk '
        /^---$/ {
            delimiters++
            if (delimiters == 2) {
                body = 1
                next
            }
        }
        body { print }
    ' "$file"
}

emit_toml_multiline_string() {
    local key="$1"
    local value="$2"

    if [[ "$value" != *"'''"* ]]; then
        printf "%s = '''\n%s\n'''\n" "$key" "$value"
        return
    fi

    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    printf '%s = """\n%s\n"""\n' "$key" "$value"
}

convert_gemini_prompt_body() {
    local value="$1"

    printf '%s\n' "$value" | awk '
        function convert_inline(line,    out, i, c, cmd, escaped) {
            out = ""
            i = 1

            while (i <= length(line)) {
                c = substr(line, i, 1)
                if (c == "!" && substr(line, i + 1, 1) == "`") {
                    i += 2
                    cmd = ""
                    escaped = 0

                    while (i <= length(line)) {
                        c = substr(line, i, 1)
                        if (escaped) {
                            if (c == "`") {
                                cmd = cmd c
                            } else {
                                cmd = cmd "\\" c
                            }
                            escaped = 0
                        } else if (c == "\\") {
                            escaped = 1
                        } else if (c == "`") {
                            break
                        } else {
                            cmd = cmd c
                        }
                        i++
                    }

                    if (escaped) {
                        cmd = cmd "\\"
                    }
                    out = out "!{" cmd "}"
                    if (i <= length(line) && substr(line, i, 1) == "`") {
                        i++
                    }
                } else {
                    out = out c
                    i++
                }
            }

            return out
        }

        {
            line = convert_inline($0)
            if (line ~ /^![^\[{]/) {
                line = "!{" substr(line, 2) "}"
            }
            print line
        }
    '
}

create_archive() {
    local source_dir="$1"
    local archive="$2"
    local archive_tar="${archive%.gz}"
    local temp_base="${TMPDIR:-${TMP:-${TEMP:-/tmp}}}"
    local member_list
    local tar_owner_args

    if [[ "$temp_base" != /* ]]; then
        temp_base="$PWD/$temp_base"
    fi
    if ! member_list=$(mktemp "${temp_base%/}/gopher-ai-archive-members.XXXXXX"); then
        echo "error: failed to allocate archive member list in $temp_base" >&2
        return 1
    fi
    find "$source_dir" -depth \( -name '._*' -o -name '.DS_Store' \) -delete
    find "$source_dir" -type d -exec chmod 0755 {} +
    find "$source_dir" -type f -perm -0100 -exec chmod 0755 {} +
    find "$source_dir" -type f ! -perm -0100 -exec chmod 0644 {} +
    TZ=UTC find "$source_dir" -exec touch -t 200001010000 {} +

    if tar --version 2>&1 | grep -q 'GNU tar'; then
        tar_owner_args=(--owner=0 --group=0 --numeric-owner)
    else
        tar_owner_args=(--uid 0 --gid 0 --uname '' --gname '')
    fi

    (
        cd "$DIST_DIR"
        LC_ALL=C find "$(basename "$source_dir")" -print | LC_ALL=C sort > "$member_list"
        tar --format=ustar --no-recursion "${tar_owner_args[@]}" -cf "$archive_tar" -T "$member_list"
    )
    gzip -n -f "$archive_tar"
    rm -f "$member_list"
}

create_archives() {
    echo ""
    echo "Creating distribution archives..."
    echo "----------------------------------"

    if [[ -d "$DIST_DIR/codex" ]]; then
        create_archive "$DIST_DIR/codex" "$DIST_DIR/gopher-ai-codex-plugins-v${VERSION}.tar.gz"
        echo "  - Created: gopher-ai-codex-plugins-v${VERSION}.tar.gz"
    fi

    if [[ -d "$DIST_DIR/gemini" ]]; then
        create_archive "$DIST_DIR/gemini" "$DIST_DIR/gopher-ai-gemini-extensions-v${VERSION}.tar.gz"
        echo "  - Created: gopher-ai-gemini-extensions-v${VERSION}.tar.gz"
    fi

    if [[ -d "$DIST_DIR/opencode" ]]; then
        create_archive "$DIST_DIR/opencode" "$DIST_DIR/gopher-ai-opencode-v${VERSION}.tar.gz"
        echo "  - Created: gopher-ai-opencode-v${VERSION}.tar.gz"
    fi

    if [[ -d "$DIST_DIR/agy" ]]; then
        create_archive "$DIST_DIR/agy" "$DIST_DIR/gopher-ai-agy-plugins-v${VERSION}.tar.gz"
        echo "  - Created: gopher-ai-agy-plugins-v${VERSION}.tar.gz"
    fi
}

print_summary() {
    echo ""
    echo "======================================================="
    echo "Build complete!"
    echo ""
    echo "Distribution structure:"
    echo ""
    if command -v tree &> /dev/null; then
        tree -L 3 "$DIST_DIR" 2>/dev/null || true
    else
        # Avoid SIGPIPE from head closing early with set -o pipefail active
        find "$DIST_DIR" -type f 2>/dev/null | head -30 || true
    fi
    echo ""
    echo "Installation instructions:"
    echo ""
    echo "  Codex CLI (repository-backed marketplace staging):"
    echo "    ./scripts/install-codex.sh --repo /path/to/your-repo"
    echo "    Then run the marketplace and plugin activation commands printed by the installer."
    echo ""
    echo "  Codex CLI (clean up legacy ~/.codex/skills/ entries):"
    echo "    ./scripts/install-codex.sh --cleanup"
    echo ""
    echo "  Gemini CLI:"
    echo "    gemini extensions install ./dist/gemini/gopher-ai-<plugin>"
    echo ""
    echo "  OpenCode:"
    echo "    ./scripts/install-opencode.sh"
    echo ""
    echo "  Antigravity (agy):"
    echo "    ./scripts/install-agy.sh"
    echo ""
}

main() {
    build_codex
    build_gemini
    build_opencode
    build_agy
    create_archives
    print_summary
}

main "$@"
