# Claude Cleaner

`claude-cleaner.sh` is a safe-by-default Bash utility for inspecting and pruning Claude Code state under `~/.claude`.

It focuses on the parts that usually grow the fastest:

- per-project session JSONL files
- session bundle directories with `subagents/` and `tool-results/`
- matching `debug/`, `file-history/`, and `session-env/` artifacts
- orphaned cache-like Claude directories

## Features

- JSON inventory generation with project, session, artifact, and recommendation data
- interactive project/session manager built on `fzf` + `gum`
- archive-first cleanup with run manifests and `undo`
- pinned projects so whole-project archive recommendations can be suppressed
- policy knobs for project retention, session retention, size budgets, and ephemeral caches
- modular Bash layout so scan, policy, execution, reporting, and UI logic are separated
- path guards that refuse archive, delete, or restore outside the Claude root
- command locking to prevent concurrent cleanup runs against the same cache base
- `doctor` and JSON report output for automation and runtime checks

## Layout

```text
claude-cleaner.sh     entrypoint and module loader
bin/claude-cleaner    convenience wrapper
lib/common.sh         shared helpers and validation
lib/state.sh          state, pins, run paths, inventory resolution
lib/hardening.sh      locks, path guards, id validation, doctor checks
lib/scan.sh           inventory scan and recommendation building
lib/report.sh         reports, previews, and selection row formatting
lib/execute.sh        archive, delete, and undo execution
lib/ui.sh             interactive `fzf` / `gum` flows
lib/cli.sh            usage text, preview dispatch, argument parsing, command dispatch
scripts/config_wizard.py
                     guided Python wizard for editing config.json
tests/smoke.sh        fixture-based happy-path smoke test
tests/hardening.sh    adversarial safety and hardening test
tests/config_wizard.sh
                     stdin-driven wizard regression test
Makefile              syntax, smoke, hardening, and doctor targets
```

## Quick Start

Use the wrapper if the project is already on your `PATH`:

```bash
claude-cleaner scan
```

Use the entrypoint directly from the repo if not:

```bash
bash claude-cleaner.sh scan
```

A safe first run looks like this:

```bash
# 1. Inspect current Claude state
claude-cleaner scan

# 2. Persist the current effective config so it can be edited later
claude-cleaner config init --force

# 3. Open the interactive manager
claude-cleaner interactive

# 4. Archive the current recommendation set
claude-cleaner apply --recommended
```

## CLI Guide

The cleaner has two main ways to work:

- `scan` / `report` / `apply` for scriptable CLI usage
- `interactive` for a visual manager with previews and direct actions

### Core Commands

```bash
claude-cleaner scan
claude-cleaner interactive
claude-cleaner interactive --legacy
claude-cleaner interactive --force
claude-cleaner apply --recommended
claude-cleaner apply --recommended --action delete --force
claude-cleaner report
claude-cleaner report --json
claude-cleaner config show
claude-cleaner config init --force
claude-cleaner config wizard
claude-cleaner config wizard --plain
claude-cleaner config path
claude-cleaner doctor
claude-cleaner undo <run-id>
claude-cleaner pin <project-id>
claude-cleaner unpin <project-id>
```

### Scan And Report

`scan` walks the Claude root, writes a JSON inventory under the cache base, and prints a readable summary.

```bash
claude-cleaner scan
claude-cleaner report
claude-cleaner report --json
```

Use `report --json` when you want the raw inventory for `jq`, automation, or debugging the recommendation engine.

### Interactive Manager

`interactive` opens the full-screen Python TUI by default.

```bash
claude-cleaner interactive
claude-cleaner interactive --tui
claude-cleaner interactive --legacy
```

Use `--legacy` when you specifically want the older `fzf` + `gum` flow. Use `--tui` when you want the curses interface and do not want fallback behavior.

Delete actions inside the interactive manager are intentionally blocked unless the session was launched with `--force`.

```bash
claude-cleaner interactive --force
```

Without `--force`, the TUI still supports archive, pin, restore, rescan, and config editing, but `x` will refuse permanent deletion.

### Apply And Undo

