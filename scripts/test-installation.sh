#!/bin/bash
# Verify marketplace.json is valid, all plugins referenced exist, and plugin.json files are valid
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

MARKETPLACE="$ROOT_DIR/.claude-plugin/marketplace.json"
ERRORS=0
unset PLUGIN_ROOT PLUGIN_DATA CLAUDE_PLUGIN_ROOT CLAUDE_PLUGIN_DATA

line_absence_status() {
  local checker="$1"
  local expected_line="$2"
  local file="$3"
  local checker_status

  if ! command -v "$checker" >/dev/null 2>&1; then
    return 2
  fi
  if "$checker" -Fqx -- "$expected_line" "$file"; then
    return 1
  else
    checker_status=$?
  fi
  if [ "$checker_status" -eq 1 ]; then
    return 0
  fi
  return 2
}

# Resolve Python before hook fixtures deliberately restrict PATH.
HOOK_TEST_PYTHON=$(command -v python3)
HOOK_LOG_DIR=$(mktemp -d "${TMPDIR:-/tmp}/gopher-ai-hook-logs.XXXXXX")
trap 'rm -rf "$HOOK_LOG_DIR"' EXIT
run_hook() {
  local log="$1" status
  shift
  if "$HOOK_TEST_PYTHON" "$SCRIPT_DIR/run-with-timeout.py" 15 bash "$@" >"$log" 2>&1; then
    return 0
  else
    status=$?
    cat "$log" >&2
    return "$status"
  fi
}

echo "=== Plugin Installation Tests ==="
python3 "$SCRIPT_DIR/test-run-with-timeout.py"
/bin/bash "$SCRIPT_DIR/test-session-start.sh"

echo -n "Gemini generation avoids heredoc and here-string I/O... "
GEMINI_GENERATORS=$(sed -n '/^generate_gemini_extension_json()/,/^create_archive()/p' "$ROOT_DIR/scripts/build-universal.sh")
if rg -q '<<<|<<[[:space:]]*[[:alnum:]'\''"]' <<< "$GEMINI_GENERATORS"; then
  echo "FAIL"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Gemini frontmatter parsing drains large inputs... "
FRONTMATTER_EXTRACTOR=$(sed -n '/^extract_frontmatter_value()/,/^}/p' "$ROOT_DIR/scripts/build-universal.sh")
eval "$FRONTMATTER_EXTRACTOR"
LARGE_FRONTMATTER=$(awk 'BEGIN {
  print "description: expected"
  for (i = 0; i < 20000; i++) print "padding-key: padding-value"
}')
if EXTRACTED_DESCRIPTION=$(extract_frontmatter_value "$LARGE_FRONTMATTER" description) &&
   [ "$EXTRACTED_DESCRIPTION" = "expected" ]; then
  echo "OK"
else
  echo "FAIL"
  ERRORS=$((ERRORS + 1))
fi

CODEX_SKILL_SIZE_TEST_ROOT=$(mktemp -d "${TMPDIR:-${TMP:-${TEMP:-/tmp}}}/gopher-ai-codex-skill-size.XXXXXX")
mkdir -p \
  "$CODEX_SKILL_SIZE_TEST_ROOT/.claude-plugin" \
  "$CODEX_SKILL_SIZE_TEST_ROOT/plugins/example/.codex-plugin" \
  "$CODEX_SKILL_SIZE_TEST_ROOT/plugins/example/skills/example" \
  "$CODEX_SKILL_SIZE_TEST_ROOT/scripts"
cp "$ROOT_DIR/scripts/build-universal.sh" "$CODEX_SKILL_SIZE_TEST_ROOT/scripts/"
printf '%s\n' '{"metadata":{"version":"0.0.0"},"plugins":[{"name":"example","source":"plugins/example","version":"0.0.0","description":"Example"}]}' \
  > "$CODEX_SKILL_SIZE_TEST_ROOT/.claude-plugin/marketplace.json"
printf '%s\n' '{}' \
  > "$CODEX_SKILL_SIZE_TEST_ROOT/plugins/example/.codex-plugin/plugin.json"
printf '%s\n' '#!/bin/bash' 'exit 0' \
  > "$CODEX_SKILL_SIZE_TEST_ROOT/scripts/validate-gemini-extensions.sh"
chmod +x \
  "$CODEX_SKILL_SIZE_TEST_ROOT/scripts/build-universal.sh" \
  "$CODEX_SKILL_SIZE_TEST_ROOT/scripts/validate-gemini-extensions.sh"

echo -n "Universal build warns when a packaged Codex skill reaches 6000 bytes... "
awk 'BEGIN { for (i = 0; i < 6000; i++) printf "x" }' \
  > "$CODEX_SKILL_SIZE_TEST_ROOT/plugins/example/skills/example/SKILL.md"
if "$CODEX_SKILL_SIZE_TEST_ROOT/scripts/build-universal.sh" \
     > "$CODEX_SKILL_SIZE_TEST_ROOT/warning.log" 2>&1 &&
   grep -Fq 'WARNING: Codex skill plugins/example/skills/example/SKILL.md is 6000 bytes' \
     "$CODEX_SKILL_SIZE_TEST_ROOT/warning.log" &&
   [ "$(wc -c < "$CODEX_SKILL_SIZE_TEST_ROOT/dist/codex/plugins/example/skills/example/SKILL.md" | tr -d ' ')" = 6000 ]; then
  echo "OK"
else
  echo "FAIL"
  sed -n '1,120p' "$CODEX_SKILL_SIZE_TEST_ROOT/warning.log"
  ERRORS=$((ERRORS + 1))
fi

echo -n "Universal build rejects a packaged Codex skill at 8000 bytes... "
awk 'BEGIN { for (i = 0; i < 8000; i++) printf "x" }' \
  > "$CODEX_SKILL_SIZE_TEST_ROOT/plugins/example/skills/example/SKILL.md"
if "$CODEX_SKILL_SIZE_TEST_ROOT/scripts/build-universal.sh" \
     > "$CODEX_SKILL_SIZE_TEST_ROOT/failure.log" 2>&1; then
  echo "FAIL (build succeeded)"
  ERRORS=$((ERRORS + 1))
elif grep -Fq 'ERROR: Codex skill plugins/example/skills/example/SKILL.md is 8000 bytes; must be under 8000 bytes' \
  "$CODEX_SKILL_SIZE_TEST_ROOT/failure.log"; then
  echo "OK"
else
  echo "FAIL (missing size error)"
  sed -n '1,120p' "$CODEX_SKILL_SIZE_TEST_ROOT/failure.log"
  ERRORS=$((ERRORS + 1))
fi
rm -rf "$CODEX_SKILL_SIZE_TEST_ROOT"

if [ -x /opt/homebrew/bin/bash ] &&
   [[ "$(/opt/homebrew/bin/bash --version)" == *"version 5.3."* ]] &&
   command -v gtimeout >/dev/null 2>&1; then
  echo -n "Universal build completes under Bash 5.3... "
  BASH_53_LOG=$(mktemp "${TMPDIR:-${TMP:-${TEMP:-/tmp}}}/gopher-ai-bash-53-build.XXXXXX")
  if gtimeout 30 /opt/homebrew/bin/bash "$ROOT_DIR/scripts/build-universal.sh" >"$BASH_53_LOG" 2>&1; then
    echo "OK"
  else
    BASH_53_STATUS=$?
    echo "FAIL (status $BASH_53_STATUS)"
    sed -n '1,120p' "$BASH_53_LOG"
    ERRORS=$((ERRORS + 1))
  fi
  rm -f "$BASH_53_LOG"
fi

# Test 1: marketplace.json exists and is valid JSON
echo -n "marketplace.json is valid JSON... "
if ! jq . "$MARKETPLACE" >/dev/null 2>&1; then
  echo "FAIL"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

# Test 2: marketplace.json has required fields
echo -n "marketplace.json has required fields... "
MISSING=""
for field in name metadata plugins; do
  if ! jq -e ".$field" "$MARKETPLACE" >/dev/null 2>&1; then
    MISSING="$MISSING $field"
  fi
done
if [ -n "$MISSING" ]; then
  echo "FAIL (missing:$MISSING)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

# Test 3: All referenced plugins exist
echo -n "All referenced plugin directories exist... "
PLUGIN_COUNT=$(jq '.plugins | length' "$MARKETPLACE")
MISSING_PLUGINS=""
for i in $(seq 0 $((PLUGIN_COUNT - 1))); do
  SOURCE=$(jq -r ".plugins[$i].source" "$MARKETPLACE")
  PLUGIN_DIR="$ROOT_DIR/$SOURCE"
  if [ ! -d "$PLUGIN_DIR" ]; then
    NAME=$(jq -r ".plugins[$i].name" "$MARKETPLACE")
    MISSING_PLUGINS="$MISSING_PLUGINS $NAME($SOURCE)"
  fi
done
if [ -n "$MISSING_PLUGINS" ]; then
  echo "FAIL (missing:$MISSING_PLUGINS)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK ($PLUGIN_COUNT plugins)"
fi

# Test 4: Each plugin has a valid plugin.json
echo -n "All plugins have valid plugin.json... "
INVALID_PLUGINS=""
for i in $(seq 0 $((PLUGIN_COUNT - 1))); do
  SOURCE=$(jq -r ".plugins[$i].source" "$MARKETPLACE")
  NAME=$(jq -r ".plugins[$i].name" "$MARKETPLACE")
  PLUGIN_JSON="$ROOT_DIR/$SOURCE/.claude-plugin/plugin.json"
  if [ ! -f "$PLUGIN_JSON" ]; then
    INVALID_PLUGINS="$INVALID_PLUGINS $NAME(missing)"
  elif ! jq . "$PLUGIN_JSON" >/dev/null 2>&1; then
    INVALID_PLUGINS="$INVALID_PLUGINS $NAME(invalid)"
  fi
done
if [ -n "$INVALID_PLUGINS" ]; then
  echo "FAIL:$INVALID_PLUGINS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

# Test 5: Plugin versions match marketplace version
echo -n "Plugin versions are consistent... "
MARKETPLACE_VER=$(jq -r '.metadata.version' "$MARKETPLACE")
VERSION_MISMATCHES=""
for i in $(seq 0 $((PLUGIN_COUNT - 1))); do
  NAME=$(jq -r ".plugins[$i].name" "$MARKETPLACE")
  PLUGIN_VER=$(jq -r ".plugins[$i].version" "$MARKETPLACE")
  if [ "$PLUGIN_VER" != "$MARKETPLACE_VER" ]; then
    VERSION_MISMATCHES="$VERSION_MISMATCHES $NAME($PLUGIN_VER!=$MARKETPLACE_VER)"
  fi
done
if [ -n "$VERSION_MISMATCHES" ]; then
  echo "FAIL:$VERSION_MISMATCHES"
  ERRORS=$((ERRORS + 1))
else
  echo "OK (all v$MARKETPLACE_VER)"
fi

# Test 6: Plugin plugin.json versions match marketplace versions
echo -n "Plugin plugin.json versions match marketplace... "
PLUGIN_JSON_MISMATCHES=""
for i in $(seq 0 $((PLUGIN_COUNT - 1))); do
  NAME=$(jq -r ".plugins[$i].name" "$MARKETPLACE")
  EXPECTED_VER=$(jq -r ".plugins[$i].version" "$MARKETPLACE")
  PLUGIN_JSON="$ROOT_DIR/plugins/$NAME/.claude-plugin/plugin.json"
  if [ -f "$PLUGIN_JSON" ]; then
    ACTUAL_VER=$(jq -r '.version // empty' "$PLUGIN_JSON" 2>/dev/null)
    if [ -z "$ACTUAL_VER" ]; then
      PLUGIN_JSON_MISMATCHES="$PLUGIN_JSON_MISMATCHES $NAME(plugin.json:missing-version)"
    elif [ "$ACTUAL_VER" != "$EXPECTED_VER" ]; then
      PLUGIN_JSON_MISMATCHES="$PLUGIN_JSON_MISMATCHES $NAME(plugin.json:$ACTUAL_VER!=marketplace:$EXPECTED_VER)"
    fi
  fi
done
if [ -n "$PLUGIN_JSON_MISMATCHES" ]; then
  echo "FAIL:$PLUGIN_JSON_MISMATCHES"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Codex plugin.json versions match marketplace... "
CODEX_PLUGIN_JSON_MISMATCHES=""
for i in $(seq 0 $((PLUGIN_COUNT - 1))); do
  NAME=$(jq -r ".plugins[$i].name" "$MARKETPLACE")
  EXPECTED_VER=$(jq -r ".plugins[$i].version" "$MARKETPLACE")
  CODEX_PLUGIN_JSON="$ROOT_DIR/plugins/$NAME/.codex-plugin/plugin.json"
  if [ -f "$CODEX_PLUGIN_JSON" ]; then
    ACTUAL_VER=$(jq -r '.version // empty' "$CODEX_PLUGIN_JSON" 2>/dev/null)
    if [ -z "$ACTUAL_VER" ]; then
      CODEX_PLUGIN_JSON_MISMATCHES="$CODEX_PLUGIN_JSON_MISMATCHES $NAME(codex-plugin.json:missing-version)"
    elif [ "$ACTUAL_VER" != "$EXPECTED_VER" ]; then
      CODEX_PLUGIN_JSON_MISMATCHES="$CODEX_PLUGIN_JSON_MISMATCHES $NAME(codex-plugin.json:$ACTUAL_VER!=marketplace:$EXPECTED_VER)"
    fi
  fi
done
if [ -n "$CODEX_PLUGIN_JSON_MISMATCHES" ]; then
  echo "FAIL:$CODEX_PLUGIN_JSON_MISMATCHES"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

ARCHIVE_TEMP_BASE="${TMPDIR:-${TMP:-${TEMP:-/tmp}}}"
ARCHIVE_TEMP_BASE="${ARCHIVE_TEMP_BASE%/}"
ARCHIVE_TEMP_TEST_ROOT=$(mktemp -d "$ARCHIVE_TEMP_BASE/gopher-ai-universal-archive.XXXXXX")
ARCHIVE_TEMP_DIR="$ARCHIVE_TEMP_TEST_ROOT/configured"
ARCHIVE_MKTEMP_BIN="$ARCHIVE_TEMP_TEST_ROOT/bin"
ARCHIVE_MKTEMP_LOG="$ARCHIVE_TEMP_TEST_ROOT/mktemp.log"
ARCHIVE_REAL_MKTEMP=$(type -P mktemp)
mkdir -p "$ARCHIVE_TEMP_DIR" "$ARCHIVE_MKTEMP_BIN"
printf '%s\n' \
  '#!/bin/sh' \
  "printf '%s\n' \"\$*\" >> \"\${GOPHER_AI_MKTEMP_LOG:?}\"" \
  "if [ \"\${GOPHER_AI_MKTEMP_FAIL:-false}\" = true ]; then exit 73; fi" \
  "exec \"\${GOPHER_AI_REAL_MKTEMP:?}\" \"\$@\"" \
  > "$ARCHIVE_MKTEMP_BIN/mktemp"
chmod +x "$ARCHIVE_MKTEMP_BIN/mktemp"

echo -n "Archive allocation failures stop universal builds... "
if PATH="$ARCHIVE_MKTEMP_BIN:$PATH" \
  GOPHER_AI_MKTEMP_FAIL=true \
  GOPHER_AI_MKTEMP_LOG="$ARCHIVE_MKTEMP_LOG" \
  GOPHER_AI_REAL_MKTEMP="$ARCHIVE_REAL_MKTEMP" \
  TMPDIR="$ARCHIVE_TEMP_DIR" \
  TMP="$ARCHIVE_TEMP_TEST_ROOT/unused-tmp" \
  TEMP="$ARCHIVE_TEMP_TEST_ROOT/unused-temp" \
  "$ROOT_DIR/scripts/build-universal.sh" >"$ARCHIVE_TEMP_TEST_ROOT/failure.log" 2>&1; then
  echo "FAIL (build succeeded)"
  ERRORS=$((ERRORS + 1))
elif compgen -G "$ROOT_DIR/dist/*.tar.gz" >/dev/null; then
  echo "FAIL (archive created)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Universal archives use the configured temp directory... "
: > "$ARCHIVE_MKTEMP_LOG"
if ! (
  cd "$ARCHIVE_TEMP_TEST_ROOT"
  PATH="$ARCHIVE_MKTEMP_BIN:$PATH" \
    GOPHER_AI_MKTEMP_LOG="$ARCHIVE_MKTEMP_LOG" \
    GOPHER_AI_REAL_MKTEMP="$ARCHIVE_REAL_MKTEMP" \
    TMPDIR="configured/" \
    TMP="$ARCHIVE_TEMP_TEST_ROOT/unused-tmp" \
    TEMP="$ARCHIVE_TEMP_TEST_ROOT/unused-temp" \
    "$ROOT_DIR/scripts/build-universal.sh" >"$ARCHIVE_TEMP_TEST_ROOT/build.log" 2>&1
); then
  echo "FAIL (build failed)"
  sed -n '1,120p' "$ARCHIVE_TEMP_TEST_ROOT/build.log"
  ERRORS=$((ERRORS + 1))
else
  EXPECTED_ARCHIVE_TEMPLATE="$ARCHIVE_TEMP_DIR/gopher-ai-archive-members.XXXXXX"
  if ! awk -v expected="$EXPECTED_ARCHIVE_TEMPLATE" \
    '$0 != expected { exit 1 } END { exit NR == 4 ? 0 : 1 }' \
    "$ARCHIVE_MKTEMP_LOG"; then
    echo "FAIL (unexpected mktemp arguments)"
    sed -n '1,20p' "$ARCHIVE_MKTEMP_LOG"
    ERRORS=$((ERRORS + 1))
  else
    echo "OK"
  fi
fi
rm -rf "$ARCHIVE_TEMP_TEST_ROOT"

EXPECTED_VERSION=$(jq -r '.metadata.version' "$ROOT_DIR/.claude-plugin/marketplace.json")
CODEX_RELEASE_ASSET="$ROOT_DIR/dist/gopher-ai-codex-plugins-v${EXPECTED_VERSION}.tar.gz"
GEMINI_RELEASE_ASSET="$ROOT_DIR/dist/gopher-ai-gemini-extensions-v${EXPECTED_VERSION}.tar.gz"
OPENCODE_RELEASE_ASSET="$ROOT_DIR/dist/gopher-ai-opencode-v${EXPECTED_VERSION}.tar.gz"
ARCHIVE_MTIME=946684800

