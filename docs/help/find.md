---
title: Find and replace text
questions:
  - Search for a word
  - Replace all
  - Find the next match
  - Match upper and lower case
  - Change a word everywhere in the file
phrases: search, substitute, replace all, count occurrences, how many times, case sensitive, whole word, next result, match
command: findAndReplace
related: [regex, find-file, go-to-line]
---

# Find and replace text

Press {find} to find text, or {findAndReplace} to find and replace it. The matches show while you type, with their number ("3 of 12").

![The find bar with a replace field. The matches in the text have a color](images/find.webp)

- **Next and previous match:** {findNext} and {findPrevious}.
- **One replacement:** press Return in the replace field.
- **All replacements:** click Replace All. One ⌘Z undoes all of them.
- **Upper and lower case:** turn on match case.
- **Use the selected text as the search text:** {useSelectionForFind}. {jumpToSelection} scrolls to the selection.

Find looks in the file that you see, not in other files.
