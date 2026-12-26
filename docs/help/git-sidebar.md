---
title: Read the git colors in the sidebar
questions:
  - What does the M next to a file mean?
  - Why is a file name green?
  - Which files did I change?
  - What does the red exclamation mark mean?
phrases: git status, modified files, changed files, letter m, letter u, letter a, untracked, green name, color of file name, conflict, exclamation mark
command: gitChanges
related: [git-changes, git-branch, folder]
---

# Read the git colors in the sidebar

The color and the letter show how a file differs from the last commit:

![The sidebar of a folder. Three files have the letters U, M and A](images/git-sidebar.webp)

| Letter | Color | Meaning |
|---|---|---|
| M | Color of the theme | Changed |
| A | Green | New, and part of the next commit |
| U | Green | New, and git does not know it |
| ! | Red | A conflict from a merge |

A folder with a small ring contains such a file. Ignored files have no mark.

{gitChanges} turns the marks on or off, also in the text.