echo -n "Codex and Gemini builds resolve shared skill resources... "
CODEX_GO_WORKFLOW_SKILL="$ROOT_DIR/dist/codex/plugins/go-workflow/skills/start-issue/SKILL.md"
CODEX_GOPHER_GUIDES_SKILL="$ROOT_DIR/dist/codex/plugins/gopher-guides/skills/gopher-guides/SKILL.md"
CODEX_GOPHER_GUIDES_CLEAR_SKILL="$ROOT_DIR/dist/codex/plugins/gopher-guides/skills/clear-cache/SKILL.md"
GEMINI_GO_WORKFLOW_SKILL="$ROOT_DIR/dist/gemini/gopher-ai-go-workflow/skills/start-issue/SKILL.md"
GEMINI_GOPHER_GUIDES_SKILL="$ROOT_DIR/dist/gemini/gopher-ai-gopher-guides/skills/gopher-guides/SKILL.md"
GEMINI_GOPHER_GUIDES_CLEAR_SKILL="$ROOT_DIR/dist/gemini/gopher-ai-gopher-guides/skills/clear-cache/SKILL.md"
GEMINI_GO_DEV_ROUTER="$ROOT_DIR/dist/gemini/gopher-ai-go-dev/skills/verify/SKILL.md"
GEMINI_GO_DEV_COMMAND="$ROOT_DIR/dist/gemini/gopher-ai-go-dev/commands/verify.toml"
BUILT_RESOURCE_FAILURE=""
for codex_skill in "$CODEX_GO_WORKFLOW_SKILL" "$CODEX_GOPHER_GUIDES_SKILL" "$CODEX_GOPHER_GUIDES_CLEAR_SKILL"; do
  if [ ! -f "$codex_skill" ]; then
    BUILT_RESOURCE_FAILURE="missing ${codex_skill#"$ROOT_DIR"/}"
    break
  fi
  if ! grep -Fq '## Plugin Resource Resolution' "$codex_skill" ||
     ! grep -Fq 'directory containing the absolute selected `SKILL.md` path, then ascend two directories' "$codex_skill"; then
    BUILT_RESOURCE_FAILURE="Codex artifact lacks the binding contract: ${codex_skill#"$ROOT_DIR"/}"
    break
  fi
done
if [ -z "$BUILT_RESOURCE_FAILURE" ]; then
  LEGACY_CODEX_RESOURCE_PATHS=$(grep -RInF --include='*.md' '${CLAUDE_PLUGIN_ROOT}/' \
    "$ROOT_DIR/dist/codex/plugins/go-workflow/skills" \
    "$ROOT_DIR/dist/codex/plugins/go-workflow/lib" \
    "$ROOT_DIR/dist/codex/plugins/go-workflow/agents" \
    "$CODEX_GOPHER_GUIDES_SKILL" || true)
  if [ -n "$LEGACY_CODEX_RESOURCE_PATHS" ]; then
    BUILT_RESOURCE_FAILURE="Codex artifacts contain Claude-only executable resource paths"
  elif [ ! -f "$ROOT_DIR/dist/codex/plugins/go-workflow/lib/driver-interaction.md" ] ||
       [ ! -x "$ROOT_DIR/dist/codex/plugins/go-workflow/scripts/setup-loop.sh" ] ||
       [ ! -x "$ROOT_DIR/dist/codex/plugins/gopher-guides/scripts/cache-lock.sh" ] ||
       [ ! -x "$ROOT_DIR/dist/codex/plugins/gopher-guides/scripts/cache-mutate.sh" ] ||
       [ ! -x "$ROOT_DIR/dist/codex/plugins/gopher-guides/scripts/cache-api.sh" ] ||
       [ ! -x "$ROOT_DIR/dist/codex/plugins/gopher-guides/scripts/clear-cache.sh" ]; then
    BUILT_RESOURCE_FAILURE="Codex artifacts omit representative bundled resources"
  elif [ ! -f "$GEMINI_GO_WORKFLOW_SKILL" ] ||
       [ ! -f "$GEMINI_GOPHER_GUIDES_SKILL" ] ||
       [ ! -f "$GEMINI_GOPHER_GUIDES_CLEAR_SKILL" ] ||
       [ ! -x "$ROOT_DIR/dist/gemini/gopher-ai-gopher-guides/scripts/cache-lock.sh" ] ||
       [ ! -x "$ROOT_DIR/dist/gemini/gopher-ai-gopher-guides/scripts/cache-mutate.sh" ] ||
       [ ! -x "$ROOT_DIR/dist/gemini/gopher-ai-gopher-guides/scripts/clear-cache.sh" ]; then
    BUILT_RESOURCE_FAILURE="Gemini artifacts omit representative skills"
  elif [ -e "$GEMINI_GO_DEV_ROUTER" ]; then
    BUILT_RESOURCE_FAILURE="Gemini artifacts include a Codex command router"
  elif [ ! -f "$GEMINI_GO_DEV_COMMAND" ]; then
    BUILT_RESOURCE_FAILURE="Gemini artifacts omit the routed command"
  elif grep -Fq '<PLUGIN_ROOT>' "$GEMINI_GO_WORKFLOW_SKILL" "$GEMINI_GOPHER_GUIDES_SKILL" "$GEMINI_GOPHER_GUIDES_CLEAR_SKILL"; then
    BUILT_RESOURCE_FAILURE="Gemini artifacts retain unresolved plugin-root notation"
  elif ! grep -Fq '$HOME/.gemini/extensions/gopher-ai-go-workflow/lib/driver-interaction.md' "$GEMINI_GO_WORKFLOW_SKILL" ||
       ! grep -Fq '$HOME/.gemini/extensions/gopher-ai-gopher-guides/scripts/cache-api.sh' "$GEMINI_GOPHER_GUIDES_SKILL" ||
       ! grep -Fq '$HOME/.gemini/extensions/gopher-ai-gopher-guides/scripts/clear-cache.sh' "$GEMINI_GOPHER_GUIDES_CLEAR_SKILL"; then
    BUILT_RESOURCE_FAILURE="Gemini artifacts lack installed extension resource paths"
  fi
fi
if [ -n "$BUILT_RESOURCE_FAILURE" ]; then
  echo "FAIL ($BUILT_RESOURCE_FAILURE)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

archive_members() {
  ruby -rzlib -rrubygems/package -e '
    Zlib::GzipReader.open(ARGV[0]) do |gzip|
      Gem::Package::TarReader.new(gzip) do |tar|
        tar.each { |entry| puts entry.full_name }
      end
    end
  ' "$1"
}

archive_headers_are_normalized() {
  ruby -rzlib -rrubygems/package -e '
    expected_mtime = Integer(ARGV[1])
    Zlib::GzipReader.open(ARGV[0]) do |gzip|
      Gem::Package::TarReader.new(gzip) do |tar|
        tar.each do |entry|
          header = entry.header
          mode_ok = (entry.directory? && header.mode == 0o755) || (entry.file? && [0o644, 0o755].include?(header.mode))
          next if header.uid == 0 && header.gid == 0 && header.uname.to_s.empty? && header.gname.to_s.empty? && header.mtime == expected_mtime && mode_ok
          warn "#{entry.full_name}: uid=#{header.uid} gid=#{header.gid} uname=#{header.uname.inspect} gname=#{header.gname.inspect} mtime=#{header.mtime} mode=#{format("%04o", header.mode)}"
          exit 1
        end
      end
    end
  ' "$1" "$ARCHIVE_MTIME"
}

archive_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

echo -n "Release archives are byte-for-byte reproducible... "
FIRST_CODEX_SHA=$(archive_sha256 "$CODEX_RELEASE_ASSET")
FIRST_GEMINI_SHA=$(archive_sha256 "$GEMINI_RELEASE_ASSET")
FIRST_OPENCODE_SHA=$(archive_sha256 "$OPENCODE_RELEASE_ASSET")
sleep 1
if ! "$ROOT_DIR/scripts/build-universal.sh" >/tmp/gopher-ai-rebuild.log 2>&1; then
  echo "FAIL (second build failed)"
  sed -n '1,120p' /tmp/gopher-ai-rebuild.log
  ERRORS=$((ERRORS + 1))
else
  SECOND_CODEX_SHA=$(archive_sha256 "$CODEX_RELEASE_ASSET")
  SECOND_GEMINI_SHA=$(archive_sha256 "$GEMINI_RELEASE_ASSET")
  SECOND_OPENCODE_SHA=$(archive_sha256 "$OPENCODE_RELEASE_ASSET")
  if [ "$FIRST_CODEX_SHA" != "$SECOND_CODEX_SHA" ] || [ "$FIRST_GEMINI_SHA" != "$SECOND_GEMINI_SHA" ] || [ "$FIRST_OPENCODE_SHA" != "$SECOND_OPENCODE_SHA" ]; then
    echo "FAIL"
    echo "  Codex: $FIRST_CODEX_SHA != $SECOND_CODEX_SHA"
    echo "  Gemini: $FIRST_GEMINI_SHA != $SECOND_GEMINI_SHA"
    echo "  OpenCode: $FIRST_OPENCODE_SHA != $SECOND_OPENCODE_SHA"
    ERRORS=$((ERRORS + 1))
  else
    echo "OK"
  fi
fi

echo -n "Release archives are byte-for-byte reproducible across umasks... "
DEFAULT_UMASK_CODEX_SHA=$(archive_sha256 "$CODEX_RELEASE_ASSET")
DEFAULT_UMASK_GEMINI_SHA=$(archive_sha256 "$GEMINI_RELEASE_ASSET")
DEFAULT_UMASK_OPENCODE_SHA=$(archive_sha256 "$OPENCODE_RELEASE_ASSET")
if ! (umask 077; "$ROOT_DIR/scripts/build-universal.sh" >/tmp/gopher-ai-restrictive-umask-build.log 2>&1); then
  echo "FAIL (restrictive-umask build failed)"
  sed -n '1,120p' /tmp/gopher-ai-restrictive-umask-build.log
  ERRORS=$((ERRORS + 1))
else
  RESTRICTIVE_UMASK_CODEX_SHA=$(archive_sha256 "$CODEX_RELEASE_ASSET")
  RESTRICTIVE_UMASK_GEMINI_SHA=$(archive_sha256 "$GEMINI_RELEASE_ASSET")
  RESTRICTIVE_UMASK_OPENCODE_SHA=$(archive_sha256 "$OPENCODE_RELEASE_ASSET")
  if [ "$DEFAULT_UMASK_CODEX_SHA" != "$RESTRICTIVE_UMASK_CODEX_SHA" ] || [ "$DEFAULT_UMASK_GEMINI_SHA" != "$RESTRICTIVE_UMASK_GEMINI_SHA" ] || [ "$DEFAULT_UMASK_OPENCODE_SHA" != "$RESTRICTIVE_UMASK_OPENCODE_SHA" ]; then
    echo "FAIL"
    echo "  Codex: $DEFAULT_UMASK_CODEX_SHA != $RESTRICTIVE_UMASK_CODEX_SHA"
    echo "  Gemini: $DEFAULT_UMASK_GEMINI_SHA != $RESTRICTIVE_UMASK_GEMINI_SHA"
    echo "  OpenCode: $DEFAULT_UMASK_OPENCODE_SHA != $RESTRICTIVE_UMASK_OPENCODE_SHA"
    ERRORS=$((ERRORS + 1))
  else
    echo "OK"
  fi
fi

echo -n "Release archives exclude AppleDouble and Finder metadata... "
APPLEDOUBLE_FIXTURE="$ROOT_DIR/plugins/go-dev/scripts/._archive-metadata-test"
COMMAND_APPLEDOUBLE_FIXTURE="$ROOT_DIR/plugins/go-dev/commands/._archive-metadata-test.md"
DSSTORE_FIXTURE="$ROOT_DIR/plugins/go-dev/scripts/.DS_Store"
cleanup_metadata_fixtures() {
  rm -f "$APPLEDOUBLE_FIXTURE" "$COMMAND_APPLEDOUBLE_FIXTURE" "$DSSTORE_FIXTURE"
}
trap 'cleanup_metadata_fixtures; rm -rf "$HOOK_LOG_DIR"' EXIT
printf '%s\n' 'metadata fixture' > "$APPLEDOUBLE_FIXTURE"
printf '%s\n' 'metadata fixture' > "$COMMAND_APPLEDOUBLE_FIXTURE"
printf '%s\n' 'metadata fixture' > "$DSSTORE_FIXTURE"
ARCHIVE_METADATA_ERRORS=""
if ! "$ROOT_DIR/scripts/build-universal.sh" >/tmp/gopher-ai-metadata-build.log 2>&1; then
  ARCHIVE_METADATA_ERRORS="$ARCHIVE_METADATA_ERRORS\n  metadata-fixture build failed: $(sed -n '1p' /tmp/gopher-ai-metadata-build.log)"
fi
rm -f "$APPLEDOUBLE_FIXTURE" "$DSSTORE_FIXTURE"
for archive in "$CODEX_RELEASE_ASSET" "$GEMINI_RELEASE_ASSET" "$OPENCODE_RELEASE_ASSET"; do
  METADATA_MEMBERS=$(archive_members "$archive" | awk -F/ '$NF ~ /^\._/ || $NF == ".DS_Store"' || true)
  if [ -n "$METADATA_MEMBERS" ]; then
    ARCHIVE_METADATA_ERRORS="$ARCHIVE_METADATA_ERRORS\n  ${archive#"$ROOT_DIR"/} contains $(printf '%s\n' "$METADATA_MEMBERS" | wc -l | tr -d ' ') metadata member(s)"
  fi
done
if [ -n "$ARCHIVE_METADATA_ERRORS" ]; then
  echo "FAIL"
  printf '%b\n' "$ARCHIVE_METADATA_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Release archive headers are normalized... "
ARCHIVE_HEADER_ERRORS=""
for archive in "$CODEX_RELEASE_ASSET" "$GEMINI_RELEASE_ASSET" "$OPENCODE_RELEASE_ASSET"; do
  if ! archive_headers_are_normalized "$archive" >/tmp/gopher-ai-archive-header.log 2>&1; then
    ARCHIVE_HEADER_ERRORS="$ARCHIVE_HEADER_ERRORS\n  ${archive#"$ROOT_DIR"/}: $(sed -n '1p' /tmp/gopher-ai-archive-header.log)"
  fi
done
if [ -n "$ARCHIVE_HEADER_ERRORS" ]; then
  echo "FAIL"
  printf '%b\n' "$ARCHIVE_HEADER_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Release command uses builder-produced asset names... "
if ! awk 'index($0, "dist/gopher-ai-codex-plugins-v${VERSION}.tar.gz") { found=1 } END { exit found ? 0 : 1 }' "$ROOT_DIR/plugins/productivity/commands/release.md" ||
   ! awk 'index($0, "dist/gopher-ai-gemini-extensions-v${VERSION}.tar.gz") { found=1 } END { exit found ? 0 : 1 }' "$ROOT_DIR/plugins/productivity/commands/release.md" ||
   ! awk 'index($0, "dist/gopher-ai-opencode-v${VERSION}.tar.gz") { found=1 } END { exit found ? 0 : 1 }' "$ROOT_DIR/plugins/productivity/commands/release.md" ||
   awk 'index($0, "gopher-ai-codex-skills-") { found=1 } END { exit found ? 0 : 1 }' "$ROOT_DIR/plugins/productivity/commands/release.md"; then
  echo "FAIL"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Release archives contain canonical manifests and commands... "
