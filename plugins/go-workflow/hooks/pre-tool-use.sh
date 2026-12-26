#!/bin/bash
# PreToolUse validation hook for go-workflow
# Validates environment, tool availability, and git state before tool execution.
#
# Hook input (stdin): JSON with tool_name, tool_input fields
# Exit 0 with no output: allow tool use
# Exit 0 with JSON {"decision":"block","reason":"..."}: block tool use

set -euo pipefail

# Hooks inherit the host process environment, not the user's shell profile.
# GUI-launched hosts get launchd's minimal PATH, so add the usual install
# locations before checking whether tools such as gh or golangci-lint are installed.
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/local/go/bin:${PATH:-/usr/bin:/bin:/usr/sbin:/sbin}"

HOOK_INPUT=$(cat)
IS_AGY=false
if printf '%s\n' "$HOOK_INPUT" | jq -e 'type == "object" and (has("toolCall") or has("conversationId"))' >/dev/null 2>&1; then
  IS_AGY=true
fi
TOOL_NAME=$(printf '%s\n' "$HOOK_INPUT" | jq -r '.toolCall.name // .tool_name // empty' 2>/dev/null)
TOOL_INPUT=$(printf '%s\n' "$HOOK_INPUT" | jq -c '.toolCall.args // .tool_input // empty' 2>/dev/null)

emit_block() {
  local reason="$1"
  if [ "$IS_AGY" = true ]; then
    jq -cn --arg reason "$reason" '{"decision":"deny","reason":$reason}'
  else
    jq -cn --arg reason "$reason" '{"decision":"block","reason":$reason}'
  fi
  exit 0
}

emit_allow() {
  if [ "$IS_AGY" = true ]; then
    printf '{"decision":"allow"}\n'
  fi
  exit 0
}

check_env_vars() {
  local missing=()
  case "$TOOL_NAME" in
    *)
      [ -z "${GITHUB_TOKEN:-}" ] && [ -z "${GH_TOKEN:-}" ] && {
        if echo "$TOOL_INPUT" | grep -qiE 'github|gh |pull.request|issue' 2>/dev/null; then
          missing+=("GITHUB_TOKEN")
        fi
      }
      [ -z "${OPENAI_API_KEY:-}" ] && {
        if echo "$TOOL_INPUT" | grep -qiE 'openai|gpt|codex' 2>/dev/null; then
          missing+=("OPENAI_API_KEY")
        fi
      }
      ;;
  esac
  if [ ${#missing[@]} -gt 0 ]; then
    echo "Warning: Missing environment variables: ${missing[*]}" >&2
  fi
}

# Reports whether a go-installed tool is available. The Go bin directory is
# resolved only when the tool is not already on PATH, because running go adds
# a process start to the hook and only the golangci-lint and templ checks need it.
go_tool_available() {
  command -v "$1" &>/dev/null && return 0
  # go install writes to GOBIN, else the first GOPATH entry's bin directory.
  # Ask go for the effective values so settings stored with `go env -w` count.
  local gobin="" gopath=""
  if command -v go &>/dev/null; then
    { IFS= read -r gobin; IFS= read -r gopath; } < <(GOTOOLCHAIN=local go env GOBIN GOPATH 2>/dev/null) || true
  fi
  gobin="${gobin:-${GOBIN:-}}"
  if [ -z "$gobin" ]; then
    gopath="${gopath:-${GOPATH:-${HOME:+$HOME/go}}}"
    [ -n "$gopath" ] && gobin="${gopath%%:*}/bin"
  fi
  [ -n "$gobin" ] && [ -x "$gobin/$1" ]
}

check_tool_availability() {
  local cmd_text
  cmd_text=$(echo "$TOOL_INPUT" | jq -r '.CommandLine // .command // .cmd // empty' 2>/dev/null)
  [ -z "$cmd_text" ] && return 0
  case "$TOOL_NAME" in
    Bash|bash|run_command)
      if echo "$cmd_text" | grep -q 'golangci-lint' && ! go_tool_available golangci-lint; then
        # Allow go install commands for the tool itself
        if ! echo "$cmd_text" | grep -qE 'go install.*golangci-lint'; then
          emit_block "golangci-lint is not installed. Install with: go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@latest"
        fi
      fi
      if echo "$cmd_text" | grep -q 'templ ' && ! go_tool_available templ; then
        # Allow go install commands for the tool itself
        if ! echo "$cmd_text" | grep -qE 'go install.*templ'; then
          emit_block "templ is not installed. Install with: go install github.com/a-h/templ/cmd/templ@latest"
        fi
      fi
      if echo "$cmd_text" | grep -qE '^gh |[|&;] *gh ' && ! command -v gh &>/dev/null; then
        emit_block "GitHub CLI (gh) is not installed. Install from https://cli.github.com/"
      fi
      if echo "$cmd_text" | grep -qE '^node |[|&;] *node |npx |npm ' && ! command -v node &>/dev/null; then
        emit_block "Node.js is not installed. Install from https://nodejs.org/"
      fi
      ;;
  esac
}

