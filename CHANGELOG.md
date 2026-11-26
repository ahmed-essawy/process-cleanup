# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-11-25

### Added

- Agent skill `process-cleanup` for Claude Code and any AI coding agent with a local shell on a Windows PC, with an environment gate and one checklist.
- Read-only scan, `scan.ps1`, that measures running programs twice and writes `snapshot.json`.
- Four categories: leftover helpers from closed terminals (ticked), busy leftovers (one row per tool), not responding and idle in the background (all unticked). Busy leftovers are never recommended.
- Guarded close, `close.ps1`, that checks every program again before closing, stops windowless programs directly, asks windowed programs to close first and stops them after a wait, and never elevates.
- Dry run with `-DryRun`.
- Three checklist layers: an inline widget, the agent's multi-select question and a numbered table.
- `rules.json` as the single source of protected programs, leftover tools and thresholds.
- Sandboxed Pester tests that close only dummy programs they start.
- Claude Code plugin and marketplace manifests.

[1.0.0]: https://github.com/ahmed-essawy/process-cleanup/releases/tag/v1.0.0
