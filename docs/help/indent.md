---
title: Indent lines and use tabs or spaces
questions:
  - Indent the selected lines
  - Use spaces and not tabs
  - Change the tab size to 2 spaces
  - Type a real tab character
  - Does Kiri read editorconfig?
phrases: tab size, tab width, spaces, 2 spaces, 4 spaces, tab character, makefile, editorconfig, outdent, unindent, shift left, shift right, move code right, indentation
command: shiftRight
related: [comment, format, status-bar, multi-caret]
---

# Indent lines and use tabs or spaces

Select the lines and press Tab. ⇧Tab moves them back. {shiftRight} and {shiftLeft} do the same, wherever the caret is.

![The status bar. The pointer is on the indentation, Spaces: 4](images/indent.webp)

**To select tabs or spaces, and the size,** click the indentation in the status bar. This applies to the open tab and does not change the text that is there.

Kiri finds the indentation in this order: an `.editorconfig` file, the text of the file, the usual style of the language, and Settings ▸ Editor ▸ Indentation.

⌥Tab always types a tab character, for example in a Makefile.
