---
title: See who changed a line
questions:
  - Who wrote this line?
  - When was this line changed?
  - Show the commit message for a line
  - Hide the names beside the lines
phrases: annotate, author, who wrote, history of a line, why was this added, commit message, gitlens, last change, responsible
command: gitBlame
related: [git-changes, git-branch]
---

# See who changed a line

Press {gitBlame}. A column beside the line numbers shows who last changed each line. Press it again to hide the column.

![Names beside the line numbers, and a card with the date, the hash and the message of a commit](images/git-blame.webp)

Rest the pointer on a name to see the date, the hash and the message of the commit. {blameLine} shows this card for the line of the caret, and Esc closes it.

Lines that you changed show as not committed yet.

The file must be in a git repository, and git must be installed on your Mac.
