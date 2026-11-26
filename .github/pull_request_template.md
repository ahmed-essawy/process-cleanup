## Summary

## Changes

## Checks

- [ ] Pester passes on Windows PowerShell 5.1 and PowerShell 7
- [ ] PSScriptAnalyzer reports nothing
- [ ] No comments in code
- [ ] No em or en dash in any text
- [ ] Tests close only dummy programs they start

## Safety review

Busy leftovers are never recommended or ticked in advance.

- [ ] S1 Protected programs are never listed
- [ ] S2 The scan's own ancestors are never listed
- [ ] S3 Programs of another session are never listed
- [ ] S4 A missing parent alone lists nothing
- [ ] S5 Reused parent numbers count as orphans
- [ ] S6 A leftover tool outside the leftover folders is not a leftover
- [ ] S7 The close checks every program again
- [ ] S8 Only the selected programs are stopped
- [ ] S9 Unknown ids and old snapshots are refused
- [ ] S10 A dry run closes nothing
- [ ] S11 The state folder is trusted
- [ ] S12 Tests close only dummies they started
- [ ] S13 A busy leftover is never in the leftover group and never recommended
- [ ] S14 Helpers of running apps are never listed
- [ ] S15 A leftover still running a job is never listed
- [ ] S16 Programs started from the desktop are not hidden
- [ ] This change removes a protection, adds a category or loosens a threshold, and the safety note below explains why

## Safety note
