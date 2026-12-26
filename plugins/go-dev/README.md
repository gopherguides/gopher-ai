# go-dev

Go-specific development tools with idiomatic best practices.

## Installation

Claude Code:

```bash
/plugin install go-dev@gopher-ai
```

Codex, after registering the repository-backed `gopher-ai` marketplace:

```bash
codex plugin add go-dev@gopher-ai
```

## Development Workflows

Claude Code exposes slash commands. Codex exposes the same focused workflows
as qualified skills; bare skill names are not resolver aliases.

| Workflow | Claude Code | Codex |
|----------|-------------|-------|
| Skill validation | `/go-dev:validate-skills [file\|directory] [--json]` | `$go-dev:validate-skills [file\|directory] [--json]` |
| Full verification | `/go-dev:verify [path]` | `$go-dev:verify [path]` |

`validate-skills` accepts one Markdown file, one directory, or no path for the
default plugin command and skill Markdown paths. Pass `--json` before or after
the optional path for machine-readable results.

## Advisory Skills

The `go` and `go-profiling-optimization` skills provide idiomatic Go and
performance guidance on both platforms. In Codex, their qualified names are
`$go-dev:go` and `$go-dev:go-profiling-optimization`.

## Requirements

- Go toolchain
- `golangci-lint` (optional, used by `verify`)

## License

MIT - see [LICENSE](../../LICENSE)
