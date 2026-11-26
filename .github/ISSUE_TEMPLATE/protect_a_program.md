---
name: Protect a program
about: A program was offered for closing and must never be
title: "protect: "
labels: protection
---

## Program name

The file name without `.exe`, in lowercase.

## Folder it runs from

Use variables such as `%LOCALAPPDATA%` or `%ProgramFiles%`. Never write a user name.

## Where it appeared

The checklist row and the reason shown for it.

## Why closing it is harmful

## Proposed change to `rules.json`

```json
{
  "protectedNames": ["exampleprogram"],
  "protectedPaths": ["${LOCALAPPDATA}/ExampleProgram"]
}
```
