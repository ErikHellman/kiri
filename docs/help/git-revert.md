---
title: Undo one change back to the last commit
questions:
  - Revert a change
  - Restore the committed version of some lines
  - Undo one git hunk
  - Get back lines that I deleted
phrases: undo hunk, discard change, restore original lines, put back, reset, checkout, rollback
command: showChange
related: [git-changes, recover]
---

# Undo one change back to the last commit

Click the mark beside the changed lines. Kiri shows the lines from the last commit. Click Revert to put them back.

![An open change below line 15, with the committed line and the Revert button](images/git-revert.webp)

With the keyboard, put the caret in the change and press {showChange}. {revertChange} does it in one step.

Revert changes only these lines. ⌘Z brings your text back. Save the file to keep the result.

To go back to the last commit for the whole file, use git in a terminal.
