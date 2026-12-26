---
title: Go to a line, a page or an offset
questions:
  - Jump to line 200
  - Go to a page in a PDF
  - Go to a line and a column
  - Move to an offset in hex
phrases: line number, jump, error at line, column, page number, offset, compiler error
command: goToLine
related: [move, palette, hex]
---

# Go to a line, a page or an offset

Press {goToLine} and type a number. Kiri shows the line while you type. Return stays there, and Esc goes back.

![The palette with :42. Line 42 is highlighted in the text](images/go-to-line.webp)

- **Line and column:** `:42:7` goes to line 42, column 7.
- **In a PDF,** the number is a page.
- **In the hex view,** it is an offset, for example 496 or `0x1F0`.

You can also click the position in the status bar. From the terminal, `kiri main.swift:42` opens a file at a line.
