---
title: Edit many lines at once
questions:
  - Edit two lines at the same time
  - Multiple cursors
  - Type on many lines at once
  - Column selection
  - Get back to one caret
phrases: multiple cursors, multi cursor, column mode, block selection, rectangular selection, many rows, same text on every line, prefix, escape, vertical selection
command: addCaretBelow
related: [indent, find, regex]
---

# Edit many lines at once

Add a caret on more than one line. Then type, delete or paste at all of them.

![Four lines with a caret at the start of each line](images/multi-caret.webp)

1. Put the caret in the first line.
2. Press {addCaretBelow} for each line below, or {addCaretAbove} for each line above.
3. Type.

- **A caret at any position:** hold ⌃⇧ and click.
- **Select on all lines:** hold ⇧ and use ← or →.
- **Back to one caret:** press Esc.

{multiLineEditing} turns on a mode where ⇧↑ and ⇧↓ also add carets.

To change the same word in the whole file, use Replace All.
