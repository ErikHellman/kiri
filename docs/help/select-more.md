---
title: Select more or less text
questions:
  - Select a whole function
  - Select the sentence or the paragraph around the caret
  - Select everything between brackets or quotes
  - Make the selection larger or smaller
phrases: smart select, expand selection, shrink selection, extend selection, select enclosing, grow selection, select block, select function, select sentence, select paragraph, select element, select tag, syntax node
command: expandSelection
related: [move, multi-caret, fold, language]
---

# Select more or less text

Press {expandSelection} to select the word at the caret. Press it again for each larger part, up to the whole file.

- **Text and Markdown:** the word, the sentence, the paragraph, the list, the section.
- **Code:** the word, the expression, the statement, the function.
- **JSON, YAML, TOML and XML:** the value, the entry, the object, section or element around it.

{shrinkSelection} goes back, one step for each press, until the caret is where it was.

Text in quotes or brackets comes first without them, then with them.

Both commands are off when you have more than one caret.
