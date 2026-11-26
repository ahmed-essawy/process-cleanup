# Safety model

## The four categories

| Category | Default in the checklist | Meaning |
|---|---|---|
| Leftover helpers from closed terminals | ticked, one group row | small command line tools left running after the terminal that started them was closed, with no window and no activity |
| Busy leftovers | unticked, one row per tool | the same kind of tool, but still using the processor or the disk, so it may still feed something you use |
| Not responding | unticked, one row each | programs with a window that Windows reports as frozen |
| Idle in the background | unticked, one row each | large programs without a window that were quiet during the check and are not helpers of a running app |

Scanning is read-only. Nothing is closed before you answer, and only the ids you selected are sent to the close. Busy leftovers are never recommended or ticked in advance.

## What is never listed

Windows itself, security software, drivers, other users' programs, programs of another Windows session, programs whose location cannot be read, and the agent that runs the skill are never listed. The full lists live in one file, `skills/process-cleanup/rules/rules.json`, and are not repeated in these docs.

## No elevation

The scripts never ask for administrator rights, never call `runas` and never change User Account Control. They can only close programs that run as you. A program Windows refuses to close is reported as failed.

## The rules

Each rule below has a test before its code.

### S1 Protected programs are never listed

A program in Windows session 0, a program whose location is unknown, a program under the Windows folder, and any program named or located in the protected lists of `rules.json` is never listed. This is checked before any category is considered.

### S2 The scan's own ancestors are never listed

The scan walks up from itself through the programs that started it, such as the shell and the agent, and never lists any of them. Closing the agent that runs the skill would end the cleanup in the middle.

### S3 Programs of another session are never listed

Only programs in your own Windows session can be listed. Another user's programs, and programs of other sign-ins on the same PC, are never offered.

### S4 A missing parent alone lists nothing

Many healthy programs run without their original parent, for example OneDrive or a tool started by a launcher. A missing parent is only one of the conditions of a leftover. The program must also be a listed leftover tool in a listed folder, have no window, be old enough and be quiet.

### S5 Reused parent numbers count as orphans

Windows reuses process numbers. When the program now using the parent's number was created after the child, the real parent is gone and the program counts as an orphan. A parent that is still alive never makes its child an orphan.

### S6 A leftover tool outside the leftover folders is not a leftover

A tool such as `tail` or `sleep` is a leftover candidate only when it runs from one of the listed folders, for example the Git for Windows tools folder. A program with the same name from anywhere else is never treated as a leftover.

### S7 The close checks every program again

Right before closing, the close takes a fresh sample and classifies again. A program that is gone, whose process number now belongs to a different program, that became active, that became protected, or that moved to a different category is skipped and named in the result.

### S8 Only the selected programs are stopped

The close stops the exact processes of the selected rows, one at a time. It never stops a program by name, never stops a whole process tree, and leaves the children of a stopped program running unless they are in a selected row.

### S9 Unknown ids and old snapshots are refused

An id that is not in the snapshot is refused. A snapshot that is older than the age limit or was made in another session stops the whole run with exit code 6 and nothing is closed. The agent then scans again and shows a new checklist.

### S10 A dry run closes nothing

With `-DryRun` the close does all the checks and reports what it would do. It starts no stop and no polite close.

### S11 The state folder is trusted

The state folder must be outside Temp, must not be a folder link and must be owned by you. Otherwise both scripts refuse it, so another user cannot swap the snapshot between the scan and the close.

### S12 Tests close only dummies they started

Before any test runs the close script, every program in the snapshot must be a dummy program that the test itself started. Otherwise the test fails without closing anything.

### S13 A busy leftover is never in the leftover group and never recommended

A leftover that is still active is a busy leftover. It is in the unticked row of its tool and is never in the group row. A quiet leftover that turns active before the close is skipped, not closed with the group.

### S14 Helpers of running apps are never listed

A big quiet program whose parent program is still running is a helper of a running app, whatever the parent's name. It is never listed, so closing it cannot break the app. The parent counts as running only when it started before the program, so a reused process number never hides a program whose parent is gone.

### S15 A leftover still running a job is never listed

A leftover tool that has a running child which is not a leftover tool is still doing a job. It is never listed.

### S16 Programs started from the desktop are not hidden

The skill's own chain stops at the first Windows or protected folder program, so `explorer.exe` does not make every desktop app count as the skill's own.

## Tests

The Pester tests run only dummy programs that they start themselves, in a sandbox state folder. They never close a real program, never touch your real state folder and never need administrator rights. A test run on a machine with leftover helpers of its own leaves them alone.
