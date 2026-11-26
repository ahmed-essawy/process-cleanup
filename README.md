# process-cleanup

[![CI](https://github.com/ahmed-essawy/process-cleanup/actions/workflows/ci.yml/badge.svg)](https://github.com/ahmed-essawy/process-cleanup/actions/workflows/ci.yml) [![License](https://img.shields.io/github/license/ahmed-essawy/process-cleanup)](LICENSE) [![Release](https://img.shields.io/github/v/release/ahmed-essawy/process-cleanup)](https://github.com/ahmed-essawy/process-cleanup/releases)

process-cleanup is an Agent Skill that finds leftover, frozen and idle programs slowing down a Windows PC and closes only the ones you tick. It works in Claude Code and in any other AI coding agent that can run shell commands on your PC, such as Codex CLI, Gemini CLI, GitHub Copilot, Cursor, Windsurf, Cline, OpenCode and Antigravity.

## Safety first

Scanning is read-only, and nothing is closed before you choose.

| Category | In the checklist | Example | Closed when |
|---|---|---|---|
| Leftover helpers from closed terminals | one group row, ticked and recommended | a `tail` or `sleep` left behind after a terminal window was closed, with no window and no activity | you leave it ticked |
| Busy leftovers | one row per tool, for example `tail (53)`, unticked | a leftover helper that is still using the processor or the disk | you tick it |
| Not responding | one row per program, unticked | a program with a window that Windows reports as frozen | you tick it |
| Idle in the background | one row per program, unticked | a large program with no window that was quiet during the check and whose parent program is no longer running | you tick it |

Busy leftovers are never recommended or ticked in advance. Windows itself, security software, drivers, other users' programs and the agent running the skill are never listed. The skill never asks for administrator rights. Read the full model in [docs/safety-model.md](docs/safety-model.md).

## Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 or PowerShell 7.
- An AI coding agent with a real shell on the PC you want to clean. Claude Code works, and so does every agent under Install.

### Chat-only apps

Chat-only apps (claude.ai, ChatGPT and Gemini on the web or on mobile) and cloud agents or sandboxes have no shell on your PC, so anything they run happens on a remote server. The skill detects this and stops with the one message `This skill needs an AI coding agent running on your Windows PC.`

### Agents that sandbox commands

Some agents run commands in a sandbox limited to the current workspace. The scan reads the process list of the whole PC and the close can stop programs started elsewhere, so approve the two script commands to run outside the sandbox when the agent asks. Otherwise they fail with access errors.

## Install

Every agent below loads Agent Skills, a folder with a `SKILL.md` file. Installing means copying `skills/process-cleanup` into the agent's personal skills folder. The folders come from each agent's official docs (checked November 2026), linked in each section.

Clone the repo once (PowerShell):

```powershell
git clone https://github.com/ahmed-essawy/process-cleanup.git "$env:TEMP\process-cleanup"
```

| Agent | Personal skills folder | Docs |
|---|---|---|
| Claude Code | `~/.claude/skills/` | [Claude Code skills](https://code.claude.com/docs/en/skills) |
| OpenAI Codex CLI | `~/.agents/skills/` | [Codex skills](https://learn.chatgpt.com/docs/build-skills) |
| Gemini CLI | `~/.gemini/skills/` | [Gemini CLI skills](https://geminicli.com/docs/cli/skills/) |
| GitHub Copilot (VS Code agent mode and Copilot CLI) | `~/.copilot/skills/` | [VS Code agent skills](https://code.visualstudio.com/docs/copilot/customization/agent-skills) |
| Cursor | `~/.cursor/skills/` | [Cursor skills](https://cursor.com/docs/context/skills) |
| Windsurf (Devin Desktop) | `~/.agents/skills/` | [Devin Desktop skills](https://docs.devin.ai/desktop/cascade/skills) |
| Cline | `~/.cline/skills/` | [Cline skills](https://docs.cline.bot/features/skills) |
| OpenCode | `~/.agents/skills/` | [OpenCode skills](https://opencode.ai/docs/skills/) |
| Google Antigravity | `~/.gemini/config/skills/` | [Antigravity skills](https://antigravity.google/docs/skills) |

Tip: one copy in ~/.agents/skills is read by Codex CLI, Gemini CLI, GitHub Copilot CLI, Cursor, Windsurf (Devin Desktop) and OpenCode. On Windows, ~ is your user folder ($HOME in PowerShell).

### Claude Code

Personal skills folder: ~/.claude/skills/. Docs: [skills](https://code.claude.com/docs/en/skills), [plugins](https://code.claude.com/docs/en/discover-plugins).

```powershell
New-Item -ItemType Directory -Force "$HOME\.claude\skills" | Out-Null; Copy-Item -Recurse -Force "$env:TEMP\process-cleanup\skills\process-cleanup" "$HOME\.claude\skills\"
```

Or install it as a plugin. Inside Claude Code:

```
/plugin marketplace add ahmed-essawy/process-cleanup
/plugin install process-cleanup@process-cleanup
```

From a terminal:

```
claude plugin marketplace add ahmed-essawy/process-cleanup
claude plugin install process-cleanup@process-cleanup
```

The copied skill is `/process-cleanup`, the plugin skill is `/process-cleanup:process-cleanup`, and both also start from a matching request.

### OpenAI Codex CLI

Personal skills folder: ~/.agents/skills/. Docs: [Codex skills](https://learn.chatgpt.com/docs/build-skills).

```powershell
New-Item -ItemType Directory -Force "$HOME\.agents\skills" | Out-Null; Copy-Item -Recurse -Force "$env:TEMP\process-cleanup\skills\process-cleanup" "$HOME\.agents\skills\"
```

### Gemini CLI

Personal skills folder: ~/.gemini/skills/. Docs: [Gemini CLI skills](https://geminicli.com/docs/cli/skills/), [transition to Antigravity CLI](https://developers.googleblog.com/an-important-update-transitioning-gemini-cli-to-antigravity-cli/).

```powershell
New-Item -ItemType Directory -Force "$HOME\.gemini\skills" | Out-Null; Copy-Item -Recurse -Force "$env:TEMP\process-cleanup\skills\process-cleanup" "$HOME\.gemini\skills\"
```

On June 18, 2026 Google replaced Gemini CLI with Antigravity CLI for free, Google One and AI Pro or Ultra users. It still runs with paid Gemini API keys and Gemini Code Assist Standard or Enterprise. Antigravity users follow [Google Antigravity](#google-antigravity).

### GitHub Copilot (VS Code agent mode and Copilot CLI)

Personal skills folder: ~/.copilot/skills/. Docs: [VS Code agent skills](https://code.visualstudio.com/docs/copilot/customization/agent-skills), [Copilot CLI skills](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-skills).

```powershell
New-Item -ItemType Directory -Force "$HOME\.copilot\skills" | Out-Null; Copy-Item -Recurse -Force "$env:TEMP\process-cleanup\skills\process-cleanup" "$HOME\.copilot\skills\"
```

VS Code agent mode and Copilot CLI both read ~/.copilot/skills.

### Cursor

Personal skills folder: ~/.cursor/skills/. Docs: [Cursor skills](https://cursor.com/docs/context/skills).

```powershell
New-Item -ItemType Directory -Force "$HOME\.cursor\skills" | Out-Null; Copy-Item -Recurse -Force "$env:TEMP\process-cleanup\skills\process-cleanup" "$HOME\.cursor\skills\"
```

### Windsurf (Devin Desktop)

Personal skills folder: ~/.agents/skills/. Docs: [Devin Desktop skills](https://docs.devin.ai/desktop/cascade/skills), [Devin Desktop FAQ](https://docs.devin.ai/desktop/devin-desktop-faq).

```powershell
New-Item -ItemType Directory -Force "$HOME\.agents\skills" | Out-Null; Copy-Item -Recurse -Force "$env:TEMP\process-cleanup\skills\process-cleanup" "$HOME\.agents\skills\"
```

Windsurf is now Devin Desktop; its skills docs list ~/.agents/skills as a global skills folder.

### Cline

Personal skills folder: ~/.cline/skills/. Docs: [Cline skills](https://docs.cline.bot/features/skills).

```powershell
New-Item -ItemType Directory -Force "$HOME\.cline\skills" | Out-Null; Copy-Item -Recurse -Force "$env:TEMP\process-cleanup\skills\process-cleanup" "$HOME\.cline\skills\"
```

### OpenCode

Personal skills folder: ~/.agents/skills/. Docs: [OpenCode skills](https://opencode.ai/docs/skills/).

```powershell
New-Item -ItemType Directory -Force "$HOME\.agents\skills" | Out-Null; Copy-Item -Recurse -Force "$env:TEMP\process-cleanup\skills\process-cleanup" "$HOME\.agents\skills\"
```

### Google Antigravity

Personal skills folder: ~/.gemini/config/skills/. Docs: [Antigravity skills](https://antigravity.google/docs/skills).

```powershell
New-Item -ItemType Directory -Force "$HOME\.gemini\config\skills" | Out-Null; Copy-Item -Recurse -Force "$env:TEMP\process-cleanup\skills\process-cleanup" "$HOME\.gemini\config\skills\"
```

### Any other agent with a local shell

Copy `skills/process-cleanup` to any folder in your home folder, then add one line to that agent's own instructions or rules file:

```
When I ask to free memory or CPU, read and follow <absolute path>/process-cleanup/SKILL.md; its scripts are in the scripts folder next to it.
```

Restart the agent or start a new session so it loads the skill.

## How to use

### Example prompts

- "my PC is slow"
- "close leftover processes"
- "free some memory"
- "what is using my CPU"

In Claude Code you can also type `/process-cleanup`.

### What happens, step by step

1. Gate: the agent checks it has a shell on this PC and stops with a message when it does not.
2. Question: it asks one question, "What should I free up?", with the choices Memory and CPU. The answer only changes the order of the rows and adds a CPU column.
3. Scan: it runs the read-only scan, which takes a few seconds and writes a snapshot file.
4. Checklist: it shows one checklist with the four categories. Leftover helpers are ticked, everything else is unticked.
5. Close: only after you answer, it closes only the ticked rows. Each program is checked again right before it is closed, and a program that changed since the scan is skipped.
6. Result: it prints the before and after lines, for example `Programs: 860 -> 753 | Memory in use: 25.1 GB -> 24.6 GB (freed 0.5 GB) | CPU: 34% -> 21%`, then `Closed 107 (1 needed force) | Skipped 1 | Failed 0`, plus one line naming anything that was not closed.

When nothing qualifies, the agent says `Nothing to clean.` with the current totals.

### The checklist

The checklist has three layers, and the agent uses the first one it can show:

1. An inline widget with one group row for the leftover helpers and one row per other program, with buttons to close the selection or close nothing.
2. The agent's multi-select question, one question per category.
3. A numbered table. You reply with the numbers to close, `ok` for the recommended set, or `none`.

Every row shows a friendly name, the reason it was listed and how much memory closing it frees. Rows never show process ids, paths or command lines.

### Dry run

A dry run checks everything and closes nothing:

```
powershell -NoProfile -ExecutionPolicy Bypass -File skills/process-cleanup/scripts/close.ps1 -Ids leftover -DryRun
```

It ends with `Dry run: nothing closed. Would close <n> programs, about <size>.`

### Where files go

| File | Location |
|---|---|
| `snapshot.json` | `%LOCALAPPDATA%\process-cleanup\snapshot.json` |
| `close.log` | `%LOCALAPPDATA%\process-cleanup\close.log` |

Nothing else is written. The scripts refuse a state folder inside a Temp folder, a folder link or a folder owned by someone else.

### Run the scripts without an agent

From the cloned repo:

```
powershell -NoProfile -ExecutionPolicy Bypass -File skills/process-cleanup/scripts/scan.ps1 -Focus memory
powershell -NoProfile -ExecutionPolicy Bypass -File skills/process-cleanup/scripts/close.ps1 -Ids leftover
```

Open `snapshot.json` to see the rows and their ids. The id of the group row is `leftover`, and every other row has its own id. Pass several ids as a comma list.

| Script | Exit code | Meaning |
|---|---|---|
| `scan.ps1` | 0 | snapshot written |
| `scan.ps1` | 2 | invalid argument or not Windows |
| `scan.ps1` | 3 | state folder refused |
| `scan.ps1` | 4 | rules file invalid |
| `close.ps1` | 0 | no program failed to close (skipped and refused are not failures) |
| `close.ps1` | 1 | at least one program failed to close |
| `close.ps1` | 2 | invalid argument or not Windows |
| `close.ps1` | 3 | state folder or snapshot refused, or snapshot missing |
| `close.ps1` | 4 | rules file invalid |
| `close.ps1` | 6 | snapshot too old or from another session, scan again |

Always run the dry run first. Every step is explained in [docs/how-it-works.md](docs/how-it-works.md).

## Add or protect a program

To make sure a program is never offered for closing, or to teach the scan a new leftover tool, follow [docs/adding-rules.md](docs/adding-rules.md). If a program was offered and must never be, open a [Protect a program issue](https://github.com/ahmed-essawy/process-cleanup/issues/new?template=protect_a_program.md).

## FAQ

### Which AI agents does it work with?

Any AI coding agent whose shell runs on your Windows PC. Install steps for the common ones are under [Install](#install).

### Will it close my work?

Only the rows you tick. Programs with a window are asked to close first, like clicking the X, and are stopped only if they are still running after the wait. Programs without a window are stopped directly. Nothing is closed without your selection.

### Why is a program I want closed not listed?

It may be protected (Windows, security software, drivers, other users' programs and the agent itself), too young, still busy, or outside the rules. The rules are in `skills/process-cleanup/rules/rules.json`.

### Why does it never ask for admin rights?

It only closes programs that run as you, and it never elevates. A program it cannot close is reported as failed.

### Where does it write its files?

`snapshot.json` and `close.log` in `%LOCALAPPDATA%\process-cleanup`, see [Where files go](#where-files-go).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Report anything that could close the wrong program through [SECURITY.md](SECURITY.md). Everyone taking part follows the [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## License

MIT, see [LICENSE](LICENSE).
