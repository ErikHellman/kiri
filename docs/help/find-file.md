---
title: Find a file in a folder by its name
questions:
  - Find a file by name
  - Search for a file in my project
  - Where is my file in the tree?
  - Go to a file fast
phrases: file by name, locate, fuzzy search, big repo, search the tree, cmd p, filename, go to file
command: palette
related: [palette, folder, find]
---

# Find a file in a folder by its name

Press {palette} and type some letters of the name. "grsw" finds Greeter.swift. Return opens the file. {goToFile} does the same.

![The search field of the sidebar with the text hive. A match in the folder Sources has a frame](images/find-file.webp)

**To see where a file is in the tree,** press {focusSidebar} and then {find}. Type a part of the name. The sidebar also looks in closed folders.

- {findNext} and {findPrevious} go to the next and the previous match.
- Return stays on the match. Esc goes back.

These searches find names. Kiri cannot search the text of all files in a folder.
