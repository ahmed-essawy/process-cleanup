# How it works

## The flow

Any AI coding agent with a shell on your PC runs the same flow:

1. Gate: the agent checks that it has a shell on this Windows PC and stops with a message when it does not.
2. Question: it asks one question, "What should I free up?", with the choices Memory and CPU.
3. Scan: `scan.ps1` measures the running programs read-only and writes `snapshot.json`.
4. Classify: every program is checked against `skills/process-cleanup/rules/rules.json` and lands in at most one of four categories, or is left out.
5. Checklist: the agent shows one checklist. Leftover helpers are ticked, everything else is unticked.
6. Close: after you answer, `close.ps1` closes only the selected rows.
7. Result: the agent prints the before and after lines, plus any skipped or failed programs.

## Scan

```
powershell -NoProfile -ExecutionPolicy Bypass -File scan.ps1 [-Focus <cpu|memory>] [-StateDir <string>] [-RulesPath <string>]
```

| Parameter | Default | Meaning |
|---|---|---|
| `-Focus` | `memory` | the order of the rows and the CPU column, see Rows |
| `-StateDir` | `%LOCALAPPDATA%\process-cleanup` | folder that receives `snapshot.json` |
| `-RulesPath` | `rules/rules.json` next to the scripts | rules file to use |

`-ExecutionPolicy Bypass` applies to that one process only. It is not an elevation.

The scan never closes, suspends or changes a program. It writes only `snapshot.json` inside the state folder.

On success the scan prints one line:

```
Scan complete: <path of snapshot.json> (<rows> rows, <checked> programs checked)
```

| Exit code | Meaning | stderr |
|---|---|---|
| 0 | snapshot written (also with zero rows) | none |
| 2 | invalid argument or not Windows | `Invalid argument: <detail>` or `Unsupported OS: <name>` |
| 3 | state folder inside Temp, a folder link, owned by someone else, or not creatable | `State folder refused: <path> <reason>` |
| 4 | rules file missing, not valid JSON or failing its checks | `Rules file invalid: <path>` |

## Two samples: quiet now and quiet over its life

Windows keeps no "last active" time per program, so the scan proves that a program is silent with two signals.

- Quiet now: the scan reads every program twice, a few seconds apart (the sample gap in the rules file). A program is quiet now when its CPU time grew by almost nothing and its file transfer counts did not grow between the two samples.
- Quiet over its life: the scan divides the CPU time a program has used in total by its age (its lifetime CPU share), and the file data it has moved in total by its age in hours (its lifetime transfer per hour). A program is quiet over its life when both stay at or under the limits in the rules file.

## The four categories

A program lands in at most one category, checked in this order. Protected programs are removed first and never reach a category.

| Category | Plain conditions |
|---|---|
| Leftover helpers from closed terminals | a tool from the leftover list, running from one of the listed folders, whose parent program is gone, with no window, old enough, quiet now and quiet over its life, and no running child that is not a leftover tool |
| Busy leftovers | the same as a leftover helper, except that it is not quiet now or not quiet over its life, and no running child that is not a leftover tool |
| Not responding | has a window, and Windows reported it as not responding at two separate checks |
| Idle in the background | no window, using a large amount of memory, old enough, quiet now, with low lifetime transfer, and not a leftover tool, and whose parent program is gone (a helper of a running app is never listed, whatever the parent's name) |

A parent program counts as gone when its process no longer exists, or when the process now using that number was created after the child, which means Windows reused the number. A parent that is still alive never makes a program a leftover, and a missing parent alone never lists anything.

Extra copies of a program are never flagged for being copies. The exact limits are in `rules.json` and are not repeated here.

## Rows

- Quiet leftover helpers share one group row, with the id `leftover`, ticked and recommended.
- Busy leftovers share one unticked row per tool name, with the id `busy-leftover-<tool>`. Every other program has its own row, unticked.
- Busy leftovers are never in the group row and are never recommended or ticked in advance.
- Rows are ordered by category, in the order of the table above. Inside a category, the Memory focus orders by memory freed, and the CPU focus orders by CPU use during the sample and then by memory freed.
- The focus only changes the order and adds a CPU column. It never changes which programs are listed.

Each row has a friendly name, a plain reason, the memory it frees and, for a group, how many programs it holds. The snapshot also records process ids, creation times and paths so the close can check them again. The agent never shows them.

## Close

```
powershell -NoProfile -ExecutionPolicy Bypass -File close.ps1 -Ids <string[]> [-DryRun] [-StateDir <string>] [-RulesPath <string>]
```

| Parameter | Default | Meaning |
|---|---|---|
| `-Ids` | required | row ids from the snapshot; a comma list is accepted, blanks are dropped and repeats are removed |
| `-DryRun` | off | check everything and report what would happen, closing nothing |
| `-StateDir` | `%LOCALAPPDATA%\process-cleanup` | folder with `snapshot.json` and `close.log` |
| `-RulesPath` | `rules/rules.json` next to the scripts | rules file to use |

The close works in this order:

1. An id that is not in the snapshot is refused.
2. A snapshot older than the age limit, or made in another Windows session, stops the whole run before anything is closed.
3. Each program of a selected row is checked again after a fresh two second sample: it is skipped when it is gone, when its process number now belongs to a different program, when it is protected now, or when it no longer belongs to the category it was selected from (for example a leftover helper that became busy, or a frozen window that recovered).
4. A dry run reports `would close` for each remaining program and stops.
5. Programs without a window are stopped directly, one process at a time.
6. Programs with a window are asked to close first, like clicking the X. All of them get the same wait, and any that is still running after the wait is stopped.

The close never closes by program name, never closes a whole process tree, never raises its own rights and never touches a program that is not in a selected row.

Each program ends as one of: closed (the polite close worked), forced (the polite close timed out and the program was stopped), stopped (no window, stopped directly), skipped (changed since the scan), failed (Windows refused or an error occurred) or refused (the id was unknown).

The result is a short summary:

```
Programs: 860 -> 753 | Memory in use: 25.1 GB -> 24.6 GB (freed 0.5 GB) | CPU: 34% -> 21%
Closed 107 (1 needed force) | Skipped 1 | Failed 0
Not closed: Node.js JavaScript Runtime (changed since the scan)
```

The last line is left out when nothing was skipped or failed. A dry run ends with `Dry run: nothing closed. Would close <n> programs, about <size>.`

| Exit code | Meaning |
|---|---|
| 0 | no program failed (refused and skipped are not failures) |
| 1 | at least one program failed |
| 2 | invalid argument or not Windows |
| 3 | state folder or snapshot refused, or snapshot missing |
| 4 | rules file invalid |
| 6 | snapshot too old or from another session, run the scan again |

## State folder and log

Both scripts use `%LOCALAPPDATA%\process-cleanup`. They refuse a folder inside a Temp folder, a folder link and a folder owned by someone else.

`close.log` is a tab-separated text file. Each run writes a start line, one line per program with its outcome, and an end line that records how many programs failed.
