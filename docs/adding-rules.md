# Adding rules

All rules live in `skills/process-cleanup/rules/rules.json`: UTF-8 without BOM, 2-space indent. The scripts read this one file. The current file is the reference for every field below.

## Protect a program

A protected program is never listed, whatever it does.

- To protect a program by name, add its file name in lowercase and without `.exe` to `protectedNames`.
- To protect everything in a folder, add the folder to `protectedPaths`. Anything under it is protected.

Write folders with `/` as the separator and start them with a `${VAR}` token, never with a user name or a typed `C:\Users` path.

## Add a leftover tool

A leftover tool is a small command line program that can be left behind by a closed terminal.

- Add its lowercase name without `.exe` to `leftoverTools.names`.
- Add the folder it runs from to `leftoverTools.folders`.

Both must match. A tool counts as a leftover only when its name is in the names list and its folder is in the folders list. A tool outside the listed folders is never a leftover.

## Path tokens

A folder entry may use these tokens: `${SystemRoot}`, `${ProgramFiles}`, `${ProgramFiles(x86)}`, `${ProgramData}`, `${LOCALAPPDATA}`, `${APPDATA}` and `${USERPROFILE}`. A token that is unset or empty drops that entry, so a missing variable can never collapse a path to a drive root. Literal drive paths are allowed only for well-known tool installs.

## Thresholds and categories

The thresholds and the four categories are fixed. They set what counts as quiet, old and large, and which categories are ticked. A change to either, and any change that removes a protection, adds a category or loosens a threshold, needs a safety review note in the pull request: what could now be offered for closing that was not before, and why that is safe. The pull request template asks for this note.

## Choosing what to protect

- When unsure, protect. A protected program only costs a missed cleanup. An unprotected one can cost lost work.
- Protect a program by name when it is the same everywhere, and by folder when its files live in one place.

## Tests to run

Run these from the repo root before you open a pull request:

```
powershell -NoProfile -Command "Import-Module Pester -RequiredVersion 5.7.1; Invoke-Pester tests -CI"
pwsh -NoProfile -Command "Import-Module Pester -RequiredVersion 5.7.1; Invoke-Pester tests -CI"
```

The first runs the Pester suite on Windows PowerShell 5.1 and the second on PowerShell 7. The rules tests fail when `rules.json` breaks its shape.

## Changing a rule in your copy

Edit `rules.json` in your own copy or fork. There is no override file and no config file.
