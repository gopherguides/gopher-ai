#!/bin/bash
set -euo pipefail

HOOK_INPUT=$(cat)

if ! PLATFORM=$(printf '%s\n' "$HOOK_INPUT" | jq -r '
  if type != "object" then "unknown"
  elif has("toolCall") or (has("hookEventName") and has("conversationId")) then "agy"
  elif has("turn_id") and has("tool_response") then "codex"
  else "unknown"
  end
' 2>/dev/null); then
  exit 0
fi

if [ "$PLATFORM" = "agy" ]; then
  printf '{}\n'
  exit 0
fi

if [ "$PLATFORM" != "codex" ]; then
  exit 0
fi

if ! TOOL_OUTPUT=$(printf '%s\n' "$HOOK_INPUT" | jq -r '
  .tool_response |
  if . == null then ""
  elif type == "string" then .
  else [.. | scalars | tostring] | join("\n")
  end
' 2>/dev/null); then
  exit 0
fi

detect_network_timeout() {
  printf '%s\n' "$TOOL_OUTPUT" | grep -qiE 'connection timed out|network.*(unreachable|timeout)|dial tcp.*timeout|context deadline exceeded|ETIMEDOUT|i/o timeout'
}

detect_rate_limit() {
  printf '%s\n' "$TOOL_OUTPUT" | grep -qiE 'rate limit|429|too many requests|API rate limit exceeded|secondary rate limit'
}

detect_compilation_error() {
  printf '%s\n' "$TOOL_OUTPUT" | grep -qE '^.+\.go:[0-9]+:[0-9]+: '
}

detect_lint_error() {
  printf '%s\n' "$TOOL_OUTPUT" | grep -qiE 'golangci-lint.*error|staticcheck.*error'
}

detect_permission_error() {
  printf '%s\n' "$TOOL_OUTPUT" | grep -qiE 'permission denied|403 Forbidden|EACCES|not authorized'
}

codex_command_status() {
  printf '%s\n' "$HOOK_INPUT" | jq -r '
    .tool_response |
    if type == "object" then
      if (.exit_code? // .exitCode?) != null then
        if (((.exit_code? // .exitCode?) | tonumber? // 0) != 0) then "failed" else "succeeded" end
      elif has("success") and (.success | type == "boolean") then
        if .success then "succeeded" else "failed" end
      else
        "unknown"
      end
    elif type == "string" then
      if test("(^|\\n)[[:space:]]*(Process|Command) exited with code [1-9][0-9]*[[:space:]]*(\\n|$)"; "i") then
        "failed"
      elif test("(^|\\n)[[:space:]]*(Process|Command) exited with code 0[[:space:]]*(\\n|$)"; "i") then
        "succeeded"
      else
        "unknown"
      end
    else
      "unknown"
    end
  ' 2>/dev/null
}

emit_codex_block() {
  local reason="$1"
  local guidance="$2"
  local output_excerpt="${TOOL_OUTPUT:0:4000}"
  local feedback
  feedback=$(printf '%s\n\n%s\n\nCommand output excerpt:\n%s' "$reason" "$guidance" "$output_excerpt")
  jq -cn \
    --arg reason "$feedback" \
    '{
      decision: "block",
      reason: $reason
    }'
}

emit_codex_context() {
  local context="$1"
  jq -cn \
    --arg context "$context" \
    '{
      hookSpecificOutput: {
        hookEventName: "PostToolUse",
        additionalContext: $context
      }
    }'
}

emit_codex_diagnostic() {
  local failed_reason="$1"
  local unknown_reason="$2"
  local guidance="$3"
  if [ "$CODEX_COMMAND_STATUS" = failed ]; then
    emit_codex_block "$failed_reason" "$guidance"
    return
  fi
  local output_excerpt="${TOOL_OUTPUT:0:4000}"
  local context
  context=$(printf '%s\n\n%s\n\nCommand output excerpt:\n%s' \
    "$unknown_reason" \
    "Treat this as context only. Confirm that the command failed before retrying it or changing code." \
    "$output_excerpt")
  emit_codex_context "$context"
}

CODEX_COMMAND_STATUS=$(codex_command_status) || CODEX_COMMAND_STATUS=unknown

if [ "$CODEX_COMMAND_STATUS" != succeeded ] && detect_network_timeout; then
  emit_codex_diagnostic \
    "Network timeout detected after the Bash command ran." \
    "The Bash output matches a network-timeout diagnostic, but command completion status is unavailable." \
    "Do not retry automatically. Retry only after assessing whether repeating the command is safe and idempotent and whether the prior attempt may have produced side effects."
  exit 0
fi
if [ "$CODEX_COMMAND_STATUS" != succeeded ] && detect_rate_limit; then
  emit_codex_diagnostic \
    "Rate limit detected after the Bash command ran." \
    "The Bash output matches a rate-limit diagnostic, but command completion status is unavailable." \
    "Do not retry automatically. Retry only after assessing whether repeating the command is safe and idempotent and whether the prior attempt may have produced side effects."
  exit 0
fi
if [ "$CODEX_COMMAND_STATUS" != succeeded ] && detect_compilation_error; then
  emit_codex_diagnostic \
    "Go compilation error detected." \
    "The Bash output matches a Go compilation diagnostic, but command completion status is unavailable." \
    "Fix the reported compilation errors before proceeding."
  exit 0
fi
if [ "$CODEX_COMMAND_STATUS" != succeeded ] && detect_lint_error; then
  emit_codex_diagnostic \
    "Lint failures detected." \
    "The Bash output matches a lint-failure diagnostic, but command completion status is unavailable." \
    "Review and fix the reported lint failures before committing."
  exit 0
fi
if [ "$CODEX_COMMAND_STATUS" != succeeded ] && detect_permission_error; then
  emit_codex_diagnostic \
    "Permission denied by the Bash command." \
    "The Bash output matches a permission-denied diagnostic, but command completion status is unavailable." \
    "Check credentials and access rights before proceeding."
  exit 0
fi

output_lines=$(printf '%s\n' "$TOOL_OUTPUT" | wc -l)
if [ "$output_lines" -gt 200 ]; then
  emit_codex_context "The Bash command produced ${output_lines} lines of output. Summarize the relevant result before proceeding."
fi
exit 0
