---
name: process-cleanup
description: Find and close leftover, frozen and idle programs that slow down a Windows PC, from one checklist, closing only what the user ticks. Use when the user says "PC is slow", "close stuck programs", "kill leftover processes", "free memory" or "high CPU". Needs an AI coding agent with a shell on the Windows PC.
---

# Process cleanup

Find leftover programs that slow down this Windows PC, let the user tick what to close, and close only that.

Output rule: show only the gate message, the focus question, the checklist and the result lines. Write no other text: no plans, no explanations, no progress notes and no follow-up offers.

Script paths: every script command below starts with `${CLAUDE_SKILL_DIR}`, which Claude Code fills in. In any other agent, replace it with the absolute path of the folder that holds this SKILL.md (the scripts are in its scripts/ subfolder).

## 0. Environment gate

Requirement: a shell tool whose commands run natively on the Windows PC to clean.

Check: run

```
powershell -NoProfile -Command '$PSVersionTable.PSVersion; [Environment]::OSVersion.Platform'
```

Stop when there is no shell tool, the command fails, or the platform is not `Win32NT`. Chat-only apps and cloud or remote sandboxes cannot run this skill.

If the agent runs commands in a sandbox limited to the workspace, ask the user once to allow the two script commands below to run outside it.

When stopping, reply only with this line:

> This skill needs an AI coding agent running on your Windows PC.

## 1. Focus

Ask one question: "What should I free up?" with the two choices `Memory` and `CPU`. Use the agent's question tool when it has one, else ask it as one line. Ask nothing else and show nothing else before the checklist.

## 2. Scan (read-only)

```
powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_SKILL_DIR}/scripts/scan.ps1" -Focus <memory|cpu>
```

`<memory|cpu>` comes from the answer: `Memory` gives `memory`, `CPU` gives `cpu`.

Exit 0: read `%LOCALAPPDATA%\process-cleanup\snapshot.json`. Any other exit code: print the script's stderr line and stop.

## 3. Checklist

Rows are the snapshot `rows` in file order, grouped by category in the order of `rules/rules.json`. Each row shows its `name`, the `reason`, the size of `freesBytes` (MB below 1 GB, else GB with one decimal) and, when `count` is above 1, the count in brackets after the name, for example `tail (53)`. Only rows whose `recommended` is true start ticked. Never show PIDs, paths or command lines.

No rows: reply with one line and stop:

`Nothing to clean. Programs: <processCount> | Memory in use: <memoryUsedBytes> of <memoryTotalBytes> | CPU: <cpuLoadPercent>%`

Sizes use the same MB and GB rule.

Layer 1: when the agent can render an inline widget, show `assets/checklist.html` with its `const DATA` replaced by the snapshot's `focus`, `totals` and `rows`.

Layer 2: otherwise use the multi-select question tool. One question per category, up to 4 rows per question and 4 questions per prompt. A category with more than 4 rows is split into further questions of up to 4 rows in file order, and questions beyond 4 go into further prompts until every row was offered. The option label is the `name`, followed by ` (<count>)` when `count` is above 1, and the description is the reason and size, plus `CPU <cpuPercent>%` when the snapshot `focus` is `cpu`. The label of a row whose `recommended` is true ends with ` (Recommended)`.

Layer 3: otherwise print a numbered table, one number per row, with the columns `#`, `Program` (the `name` followed by ` (<count>)` when `count` is above 1), `Why`, `Memory`, then `CPU` only when the snapshot `focus` is `cpu`, and `Default` (`yes` for rows whose `recommended` is true, else `no`), then one line:

`Reply with the numbers to close, ok for the recommended set, or none.`

## 4. Close

Only after the user answers:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_SKILL_DIR}/scripts/close.ps1" -Ids <id1,id2>
```

Pass exactly the selected row ids and never add an id the user did not select.

- `ok` means `-Ids` with the ids of every row whose `recommended` is true; when no row is recommended, `ok` ends with the one line `Nothing closed.`
- `none`, an empty selection or the widget text `Close nothing` ends with the one line `Nothing closed.`
- The widget text `Close these ids: a,b` means `-Ids a,b`.
- Exit 6: run section 2 again and show the new checklist.
- Exit 2, 3 or 4: print the stderr line and stop.

## 5. Result

Print the script's stdout lines verbatim and nothing else.