RELEASE_ASSET_ERRORS=""
EXPECTED_CODEX_MANIFESTS=$(
  for manifest in "$ROOT_DIR"/plugins/*/.codex-plugin/plugin.json; do
    [ -f "$manifest" ] || continue
    plugin_dir=${manifest%/.codex-plugin/plugin.json}
    printf 'codex/plugins/%s/.codex-plugin/plugin.json\n' "${plugin_dir##*/}"
  done | LC_ALL=C sort
)
EXPECTED_GEMINI_MANIFESTS=$(jq -r '.plugins[].name | "gemini/gopher-ai-\(.)/gemini-extension.json"' "$MARKETPLACE" | LC_ALL=C sort)
EXPECTED_GEMINI_COMMAND_MEMBERS=$(
  for command in "$ROOT_DIR"/plugins/*/commands/*.md "$ROOT_DIR"/plugins/*/commands/._*.md; do
    [ -f "$command" ] || continue
    command_dir=${command%/*}
    plugin_dir=${command_dir%/commands}
    command_name=${command##*/}
    if [[ "$command_name" == ._* ]]; then
      continue
    fi
    printf 'gemini/gopher-ai-%s/commands/%s.toml\n' "${plugin_dir##*/}" "${command_name%.md}"
  done | LC_ALL=C sort
)
rm -f "$COMMAND_APPLEDOUBLE_FIXTURE"
EXPECTED_CODEX_MANIFEST_COUNT=$(printf '%s\n' "$EXPECTED_CODEX_MANIFESTS" | awk 'NF {count++} END {print count+0}')
EXPECTED_GEMINI_MANIFEST_COUNT=$(printf '%s\n' "$EXPECTED_GEMINI_MANIFESTS" | awk 'NF {count++} END {print count+0}')
if [ ! -f "$CODEX_RELEASE_ASSET" ]; then
  RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  missing ${CODEX_RELEASE_ASSET#"$ROOT_DIR"/}"
else
  CODEX_MANIFESTS=$(archive_members "$CODEX_RELEASE_ASSET" | awk -F/ '$NF ~ /plugin[.]json$/ {print}' || true)
  CODEX_MANIFEST_COUNT=$(printf '%s\n' "$CODEX_MANIFESTS" | awk 'NF {count++} END {print count+0}')
  if [ "$CODEX_MANIFEST_COUNT" -ne "$EXPECTED_CODEX_MANIFEST_COUNT" ]; then
    RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  Codex archive has $CODEX_MANIFEST_COUNT manifest-shaped member(s), expected $EXPECTED_CODEX_MANIFEST_COUNT"
  elif [ "$(printf '%s\n' "$CODEX_MANIFESTS" | LC_ALL=C sort)" != "$EXPECTED_CODEX_MANIFESTS" ]; then
    RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  Codex archive manifest set does not match the marketplace"
  fi
  while IFS= read -r manifest; do
    [ -n "$manifest" ] || continue
    if ! printf '%s\n' "$manifest" | awk -F/ 'NF == 5 && $1 == "codex" && $2 == "plugins" && $3 != "" && $4 == ".codex-plugin" && $5 == "plugin.json" {found=1} END {exit found ? 0 : 1}'; then
      RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  unexpected Codex manifest-shaped member: $manifest"
      continue
    fi
    ACTUAL_VERSION=$(tar -xOzf "$CODEX_RELEASE_ASSET" "$manifest" | jq -r '.version // empty')
    if [ "$ACTUAL_VERSION" != "$EXPECTED_VERSION" ]; then
      RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  $manifest ($ACTUAL_VERSION != $EXPECTED_VERSION)"
    fi
  done <<< "$CODEX_MANIFESTS"
fi

if [ ! -f "$GEMINI_RELEASE_ASSET" ]; then
  RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  missing ${GEMINI_RELEASE_ASSET#"$ROOT_DIR"/}"
else
  GEMINI_MANIFESTS=$(archive_members "$GEMINI_RELEASE_ASSET" | awk -F/ '$NF ~ /gemini-extension[.]json$/ {print}' || true)
  GEMINI_MANIFEST_COUNT=$(printf '%s\n' "$GEMINI_MANIFESTS" | awk 'NF {count++} END {print count+0}')
  if [ "$GEMINI_MANIFEST_COUNT" -ne "$EXPECTED_GEMINI_MANIFEST_COUNT" ]; then
    RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  Gemini archive has $GEMINI_MANIFEST_COUNT manifest-shaped member(s), expected $EXPECTED_GEMINI_MANIFEST_COUNT"
  elif [ "$(printf '%s\n' "$GEMINI_MANIFESTS" | LC_ALL=C sort)" != "$EXPECTED_GEMINI_MANIFESTS" ]; then
    RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  Gemini archive manifest set does not match the marketplace"
  fi
  while IFS= read -r manifest; do
    [ -n "$manifest" ] || continue
    if ! printf '%s\n' "$manifest" | awk -F/ 'NF == 3 && $1 == "gemini" && $2 ~ /^gopher-ai-/ && $3 == "gemini-extension.json" {found=1} END {exit found ? 0 : 1}'; then
      RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  unexpected Gemini manifest-shaped member: $manifest"
      continue
    fi
    ACTUAL_VERSION=$(tar -xOzf "$GEMINI_RELEASE_ASSET" "$manifest" | jq -r '.version // empty')
    if [ "$ACTUAL_VERSION" != "$EXPECTED_VERSION" ]; then
      RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  $manifest ($ACTUAL_VERSION != $EXPECTED_VERSION)"
    fi
  done <<< "$GEMINI_MANIFESTS"
  GEMINI_COMMAND_MEMBERS=$(archive_members "$GEMINI_RELEASE_ASSET" | awk -F/ '$NF ~ /[.]toml$/ && $0 ~ /\/commands\// {print}' || true)
  SORTED_GEMINI_COMMAND_MEMBERS=$(printf '%s\n' "$GEMINI_COMMAND_MEMBERS" | LC_ALL=C sort)
  if [ "$SORTED_GEMINI_COMMAND_MEMBERS" != "$EXPECTED_GEMINI_COMMAND_MEMBERS" ]; then
    RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  Gemini archive command set does not match plugins/*/commands/*.md"
  fi
  while IFS= read -r command; do
    [ -n "$command" ] || continue
    if ! printf '%s\n' "$command" | awk -F/ 'NF == 4 && $1 == "gemini" && $2 ~ /^gopher-ai-/ && $3 == "commands" && $4 !~ /^\._/ && $4 ~ /[.]toml$/ {found=1} END {exit found ? 0 : 1}'; then
      RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  unexpected Gemini command-shaped member: $command"
      continue
    fi
    COMMAND_PLUGIN=${command#gemini/gopher-ai-}
    COMMAND_PLUGIN=${COMMAND_PLUGIN%%/*}
    if ! jq -e --arg name "$COMMAND_PLUGIN" '.plugins[] | select(.name == $name)' "$MARKETPLACE" >/dev/null; then
      RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  $command references a plugin absent from the marketplace"
    elif ! tar -xOzf "$GEMINI_RELEASE_ASSET" "$command" | awk -v expected="# gopher-ai v$EXPECTED_VERSION" '$0 == expected {found=1} END {exit found ? 0 : 1}'; then
      RELEASE_ASSET_ERRORS="$RELEASE_ASSET_ERRORS\n  $command is missing the v$EXPECTED_VERSION generation header"
    fi
  done <<< "$GEMINI_COMMAND_MEMBERS"
fi

if [ -n "$RELEASE_ASSET_ERRORS" ]; then
  echo "FAIL"
  printf '%b\n' "$RELEASE_ASSET_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

CODEX_MARKETPLACE="$ROOT_DIR/dist/codex/plugins/marketplace.json"
echo -n "Codex marketplace is valid JSON... "
if ! jq . "$CODEX_MARKETPLACE" >/dev/null 2>&1; then
  echo "FAIL"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Codex distribution includes go-web project workflows... "
CODEX_GO_WEB_ERRORS=""
for asset in \
  "plugins/go-web/skills/create-go-project/SKILL.md" \
  "plugins/go-web/references/create-go-project.md" \
  "plugins/go-web/skills/convert-to-go-project/SKILL.md" \
  "plugins/go-web/references/convert-to-go-project.md"; do
  if [ ! -f "$ROOT_DIR/dist/codex/$asset" ]; then
    CODEX_GO_WEB_ERRORS="$CODEX_GO_WEB_ERRORS\n  missing dist/codex/$asset"
  fi
done
if [ -n "$CODEX_GO_WEB_ERRORS" ]; then
  echo "FAIL"
  printf '%b\n' "$CODEX_GO_WEB_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

CODEX_PLUGIN_COUNT=$(jq '.plugins | length' "$CODEX_MARKETPLACE")

echo -n "Codex slash-only skills disable implicit invocation... "
CODEX_POLICY_ERRORS=""
for skill_dir in "$ROOT_DIR"/plugins/*/skills/*/; do
  skill_file="$skill_dir/SKILL.md"
  [ -f "$skill_file" ] || continue

  if ! awk '
    /^---$/ { delimiters++; next }
    delimiters == 1 && /^disable-model-invocation:[[:space:]]*true[[:space:]]*$/ { found = 1 }
    delimiters == 2 { exit }
    END { exit found ? 0 : 1 }
  ' "$skill_file"; then
    continue
  fi

  rel_path="${skill_dir#"$ROOT_DIR"/}"
  plugin_name=$(printf '%s\n' "$rel_path" | cut -d/ -f2)
  skill_name=$(basename "$skill_dir")
  policy_file="$skill_dir/agents/openai.yaml"
  dist_policy_file="$ROOT_DIR/dist/codex/plugins/$plugin_name/skills/$skill_name/agents/openai.yaml"

  if [ ! -f "$policy_file" ]; then
    CODEX_POLICY_ERRORS="$CODEX_POLICY_ERRORS\n  $rel_path (missing agents/openai.yaml)"
    continue
  fi

  if ! ruby -ryaml -e 'data = YAML.load_file(ARGV[0]); exit(data.is_a?(Hash) && data.dig("policy", "allow_implicit_invocation") == false ? 0 : 1)' "$policy_file"; then
    CODEX_POLICY_ERRORS="$CODEX_POLICY_ERRORS\n  $rel_path (source policy does not set allow_implicit_invocation: false)"
  fi

  if [ -f "$ROOT_DIR/plugins/$plugin_name/.codex-plugin/plugin.json" ]; then
    if [ ! -f "$dist_policy_file" ]; then
      CODEX_POLICY_ERRORS="$CODEX_POLICY_ERRORS\n  dist/codex/plugins/$plugin_name/skills/$skill_name/agents/openai.yaml (missing from Codex dist)"
    elif ! ruby -ryaml -e 'data = YAML.load_file(ARGV[0]); exit(data.is_a?(Hash) && data.dig("policy", "allow_implicit_invocation") == false ? 0 : 1)' "$dist_policy_file"; then
      CODEX_POLICY_ERRORS="$CODEX_POLICY_ERRORS\n  dist/codex/plugins/$plugin_name/skills/$skill_name/agents/openai.yaml (dist policy does not set allow_implicit_invocation: false)"
    fi
  fi
done
if [ -n "$CODEX_POLICY_ERRORS" ]; then
  echo "FAIL"
  printf '%b\n' "$CODEX_POLICY_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Gemini command TOMLs use prompt schema... "
GEMINI_SCHEMA_ERRORS=""
GEMINI_COMMAND_COUNT=0
EXPECTED_GEMINI_COMMAND_COUNT=$(find "$ROOT_DIR/plugins" -path "*/commands/*.md" -type f | wc -l | tr -d ' ')
for f in "$ROOT_DIR"/dist/gemini/gopher-ai-*/commands/*.toml; do
  [ -f "$f" ] || continue
  GEMINI_COMMAND_COUNT=$((GEMINI_COMMAND_COUNT + 1))
  REL_PATH="${f#"$ROOT_DIR"/}"

  if ! grep -q '^description[[:space:]]*=' "$f"; then
    GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  $REL_PATH (missing top-level description)"
  fi
  if ! grep -q '^prompt[[:space:]]*=' "$f"; then
    GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  $REL_PATH (missing top-level prompt)"
  fi
  if grep -Eq '^\[(command|options)\]' "$f"; then
    GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  $REL_PATH (contains unsupported table)"
  fi
  if grep -Eq '^(name|argumentHint|excludeTools)[[:space:]]*=' "$f"; then
    GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  $REL_PATH (contains unsupported field)"
  fi
  if grep -qF "\$ARGUMENTS" "$f"; then
    GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  $REL_PATH (contains unmapped \$ARGUMENTS)"
  fi
  if grep -qF '!`' "$f"; then
    GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  $REL_PATH (contains Claude shell substitution syntax)"
  fi
  if awk '/^!/ && substr($0, 2, 1) != "{" && substr($0, 2, 1) != "[" { found = 1 } END { exit found ? 0 : 1 }' "$f"; then
    GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  $REL_PATH (contains unwrapped Claude shell command line)"
  fi
done
OLLAMA_TOML="$ROOT_DIR/dist/gemini/gopher-ai-llm-tools/commands/ollama.toml"
SHIP_TOML="$ROOT_DIR/dist/gemini/gopher-ai-go-workflow/commands/ship.toml"
START_ISSUE_TOML="$ROOT_DIR/dist/gemini/gopher-ai-go-workflow/commands/start-issue.toml"
if [ "$GEMINI_COMMAND_COUNT" -ne "$EXPECTED_GEMINI_COMMAND_COUNT" ]; then
  GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  expected $EXPECTED_GEMINI_COMMAND_COUNT generated commands, got $GEMINI_COMMAND_COUNT"
fi
if ! grep -q '# Use Local Models via Ollama' "$OLLAMA_TOML"; then
  GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  dist/gemini/gopher-ai-llm-tools/commands/ollama.toml (missing markdown body)"
fi
if ! grep -q '{{args}}' "$OLLAMA_TOML"; then
  GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  dist/gemini/gopher-ai-llm-tools/commands/ollama.toml (missing Gemini args placeholder)"
fi
if [ -f "$SHIP_TOML" ] && ! grep -qF '!{if [ -f ".local/state/ship.loop.local.json" ]' "$SHIP_TOML"; then
  GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  dist/gemini/gopher-ai-go-workflow/commands/ship.toml (missing Gemini shell substitution)"
fi
if [ -f "$START_ISSUE_TOML" ] && ! grep -qF '!{ISSUE_NUM=' "$START_ISSUE_TOML"; then
  GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  dist/gemini/gopher-ai-go-workflow/commands/start-issue.toml (missing Gemini shell command line)"
fi
if [ -f "$START_ISSUE_TOML" ] && ! grep -qF -- '- Issue details: !{ISSUE_NUM=' "$START_ISSUE_TOML"; then
  GEMINI_SCHEMA_ERRORS="$GEMINI_SCHEMA_ERRORS\n  dist/gemini/gopher-ai-go-workflow/commands/start-issue.toml (missing inline Gemini shell substitution)"
fi
if [ -n "$GEMINI_SCHEMA_ERRORS" ]; then
  echo "FAIL"
  printf '%b\n' "$GEMINI_SCHEMA_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK ($GEMINI_COMMAND_COUNT commands)"
fi

echo -n "Gemini extensions are dependency-closed... "
if ! "$ROOT_DIR/scripts/validate-gemini-extensions.sh" "$ROOT_DIR/dist/gemini" >/tmp/gopher-ai-gemini-validation.log 2>&1; then
  echo "FAIL"
  sed -n '1,120p' /tmp/gopher-ai-gemini-validation.log
  ERRORS=$((ERRORS + 1))
else
  GEMINI_RUNTIME_ERRORS=""
  if [ ! -x "$ROOT_DIR/dist/gemini/gopher-ai-go-workflow/scripts/worktree-create.sh" ]; then
    GEMINI_RUNTIME_ERRORS="$GEMINI_RUNTIME_ERRORS\n  missing executable dist/gemini/gopher-ai-go-workflow/scripts/worktree-create.sh"
  fi
  for asset in \
    "gopher-ai-go-workflow/lib/ship/local-review.md" \
    "gopher-ai-go-dev/commands/verify.md" \
    "gopher-ai-go-dev/lib/codex-command-adapter.md" \
    "gopher-ai-go-dev/scripts/validate-skills.py" \
    "gopher-ai-llm-tools/prompts/codex-review.md" \
    "gopher-ai-go-web/templates/deploy/Dockerfile" \
    "gopher-ai-go-web/skills/create-go-project/SKILL.md" \
    "gopher-ai-go-web/references/create-go-project.md" \
    "gopher-ai-go-web/references/convert-to-go-project.md"; do
    if [ ! -f "$ROOT_DIR/dist/gemini/$asset" ]; then
      GEMINI_RUNTIME_ERRORS="$GEMINI_RUNTIME_ERRORS\n  missing dist/gemini/$asset"
    fi
  done
  if [ -n "$GEMINI_RUNTIME_ERRORS" ]; then
    echo "FAIL"
    printf '%b\n' "$GEMINI_RUNTIME_ERRORS"
    ERRORS=$((ERRORS + 1))
  else
    echo "OK"
  fi
fi

echo -n "Gemini validation rejects missing local assets... "
TMP_GEMINI_DIST=$(mktemp -d)
cp -R "$ROOT_DIR/dist/gemini/gopher-ai-go-workflow" "$TMP_GEMINI_DIST/"
printf '%s\n' "\$HOME/.gemini/extensions/gopher-ai-go-workflow/scripts/not-present.sh" \
  >> "$TMP_GEMINI_DIST/gopher-ai-go-workflow/commands/cancel-loop.toml"
if "$ROOT_DIR/scripts/validate-gemini-extensions.sh" "$TMP_GEMINI_DIST" >/tmp/gopher-ai-gemini-missing.log 2>&1; then
  echo "FAIL (missing asset was accepted)"
  ERRORS=$((ERRORS + 1))
elif ! grep -q 'scripts/not-present.sh' /tmp/gopher-ai-gemini-missing.log; then
  echo "FAIL (missing asset diagnostic omitted the path)"
  sed -n '1,40p' /tmp/gopher-ai-gemini-missing.log
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_GEMINI_DIST"

markdown_frontmatter() {
  awk 'NR == 1 && $0 == "---" { inside = 1; next } inside && $0 == "---" { exit } inside { print }' "$1"
}

echo -n "OpenCode bundle maps skills, commands, and agents... "
OPENCODE_DIST="$ROOT_DIR/dist/opencode"
OPENCODE_BUILD_ERRORS=""
EXPECTED_OPENCODE_COMMANDS=$(cd "$ROOT_DIR/plugins" && find . -path './*/commands/*.md' -type f | sed 's#^\./\([^/]*\)/commands/#\1/#' | LC_ALL=C sort)
ACTUAL_OPENCODE_COMMANDS=$(cd "$OPENCODE_DIST/commands" 2>/dev/null && find . -type f -name '*.md' | sed 's#^\./##' | LC_ALL=C sort)
if [ "$EXPECTED_OPENCODE_COMMANDS" != "$ACTUAL_OPENCODE_COMMANDS" ]; then
  OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  command set does not match plugins/*/commands/*.md"
fi
for skill_file in "$ROOT_DIR"/plugins/*/skills/*/SKILL.md; do
  skill_plugin=$(basename "$(dirname "$(dirname "$(dirname "$skill_file")")")")
  skill_name=$(basename "$(dirname "$skill_file")")
  built="$OPENCODE_DIST/skills/gopher-ai/$skill_plugin/$skill_name/SKILL.md"
  if grep -Fq 'lib/codex-command-adapter.md' "$skill_file"; then
    [ ! -e "$built" ] || OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  command adapter skill shipped: $skill_plugin/$skill_name"
  else
    [ -f "$built" ] || OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  missing skill: $skill_plugin/$skill_name"
  fi
done
for agent_file in "$ROOT_DIR"/plugins/*/agents/*.md; do
  agent_plugin=$(basename "$(dirname "$(dirname "$agent_file")")")
  built="$OPENCODE_DIST/agents/$agent_plugin/$(basename "$agent_file")"
  if [ ! -f "$built" ]; then
    OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  missing agent: ${built#"$OPENCODE_DIST"/}"
  elif ! grep -qx 'mode: subagent' <<< "$(markdown_frontmatter "$built")" ||
       grep -Eq '^(name|model):' <<< "$(markdown_frontmatter "$built")"; then
    OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  agent frontmatter not converted: ${built#"$OPENCODE_DIST"/}"
  fi
done
for built in "$OPENCODE_DIST"/commands/*/*.md; do
  if grep -Eq '^(allowed-tools|argument-hint|model|effort):' <<< "$(markdown_frontmatter "$built")"; then
    OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  Claude-only frontmatter survived: ${built#"$OPENCODE_DIST"/}"
  fi
  if ! grep -q '^description:' <<< "$(markdown_frontmatter "$built")"; then
    OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  missing description: ${built#"$OPENCODE_DIST"/}"
  fi
done
if grep -lE '!`[^`]*\$(ARGUMENTS|[1-9])' "$OPENCODE_DIST"/commands/*/*.md >/dev/null 2>&1; then
  OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  a pre-executed shell block interpolates command arguments"
fi
if ! grep -Fq 'Run this command with your shell tool' "$OPENCODE_DIST/commands/go-workflow/cancel-loop.md" ||
   ! grep -Fq 'cleanup-loop.sh" "$ARGUMENTS"' "$OPENCODE_DIST/commands/go-workflow/cancel-loop.md"; then
  OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  cancel-loop did not become an agent-run shell instruction"
fi
if ! grep -Fq 'description: "Run full pre-push verification: build, test, lint, vet, dev-server checks"' "$OPENCODE_DIST/commands/go-dev/verify.md"; then
  OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  command description was dropped"
fi
if grep -rlE '\$\{CLAUDE_PLUGIN_ROOT\}|\$\{CLAUDE_PLUGIN_ROOT:-\}|<PLUGIN_ROOT>' "$OPENCODE_DIST/skills" "$OPENCODE_DIST/commands" "$OPENCODE_DIST/agents" >/dev/null 2>&1; then
  OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  unresolved plugin-root notation in skills, commands, or agents"
fi
if ! grep -Fq '"__GOPHER_AI_OPENCODE_HOME__/plugins/go-workflow/scripts/cleanup-loop.sh"' "$OPENCODE_DIST/commands/go-workflow/cancel-loop.md"; then
  OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  cancel-loop does not reference the installed runtime root"
fi
if [ ! -x "$OPENCODE_DIST/gopher-ai/plugins/go-workflow/scripts/cleanup-loop.sh" ]; then
  OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  runtime script lost its executable bit"
fi
if [ "$(cat "$OPENCODE_DIST/gopher-ai/VERSION" 2>/dev/null)" != "$EXPECTED_VERSION" ]; then
  OPENCODE_BUILD_ERRORS="$OPENCODE_BUILD_ERRORS\n  VERSION does not match the marketplace version"
fi
if [ -n "$OPENCODE_BUILD_ERRORS" ]; then
  echo "FAIL"
  printf '%b\n' "$OPENCODE_BUILD_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "OpenCode installer installs, reinstalls, and uninstalls safely... "
OPENCODE_TEST_CONFIG=$(mktemp -d)/opencode
OPENCODE_INSTALL_ERRORS=""
mkdir -p "$OPENCODE_TEST_CONFIG/commands/go-dev" "$OPENCODE_TEST_CONFIG/skills/mine" "$OPENCODE_TEST_CONFIG/agents"
printf '%s\n' 'user command' > "$OPENCODE_TEST_CONFIG/commands/go-dev/verify.md"
printf -- '---\nname: mine\ndescription: user skill\n---\n' > "$OPENCODE_TEST_CONFIG/skills/mine/SKILL.md"
printf '%s\n' '{"$schema":"https://opencode.ai/config.json","model":"user/model"}' > "$OPENCODE_TEST_CONFIG/opencode.json"
OPENCODE_USER_CONFIG_SHA=$(archive_sha256 "$OPENCODE_TEST_CONFIG/opencode.json")
if ! "$ROOT_DIR/scripts/install-opencode.sh" --config-dir "$OPENCODE_TEST_CONFIG" --no-reload >/tmp/gopher-ai-opencode-install.log 2>&1; then
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  first install failed: $(sed -n '1p' /tmp/gopher-ai-opencode-install.log)"
fi
OPENCODE_ABS_CONFIG=$(cd "$OPENCODE_TEST_CONFIG" && pwd -P)
[ "$(cat "$OPENCODE_TEST_CONFIG/commands/go-dev/verify.md")" = "user command" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  overwrote a user command"
grep -q 'Skipping commands/go-dev/verify.md' /tmp/gopher-ai-opencode-install.log ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  did not report the skipped user command"
[ -f "$OPENCODE_TEST_CONFIG/skills/mine/SKILL.md" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  removed a user skill"
[ "$(archive_sha256 "$OPENCODE_TEST_CONFIG/opencode.json")" = "$OPENCODE_USER_CONFIG_SHA" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  modified opencode.json"
[ -f "$OPENCODE_TEST_CONFIG/skills/gopher-ai/go-dev/go/SKILL.md" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  missing installed skill"
[ -f "$OPENCODE_TEST_CONFIG/agents/go-workflow/explore-prompt.md" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  missing installed agent"
grep -Fq "\"$OPENCODE_ABS_CONFIG/gopher-ai/plugins/go-workflow/scripts/cleanup-loop.sh\"" "$OPENCODE_TEST_CONFIG/commands/go-workflow/cancel-loop.md" ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  runtime root token not replaced with the install path"
if grep -rlF '__GOPHER_AI_OPENCODE_HOME__' "$OPENCODE_TEST_CONFIG" >/dev/null 2>&1; then
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  unresolved runtime root token after install"
fi
[ -x "$OPENCODE_TEST_CONFIG/gopher-ai/plugins/go-workflow/scripts/cleanup-loop.sh" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  installed runtime script is not executable"
if ! (cd "$(mktemp -d)" && "$OPENCODE_TEST_CONFIG/gopher-ai/plugins/go-workflow/scripts/cleanup-loop.sh" >/tmp/gopher-ai-opencode-cleanup.log 2>&1); then
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  installed cleanup-loop.sh failed: $(sed -n '1p' /tmp/gopher-ai-opencode-cleanup.log)"
fi
grep -Fxq 'commands/go-dev/verify.md' "$OPENCODE_TEST_CONFIG/gopher-ai/manifest.txt" &&
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  manifest claims the skipped user command"
OPENCODE_FIRST_MANIFEST=$(cat "$OPENCODE_TEST_CONFIG/gopher-ai/manifest.txt")
mkdir -p "$OPENCODE_TEST_CONFIG/skills/gopher-ai/go-dev/retired-skill"
printf '%s\n' 'stale' > "$OPENCODE_TEST_CONFIG/skills/gopher-ai/go-dev/retired-skill/SKILL.md"
printf '%s\n' 'skills/gopher-ai/go-dev/retired-skill/SKILL.md' >> "$OPENCODE_TEST_CONFIG/gopher-ai/manifest.txt"
if ! "$ROOT_DIR/scripts/install-opencode.sh" --config-dir "$OPENCODE_TEST_CONFIG" --no-reload >/tmp/gopher-ai-opencode-reinstall.log 2>&1; then
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  reinstall failed: $(sed -n '1p' /tmp/gopher-ai-opencode-reinstall.log)"
fi
[ ! -e "$OPENCODE_TEST_CONFIG/skills/gopher-ai/go-dev/retired-skill" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  stale gopher-ai skill from a previous version survived"
[ "$(cat "$OPENCODE_TEST_CONFIG/gopher-ai/manifest.txt")" = "$OPENCODE_FIRST_MANIFEST" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  reinstall is not idempotent"
if [ -n "$(find "$OPENCODE_TEST_CONFIG" -maxdepth 1 -name '.gopher-ai-*')" ]; then
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  staging directories left behind"
fi
if ! "$ROOT_DIR/scripts/install-opencode.sh" --config-dir "$OPENCODE_TEST_CONFIG" --uninstall --no-reload >/tmp/gopher-ai-opencode-uninstall.log 2>&1; then
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  uninstall failed: $(sed -n '1p' /tmp/gopher-ai-opencode-uninstall.log)"
fi
OPENCODE_REMAINING=$(cd "$OPENCODE_TEST_CONFIG" && find . -type f | LC_ALL=C sort | tr '\n' ' ')
[ "$OPENCODE_REMAINING" = "./commands/go-dev/verify.md ./opencode.json ./skills/mine/SKILL.md " ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  uninstall left or removed the wrong files: $OPENCODE_REMAINING"
rm -rf "$(dirname "$OPENCODE_TEST_CONFIG")"
OPENCODE_UNOWNED_CONFIG=$(mktemp -d)/opencode
mkdir -p "$OPENCODE_UNOWNED_CONFIG/gopher-ai"
printf '%s\n' 'user notes' > "$OPENCODE_UNOWNED_CONFIG/gopher-ai/notes.txt"
if "$ROOT_DIR/scripts/install-opencode.sh" --config-dir "$OPENCODE_UNOWNED_CONFIG" --no-reload >/tmp/gopher-ai-opencode-unowned.log 2>&1; then
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  installed over an unowned gopher-ai directory"
fi
[ "$(cat "$OPENCODE_UNOWNED_CONFIG/gopher-ai/notes.txt" 2>/dev/null)" = "user notes" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  unowned gopher-ai directory was modified"
[ ! -e "$OPENCODE_UNOWNED_CONFIG/commands" ] ||
  OPENCODE_INSTALL_ERRORS="$OPENCODE_INSTALL_ERRORS\n  refused install still wrote commands"
rm -rf "$(dirname "$OPENCODE_UNOWNED_CONFIG")"
if [ -n "$OPENCODE_INSTALL_ERRORS" ]; then
  echo "FAIL"
  printf '%b\n' "$OPENCODE_INSTALL_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Installed Gemini helper-backed command runs... "
TMP_GEMINI_HOME=$(mktemp -d)
TMP_GEMINI_WORKSPACE=$(mktemp -d)
mkdir -p "$TMP_GEMINI_HOME/.gemini/extensions"
cp -R "$ROOT_DIR/dist/gemini/gopher-ai-go-workflow" "$TMP_GEMINI_HOME/.gemini/extensions/"
GEMINI_CANCEL_TOML="$TMP_GEMINI_HOME/.gemini/extensions/gopher-ai-go-workflow/commands/cancel-loop.toml"
GEMINI_CANCEL_COMMAND=$(awk '/^!\{if .*cleanup-loop[.]sh/ { sub(/^!\{/, ""); sub(/\}$/, ""); print; exit }' "$GEMINI_CANCEL_TOML")
GEMINI_CANCEL_COMMAND=${GEMINI_CANCEL_COMMAND//\{\{args\}\}/gemini-smoke}
if [ -z "$GEMINI_CANCEL_COMMAND" ]; then
  echo "FAIL (generated helper command not found)"
  ERRORS=$((ERRORS + 1))
elif ! (cd "$TMP_GEMINI_WORKSPACE" && HOME="$TMP_GEMINI_HOME" bash -c "$GEMINI_CANCEL_COMMAND") >/tmp/gopher-ai-gemini-smoke.log 2>&1; then
  echo "FAIL"
  sed -n '1,40p' /tmp/gopher-ai-gemini-smoke.log
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_GEMINI_HOME" "$TMP_GEMINI_WORKSPACE"

echo -n "Codex repo install writes matching marketplace entries... "
TMP_REPO=$(mktemp -d)
if ! "$ROOT_DIR/scripts/install-codex.sh" --repo "$TMP_REPO" >/tmp/gopher-ai-install-repo.log 2>&1; then
  echo "FAIL"
  sed -n '1,120p' /tmp/gopher-ai-install-repo.log
  ERRORS=$((ERRORS + 1))
else
  REPO_MARKETPLACE="$TMP_REPO/.agents/plugins/marketplace.json"
  ACTUAL_COUNT=$(jq '.plugins | length' "$REPO_MARKETPLACE")
  BAD_PATHS=$(jq -r '.plugins[] | select(.source.path | startswith("./plugins/") | not) | .source.path' "$REPO_MARKETPLACE")
  MISSING_DIRS=""
  for i in $(seq 0 $((ACTUAL_COUNT - 1))); do
    PLUGIN_PATH=$(jq -r ".plugins[$i].source.path" "$REPO_MARKETPLACE")
    if [ ! -d "$TMP_REPO/${PLUGIN_PATH#./}" ]; then
      MISSING_DIRS="$MISSING_DIRS $PLUGIN_PATH"
    fi
  done
  MISSING_GO_WEB_ASSETS=""
  for asset in \
    "plugins/go-web/skills/create-go-project/SKILL.md" \
    "plugins/go-web/references/create-go-project.md" \
    "plugins/go-web/skills/convert-to-go-project/SKILL.md" \
    "plugins/go-web/references/convert-to-go-project.md"; do
    if [ ! -f "$TMP_REPO/$asset" ]; then
      MISSING_GO_WEB_ASSETS="$MISSING_GO_WEB_ASSETS $asset"
    fi
  done
  if [ "$ACTUAL_COUNT" -ne "$CODEX_PLUGIN_COUNT" ] || [ -n "$BAD_PATHS" ] || [ -n "$MISSING_DIRS" ] || [ -n "$MISSING_GO_WEB_ASSETS" ]; then
    echo "FAIL"
    [ "$ACTUAL_COUNT" -ne "$CODEX_PLUGIN_COUNT" ] && echo "expected $CODEX_PLUGIN_COUNT plugins, got $ACTUAL_COUNT"
    [ -n "$BAD_PATHS" ] && echo "bad plugin paths:$BAD_PATHS"
    [ -n "$MISSING_DIRS" ] && echo "missing plugin dirs:$MISSING_DIRS"
    [ -n "$MISSING_GO_WEB_ASSETS" ] && echo "missing go-web project workflow assets:$MISSING_GO_WEB_ASSETS"
    ERRORS=$((ERRORS + 1))
  else
    echo "OK"
  fi
fi
rm -rf "$TMP_REPO"

echo -n "Codex installer --cleanup --yes removes only owned skills... "
TMP_HOME=$(mktemp -d)
SKILLS_DIR="$TMP_HOME/.codex/skills"
mkdir -p "$SKILLS_DIR"
# Seed four scenarios:
#   1. SEEDED_OWNED         — gopher-ai name + matching content (gopher-ai SKILL.md verbatim)
#                             → MUST be removed.
#   2. SEEDED_NAME_DRIFT    — gopher-ai name + non-matching frontmatter name
#                             → MUST be kept (frontmatter check is the first gate).
#   3. SEEDED_CONTENT_DRIFT — gopher-ai name + matching frontmatter name + DIFFERENT content
#                             → MUST be kept (content fingerprint catches user-authored
#                             skills with generic names like `commit` or `ship`).
#   4. user-custom-skill    — unrelated name
#                             → MUST be kept.
SEEDED_OWNED=""
SEEDED_NAME_DRIFT=""
SEEDED_CONTENT_DRIFT=""
COUNT=0
for skill_dir in "$ROOT_DIR"/plugins/*/skills/*/; do
  skill_name=$(basename "$skill_dir")
  # Skip support directories under skills/ that are not actual skills (e.g.
  # plugins/go-workflow/skills/coverage/ holds shared docs, not a SKILL.md).
  [ -f "$skill_dir/SKILL.md" ] || continue
  COUNT=$((COUNT + 1))
  if [ -z "$SEEDED_OWNED" ]; then
    SEEDED_OWNED="$skill_name"
    mkdir -p "$SKILLS_DIR/$skill_name"
    # Copy verbatim so content matches a current shipped version.
    cp "$skill_dir/SKILL.md" "$SKILLS_DIR/$skill_name/SKILL.md"
  elif [ -z "$SEEDED_NAME_DRIFT" ]; then
    SEEDED_NAME_DRIFT="$skill_name"
    mkdir -p "$SKILLS_DIR/$skill_name"
    printf -- "---\nname: my-personal-%s\ndescription: user override\n---\n\nbody\n" "$skill_name" > "$SKILLS_DIR/$skill_name/SKILL.md"
  elif [ -z "$SEEDED_CONTENT_DRIFT" ]; then
    SEEDED_CONTENT_DRIFT="$skill_name"
    mkdir -p "$SKILLS_DIR/$skill_name"
    # Frontmatter name matches dir name (a user could plausibly write this for
    # a generic name like `commit`), but content is NOT any version we shipped.
    printf -- "---\nname: %s\ndescription: my own custom skill\n---\n\n# My %s\n\nUnrelated body content.\n" "$skill_name" "$skill_name" > "$SKILLS_DIR/$skill_name/SKILL.md"
    break
  fi
done
mkdir -p "$SKILLS_DIR/user-custom-skill"
printf -- "---\nname: user-custom-skill\ndescription: stays\n---\n" > "$SKILLS_DIR/user-custom-skill/SKILL.md"

if ! HOME="$TMP_HOME" bash "$ROOT_DIR/scripts/install-codex.sh" --cleanup --yes >/tmp/gopher-ai-install-cleanup.log 2>&1; then
  echo "FAIL"
  sed -n '1,120p' /tmp/gopher-ai-install-cleanup.log
  ERRORS=$((ERRORS + 1))
elif [ -d "$SKILLS_DIR/$SEEDED_OWNED" ]; then
  echo "FAIL (owned gopher-ai skill not removed: $SEEDED_OWNED)"
  sed -n '1,40p' /tmp/gopher-ai-install-cleanup.log
  ERRORS=$((ERRORS + 1))
elif [ ! -d "$SKILLS_DIR/$SEEDED_NAME_DRIFT" ]; then
  echo "FAIL (cleanup wrongly removed name-drifted user skill: $SEEDED_NAME_DRIFT)"
  ERRORS=$((ERRORS + 1))
elif [ ! -d "$SKILLS_DIR/$SEEDED_CONTENT_DRIFT" ]; then
  echo "FAIL (cleanup wrongly removed content-drifted user skill: $SEEDED_CONTENT_DRIFT)"
  ERRORS=$((ERRORS + 1))
elif [ ! -d "$SKILLS_DIR/user-custom-skill" ]; then
  echo "FAIL (cleanup wrongly removed user-custom-skill)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME"

echo -n "Codex --cleanup without --yes refuses to delete on non-tty... "
TMP_HOME=$(mktemp -d)
SKILLS_DIR="$TMP_HOME/.codex/skills"
mkdir -p "$SKILLS_DIR"
SEEDED_OWNED=""
for skill_dir in "$ROOT_DIR"/plugins/*/skills/*/; do
  skill_name=$(basename "$skill_dir")
  # Skip support directories under skills/ that are not actual skills (e.g.
  # plugins/go-workflow/skills/coverage/ holds shared docs, not a SKILL.md).
  [ -f "$skill_dir/SKILL.md" ] || continue
  SEEDED_OWNED="$skill_name"
  mkdir -p "$SKILLS_DIR/$skill_name"
  # Verbatim copy so content fingerprint check recognizes it as gopher-ai-owned.
  cp "$skill_dir/SKILL.md" "$SKILLS_DIR/$skill_name/SKILL.md"
  break
done
# Pipe </dev/null so stdin is not a tty; expect non-zero exit and skill kept.
if HOME="$TMP_HOME" bash "$ROOT_DIR/scripts/install-codex.sh" --cleanup </dev/null >/tmp/gopher-ai-cleanup-noconfirm.log 2>&1; then
  echo "FAIL (should exit non-zero without --yes on non-tty)"
  ERRORS=$((ERRORS + 1))
elif [ ! -d "$SKILLS_DIR/$SEEDED_OWNED" ]; then
  echo "FAIL (deleted skill without confirmation)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME"

echo -n "install-all.sh fails cleanly when jq is missing... "
# install-all.sh requires jq for every platform now (including Codex --user,
# which reads marketplace.json for the version field). This test verifies the
# script reports a clear "missing jq" error rather than silently misbehaving.
TMP_HOME=$(mktemp -d)
mkdir -p "$TMP_HOME/.codex"
JQ_PATH="$(command -v jq 2>/dev/null || true)"
if [ -n "$JQ_PATH" ]; then
  TMP_BIN=$(mktemp -d)
  # Deliberately exclude jq and gemini from this controlled PATH.
  for cmd in bash sh awk sed grep find mkdir rm cp mktemp printf cat dirname basename tr head tail xargs sleep date wc sha256sum git sort uniq stat ln readlink; do
    cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
    [ -n "$cmd_path" ] && ln -s "$cmd_path" "$TMP_BIN/$cmd"
  done
  ln -s "$TMP_BIN/bash" "$TMP_BIN/codex"
  set +e
  HOME="$TMP_HOME" PATH="$TMP_BIN" bash "$ROOT_DIR/scripts/install-all.sh" --force </dev/null >/tmp/gopher-ai-installall-nojq.log 2>&1
  EXIT=$?
  set -e
  if [ "$EXIT" -eq 0 ]; then
    echo "FAIL (install-all.sh should error when jq is missing)"
    ERRORS=$((ERRORS + 1))
  elif ! grep -q "jq" /tmp/gopher-ai-installall-nojq.log; then
    echo "FAIL (error message did not mention jq)"
    sed -n '1,20p' /tmp/gopher-ai-installall-nojq.log
    ERRORS=$((ERRORS + 1))
  else
    echo "OK"
  fi
  rm -rf "$TMP_BIN"
else
  echo "SKIP (jq not installed locally)"
fi
rm -rf "$TMP_HOME"

echo -n "install-all.sh skips stale Codex state when the CLI is unavailable... "
TMP_HOME=$(mktemp -d)
TMP_BIN=$(mktemp -d)
mkdir -p "$TMP_HOME/.claude" "$TMP_HOME/.codex"
printf '%s\n' 'preserve me' > "$TMP_HOME/.codex/SENTINEL"
for cmd in bash sh awk sed grep find mkdir rm cp mv cmp mktemp printf cat dirname basename tr head tail xargs sleep date wc sha256sum shasum git sort uniq stat ln readlink jq comm touch chmod cut id env true false echo test tar gzip tree; do
  cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
  [ -n "$cmd_path" ] && ln -s "$cmd_path" "$TMP_BIN/$cmd"
done
set +e
HOME="$TMP_HOME" PATH="$TMP_BIN" bash "$ROOT_DIR/scripts/install-all.sh" --force \
  </dev/null >/tmp/gopher-ai-installall-stale-codex.log 2>&1
STALE_CODEX_EXIT=$?
set -e
if [ "$STALE_CODEX_EXIT" -ne 0 ]; then
  echo "FAIL (Claude-only install exited non-zero)"
  sed -n '1,80p' /tmp/gopher-ai-installall-stale-codex.log
  ERRORS=$((ERRORS + 1))
elif ! grep -Fq 'Codex CLI ...... skipped (found ~/.codex/ but no codex executable on PATH)' /tmp/gopher-ai-installall-stale-codex.log; then
  echo "FAIL (stale Codex state warning was missing)"
  ERRORS=$((ERRORS + 1))
elif grep -Fq '=== Codex CLI ===' /tmp/gopher-ai-installall-stale-codex.log; then
  echo "FAIL (Codex installer ran without a Codex executable)"
  ERRORS=$((ERRORS + 1))
elif ! grep -Fq 'Done! Installed for: Claude Code' /tmp/gopher-ai-installall-stale-codex.log; then
  echo "FAIL (Claude-only completion summary was missing)"
  ERRORS=$((ERRORS + 1))
elif [ "$(cat "$TMP_HOME/.codex/SENTINEL")" != 'preserve me' ]; then
  echo "FAIL (stale Codex state was modified)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME" "$TMP_BIN"

echo -n "install-all.sh enters Codex install for a PATH executable and propagates failure... "
TMP_HOME=$(mktemp -d)
TMP_BIN=$(mktemp -d)
mkdir -p "$TMP_HOME/.codex"
printf '%s\n' '#!/missing/codex-interpreter' > "$TMP_BIN/codex"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$TMP_BIN/gemini"
printf '%s\n' '#!/bin/sh' 'exit 1' > "$TMP_BIN/opencode"
chmod +x "$TMP_BIN/codex" "$TMP_BIN/gemini" "$TMP_BIN/opencode"
set +e
HOME="$TMP_HOME" XDG_CONFIG_HOME="$TMP_HOME/.config" PATH="$TMP_BIN:$PATH" bash "$ROOT_DIR/scripts/install-all.sh" --force \
  </dev/null >/tmp/gopher-ai-installall-unlaunchable-codex.log 2>&1
UNLAUNCHABLE_CODEX_EXIT=$?
set -e
if [ "$UNLAUNCHABLE_CODEX_EXIT" -eq 0 ]; then
  echo "FAIL (Codex installer failure was hidden)"
  ERRORS=$((ERRORS + 1))
elif ! grep -Fq 'Codex CLI ...... found — will install global plugins to ~/.codex/plugins/' /tmp/gopher-ai-installall-unlaunchable-codex.log; then
  echo "FAIL (PATH Codex executable was not detected)"
  ERRORS=$((ERRORS + 1))
elif ! grep -Fq '=== Codex CLI ===' /tmp/gopher-ai-installall-unlaunchable-codex.log; then
  echo "FAIL (Codex installer path was not entered)"
  ERRORS=$((ERRORS + 1))
elif ! grep -Fq "error: installed Codex CLI does not support 'codex plugin add'." /tmp/gopher-ai-installall-unlaunchable-codex.log; then
  echo "FAIL (Codex installer failure was not actionable)"
  sed -n '1,80p' /tmp/gopher-ai-installall-unlaunchable-codex.log
  ERRORS=$((ERRORS + 1))
elif grep -Fq 'Done! Installed for:' /tmp/gopher-ai-installall-unlaunchable-codex.log; then
  echo "FAIL (false success summary was printed)"
  ERRORS=$((ERRORS + 1))
elif ! grep -Fq 'Done with failures: Codex CLI' /tmp/gopher-ai-installall-unlaunchable-codex.log; then
  echo "FAIL (Codex failure was not summarized)"
  sed -n '1,80p' /tmp/gopher-ai-installall-unlaunchable-codex.log
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$TMP_HOME/.config/opencode/gopher-ai/manifest.txt" ] ||
     [ ! -f "$TMP_HOME/.config/opencode/commands/go-dev/verify.md" ]; then
  echo "FAIL (OpenCode install did not run after the Codex failure)"
  sed -n '1,80p' /tmp/gopher-ai-installall-unlaunchable-codex.log
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME" "$TMP_BIN"

echo -n "install-all.sh reports a Gemini extension failure... "
TMP_HOME=$(mktemp -d)
TMP_BIN=$(mktemp -d)
for cmd in bash sh awk sed grep find mkdir rm cp mv cmp mktemp printf cat dirname basename tr head tail xargs sleep date wc sha256sum shasum git sort uniq stat ln readlink jq comm touch chmod cut id env true false echo test tar gzip tree python3 rg ruby; do
  cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
  [ -n "$cmd_path" ] && ln -s "$cmd_path" "$TMP_BIN/$cmd"
done
printf '%s\n' '#!/bin/sh' 'if [ "$2" = install ]; then echo "simulated failure" >&2; exit 1; fi' 'exit 0' > "$TMP_BIN/gemini"
chmod +x "$TMP_BIN/gemini"
set +e
HOME="$TMP_HOME" XDG_CONFIG_HOME="$TMP_HOME/.config" PATH="$TMP_BIN" bash "$ROOT_DIR/scripts/install-all.sh" --force \
  </dev/null >/tmp/gopher-ai-installall-gemini-failure.log 2>&1
GEMINI_FAILURE_EXIT=$?
set -e
if [ "$GEMINI_FAILURE_EXIT" -eq 0 ]; then
  echo "FAIL (Gemini failure exited zero)"
  sed -n '1,80p' /tmp/gopher-ai-installall-gemini-failure.log
  ERRORS=$((ERRORS + 1))
elif ! grep -Fq 'Done with failures: Gemini CLI' /tmp/gopher-ai-installall-gemini-failure.log; then
  echo "FAIL (Gemini failure was not summarized)"
  sed -n '1,80p' /tmp/gopher-ai-installall-gemini-failure.log
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME" "$TMP_BIN"

echo -n "install-all.sh reports stale Codex state before no-platform exit... "
TMP_HOME=$(mktemp -d)
TMP_BIN=$(mktemp -d)
mkdir -p "$TMP_HOME/.codex"
printf '%s\n' 'preserve me' > "$TMP_HOME/.codex/SENTINEL"
cp "$TMP_HOME/.codex/SENTINEL" "$TMP_HOME/SENTINEL.expected"
for cmd in bash sh awk sed grep find mkdir rm cp mv cmp mktemp printf cat dirname basename tr head tail xargs sleep date wc sha256sum shasum git sort uniq stat ln readlink jq comm touch chmod cut id env true false echo test tar gzip tree; do
  cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
  [ -n "$cmd_path" ] && ln -s "$cmd_path" "$TMP_BIN/$cmd"
done
set +e
HOME="$TMP_HOME" PATH="$TMP_BIN" bash "$ROOT_DIR/scripts/install-all.sh" --force \
  </dev/null >/tmp/gopher-ai-installall-stale-codex-only.log 2>&1
STALE_CODEX_ONLY_EXIT=$?
set -e
if [ "$STALE_CODEX_ONLY_EXIT" -eq 0 ]; then
  echo "FAIL (stale Codex-only install should exit non-zero)"
  ERRORS=$((ERRORS + 1))
elif ! grep -Fq 'Codex CLI ...... skipped (found ~/.codex/ but no codex executable on PATH)' /tmp/gopher-ai-installall-stale-codex-only.log; then
  echo "FAIL (stale Codex state warning was missing before exit)"
  ERRORS=$((ERRORS + 1))
elif grep -Fq '=== Codex CLI ===' /tmp/gopher-ai-installall-stale-codex-only.log; then
  echo "FAIL (Codex installer ran without a Codex executable)"
  ERRORS=$((ERRORS + 1))
elif ! grep -Fq 'No supported platforms detected.' /tmp/gopher-ai-installall-stale-codex-only.log; then
  echo "FAIL (no-supported-platform message was missing)"
  ERRORS=$((ERRORS + 1))
elif ! cmp -s "$TMP_HOME/.codex/SENTINEL" "$TMP_HOME/SENTINEL.expected"; then
  echo "FAIL (stale Codex state was modified)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME" "$TMP_BIN"

echo -n "Codex --cleanup works without jq installed... "
TMP_HOME=$(mktemp -d)
SKILLS_DIR="$TMP_HOME/.codex/skills"
mkdir -p "$SKILLS_DIR"
# Hide jq via a PATH that excludes it. We deliberately keep core utilities by
# pointing PATH at the original location minus jq's directory.
JQ_PATH="$(command -v jq 2>/dev/null || true)"
if [ -n "$JQ_PATH" ]; then
  TMP_BIN=$(mktemp -d)
  for cmd in bash sh awk sed grep find mkdir rm cp mktemp printf cat dirname basename tr head tail xargs sleep date wc sha256sum shasum git sort uniq stat ln readlink cut mv; do
    cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
    [ -n "$cmd_path" ] && ln -s "$cmd_path" "$TMP_BIN/$cmd"
  done
  if HOME="$TMP_HOME" PATH="$TMP_BIN" bash "$ROOT_DIR/scripts/install-codex.sh" --cleanup --yes >/tmp/gopher-ai-cleanup-nojq.log 2>&1; then
    echo "OK"
  else
    echo "FAIL (cleanup should not require jq)"
    sed -n '1,40p' /tmp/gopher-ai-cleanup-nojq.log
    ERRORS=$((ERRORS + 1))
  fi
  rm -rf "$TMP_BIN"
else
  echo "SKIP (jq not installed locally)"
fi
rm -rf "$TMP_HOME"

echo -n "Codex --cleanup works in bootstrap mode (no .git, manifest only)... "
# Reproduces Cory's failure: install via curl one-liner pulls a tarball with
# no .git/. The skill content is from an OLD shipped version (pre-trim).
# Without the manifest, current-source-hash check would fail; with the
# manifest, the cleanup correctly identifies and removes the legacy install.
TMP_HOME=$(mktemp -d)
TMP_FAKE_ROOT=$(mktemp -d)
SKILLS_DIR="$TMP_HOME/.codex/skills"
mkdir -p "$SKILLS_DIR"
# Build a fake bootstrap root (mirrors what curl|tar produces): plugins/, scripts/,
# and the manifest, but NO .git/.
mkdir -p "$TMP_FAKE_ROOT/plugins" "$TMP_FAKE_ROOT/scripts"
cp -R "$ROOT_DIR/plugins"/. "$TMP_FAKE_ROOT/plugins/"
cp "$ROOT_DIR/scripts/install-codex.sh" "$TMP_FAKE_ROOT/scripts/"
cp "$ROOT_DIR/scripts/build-universal.sh" "$TMP_FAKE_ROOT/scripts/" 2>/dev/null || true
cp "$ROOT_DIR/scripts/legacy-skill-hashes.txt" "$TMP_FAKE_ROOT/scripts/"
SEEDED_OWNED=""
# Pick a hash from the manifest that is NOT the current SKILL.md content for
# any skill — that simulates a stale install. We do this by finding a skill
# whose manifest entry differs from the current file hash.
for skill_dir in "$ROOT_DIR"/plugins/*/skills/*/; do
  skill_name=$(basename "$skill_dir")
  # Skip support directories under skills/ that are not actual skills (e.g.
  # plugins/go-workflow/skills/coverage/ holds shared docs, not a SKILL.md).
  [ -f "$skill_dir/SKILL.md" ] || continue
  CURRENT_HASH=$(sha256sum "$skill_dir/SKILL.md" | awk '{print $1}')
  # Find a manifest entry for THIS skill whose hash differs from current — a
  # historical version of the same skill. Per-skill scoping matters: with the
  # manifest format `<hash> <skill_name>`, the cleanup only accepts a hash if
  # both fields match, so picking a hash from a different skill wouldn't
  # exercise the bootstrap-mode lookup correctly.
  HISTORICAL_HASH=$(awk -v cur="$CURRENT_HASH" -v sn="$skill_name" '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*$/ { next }
    $1 != cur && $2 == sn { print $1; exit }
  ' "$ROOT_DIR/scripts/legacy-skill-hashes.txt")
  [ -n "$HISTORICAL_HASH" ] || continue
  # Find a blob with this hash from git history and reconstruct it as a stale install.
  # Drain git rev-list after finding the first match to avoid SIGPIPE under pipefail.
  STALE_BLOB=$(cd "$ROOT_DIR" && git rev-list --objects HEAD 2>/dev/null \
    | awk '$2 ~ "^plugins/[^/]+/skills/[^/]+/SKILL[.]md$" {print $1, $2}' \
    | (
        found_blob=""
        while read -r blob path; do
          [ -z "$found_blob" ] || continue
          h=$(git cat-file blob "$blob" 2>/dev/null | sha256sum | awk '{print $1}')
          if [ "$h" = "$HISTORICAL_HASH" ] && [ "$(basename "$(dirname "$path")")" = "$skill_name" ]; then
            found_blob="$blob"
          fi
        done
        [ -z "$found_blob" ] || echo "$found_blob"
      ))
  if [ -n "$STALE_BLOB" ]; then
    SEEDED_OWNED="$skill_name"
    mkdir -p "$SKILLS_DIR/$skill_name"
    (cd "$ROOT_DIR" && git cat-file blob "$STALE_BLOB") > "$SKILLS_DIR/$skill_name/SKILL.md"
    break
  fi
done
if [ -z "$SEEDED_OWNED" ]; then
  echo "SKIP (no historical-but-not-current SKILL.md found in manifest)"
else
  if ! HOME="$TMP_HOME" bash "$TMP_FAKE_ROOT/scripts/install-codex.sh" --cleanup --yes >/tmp/gopher-ai-bootstrap-cleanup.log 2>&1; then
    echo "FAIL"
    sed -n '1,40p' /tmp/gopher-ai-bootstrap-cleanup.log
    ERRORS=$((ERRORS + 1))
  elif [ -d "$SKILLS_DIR/$SEEDED_OWNED" ]; then
    echo "FAIL (stale gopher-ai skill not removed in bootstrap mode: $SEEDED_OWNED)"
    sed -n '1,40p' /tmp/gopher-ai-bootstrap-cleanup.log
    ERRORS=$((ERRORS + 1))
  else
    echo "OK"
  fi
fi
rm -rf "$TMP_HOME" "$TMP_FAKE_ROOT"

echo -n "Gemini agent files have valid YAML frontmatter... "
AGENT_ERRORS=""
for f in "$ROOT_DIR"/plugins/*/agents/*.md; do
  [ -f "$f" ] || continue
  if [ "$(head -n 1 "$f")" != "---" ]; then
    AGENT_ERRORS="$AGENT_ERRORS $f(no-opening)"
    continue
  fi
  # Frontmatter must be a closed YAML block with a `name:` line inside it.
  # Require at least two `---` markers AND a `name:` line that appears within
  # the first block (between the opening and closing delimiter).
  if ! awk '
    /^---$/ { c++; next }
    c == 1 && /^name:[[:space:]]/ { found = 1 }
    END { exit (found && c >= 2) ? 0 : 1 }
  ' "$f"; then
    AGENT_ERRORS="$AGENT_ERRORS $f(invalid-frontmatter)"
  fi
done
if [ -n "$AGENT_ERRORS" ]; then
  echo "FAIL:$AGENT_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "legacy-skill-hashes.txt matches squash-merge history exactly... "
if OUTPUT=$("$ROOT_DIR/scripts/regen-legacy-hashes.sh" --check 2>&1); then
  echo "OK"
else
  echo "FAIL"
  printf '%s\n' "$OUTPUT" | sed -n '1,12p'
  ERRORS=$((ERRORS + 1))
fi

if ! /bin/bash "$ROOT_DIR/scripts/test-regen-legacy-hashes.sh"; then
  ERRORS=$((ERRORS + 1))
fi

# Regression test for #146 review finding: setting GOPHER_AI_ARCHIVE_URL must
# bypass the git-clone preference so callers can test PR tarballs / mirrors.
# This test runs install-codex.sh from a path WITHOUT scripts/build-universal.sh
# (so bootstrap_repo() runs), points GOPHER_AI_ARCHIVE_URL at a local tarball,
# and asserts the script logs "Bootstrap source: curl <archive>" — proving the
# archive path ran rather than the default git-clone path.
BOOTSTRAP_SENTINEL_DETENT_DIR_EXISTED=false
BOOTSTRAP_SENTINEL_TMP_DIR_EXISTED=false
if [ -d "$ROOT_DIR/.detent" ]; then
  BOOTSTRAP_SENTINEL_DETENT_DIR_EXISTED=true
fi
if [ -d "$ROOT_DIR/.detent/tmp" ]; then
  BOOTSTRAP_SENTINEL_TMP_DIR_EXISTED=true
fi
mkdir -p "$ROOT_DIR/.detent/tmp"
BOOTSTRAP_TEMP_BASE="${TMPDIR:-${TMP:-${TEMP:-$ROOT_DIR/.detent/tmp}}}"
BOOTSTRAP_TEMP_BASE="${BOOTSTRAP_TEMP_BASE%/}"
BOOTSTRAP_TEMP_ROOT=$(mktemp -d "$BOOTSTRAP_TEMP_BASE/gopher-ai-bootstrap-archive.XXXXXX")
TMP_HOME="$BOOTSTRAP_TEMP_ROOT/home"
TMP_SCRIPT_DIR="$BOOTSTRAP_TEMP_ROOT/script"
TMP_ARCHIVE_DIR="$BOOTSTRAP_TEMP_ROOT/archive"
BOOTSTRAP_ARCHIVE_SENTINEL="gopher-ai-bootstrap-archive-sentinel.${BOOTSTRAP_TEMP_ROOT##*/}"
mkdir -p "$TMP_HOME" "$TMP_SCRIPT_DIR" "$TMP_ARCHIVE_DIR"
printf '%s\n' 'must not be archived' > "$ROOT_DIR/.detent/tmp/$BOOTSTRAP_ARCHIVE_SENTINEL"
cp "$ROOT_DIR/scripts/install-codex.sh" "$TMP_SCRIPT_DIR/install-codex.sh"
git -C "$ROOT_DIR" archive --format=tar --prefix=gopher-ai-main/ --output="$BOOTSTRAP_TEMP_ROOT/source.tar" HEAD
tar -xf "$BOOTSTRAP_TEMP_ROOT/source.tar" -C "$TMP_ARCHIVE_DIR"
tar -czf "$TMP_ARCHIVE_DIR/gopher-ai-main.tar.gz" -C "$TMP_ARCHIVE_DIR" gopher-ai-main
BOOTSTRAP_ARCHIVE_MEMBERS=$(tar -tzf "$TMP_ARCHIVE_DIR/gopher-ai-main.tar.gz")
BOOTSTRAP_ARCHIVE_ERRORS=""
if [ -e "$TMP_ARCHIVE_DIR/gopher-ai-main/.detent/tmp/$BOOTSTRAP_ARCHIVE_SENTINEL" ]; then
  BOOTSTRAP_ARCHIVE_ERRORS="$BOOTSTRAP_ARCHIVE_ERRORS\n  staged source contains .detent/tmp/$BOOTSTRAP_ARCHIVE_SENTINEL"
fi
if printf '%s\n' "$BOOTSTRAP_ARCHIVE_MEMBERS" | awk -v sentinel="$BOOTSTRAP_ARCHIVE_SENTINEL" '$0 == "gopher-ai-main/.detent/tmp/" sentinel { found=1 } END { exit found ? 0 : 1 }'; then
  BOOTSTRAP_ARCHIVE_ERRORS="$BOOTSTRAP_ARCHIVE_ERRORS\n  tarball contains .detent/tmp/$BOOTSTRAP_ARCHIVE_SENTINEL"
fi
BOOTSTRAP_ARCHIVE_PREFIX_ERRORS=$(printf '%s\n' "$BOOTSTRAP_ARCHIVE_MEMBERS" | awk '$0 !~ /^gopher-ai-main\// || $0 ~ /^gopher-ai-main\/gopher-ai-main\// { print }')
if [ -n "$BOOTSTRAP_ARCHIVE_PREFIX_ERRORS" ]; then
  BOOTSTRAP_ARCHIVE_ERRORS="$BOOTSTRAP_ARCHIVE_ERRORS\n  tarball does not have exactly one gopher-ai-main/ prefix"
fi
echo -n "Bootstrap archive excludes workspace temp fixtures... "
if [ -n "$BOOTSTRAP_ARCHIVE_ERRORS" ]; then
  echo "FAIL"
  printf '%b\n' "$BOOTSTRAP_ARCHIVE_ERRORS"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
mkdir -p "$TMP_HOME/.codex/skills"
LOG_FILE="$BOOTSTRAP_TEMP_ROOT/install.log"
echo -n "Bootstrap honors GOPHER_AI_ARCHIVE_URL override... "
if HOME="$TMP_HOME" GOPHER_AI_ARCHIVE_URL="file://$TMP_ARCHIVE_DIR/gopher-ai-main.tar.gz" \
   bash "$TMP_SCRIPT_DIR/install-codex.sh" --cleanup --yes >"$LOG_FILE" 2>&1; then
  # Strict assertion: the bootstrap log line must show the archive path was used,
  # NOT the git-clone path. This guards against the regression from #146 round 1.
  if grep -q "Bootstrap source: curl file://$TMP_ARCHIVE_DIR/gopher-ai-main.tar.gz" "$LOG_FILE"; then
    echo "OK"
  elif grep -q "Bootstrap source: git clone" "$LOG_FILE"; then
    echo "FAIL (bootstrap silently cloned default repo, ignoring GOPHER_AI_ARCHIVE_URL)"
    sed -n '1,30p' "$LOG_FILE"
    ERRORS=$((ERRORS + 1))
  else
    echo "FAIL (no Bootstrap source log line found — install-codex.sh may have lost the trace echo)"
    sed -n '1,30p' "$LOG_FILE"
    ERRORS=$((ERRORS + 1))
  fi
else
  echo "FAIL (script exited non-zero with archive URL override)"
  sed -n '1,30p' "$LOG_FILE"
  ERRORS=$((ERRORS + 1))
fi
rm -f "$ROOT_DIR/.detent/tmp/$BOOTSTRAP_ARCHIVE_SENTINEL"
rm -rf "$BOOTSTRAP_TEMP_ROOT"
if [ "$BOOTSTRAP_SENTINEL_TMP_DIR_EXISTED" = false ]; then
  rmdir "$ROOT_DIR/.detent/tmp" 2>/dev/null || true
fi
if [ "$BOOTSTRAP_SENTINEL_DETENT_DIR_EXISTED" = false ]; then
  rmdir "$ROOT_DIR/.detent" 2>/dev/null || true
fi

echo -n "SessionStart hook auto-cleans legacy Codex skills... "
TMP_HOME=$(mktemp -d)
TMP_PLUGIN=$(mktemp -d)/go-workflow
mkdir -p "$TMP_HOME/.codex/skills" "$TMP_PLUGIN/hooks" "$TMP_PLUGIN/.claude-plugin"
cp "$ROOT_DIR/plugins/go-workflow/hooks/codex-cleanup-on-start.sh" "$TMP_PLUGIN/hooks/"
cp "$ROOT_DIR/plugins/go-workflow/hooks/legacy-skill-hashes.txt" "$TMP_PLUGIN/hooks/"
cp "$ROOT_DIR/plugins/go-workflow/.claude-plugin/plugin.json" "$TMP_PLUGIN/.claude-plugin/"
SEEDED_OWNED=""
for skill_dir in "$ROOT_DIR"/plugins/*/skills/*/; do
  [ -f "$skill_dir/SKILL.md" ] || continue
  skill_name=$(basename "$skill_dir")
  SEEDED_OWNED="$skill_name"
  mkdir -p "$TMP_HOME/.codex/skills/$skill_name"
  cp "$skill_dir/SKILL.md" "$TMP_HOME/.codex/skills/$skill_name/SKILL.md"
  break
done
mkdir -p "$TMP_HOME/.codex/skills/user-custom-skill"
printf -- "---\nname: user-custom-skill\ndescription: stays\n---\n" > "$TMP_HOME/.codex/skills/user-custom-skill/SKILL.md"

CLAUDE_PLUGIN_ROOT="$TMP_PLUGIN" HOME="$TMP_HOME" run_hook "$HOOK_LOG_DIR/gopher-ai-hook-1.log" "$TMP_PLUGIN/hooks/codex-cleanup-on-start.sh"
HOOK_EXIT=$?
if [ "$HOOK_EXIT" -ne 0 ]; then
  echo "FAIL (hook exited $HOOK_EXIT)"
  cat "$HOOK_LOG_DIR/gopher-ai-hook-1.log"
  ERRORS=$((ERRORS + 1))
elif [ -d "$TMP_HOME/.codex/skills/$SEEDED_OWNED" ]; then
  echo "FAIL (owned skill not removed: $SEEDED_OWNED)"
  cat "$HOOK_LOG_DIR/gopher-ai-hook-1.log"
  ERRORS=$((ERRORS + 1))
elif [ ! -d "$TMP_HOME/.codex/skills/user-custom-skill" ]; then
  echo "FAIL (cleanup wrongly removed user-custom-skill)"
  ERRORS=$((ERRORS + 1))
elif ! ls "$TMP_HOME/.codex/.gopher-ai-cleanup-"* >/dev/null 2>&1; then
  echo "FAIL (marker file not written)"
  ERRORS=$((ERRORS + 1))
elif ! grep -q "🧹 gopher-ai: removed" "$HOOK_LOG_DIR/gopher-ai-hook-1.log"; then
  echo "FAIL (no summary printed to stderr)"
  cat "$HOOK_LOG_DIR/gopher-ai-hook-1.log"
  ERRORS=$((ERRORS + 1))
else
  # Re-run: marker should gate; second run must produce no output and not re-scan.
  CLAUDE_PLUGIN_ROOT="$TMP_PLUGIN" HOME="$TMP_HOME" run_hook "$HOOK_LOG_DIR/gopher-ai-hook-2.log" "$TMP_PLUGIN/hooks/codex-cleanup-on-start.sh"
  if [ -s "$HOOK_LOG_DIR/gopher-ai-hook-2.log" ]; then
    echo "FAIL (second run was not gated by marker — output produced)"
    cat "$HOOK_LOG_DIR/gopher-ai-hook-2.log"
    ERRORS=$((ERRORS + 1))
  else
    echo "OK"
  fi
fi
rm -rf "$TMP_HOME" "$(dirname "$TMP_PLUGIN")"

echo -n "SessionStart hook is silent on clean ~/.codex/skills/... "
TMP_HOME=$(mktemp -d)
mkdir -p "$TMP_HOME/.codex/skills"
mkdir -p "$TMP_HOME/.codex/skills/user-custom-skill"
printf -- "---\nname: user-custom-skill\ndescription: stays\n---\n" > "$TMP_HOME/.codex/skills/user-custom-skill/SKILL.md"
CLAUDE_PLUGIN_ROOT="$ROOT_DIR/plugins/go-workflow" HOME="$TMP_HOME" \
  run_hook "$HOOK_LOG_DIR/gopher-ai-hook-clean.log" "$ROOT_DIR/plugins/go-workflow/hooks/codex-cleanup-on-start.sh"
if [ ! -d "$TMP_HOME/.codex/skills/user-custom-skill" ]; then
  echo "FAIL (cleanup wrongly removed user-custom-skill)"
  ERRORS=$((ERRORS + 1))
elif [ -s "$HOOK_LOG_DIR/gopher-ai-hook-clean.log" ]; then
  echo "FAIL (hook printed output when there was nothing to clean)"
  cat "$HOOK_LOG_DIR/gopher-ai-hook-clean.log"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME"

echo -n "SessionStart hook works with shasum fallback (no sha256sum)... "
# Stock macOS doesn't have sha256sum — only shasum. This test simulates that
# environment by hiding sha256sum from PATH and verifying cleanup still works.
SHASUM_CALLER_PATH="$PATH"
TMP_HOME=$(mktemp -d)
TMP_PLUGIN=$(mktemp -d)/go-workflow
mkdir -p "$TMP_HOME/.codex/skills" "$TMP_PLUGIN/hooks" "$TMP_PLUGIN/.claude-plugin"
cp "$ROOT_DIR/plugins/go-workflow/hooks/codex-cleanup-on-start.sh" "$TMP_PLUGIN/hooks/"
cp "$ROOT_DIR/plugins/go-workflow/hooks/legacy-skill-hashes.txt" "$TMP_PLUGIN/hooks/"
cp "$ROOT_DIR/plugins/go-workflow/.claude-plugin/plugin.json" "$TMP_PLUGIN/.claude-plugin/"
SEEDED_OWNED=""
for skill_dir in "$ROOT_DIR"/plugins/*/skills/*/; do
  [ -f "$skill_dir/SKILL.md" ] || continue
  skill_name=$(basename "$skill_dir")
  SEEDED_OWNED="$skill_name"
  mkdir -p "$TMP_HOME/.codex/skills/$skill_name"
  cp "$skill_dir/SKILL.md" "$TMP_HOME/.codex/skills/$skill_name/SKILL.md"
  break
done
# Build a controlled PATH that has shasum and openssl available, but NOT sha256sum.
# This simulates stock macOS.
SHASUM_PATH="$(command -v shasum 2>/dev/null || true)"
if [ -z "$SHASUM_PATH" ]; then
  echo "SKIP (shasum not installed locally — cannot simulate macOS)"
else
  TMP_BIN=$(mktemp -d)
  for cmd in bash sh awk sed grep find mkdir rm cp mktemp printf cat dirname basename tr head tail sort uniq stat shasum; do
    cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
    [ -n "$cmd_path" ] && ln -s "$cmd_path" "$TMP_BIN/$cmd"
  done
  # Deliberately do NOT link sha256sum.
  if CLAUDE_PLUGIN_ROOT="$TMP_PLUGIN" HOME="$TMP_HOME" PATH="$TMP_BIN" \
     run_hook "$HOOK_LOG_DIR/gopher-ai-hook-shasum.log" "$TMP_PLUGIN/hooks/codex-cleanup-on-start.sh"; then
    if [ -d "$TMP_HOME/.codex/skills/$SEEDED_OWNED" ]; then
      echo "FAIL (skill not removed when only shasum is available)"
      cat "$HOOK_LOG_DIR/gopher-ai-hook-shasum.log"
      ERRORS=$((ERRORS + 1))
    else
      echo "OK"
    fi
  else
    echo "FAIL (hook errored without sha256sum)"
    cat "$HOOK_LOG_DIR/gopher-ai-hook-shasum.log"
    ERRORS=$((ERRORS + 1))
  fi
  rm -rf "$TMP_BIN"
fi
PATH="$SHASUM_CALLER_PATH"
rm -rf "$TMP_HOME" "$(dirname "$TMP_PLUGIN")"

echo -n "regen-legacy-hashes.sh refuses to run on a shallow clone... "
TMP_REPO=$(mktemp -d)
# Make a real shallow clone — --no-local disables git's local-clone optimization
# that would otherwise hardlink the full object database and ignore --depth.
if git clone --depth=1 --no-local --quiet "$ROOT_DIR" "$TMP_REPO/repo" 2>/dev/null; then
  # Use the working-tree version of regen-legacy-hashes.sh (so the test sees
  # uncommitted edits) but execute it against the shallow clone.
  cp "$ROOT_DIR/scripts/regen-legacy-hashes.sh" "$TMP_REPO/repo/scripts/regen-legacy-hashes.sh"
  if ! bash "$TMP_REPO/repo/scripts/regen-legacy-hashes.sh" >/tmp/gopher-ai-shallow.log 2>&1; then
    if grep -q -i "shallow" /tmp/gopher-ai-shallow.log; then
      echo "OK"
    else
      echo "FAIL (exited non-zero but didn't mention shallow)"
      sed -n '1,15p' /tmp/gopher-ai-shallow.log
      ERRORS=$((ERRORS + 1))
    fi
  else
    echo "FAIL (regen succeeded on shallow clone — should have refused)"
    ERRORS=$((ERRORS + 1))
  fi
else
  echo "SKIP (could not create shallow test clone)"
fi
rm -rf "$TMP_REPO"

echo -n "squash-hash absence check fails closed without checker... "
set +e
line_absence_status gopher-ai-missing-checker "example" "$MARKETPLACE" >/dev/null 2>&1
MISSING_CHECKER_STATUS=$?
set -e
if [ "$MISSING_CHECKER_STATUS" -eq 2 ]; then
  echo "OK"
else
  echo "FAIL (missing checker returned $MISSING_CHECKER_STATUS instead of 2)"
  ERRORS=$((ERRORS + 1))
fi

echo -n "regen-legacy-hashes.sh excludes squash-discarded skill blobs... "
FIXTURE_TMP_BASE="${TMPDIR:-${TMP:-${TEMP:-/tmp}}}"
case "$FIXTURE_TMP_BASE/" in
  "$ROOT_DIR/"*)
    export GIT_CEILING_DIRECTORIES="$FIXTURE_TMP_BASE${GIT_CEILING_DIRECTORIES:+:$GIT_CEILING_DIRECTORIES}"
    ;;
esac
TMP_REPO=$(/usr/bin/mktemp -d "${FIXTURE_TMP_BASE%/}/gopher-ai-squash-hashes.XXXXXX")
FIXTURE_REPO="$TMP_REPO/repo"
mkdir -p \
  "$FIXTURE_REPO/scripts" \
  "$FIXTURE_REPO/plugins/example/skills/example" \
  "$FIXTURE_REPO/plugins/go-workflow/hooks"
cp "$ROOT_DIR/scripts/regen-legacy-hashes.sh" "$FIXTURE_REPO/scripts/"
git -C "$FIXTURE_REPO" init -q -b main
git -C "$FIXTURE_REPO" config user.email test@example.com
git -C "$FIXTURE_REPO" config user.name "Installation Test"
printf '%s\n' 'base version' > "$FIXTURE_REPO/plugins/example/skills/example/SKILL.md"
git -C "$FIXTURE_REPO" add .
git -C "$FIXTURE_REPO" commit -qm "base"
git -C "$FIXTURE_REPO" switch -qc feature
printf '%s\n' 'intermediate version' > "$FIXTURE_REPO/plugins/example/skills/example/SKILL.md"
INTERMEDIATE_HASH=$(sha256sum "$FIXTURE_REPO/plugins/example/skills/example/SKILL.md" | awk '{print $1}')
git -C "$FIXTURE_REPO" commit -qam "intermediate"
printf '%s\n' 'final version' > "$FIXTURE_REPO/plugins/example/skills/example/SKILL.md"
git -C "$FIXTURE_REPO" commit -qam "final"
if ! "$FIXTURE_REPO/scripts/regen-legacy-hashes.sh" --base-ref main >/dev/null 2>&1; then
  echo "FAIL (regen failed for feature branch)"
  ERRORS=$((ERRORS + 1))
else
  HASH_ABSENCE_STATUS=0
  line_absence_status grep "${INTERMEDIATE_HASH} example" \
    "$FIXTURE_REPO/scripts/legacy-skill-hashes.txt" || HASH_ABSENCE_STATUS=$?
  if [ "$HASH_ABSENCE_STATUS" -eq 1 ]; then
    echo "FAIL (manifest included an intermediate branch-only skill hash)"
    ERRORS=$((ERRORS + 1))
  elif [ "$HASH_ABSENCE_STATUS" -ne 0 ]; then
    echo "FAIL (could not verify the intermediate branch-only skill hash was absent)"
    ERRORS=$((ERRORS + 1))
  else
    git -C "$FIXTURE_REPO" add scripts/legacy-skill-hashes.txt plugins/go-workflow/hooks/legacy-skill-hashes.txt
    git -C "$FIXTURE_REPO" commit -qm "manifest"
    git -C "$FIXTURE_REPO" switch -q main
    git -C "$FIXTURE_REPO" merge --squash -q feature >/dev/null 2>&1
    git -C "$FIXTURE_REPO" commit -qm "squash feature"
    if "$FIXTURE_REPO/scripts/regen-legacy-hashes.sh" --check >/dev/null 2>&1; then
      echo "OK"
    else
      echo "FAIL (feature manifest did not match the squash result)"
      ERRORS=$((ERRORS + 1))
    fi
  fi
fi
rm -rf "$TMP_REPO"

echo -n "SessionStart hook short-circuits when ~/.codex/ missing... "
TMP_HOME=$(mktemp -d)
# No ~/.codex/ at all — hook must exit 0 silently.
CLAUDE_PLUGIN_ROOT="$ROOT_DIR/plugins/go-workflow" HOME="$TMP_HOME" \
  run_hook "$HOOK_LOG_DIR/gopher-ai-hook-nocodex.log" "$ROOT_DIR/plugins/go-workflow/hooks/codex-cleanup-on-start.sh"
HOOK_EXIT=$?
if [ "$HOOK_EXIT" -ne 0 ]; then
  echo "FAIL (hook should exit 0 on no ~/.codex/)"
  ERRORS=$((ERRORS + 1))
elif [ -s "$HOOK_LOG_DIR/gopher-ai-hook-nocodex.log" ]; then
  echo "FAIL (hook printed output when ~/.codex/ was missing)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME"

echo -n "Plugin-side manifest is in sync with scripts/ copy... "
if ! diff -q "$ROOT_DIR/scripts/legacy-skill-hashes.txt" "$ROOT_DIR/plugins/go-workflow/hooks/legacy-skill-hashes.txt" >/dev/null 2>&1; then
  echo "FAIL (run scripts/regen-legacy-hashes.sh)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Plugin refresh updates a develop-only clone and retains superseded version roots... "
REFRESH_HOME=$(mktemp -d)
REFRESH_MARKETPLACE="$REFRESH_HOME/.claude/plugins/marketplaces/gopher-ai"
REFRESH_REMOTE="$REFRESH_HOME/gopher-ai.git"
REFRESH_CACHE="$REFRESH_HOME/.claude/plugins/cache/gopher-ai/go-workflow"
REFRESH_VERSION=$(jq -r '.version' "$ROOT_DIR/plugins/go-workflow/.claude-plugin/plugin.json")
mkdir -p \
  "$REFRESH_MARKETPLACE/plugins" \
  "$REFRESH_CACHE/1.7.5" \
  "$REFRESH_CACHE/$REFRESH_VERSION"
cp -R "$ROOT_DIR/plugins/go-workflow" "$REFRESH_MARKETPLACE/plugins/"
printf '%s\n' 'active session' > "$REFRESH_CACHE/1.7.5/ACTIVE_SESSION"
printf '%s\n' 'current session' > "$REFRESH_CACHE/$REFRESH_VERSION/ACTIVE_SESSION"
git -C "$REFRESH_MARKETPLACE" init -q -b main
git -C "$REFRESH_MARKETPLACE" config user.name "Refresh Tests"
git -C "$REFRESH_MARKETPLACE" config user.email "refresh@example.com"
git -C "$REFRESH_MARKETPLACE" add .
git -C "$REFRESH_MARKETPLACE" commit -qm "test: initialize refresh fixture"
git init -q --bare "$REFRESH_REMOTE"
git -C "$REFRESH_MARKETPLACE" remote add origin "$REFRESH_REMOTE"
git -C "$REFRESH_MARKETPLACE" push -q -u origin main main:develop
git -C "$REFRESH_MARKETPLACE" config remote.origin.fetch '+refs/heads/develop:refs/remotes/origin/develop'
git -C "$REFRESH_MARKETPLACE" update-ref -d refs/remotes/origin/main
if ! HOME="$REFRESH_HOME" bash "$ROOT_DIR/scripts/refresh-plugins.sh" \
  >/tmp/gopher-ai-refresh-retention.log 2>&1; then
  echo "FAIL (refresh exited non-zero)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$REFRESH_CACHE/1.7.5/ACTIVE_SESSION" ]; then
  echo "FAIL (superseded root used by an active session was removed)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$REFRESH_CACHE/$REFRESH_VERSION/ACTIVE_SESSION" ]; then
  echo "FAIL (current root was replaced instead of updated in place)"
  ERRORS=$((ERRORS + 1))
