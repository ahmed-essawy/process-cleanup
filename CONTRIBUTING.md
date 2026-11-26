# Contributing

Thank you for helping. This project closes programs on real machines, so safety comes before features.

## Setup

Windows 10 or 11 only:

- Windows PowerShell 5.1 and PowerShell 7
- Pester 5.7.1
- PSScriptAnalyzer 1.25.0
- Claude Code, to validate the plugin

## Run the checks

```
pwsh -NoProfile -Command "Invoke-ScriptAnalyzer -Path skills -Recurse -Settings PSScriptAnalyzerSettings.psd1 -EnableExit"
pwsh -NoProfile -Command "Invoke-ScriptAnalyzer -Path tests -Recurse -Settings PSScriptAnalyzerSettings.psd1 -EnableExit"
powershell -NoProfile -Command "Import-Module Pester -RequiredVersion 5.7.1; Invoke-Pester tests -CI"
pwsh -NoProfile -Command "Import-Module Pester -RequiredVersion 5.7.1; Invoke-Pester tests -CI"
claude plugin validate .
```

The Pester suite runs on both editions and takes several minutes.

## Test rules

- Write the test first, then the code.
- Tests close only dummy programs that they start themselves.
- Tests run in a sandbox state folder and never touch the real one.
- Never need admin rights.

## Safety review

Every pull request completes the checklist in the pull request template. Any change that removes a protection, adds a category or loosens a threshold needs a safety review note in the pull request.

## Commit messages

Use Conventional Commits, imperative mood, with a lower case subject. Example:

```
feat(rules): protect a new security program
```

## Style

- No code comments.
- No em or en dash in any text.
- PowerShell files are ASCII only.
