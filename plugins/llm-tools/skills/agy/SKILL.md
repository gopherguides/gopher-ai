---
name: agy
description: "Delegates an explicit analysis, code review, or implementation request to Antigravity CLI (agy) with a disclosed cloud-data boundary and read-only isolation by default. Use only when the user asks to consult Antigravity; do not invoke implicitly or send repository context without explicit confirmation."
argument-hint: "[--model <id>] [--effort low|medium|high|xhigh|max] [--write] <prompt>"
disable-model-invocation: true
---

# Antigravity CLI (`agy`)

## Plugin Resource Resolution

`<PLUGIN_ROOT>` is notation. Replace it with a concrete absolute plugin root
before every resource read or command:

- **Codex:** Start from the directory containing the absolute selected
  `SKILL.md` path, then ascend two directories (`skills/<name>` to plugin root).
- **Claude Code:** Bind it to the injected `${CLAUDE_PLUGIN_ROOT}` value.

Read both files completely, then apply the adapter while following the command
body:

1. `<PLUGIN_ROOT>/lib/codex-command-adapter.md`
2. `<PLUGIN_ROOT>/commands/agy.md`