elif [ ! -x "$REFRESH_CACHE/$REFRESH_VERSION/hooks/pre-tool-use.sh" ]; then
  echo "FAIL (current root was not refreshed)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$REFRESH_HOME"

build_stub_path() {
  local stub_dir
  stub_dir="$(mktemp -d)"
  cat > "$stub_dir/ps" <<'STUB'
#!/bin/sh
set -eu
if [ "${CODEX_STUB_ACTIVE_PROCESS:-false}" = "true" ]; then
  printf '%s %s\n' "$(id -u)" '4242 /Applications/Codex App/codex'
else
  printf '%s %s\n' "$(id -u)" '4242 bash'
fi
STUB
  cat > "$stub_dir/codex" <<'STUB'
#!/bin/sh
set -eu
printf '%s\n' "$*" >> "${CODEX_STUB_LOG:?}"
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "add" ] && [ "${3:-}" = "--help" ]; then
  [ "${CODEX_STUB_SUPPORTS_ADD:-true}" = "true" ]
  exit
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "marketplace" ] && [ "${3:-}" = "list" ]; then
  if [ "${CODEX_STUB_MARKETPLACE_REGISTERED:-false}" = "true" ]; then
    printf '%s\n' '{"marketplaces":[{"name":"gopher-ai","marketplaceSource":{"sourceType":"git","source":"https://github.com/gopherguides/gopher-ai.git"}}]}'
  else
    printf '%s\n' '{"marketplaces":[]}'
  fi
  exit
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "marketplace" ] && [ "${3:-}" = "upgrade" ]; then
  if [ "${CODEX_STUB_FAIL_MARKETPLACE_UPGRADE:-false}" = "true" ]; then
    printf 'forced marketplace upgrade failure\n' >&2
    exit 1
  fi
  exit
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "marketplace" ] && [ "${3:-}" = "add" ]; then
  if [ "${CODEX_STUB_FAIL_MARKETPLACE_ADD:-false}" = "true" ]; then
    printf 'forced marketplace add failure\n' >&2
    exit 1
  fi
  if [ -n "${CODEX_STUB_FAIL_MARKETPLACE_ADD_REF:-}" ] && [ "${6:-}" = "${CODEX_STUB_FAIL_MARKETPLACE_ADD_REF}" ]; then
    printf 'forced marketplace add failure for ref %s\n' "$6" >&2
    exit 1
  fi
  exit
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "add" ]; then
  plugin="${3%@*}"
  legacy_marketplace="$HOME/.agents/plugins/marketplace.json"
  if [ -f "$legacy_marketplace" ] && [ "$(jq -r '.name // empty' "$legacy_marketplace")" = "gopher-ai" ]; then
    legacy_path="$(jq -r --arg plugin "$plugin" '.plugins[]? | select(.name == $plugin) | .source.path // empty' "$legacy_marketplace")"
    if [ -n "$legacy_path" ]; then
      resolved_path="$HOME/${legacy_path#./}"
      if [ ! -d "$resolved_path" ]; then
        printf 'plugin source path is not a directory: %s\n' "$resolved_path" >&2
        exit 1
      fi
    fi
  fi
  if [ "${CODEX_STUB_FAIL_ADD_PLUGIN:-}" = "$plugin" ]; then
    printf 'forced plugin add failure: %s\n' "$plugin" >&2
    exit 1
  fi
  source_root="${CODEX_STUB_SOURCE_ROOT:?}/plugins/$plugin"
  version="$(jq -r '.version' "$source_root/.codex-plugin/plugin.json")"
  plugin_cache="${CODEX_HOME:-$HOME/.codex}/plugins/cache/gopher-ai/$plugin"
  destination="$plugin_cache/$version"
  rm -rf "$plugin_cache"
  mkdir -p "$destination"
  cp -R "$source_root"/. "$destination/"
  rm -rf "$destination/.claude-plugin"
  exit
