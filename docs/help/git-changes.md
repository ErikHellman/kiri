---
title: See what you changed since the last commit
questions:
  - What did I change in this file?
  - What are the green and yellow bars?
  - Show the diff
  - Go to the next change
  - Turn off the git marks
phrases: diff, gutter, colored bars, compare with head, modified lines, hunk, next change, since commit, green, yellow, red
command: nextChange
related: [git-revert, git-sidebar, git-blame]
---

# See what you changed since the last commit

Look at the marks beside the line numbers. They compare your text with the last commit, also before you save.

![Marks beside the line numbers: a red wedge, a changed line and an added line](images/git-changes.webp)

- **Green bar:** added lines.
- **Bar with round ends,** in the color of the theme: changed lines.
- **Red wedge:** deleted lines.

{nextChange} and {previousChange} go from change to change. Click a mark, or press {showChange}, to see the text as it was.

{gitChanges} turns the marks on or off, here and in the sidebar. A file that git does not track has no marks.