`apply --recommended` is the non-interactive version of acting on the recommendation set.

```bash
claude-cleaner apply --recommended
claude-cleaner apply --recommended --action archive
claude-cleaner apply --recommended --action delete --force
```

Archive mode is the default and creates an undoable run manifest. Delete mode is destructive and always requires `--force`.

To restore a previous archive run:

```bash
claude-cleaner undo 20260321-220000-12345
```

### Config And Policy

The cleaner uses JSON for persistent tuning because the project already depends on `jq`.

```bash
claude-cleaner config show
claude-cleaner config init --force
claude-cleaner config wizard
claude-cleaner config wizard --plain
claude-cleaner config path
```

Precedence is:

- built-in defaults
- persisted `config.json`
- CLI flags for the current run

### Pinning

Pinning protects a project from recommendations and archive/delete actions driven by the cleanup policy.

```bash
claude-cleaner pin <project-id>
claude-cleaner unpin <project-id>
```

Pins are stored in the state file and are respected by both the CLI and the TUI.

## TUI Guide

The default `interactive` command opens a full-screen curses TUI. It reuses the same inventory, preview, archive, delete, pin, unpin, restore, and rescan logic as the shell implementation.

The TUI exposes four views:

- `Projects`: inspect whole projects, mark several at once, archive/delete, pin/unpin
- `Recommended`: review the current recommendation set by candidate type
- `Sessions`: inspect and prune session bundles inside active projects
- `Archives`: inspect previous runs and restore them

### Global Keys

- arrow keys or `h/j/k/l`: move
- `Space`: mark or unmark the current row
- `Enter`: quick mark on the current row
- `a`: archive current or marked items
- `x`: delete current or marked items, only if launched with `--force`
- `p`: pin or unpin projects in the `Projects` view
- `u`: restore archive runs in the `Archives` view
- `r`: rescan Claude state
- `g`: open the config wizard from inside the TUI
- `/`: jump to an item by title
- `q`: quit

### Badges And Legend

The footer now shows a live legend for the current tab.

In `Projects` and `Sessions`:

- `KEEP`: kept by current policy
- `REC`: recommended cleanup
- `PIN`: pinned project

In `Recommended`:

- `PROJ`: whole-project recommendation
- `SESS`: session-bundle recommendation
- `ART`: orphan artifact recommendation

In `Archives`:

- `ARCHIVE`: archive run
- `DELETE`: destructive run
- `RESTORE`: undo/restore action

### Reading The Interface

The selection lists are optimized for narrow panes:

- projects are grouped by workspace root like `~`, `~/dev`, `~/dev/projects`, or `/tmp`
- Claude internal project slugs stay hidden; the picker shows readable project names from the session `cwd`
- the `KEEP` badge uses the active Oasis success green palette when the terminal supports 256 colors
- the details pane shows the full source path, reclaimable size, reasons, and bundled paths

Project previews show:

- total footprint
- external artifact size
- memory files kept in the project
- largest sessions
- recommended cleanup candidates for that project

Session previews show:

- full size breakdown
- ages
- every path in the bundle that will be archived or deleted

### TUI Safety Model

- `a` is safe by default because it archives first and keeps an undo path
- `x` is destructive and requires launching `interactive` with `--force`
- `u` is only available in the `Archives` view
- `p` is only available in the `Projects` view

## Config Guide

- Default config path: `~/.config/claude-cleaner/config.json`
- Show the current effective config: `claude-cleaner config show`
- Write the current effective config to disk: `claude-cleaner config init --force`
- Open the guided wizard: `claude-cleaner config wizard`
- Print the active config path: `claude-cleaner config path`

The wizard is implemented in Python standard library code. On a real terminal it opens a full-screen visual TUI with section navigation, inline editing, help text, save/quit controls, and reset-to-loaded-value support. In non-interactive contexts it falls back to the plain prompt flow automatically. You can also force the fallback mode with `claude-cleaner config wizard --plain`.

The visual wizard uses these keys:

- arrow keys or `h/j/k/l` to move
- `Enter` to edit a field
- `Space` to toggle booleans
- `d` to reset the current field to the loaded value
- `s` to save and exit
- `q` to quit