fi
exit 0
STUB
  chmod +x "$stub_dir/codex" "$stub_dir/ps"
  for cmd in bash sh awk sed grep find mkdir rm cp mv cmp mktemp printf cat dirname basename tr head tail xargs sleep date wc sha256sum git sort uniq stat ln readlink jq comm touch chmod cut id env true false echo test; do
    cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
    [ -n "$cmd_path" ] && ln -s "$cmd_path" "$stub_dir/$cmd"
  done
  echo "$stub_dir"
}

echo -n "Codex --user installs all six plugins through codex plugin add... "
TMP_HOME=$(mktemp -d)
STUB_PATH=$(build_stub_path)
STUB_LOG=$(mktemp)
CURRENT_VERSION=$(jq -r '.metadata.version' "$ROOT_DIR/.claude-plugin/marketplace.json")
if ! HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" bash "$ROOT_DIR/scripts/install-codex.sh" --user \
  >/tmp/gopher-ai-user-install.log 2>&1; then
  echo "FAIL (--user exited non-zero)"
  sed -n '1,40p' /tmp/gopher-ai-user-install.log
  ERRORS=$((ERRORS + 1))
else
  EXPECTED_PLUGINS="go-dev go-web go-workflow gopher-guides llm-tools tailwind"
  MISSING=""
  for p in $EXPECTED_PLUGINS; do
    if ! grep -qx "plugin add ${p}@gopher-ai" "$STUB_LOG"; then
      MISSING="$MISSING $p(command)"
    elif [ ! -f "$TMP_HOME/.codex/plugins/cache/gopher-ai/$p/$CURRENT_VERSION/.codex-plugin/plugin.json" ]; then
      MISSING="$MISSING $p(cache)"
    fi
  done
  ADD_COUNT=$(awk '$1 == "plugin" && $2 == "add" && $3 != "--help" { count++ } END { print count + 0 }' "$STUB_LOG")
  if [ -n "$MISSING" ] || [ "$ADD_COUNT" -ne 6 ]; then
    echo "FAIL (plugin add calls were incorrect:$MISSING; count=$ADD_COUNT)"
    sed -n '1,40p' "$STUB_LOG"
    ERRORS=$((ERRORS + 1))
  elif ! grep -qx 'plugin marketplace add gopherguides/gopher-ai --ref main' "$STUB_LOG"; then
    echo "FAIL (marketplace was not registered through the Codex CLI)"
    ERRORS=$((ERRORS + 1))
  else
    echo "OK"
  fi
