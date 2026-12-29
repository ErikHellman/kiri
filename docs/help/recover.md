---
title: Get back unsaved or old text
questions:
  - I lost my text after a crash
  - Recover unsaved changes
  - Discard all my edits
  - Go back to the saved version
phrases: crash, power cut, computer died, lost work, backup, throw away changes, undo everything, reload from disk, version history
command: revertToSaved
related: [save, reopen, git-revert]
---

# Get back unsaved or old text

Start Kiri again. After a crash, it opens the document with the unsaved text, up to about the last five seconds. After you quit, all unsaved text comes back, if Settings ▸ Editor ▸ Reopen at launch is All tabs.

**To discard all changes since the last save,** use {revertToSaved}.

**To undo step by step,** press ⌘Z. ⇧⌘Z does the step again.

Kiri keeps no older versions of a file. If the file is in a git repository, you can go back to the last commit, one change at a time.