run_git() {
  local hook_cwd
  hook_cwd=$(printf '%s\n' "$HOOK_INPUT" | jq -r '.cwd // empty' 2>/dev/null)
  if [ -n "$hook_cwd" ] && [ -d "$hook_cwd" ]; then
    git -C "$hook_cwd" "$@"
  else
    git "$@"
  fi
}

check_git_state() {
  run_git rev-parse --is-inside-work-tree &>/dev/null || return 0
  local cmd_text
  cmd_text=$(echo "$TOOL_INPUT" | jq -r '.CommandLine // .command // .cmd // empty' 2>/dev/null)
  [ -z "$cmd_text" ] && return 0
  if echo "$cmd_text" | grep -qE 'go test|golangci-lint run'; then
    if [ -n "$(run_git status --porcelain 2>/dev/null)" ]; then
      echo "Warning: Uncommitted changes detected. Test results may not reflect saved code." >&2
    fi
  fi
  if echo "$cmd_text" | grep -qE 'git tag|goreleaser release|goreleaser build|gh release create|gh release upload'; then
    if [ -n "$(run_git status --porcelain 2>/dev/null)" ]; then
      emit_block "Uncommitted changes detected. Please commit or stash changes before releasing."
    fi
  fi
}

resolve_symlink_path() {
  local input_path="$1"
  local candidate link_target link_pending part pending_path resolved_path
  local symlink_count=0
  case "$input_path" in
    /*)
      ;;
    *)
      return 1
      ;;
  esac

  pending_path="${input_path#/}"
  resolved_path="/"
  while [ -n "$pending_path" ]; do
    case "$pending_path" in
      */*)
        part="${pending_path%%/*}"
        pending_path="${pending_path#*/}"
        ;;
      *)
        part="$pending_path"
        pending_path=""
        ;;
    esac

    case "$part" in
      ""|.)
        continue
        ;;
      ..)
        if [ "$resolved_path" != "/" ]; then
          resolved_path="${resolved_path%/*}"
          resolved_path="${resolved_path:-/}"
        fi
        continue
        ;;
    esac

    candidate="${resolved_path%/}/${part}"
    if [ ! -L "$candidate" ]; then
      resolved_path="$candidate"
      continue
    fi

    symlink_count=$((symlink_count + 1))
    [ "$symlink_count" -le 40 ] || return 1
    command -v readlink >/dev/null 2>&1 || return 1
    link_target=$(readlink "$candidate") || return 1
    case "$link_target" in
      /*)
        resolved_path="/"
        link_pending="${link_target#/}"
        ;;
      *)
        link_pending="$link_target"
        ;;
    esac
    if [ -n "$pending_path" ]; then
      pending_path="${link_pending%/}/${pending_path}"
    else
      pending_path="$link_pending"
    fi
  done

  printf '%s\n' "$resolved_path"
}

repository_state_file() {
  local common_dir repository_root
  common_dir=$(run_git rev-parse --git-common-dir 2>/dev/null) || return 1
  case "$common_dir" in
    /*)
      ;;
    *)
      repository_root=$(run_git rev-parse --show-toplevel 2>/dev/null) || return 1
      common_dir=$(cd "$repository_root" && cd "$common_dir" && pwd -P) || return 1
      ;;
  esac
  printf '%s/gopher-ai/worktree-state.json\n' "${common_dir%/}"
}

check_worktree_path() {
  local hook_cwd
  hook_cwd=$(printf '%s\n' "$HOOK_INPUT" | jq -r '.cwd // empty' 2>/dev/null)
  local state_file="" legacy_state_file="${HOME}/.claude/worktree-state.json"
  repository_state_file >/dev/null 2>&1 && state_file=$(repository_state_file)
  if [ -z "$state_file" ] || [ ! -f "$state_file" ]; then
    state_file="$legacy_state_file"
  fi
  [ -f "$state_file" ] || return 0

  local worktree_path original_path target_path=""
  worktree_path=$(jq -r '.worktree_path // empty' "$state_file" 2>/dev/null)
  original_path=$(jq -r '.original_path // empty' "$state_file" 2>/dev/null)
  [ -z "$worktree_path" ] || [ -z "$original_path" ] && return 0
  worktree_path=$(resolve_symlink_path "$worktree_path") || return 0
  original_path=$(resolve_symlink_path "$original_path") || return 0

  # Only enforce if current repo matches the saved original_path or worktree_path
  # original_path is now always the repo root (from git rev-parse --show-toplevel)
  local current_repo
  current_repo=$(run_git rev-parse --show-toplevel 2>/dev/null) || return 0
  [ "$current_repo" != "$original_path" ] && [ "$current_repo" != "$worktree_path" ] && return 0

  case "$TOOL_NAME" in
    Read|Edit|Write|read_file|edit_file|write_file)
      target_path=$(echo "$TOOL_INPUT" | jq -r '.Path // .file_path // empty' 2>/dev/null)
      ;;
    Glob|Grep)
      target_path=$(echo "$TOOL_INPUT" | jq -r '.path // empty' 2>/dev/null)
      ;;
    apply_patch)
      local patch_command patch_line patch_target
      patch_command=$(echo "$TOOL_INPUT" | jq -r '.command // empty' 2>/dev/null)
      [ -z "$patch_command" ] || [ -z "$hook_cwd" ] && return 0

      while IFS= read -r patch_line || [ -n "$patch_line" ]; do
        case "$patch_line" in
          '*** Add File: '*|'*** Update File: '*|'*** Delete File: '*|'*** Move to: '*)
            patch_target=${patch_line#*: }
            ;;
          *)
            continue
            ;;
        esac

        [ -z "$patch_target" ] && continue
        case "$patch_target" in
          /*)
            ;;
          *)
            patch_target="${hook_cwd}/${patch_target}"
            ;;
        esac
        if ! patch_target=$(resolve_symlink_path "$patch_target"); then
          emit_block "WRONG DIRECTORY: Unable to resolve patch target safely."
        fi

        case "$patch_target" in
          "${worktree_path}"|"${worktree_path}"/*)
            ;;
          "${original_path}"|"${original_path}"/*)
            emit_block "WRONG DIRECTORY: You are targeting the original repo (${original_path}) instead of the worktree (${worktree_path}). Use path: ${worktree_path}${patch_target#"$original_path"}"
            ;;
        esac
      done <<< "$patch_command"
      return 0
      ;;
    Bash|bash|run_command)
      local cmd_text
      cmd_text=$(echo "$TOOL_INPUT" | jq -r '.CommandLine // .command // .cmd // empty' 2>/dev/null)
      [ -z "$cmd_text" ] && return 0
      # Always allow worktree-state.sh commands (even with || true for cleanup)
      if echo "$cmd_text" | grep -qF "worktree-state.sh" 2>/dev/null; then
        return 0
      fi
      # Block commands that explicitly reference the original repo path
      # This is the Bash safety net — file path checks handle Read/Edit/Write/Glob/Grep
      if echo "$cmd_text" | grep -qF "$original_path" 2>/dev/null; then
        if ! echo "$cmd_text" | grep -qF "$worktree_path" 2>/dev/null; then
          emit_block "WRONG DIRECTORY: Your Bash command references the original repo (${original_path}) instead of the worktree (${worktree_path}). Replace the path to use the worktree."
        fi
      fi
      return 0
      ;;
    *)
      return 0
      ;;
  esac

  [ -z "$target_path" ] && return 0

  # Block relative paths — they resolve to the original repo CWD after plan mode reset
  case "$target_path" in
    /*)
      # Absolute path — allow worktree, block original repo
      # original_path is always the repo root (git rev-parse --show-toplevel)
      case "$target_path" in
        "${worktree_path}"|"${worktree_path}"/*)
          return 0
          ;;
        "${original_path}"|"${original_path}"/*)
          emit_block "WRONG DIRECTORY: You are targeting the original repo (${original_path}) instead of the worktree (${worktree_path}). Use path: ${worktree_path}${target_path#"$original_path"}"
          ;;
      esac
      ;;
    *)
      # Relative path — block with guidance to use absolute worktree path
      emit_block "WRONG DIRECTORY: Relative path (${target_path}) resolves to the original repo CWD, not the worktree. Use absolute path: ${worktree_path}/${target_path}"
      ;;
  esac
}

check_env_vars
check_tool_availability
check_git_state
check_worktree_path
emit_allow