fi

echo -n "Codex --user leaves config and cache publication to the CLI... "
if [ -f "$TMP_HOME/.codex/config.toml" ] && grep -q '^\[plugins\.' "$TMP_HOME/.codex/config.toml"; then
  echo "FAIL (installer wrote plugin entries to config.toml)"
  ERRORS=$((ERRORS + 1))
elif grep -Eq 'populating cache|enabled [0-9]+ new plugin' /tmp/gopher-ai-user-install.log; then
  echo "FAIL (installer reported private cache or config writes)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Codex --user upgrades a registered marketplace through the CLI... "
: > "$STUB_LOG"
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1
if ! grep -qx 'plugin marketplace upgrade gopher-ai' "$STUB_LOG"; then
  echo "FAIL (registered marketplace was not upgraded)"
  ERRORS=$((ERRORS + 1))
elif grep -q '^plugin marketplace add ' "$STUB_LOG"; then
  echo "FAIL (registered marketplace was added again)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Codex --user moves a default-branch marketplace onto the release ref... "
: > "$STUB_LOG"
mkdir -p "$TMP_HOME/.codex"
printf '[marketplaces.gopher-ai]\nsource_type = "git"\nsource = "https://github.com/gopherguides/gopher-ai.git"\n' \
  > "$TMP_HOME/.codex/config.toml"
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1
if ! grep -qx 'plugin marketplace remove gopher-ai' "$STUB_LOG"; then
  echo "FAIL (default-branch marketplace was not removed)"
  ERRORS=$((ERRORS + 1))