The config file contains four groups:

- `paths`: `config_file`, `root`, `cache_base`, `state_file`
- `policy`: retention windows, size budget, and minimum-size thresholds
- `interactive`: report-on-start, auto-rescan, and preview limits
- `report`: text report sizing

Example:

```json
{
  "paths": {
    "config_file": "/home/fer/.config/claude-cleaner/config.json",
    "root": "/home/fer/.claude",
    "cache_base": "/home/fer/.cache/claude-cleaner",
    "state_file": "/home/fer/.config/claude-cleaner/state.json"
  },
  "policy": {
    "keep_recent_projects": 8,
    "keep_sessions_per_project": 4,
    "project_retention_days": 45,
    "session_retention_days": 21,
    "debug_retention_days": 14,
    "file_history_retention_days": 21,
    "ephemeral_retention_days": 14,
    "session_env_retention_days": 21,
    "project_max_size_mb": 512,
    "project_min_size_mb": 0,
    "session_min_size_mb": 0,
    "artifact_min_size_kb": 0,
    "size_prune_grace_days": 7
  },
  "interactive": {
    "show_report_on_start": true,
    "rescan_after_actions": true,
    "project_preview_top_sessions": 8,
    "archive_preview_entries": 12
  },
  "report": {
    "top_projects_limit": 10
  }
}
```

## Recommended Knobs

The most useful policy controls are:

- `project_max_size_mb`: the project budget before size-based session pruning starts
- `keep_sessions_per_project`: how many recent sessions remain protected in active projects
- `session_retention_days`: the age threshold for session bundle cleanup
- `project_retention_days`: the age threshold for whole-project archive recommendations
- `project_min_size_mb`, `session_min_size_mb`, `artifact_min_size_kb`: opt-in noise filters for tiny candidates
- `size_prune_grace_days`: prevents size-budget pruning from touching very recent sessions
- `session_env_retention_days`: lets `session-env` cleanup be tuned independently from session bundles

The most useful UX controls are:

- `show_report_on_start`: skip the initial summary if scans are already familiar
- `rescan_after_actions`: disable automatic rescans if you want faster batch operations
- `project_preview_top_sessions`: keep previews shorter or deeper
- `archive_preview_entries`: control archive preview density
- `top_projects_limit`: make text reports shorter or more exhaustive

## Common Workflows

Archive recommended cleanup from the CLI:

```bash
claude-cleaner apply --recommended
```

Open the TUI, inspect projects, and archive interactively:

```bash
claude-cleaner interactive
```

Open the TUI with delete enabled:

```bash
claude-cleaner interactive --force
```

Use a stricter one-off policy without editing config:

```bash
claude-cleaner scan \
  --keep-sessions-per-project 2 \
  --session-retention-days 14 \
  --project-max-size-mb 256
```

Run against an alternate Claude root for testing:

```bash
claude-cleaner \
  --root /tmp/test-claude-root \
  --cache-base /tmp/test-claude-cache \
  --state-file /tmp/test-claude-state.json \
  scan
```

## State And Output

- Config: `~/.config/claude-cleaner/config.json`
- Runs: `~/.cache/claude-cleaner/runs/<run-id>/inventory.json`
- Archives: `~/.cache/claude-cleaner/archives/<run-id>/manifest.json`
- Pins: `~/.config/claude-cleaner/state.json`

You can override those with:

```bash
--config PATH
--cache-base PATH
--state-file PATH
--root PATH
```

## Safety Notes

- Archive is the default execution mode.
- Delete mode requires `--force`.
- Interactive delete with `x` requires launching `interactive` with `--force`.
- Undo only works for archive runs.
- The tool checks for active `claude` / `claude-code` processes before mutating data.
- Archive/delete targets are validated so they cannot escape `--root`.
- Undo restore targets are validated so manifests cannot restore outside `--root`.
- Mutating commands acquire a lock under the cache base to avoid concurrent runs.

## Verification

Run the smoke test:

```bash
bash tests/smoke.sh
```

Run the full local verification set:

```bash
make test
```
