---
title: When another program changes your file
questions:
  - The file changed on disk
  - Does Kiri reload a file automatically?
  - Why did my text change by itself?
  - Save asks if I want to overwrite the file
phrases: external change, modified by another app, formatter, prettier, git checkout, conflict, reload, overwrite, out of sync
related: [save, recover, git-changes]
---

# When another program changes your file

Kiri loads the new content immediately, if you have no unsaved changes. This happens for example after a git checkout, or when a formatter changes the file.

If you have unsaved changes, Kiri keeps your text. When you save, it asks before it overwrites the file:

- Overwrite the file to keep your text.
- Cancel, then use {revertToSaved}, to get the text of the other program.