elif ! grep -qx 'plugin marketplace add gopherguides/gopher-ai --ref main' "$STUB_LOG"; then
  echo "FAIL (marketplace was not re-registered on main)"
  ERRORS=$((ERRORS + 1))
elif grep -q '^plugin marketplace upgrade ' "$STUB_LOG"; then
  echo "FAIL (stale-ref marketplace was upgraded instead of re-registered)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
: > "$STUB_LOG"
printf '[marketplaces.gopher-ai]\nsource_type = "git"\nsource = "https://github.com/gopherguides/gopher-ai.git"\nref = "main"\n' \
  > "$TMP_HOME/.codex/config.toml"
echo -n "Codex --user upgrades a marketplace already on the release ref... "
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1
if ! grep -qx 'plugin marketplace upgrade gopher-ai' "$STUB_LOG"; then
  echo "FAIL (release-ref marketplace was not upgraded)"
  ERRORS=$((ERRORS + 1))
elif grep -Eq '^plugin marketplace (add|remove) ' "$STUB_LOG"; then
  echo "FAIL (release-ref marketplace was re-registered)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
echo -n "Codex --user restores the previous marketplace when re-registration fails... "
: > "$STUB_LOG"
printf '[marketplaces.gopher-ai]\nsource_type = "git"\nsource = "https://github.com/gopherguides/gopher-ai.git"\n' \
  > "$TMP_HOME/.codex/config.toml"
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  CODEX_STUB_FAIL_MARKETPLACE_ADD_REF=main \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1
REREGISTER_EXIT=$?
set -e
if [ "$REREGISTER_EXIT" -eq 0 ]; then
  echo "FAIL (failed re-registration reported success)"
  ERRORS=$((ERRORS + 1))
elif ! grep -qx 'plugin marketplace add https://github.com/gopherguides/gopher-ai.git' "$STUB_LOG"; then
  echo "FAIL (previous registration was not restored)"
  sed -n '1,20p' "$STUB_LOG"
  ERRORS=$((ERRORS + 1))
elif grep -Eq '^plugin add [^ ]+@gopher-ai$' "$STUB_LOG"; then
  echo "FAIL (plugins were installed after the marketplace failed)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$TMP_HOME/.codex/config.toml"

echo -n "Codex --user retains superseded roots in a dedicated CODEX_HOME... "
: > "$STUB_LOG"
DEDICATED_CODEX_HOME=$(mktemp -d)
DEDICATED_CACHE="$DEDICATED_CODEX_HOME/plugins/cache/gopher-ai/go-dev"
mkdir -p "$DEDICATED_CACHE/0.0.1-superseded"
printf 'live\n' > "$DEDICATED_CACHE/0.0.1-superseded/ACTIVE_SESSION"
if ! HOME="$TMP_HOME" CODEX_HOME="$DEDICATED_CODEX_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1; then
  echo "FAIL (--user failed with a dedicated CODEX_HOME)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$DEDICATED_CACHE/0.0.1-superseded/ACTIVE_SESSION" ]; then
  echo "FAIL (superseded root under CODEX_HOME was not restored)"
  ERRORS=$((ERRORS + 1))
elif [ -n "$(find "$DEDICATED_CACHE" -maxdepth 1 -name '.*gopher-ai-*' -print -quit)" ]; then
  echo "FAIL (restore left staging directories behind)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$DEDICATED_CODEX_HOME"

echo -n "Codex --user refreshes while Codex is running and keeps superseded roots... "
: > "$STUB_LOG"
ACTIVE_CODEX_LOG=$(mktemp)
ACTIVE_CACHE="$TMP_HOME/.codex/plugins/cache/gopher-ai/go-workflow"
ACTIVE_VERSION=$(jq -r '.version' "$ROOT_DIR/plugins/go-workflow/.codex-plugin/plugin.json")
mkdir -p "$ACTIVE_CACHE/0.0.1-superseded"
printf 'live\n' > "$ACTIVE_CACHE/0.0.1-superseded/ACTIVE_SESSION"
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  CODEX_STUB_ACTIVE_PROCESS=true bash "$ROOT_DIR/scripts/install-codex.sh" --user \
  >"$ACTIVE_CODEX_LOG" 2>&1
ACTIVE_CODEX_EXIT=$?
set -e
if [ "$ACTIVE_CODEX_EXIT" -ne 0 ]; then
  echo "FAIL (--user refused or failed with an active Codex process)"
  cat "$ACTIVE_CODEX_LOG"
  ERRORS=$((ERRORS + 1))
elif ! grep -q '^plugin marketplace upgrade gopher-ai' "$STUB_LOG"; then
  echo "FAIL (marketplace was not upgraded)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$ACTIVE_CACHE/0.0.1-superseded/ACTIVE_SESSION" ]; then
  echo "FAIL (superseded root used by a live session was removed)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$ACTIVE_CACHE/$ACTIVE_VERSION/.codex-plugin/plugin.json" ]; then
  echo "FAIL (current version root was not published)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$ACTIVE_CODEX_LOG"

echo -n "Codex --user migrates the owned legacy user marketplace... "
LEGACY_MARKETPLACE="$TMP_HOME/.agents/plugins/marketplace.json"
mkdir -p "$(dirname "$LEGACY_MARKETPLACE")"
cp "$ROOT_DIR/dist/codex/plugins/marketplace.json" "$LEGACY_MARKETPLACE"
: > "$STUB_LOG"
if ! HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/tmp/gopher-ai-legacy-marketplace.log 2>&1; then
  echo "FAIL (--user did not migrate the owned legacy marketplace)"
  sed -n '1,40p' /tmp/gopher-ai-legacy-marketplace.log
  ERRORS=$((ERRORS + 1))
elif [ -e "$LEGACY_MARKETPLACE" ]; then
  echo "FAIL (owned legacy marketplace remained after successful install)"
  ERRORS=$((ERRORS + 1))
elif ! grep -qx 'plugin marketplace upgrade gopher-ai' "$STUB_LOG"; then
  echo "FAIL (Git marketplace was not upgraded after migration)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Codex --user restores the legacy marketplace after plugin failure... "
mkdir -p "$(dirname "$LEGACY_MARKETPLACE")"
cp "$ROOT_DIR/dist/codex/plugins/marketplace.json" "$LEGACY_MARKETPLACE"
LEGACY_COPY=$(mktemp)
cp "$LEGACY_MARKETPLACE" "$LEGACY_COPY"
ROLLBACK_ROOT="$TMP_HOME/.codex/plugins/cache/gopher-ai/go-dev/1.7.1"
mkdir -p "$ROLLBACK_ROOT"
echo "active session" > "$ROLLBACK_ROOT/ACTIVE_SESSION"
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  CODEX_STUB_FAIL_ADD_PLUGIN=go-web bash "$ROOT_DIR/scripts/install-codex.sh" --user \
  >/tmp/gopher-ai-legacy-rollback.log 2>&1
LEGACY_EXIT=$?
set -e
if [ "$LEGACY_EXIT" -eq 0 ]; then
  echo "FAIL (forced plugin failure unexpectedly succeeded)"
  ERRORS=$((ERRORS + 1))
elif ! cmp -s "$LEGACY_COPY" "$LEGACY_MARKETPLACE"; then
  echo "FAIL (legacy marketplace was not restored byte-for-byte)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$ROLLBACK_ROOT/ACTIVE_SESSION" ]; then
  echo "FAIL (prior cache root was not restored after plugin failure)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$LEGACY_COPY"

echo -n "Codex --user restores the legacy marketplace after marketplace upgrade failure... "
LEGACY_UPGRADE_COPY=$(mktemp)
cp "$LEGACY_MARKETPLACE" "$LEGACY_UPGRADE_COPY"
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  CODEX_STUB_FAIL_MARKETPLACE_UPGRADE=true bash "$ROOT_DIR/scripts/install-codex.sh" --user \
  >/tmp/gopher-ai-legacy-upgrade-rollback.log 2>&1
UPGRADE_EXIT=$?
set -e
if [ "$UPGRADE_EXIT" -eq 0 ]; then
  echo "FAIL (forced marketplace upgrade failure unexpectedly succeeded)"
  ERRORS=$((ERRORS + 1))
elif ! cmp -s "$LEGACY_UPGRADE_COPY" "$LEGACY_MARKETPLACE"; then
  echo "FAIL (legacy marketplace was not restored after upgrade failure)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$LEGACY_UPGRADE_COPY"

echo -n "Codex --user restores the legacy marketplace after marketplace registration failure... "
LEGACY_ADD_COPY=$(mktemp)
cp "$LEGACY_MARKETPLACE" "$LEGACY_ADD_COPY"
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_FAIL_MARKETPLACE_ADD=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user \
  >/tmp/gopher-ai-legacy-add-rollback.log 2>&1
ADD_EXIT=$?
set -e
if [ "$ADD_EXIT" -eq 0 ]; then
  echo "FAIL (forced marketplace registration failure unexpectedly succeeded)"
  ERRORS=$((ERRORS + 1))
elif ! cmp -s "$LEGACY_ADD_COPY" "$LEGACY_MARKETPLACE"; then
  echo "FAIL (legacy marketplace was not restored after registration failure)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$LEGACY_ADD_COPY"

echo -n "Codex --user preserves and rejects an uncertain gopher-ai marketplace... "
UNKNOWN_COPY=$(mktemp)
jq '.plugins[0].source.path = "./custom/go-dev"' \
  "$ROOT_DIR/dist/codex/plugins/marketplace.json" > "$LEGACY_MARKETPLACE"
cp "$LEGACY_MARKETPLACE" "$UNKNOWN_COPY"
: > "$STUB_LOG"
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/tmp/gopher-ai-legacy-uncertain.log 2>&1
UNCERTAIN_EXIT=$?
set -e
if [ "$UNCERTAIN_EXIT" -eq 0 ]; then
  echo "FAIL (uncertain marketplace unexpectedly migrated)"
  ERRORS=$((ERRORS + 1))
elif ! cmp -s "$UNKNOWN_COPY" "$LEGACY_MARKETPLACE"; then
  echo "FAIL (uncertain marketplace was modified)"
  ERRORS=$((ERRORS + 1))
elif grep -q '^plugin marketplace ' "$STUB_LOG"; then
  echo "FAIL (Codex marketplace state changed before ownership was proven)"
  ERRORS=$((ERRORS + 1))
elif ! grep -q 'preserved' /tmp/gopher-ai-legacy-uncertain.log; then
  echo "FAIL (error did not explain that uncertain state was preserved)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$UNKNOWN_COPY"

echo -n "Codex --user preserves and rejects an unknown gopher-ai plugin... "
jq '.plugins += [{"name":"unknown-plugin","source":{"source":"local","path":"./.codex/plugins/unknown-plugin"}}]' \
  "$ROOT_DIR/dist/codex/plugins/marketplace.json" > "$LEGACY_MARKETPLACE"
