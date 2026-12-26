---
argument-hint: "[path] [--check]"
description: "Migrate a Tailwind CSS v3 project to v4 with the official upgrade tool"
allowed-tools: ["Bash(git:*)", "Bash(node:*)", "Bash(npx:*)", "Bash(npm:*)", "Bash(pnpm:*)", "Bash(yarn:*)", "Bash(bun:*)", "Bash(rg:*)", "Read", "Write", "Edit", "Glob", "Grep", "AskUserQuestion"]
---

# Migrate Tailwind CSS v3 to v4

Run Tailwind's own upgrade tool, then handle what it leaves behind. Do not hand-convert configuration the tool already converts.

`$ARGUMENTS` may hold the path of the package to migrate (default: the current directory) and `--check`, which reports what would change without touching the project.

## Before Running

Stop and explain if any of these fail:

- The project uses Tailwind v3. The tool does not support older versions, and a v4 project needs `/tailwind-audit` instead.
- Node.js is version 20 or newer.
- `git status --porcelain` is empty. Git is the backup, so never pass `--force` to get past this.
- The project can require Safari 16.4, Chrome 111, and Firefox 128. Ask if browser support is not documented. Older targets must stay on v3.4.

Work on a branch or worktree, not the default branch. In a workspace, run from the package that owns the Tailwind config, and confirm afterwards that only that package and the owning lockfile changed.

For `--check`, the tool has no preview mode. Create a detached temporary worktree from `HEAD`, install dependencies there, and do every step below inside it, including both builds. Report the diff, then remove that worktree. The user's checkout must be unchanged.

Build the CSS with the project's existing script and keep a copy outside the repository for comparison.

## Run

```bash
npx @tailwindcss/upgrade
```

Pass `--config <path>` when the config is not in a standard location.

## Fix What the Tool Leaves

Read the whole diff first, then check each item that applies:

- **Leftover JavaScript config.** When the config file and an `@config` line are still there, the tool could not convert something. Leave both in place until every remaining setting has an equivalent. v4 never loads the file without `@config`.
- **`safelist`** is not supported, even through `@config`, and the classes disappear without an error. Use `@source inline("...")`. Regular-expression entries must be expanded to the exact classes v3 generated.
- **`corePlugins`** is not supported. For `preflight: false`, the tool brings preflight back, so import `tailwindcss/theme.css` and `tailwindcss/utilities.css` separately and leave out `preflight.css`. Report any other disabled plugin as unresolved.
- **`separator`** is not supported. Class names must use `:`.
- **`prefix`** now reads like a variant at the front: `hover:tw-flex` becomes `tw:hover:flex`. Search for strings and helpers that build class names, which a tool cannot rewrite reliably.
- **Renamed utilities on prefixed projects.** The tool rewrites the prefix but can leave old names behind. Apply the renames yourself: `shadow` to `shadow-sm`, `shadow-sm` to `shadow-xs`, `ring` to `ring-3`, `outline-none` to `outline-hidden`, and the same one-step shift for `rounded`, `blur`, and `drop-shadow`. With `prefix: 'tw-'`, v3 also looked for the class `tw-dark`, not `dark`.
- **CLI builds** need the separate `@tailwindcss/cli` package, which the tool does not add. Without it the script can silently run a global `tailwindcss` binary.
- **`content`** paths become `@source`, relative to the CSS file. Confirm that ignored directories and `node_modules` packages that supply classes are still scanned.
- **Plugins** referenced by `@plugin` must stay installed.
- **`theme` replacements** (not `theme.extend`) need `--color-*: initial;` or the matching namespace, or v4 defaults reappear.
- **`@apply` in Vue, Svelte, or CSS modules** needs `@reference` to the main CSS file.
- **`darkMode: 'class'`** needs `@custom-variant`, with overrides kept in ordinary CSS:

```css
@custom-variant dark (&:where(.dark, .dark *));

.dark {
  --color-surface: oklch(0.2 0 0);
}
```

## Verify

1. Build with the project's own script and run its tests.
2. Compare the class selectors in the new CSS with the saved v3 build. Explain every class that disappeared.
3. Look at the affected pages in a browser. These defaults changed and do not show up as errors: border and ring color, ring width, placeholder color, button cursor, `space-*` and `divide-*` selectors, `hover:` on touch devices, dialog centering, and `container` options.

## Report

State what the tool changed, what you changed by hand, each setting left unresolved and why, and which pages were checked. The migration is not complete while an unresolved setting changes generated CSS. Do not commit unless asked.