UNKNOWN_PLUGIN_COPY=$(mktemp)
cp "$LEGACY_MARKETPLACE" "$UNKNOWN_PLUGIN_COPY"
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/tmp/gopher-ai-legacy-unknown.log 2>&1
UNKNOWN_PLUGIN_EXIT=$?
set -e
if [ "$UNKNOWN_PLUGIN_EXIT" -eq 0 ]; then
  echo "FAIL (unknown plugin marketplace unexpectedly migrated)"
  ERRORS=$((ERRORS + 1))
elif ! cmp -s "$UNKNOWN_PLUGIN_COPY" "$LEGACY_MARKETPLACE"; then
  echo "FAIL (unknown plugin marketplace was modified)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$UNKNOWN_PLUGIN_COPY"

echo -n "Codex --user preserves and rejects a malformed marketplace... "
printf '{invalid json\n' > "$LEGACY_MARKETPLACE"
MALFORMED_COPY=$(mktemp)
cp "$LEGACY_MARKETPLACE" "$MALFORMED_COPY"
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/tmp/gopher-ai-legacy-malformed.log 2>&1
MALFORMED_EXIT=$?
set -e
if [ "$MALFORMED_EXIT" -eq 0 ]; then
  echo "FAIL (malformed marketplace unexpectedly migrated)"
  ERRORS=$((ERRORS + 1))
elif ! cmp -s "$MALFORMED_COPY" "$LEGACY_MARKETPLACE"; then
  echo "FAIL (malformed marketplace was modified)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$MALFORMED_COPY"

echo -n "Codex --user preserves and rejects a mixed JSON marketplace stream... "
printf '{}\n' > "$LEGACY_MARKETPLACE"
cat "$ROOT_DIR/dist/codex/plugins/marketplace.json" >> "$LEGACY_MARKETPLACE"
MIXED_JSON_COPY=$(mktemp)
cp "$LEGACY_MARKETPLACE" "$MIXED_JSON_COPY"
: > "$STUB_LOG"
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/tmp/gopher-ai-legacy-mixed-json.log 2>&1
MIXED_JSON_EXIT=$?
set -e
if [ "$MIXED_JSON_EXIT" -eq 0 ]; then
  echo "FAIL (mixed JSON marketplace unexpectedly migrated)"
  ERRORS=$((ERRORS + 1))
elif ! cmp -s "$MIXED_JSON_COPY" "$LEGACY_MARKETPLACE"; then
  echo "FAIL (mixed JSON marketplace was modified)"
  ERRORS=$((ERRORS + 1))
elif grep -q '^plugin marketplace ' "$STUB_LOG"; then
  echo "FAIL (Codex marketplace state changed before mixed JSON was rejected)"
  ERRORS=$((ERRORS + 1))
elif ! grep -q 'move or repair it before installing gopher-ai' /tmp/gopher-ai-legacy-mixed-json.log; then
  echo "FAIL (mixed JSON error was not actionable)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$MIXED_JSON_COPY"

echo -n "Codex --user leaves an unrelated user marketplace untouched... "
jq '.name = "other-marketplace"' "$ROOT_DIR/dist/codex/plugins/marketplace.json" > "$LEGACY_MARKETPLACE"
UNRELATED_COPY=$(mktemp)
cp "$LEGACY_MARKETPLACE" "$UNRELATED_COPY"
if ! HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1; then
  echo "FAIL (unrelated marketplace blocked installation)"
  ERRORS=$((ERRORS + 1))
elif ! cmp -s "$UNRELATED_COPY" "$LEGACY_MARKETPLACE"; then
  echo "FAIL (unrelated marketplace was modified)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$UNRELATED_COPY" "$LEGACY_MARKETPLACE"

echo -n "Codex --user preserves a published root on the same version... "
PUBLISHED_ROOT="$TMP_HOME/.codex/plugins/cache/gopher-ai/go-dev/$CURRENT_VERSION"
echo "active session" > "$PUBLISHED_ROOT/ACTIVE_SESSION"
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1
if [ ! -f "$PUBLISHED_ROOT/ACTIVE_SESSION" ]; then
  echo "FAIL (published root was rewritten on re-install)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$PUBLISHED_ROOT/.codex-plugin/plugin.json" ]; then
  echo "FAIL (re-install did not repopulate cache)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Codex --user retains prior version roots across an update... "
OLD_ROOT="$TMP_HOME/.codex/plugins/cache/gopher-ai/go-workflow/1.7.1"
mkdir -p "$OLD_ROOT"
cp -R "$ROOT_DIR/plugins/go-workflow"/. "$OLD_ROOT/"
rm -rf "$OLD_ROOT/.claude-plugin"
echo "active session" > "$OLD_ROOT/ACTIVE_SESSION"
if ! HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1; then
  echo "FAIL (--user exited non-zero)"
  ERRORS=$((ERRORS + 1))
elif [ ! -x "$OLD_ROOT/hooks/pre-tool-use.sh" ] \
  || [ ! -x "$OLD_ROOT/hooks/post-tool-use.sh" ] \
  || [ ! -x "$OLD_ROOT/hooks/stop-hook.sh" ]; then
  echo "FAIL (an active hook path was removed or lost execute permission)"
  ERRORS=$((ERRORS + 1))
elif ! bash -n "$OLD_ROOT/hooks/pre-tool-use.sh" \
  || ! bash -n "$OLD_ROOT/hooks/post-tool-use.sh" \
  || ! bash -n "$OLD_ROOT/hooks/stop-hook.sh"; then
  echo "FAIL (an active hook path is no longer readable by bash)"
  ERRORS=$((ERRORS + 1))
elif [ ! -r "$OLD_ROOT/skills/ship/SKILL.md" ]; then
  echo "FAIL (an active skill path was removed or became unreadable)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$TMP_HOME/.codex/plugins/cache/gopher-ai/go-workflow/$CURRENT_VERSION/.codex-plugin/plugin.json" ]; then
  echo "FAIL (current version was not activated)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Codex --prune-cache requires explicit non-interactive confirmation... "
PRUNE_NOCONFIRM_LOG=$(mktemp)
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" bash "$ROOT_DIR/scripts/install-codex.sh" --prune-cache \
  </dev/null >"$PRUNE_NOCONFIRM_LOG" 2>&1
PRUNE_EXIT=$?
set -e
if [ "$PRUNE_EXIT" -eq 0 ]; then
  echo "FAIL (--prune-cache should require --yes without a terminal)"
  ERRORS=$((ERRORS + 1))
elif [ ! -d "$OLD_ROOT" ]; then
  echo "FAIL (superseded root was removed without confirmation)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$PRUNE_NOCONFIRM_LOG"

echo -n "Codex --prune-cache refuses while Codex is running... "
ACTIVE_PRUNE_LOG=$(mktemp)
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_ACTIVE_PROCESS=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --prune-cache --yes \
  >"$ACTIVE_PRUNE_LOG" 2>&1
ACTIVE_PRUNE_EXIT=$?
set -e
if [ "$ACTIVE_PRUNE_EXIT" -eq 0 ]; then
  echo "FAIL (--prune-cache unexpectedly ran with an active Codex process)"
  ERRORS=$((ERRORS + 1))
elif [ ! -d "$OLD_ROOT" ]; then
  echo "FAIL (superseded root was removed before the active-session refusal)"
  ERRORS=$((ERRORS + 1))
elif ! grep -q 'Codex processes are running' "$ACTIVE_PRUNE_LOG"; then
  echo "FAIL (refusal did not explain how to recover)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -f "$ACTIVE_PRUNE_LOG"

echo -n "Codex --prune-cache retains prior roots until the current root is complete... "
CURRENT_WORKFLOW_ROOT="$TMP_HOME/.codex/plugins/cache/gopher-ai/go-workflow/$CURRENT_VERSION"
rm -f "$CURRENT_WORKFLOW_ROOT/skills/ship/SKILL.md"
if ! HOME="$TMP_HOME" PATH="$STUB_PATH" bash "$ROOT_DIR/scripts/install-codex.sh" --prune-cache --yes >/dev/null 2>&1; then
  echo "FAIL (--prune-cache exited non-zero)"
  ERRORS=$((ERRORS + 1))
elif [ ! -d "$OLD_ROOT" ]; then
  echo "FAIL (prior root was removed while the current root was incomplete)"
  ERRORS=$((ERRORS + 1))
elif [ -d "$CURRENT_WORKFLOW_ROOT" ]; then
  echo "FAIL (incomplete current root was not removed)"
  ERRORS=$((ERRORS + 1))
elif ! HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_MARKETPLACE_REGISTERED=true \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1; then
  echo "FAIL (--user did not restore the current root)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo -n "Codex --prune-cache keeps the current versioned root... "
if ! HOME="$TMP_HOME" PATH="$STUB_PATH" bash "$ROOT_DIR/scripts/install-codex.sh" --prune-cache --yes >/dev/null 2>&1; then
  echo "FAIL (--prune-cache exited non-zero)"
  ERRORS=$((ERRORS + 1))
elif [ -d "$OLD_ROOT" ]; then
  echo "FAIL (superseded version root was not removed)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$PUBLISHED_ROOT/.codex-plugin/plugin.json" ]; then
  echo "FAIL (current versioned root was removed)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

rm -rf "$TMP_HOME" "$STUB_PATH" "$STUB_LOG"

echo -n "Codex --user removes legacy direct ~/.codex/plugins/<name>/ installs... "
TMP_HOME=$(mktemp -d)
STUB_PATH=$(build_stub_path)
STUB_LOG=$(mktemp)
# Plant a legacy unmarked direct install with our author email.
mkdir -p "$TMP_HOME/.codex/plugins/go-dev/.codex-plugin"
cp "$ROOT_DIR/plugins/go-dev/.codex-plugin/plugin.json" "$TMP_HOME/.codex/plugins/go-dev/.codex-plugin/"
# Plant a user-authored same-named plugin (must NOT be removed).
mkdir -p "$TMP_HOME/.codex/plugins/go-workflow/.codex-plugin"
printf '{\n  "name": "go-workflow",\n  "version": "9.9.9",\n  "author": { "email": "other@example.com" }\n}\n' \
  > "$TMP_HOME/.codex/plugins/go-workflow/.codex-plugin/plugin.json"
echo "user content" > "$TMP_HOME/.codex/plugins/go-workflow/USER_FILE"
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" bash "$ROOT_DIR/scripts/install-codex.sh" --user >/dev/null 2>&1
if [ -d "$TMP_HOME/.codex/plugins/go-dev" ]; then
  echo "FAIL (gopher-ai legacy direct install not removed: go-dev)"
  ERRORS=$((ERRORS + 1))
elif [ ! -f "$TMP_HOME/.codex/plugins/go-workflow/USER_FILE" ]; then
  echo "FAIL (user-authored plugin wrongly removed: go-workflow)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME" "$STUB_PATH" "$STUB_LOG"

echo -n "Codex --user rejects a CLI without plugin add support... "
TMP_HOME=$(mktemp -d)
STUB_PATH=$(build_stub_path)
STUB_LOG=$(mktemp)
set +e
HOME="$TMP_HOME" PATH="$STUB_PATH" CODEX_STUB_LOG="$STUB_LOG" \
  CODEX_STUB_SOURCE_ROOT="$ROOT_DIR" CODEX_STUB_SUPPORTS_ADD=false \
  bash "$ROOT_DIR/scripts/install-codex.sh" --user >/tmp/gopher-ai-user-old-codex.log 2>&1
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ]; then
  echo "FAIL (--user should reject an unsupported Codex CLI)"
  ERRORS=$((ERRORS + 1))
elif ! grep -q "does not support 'codex plugin add'" /tmp/gopher-ai-user-old-codex.log; then
  echo "FAIL (error did not explain the required CLI support)"
  ERRORS=$((ERRORS + 1))
elif grep -q '^plugin marketplace ' "$STUB_LOG"; then
  echo "FAIL (installer mutated marketplace state before the capability check)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME" "$STUB_PATH" "$STUB_LOG"

echo -n "Codex --user fails cleanly when codex CLI is missing... "
TMP_HOME=$(mktemp -d)
TMP_BIN_NOCODEX=$(mktemp -d)
for cmd in bash sh awk sed grep find mkdir rm cp mktemp printf cat dirname basename tr head tail jq git; do
  cmd_path="$(command -v "$cmd" 2>/dev/null || true)"
  [ -n "$cmd_path" ] && ln -s "$cmd_path" "$TMP_BIN_NOCODEX/$cmd"
done
# Deliberately do NOT link codex.
set +e
HOME="$TMP_HOME" PATH="$TMP_BIN_NOCODEX" bash "$ROOT_DIR/scripts/install-codex.sh" --user >/tmp/gopher-ai-user-nocodex.log 2>&1
EXIT=$?
set -e
if [ "$EXIT" -eq 0 ]; then
  echo "FAIL (--user should error when codex is missing)"
  ERRORS=$((ERRORS + 1))
elif ! grep -qi "codex" /tmp/gopher-ai-user-nocodex.log; then
  echo "FAIL (error didn't mention codex)"
  cat /tmp/gopher-ai-user-nocodex.log
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME" "$TMP_BIN_NOCODEX"

echo -n "json_author_email parses author.email, not first email anywhere... "
TMP_PLUGIN_JSON=$(mktemp)
cat > "$TMP_PLUGIN_JSON" <<'EOF'
{
  "name": "go-dev",
  "contributors": [{"email": "first-match@wrong.com"}],
  "author": {"name": "Gopher Guides", "email": "support@gopherguides.com"}
}
EOF
RESULT=$(awk '/^json_author_email\(\) \{/,/^\}/' "$ROOT_DIR/plugins/go-workflow/hooks/codex-cleanup-on-start.sh" \
  | { cat; echo "json_author_email \"\$1\""; } | bash -s "$TMP_PLUGIN_JSON" 2>/dev/null)
if [ "$RESULT" = "support@gopherguides.com" ]; then
  echo "OK"
else
  echo "FAIL (expected support@gopherguides.com, got: '$RESULT')"
  ERRORS=$((ERRORS + 1))
fi
rm -f "$TMP_PLUGIN_JSON"

echo -n "SessionStart hook removes ALL stale ~/.codex/plugins/<our-name>/ dirs... "
TMP_HOME=$(mktemp -d)
TMP_PLUGIN=$(mktemp -d)/go-workflow
mkdir -p "$TMP_HOME/.codex/plugins" "$TMP_PLUGIN/hooks" "$TMP_PLUGIN/.claude-plugin"
cp "$ROOT_DIR/plugins/go-workflow/hooks/codex-cleanup-on-start.sh" "$TMP_PLUGIN/hooks/"
cp "$ROOT_DIR/plugins/go-workflow/hooks/legacy-skill-hashes.txt" "$TMP_PLUGIN/hooks/"
cp "$ROOT_DIR/plugins/go-workflow/.claude-plugin/plugin.json" "$TMP_PLUGIN/.claude-plugin/"
# Three scenarios:
#   1. UNMARKED gopher-ai plugin → MUST be removed
#   2. MARKED gopher-ai plugin (legacy from broken --user) → MUST be removed
#      (was the OLD hook's behavior to keep these, but now they're stale too)
#   3. User-authored same-named plugin with different author → MUST be kept
mkdir -p "$TMP_HOME/.codex/plugins/go-dev/.codex-plugin"
cp "$ROOT_DIR/plugins/go-dev/.codex-plugin/plugin.json" "$TMP_HOME/.codex/plugins/go-dev/.codex-plugin/"

mkdir -p "$TMP_HOME/.codex/plugins/llm-tools/.codex-plugin"
cp "$ROOT_DIR/plugins/llm-tools/.codex-plugin/plugin.json" "$TMP_HOME/.codex/plugins/llm-tools/.codex-plugin/"
echo "marker" > "$TMP_HOME/.codex/plugins/llm-tools/.gopher-ai-installed"

mkdir -p "$TMP_HOME/.codex/plugins/go-workflow/.codex-plugin"
printf '{\n  "name": "go-workflow",\n  "version": "0.1.0",\n  "author": { "email": "other@example.com" }\n}\n' \
  > "$TMP_HOME/.codex/plugins/go-workflow/.codex-plugin/plugin.json"

CLAUDE_PLUGIN_ROOT="$TMP_PLUGIN" HOME="$TMP_HOME" \
  run_hook "$HOOK_LOG_DIR/gopher-ai-hook-plugins.log" "$TMP_PLUGIN/hooks/codex-cleanup-on-start.sh"
if [ -d "$TMP_HOME/.codex/plugins/go-dev" ]; then
  echo "FAIL (unmarked gopher-ai plugin not removed: go-dev)"
  cat "$HOOK_LOG_DIR/gopher-ai-hook-plugins.log"
  ERRORS=$((ERRORS + 1))
elif [ -d "$TMP_HOME/.codex/plugins/llm-tools" ]; then
  echo "FAIL (marked legacy plugin not removed: llm-tools — should now be stale too)"
  cat "$HOOK_LOG_DIR/gopher-ai-hook-plugins.log"
  ERRORS=$((ERRORS + 1))
elif [ ! -d "$TMP_HOME/.codex/plugins/go-workflow" ]; then
  echo "FAIL (user-authored plugin wrongly removed: go-workflow)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME" "$(dirname "$TMP_PLUGIN")"

echo -n "SessionStart hook does NOT touch ~/.codex/plugins/cache/gopher-ai/... "
TMP_HOME=$(mktemp -d)
TMP_PLUGIN=$(mktemp -d)/go-workflow
mkdir -p "$TMP_HOME/.codex/plugins/cache/gopher-ai/go-dev/abc12345"
echo "test" > "$TMP_HOME/.codex/plugins/cache/gopher-ai/go-dev/abc12345/SKILL.md"
mkdir -p "$TMP_PLUGIN/hooks" "$TMP_PLUGIN/.claude-plugin"
cp "$ROOT_DIR/plugins/go-workflow/hooks/codex-cleanup-on-start.sh" "$TMP_PLUGIN/hooks/"
cp "$ROOT_DIR/plugins/go-workflow/hooks/legacy-skill-hashes.txt" "$TMP_PLUGIN/hooks/"
cp "$ROOT_DIR/plugins/go-workflow/.claude-plugin/plugin.json" "$TMP_PLUGIN/.claude-plugin/"
CLAUDE_PLUGIN_ROOT="$TMP_PLUGIN" HOME="$TMP_HOME" \
  run_hook "$HOOK_LOG_DIR/gopher-ai-hook-cache.log" "$TMP_PLUGIN/hooks/codex-cleanup-on-start.sh"
if [ ! -f "$TMP_HOME/.codex/plugins/cache/gopher-ai/go-dev/abc12345/SKILL.md" ]; then
  echo "FAIL (cache wrongly cleared by hook)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi
rm -rf "$TMP_HOME" "$(dirname "$TMP_PLUGIN")"

echo -n "Build no longer emits dist/codex/skills/... "
if [ -d "$ROOT_DIR/dist/codex/skills" ]; then
  echo "FAIL (dist/codex/skills/ still exists after build)"
  ERRORS=$((ERRORS + 1))
else
  echo "OK"
fi

echo ""
if [ $ERRORS -gt 0 ]; then
  echo "FAILED: $ERRORS test(s) failed"
  exit 1
else
  echo "All installation tests passed."
fi
