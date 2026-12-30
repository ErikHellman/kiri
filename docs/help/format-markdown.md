---
title: Set the line length of Markdown text
questions:
  - Wrap Markdown at 80 columns
  - Why is max_line_length ignored in my Markdown file?
  - Reflow a paragraph
  - Put each paragraph on one line
phrases: hard wrap, rewrap, reflow, fill paragraph, 80 characters, line width, max_line_length, editorconfig, prose wrap, proseWrap, format markdown, break long lines
command: formatDocument
related: [format, wrap, markdown]
---

# Set the line length of Markdown text

Set `max_line_length` in the `.editorconfig` file of the folder, and press {formatDocument}. Kiri fills the lines of paragraphs, lists and quotes up to that length.

```ini
[*.md]
max_line_length = 80
```

**Prettier:** `proseWrap` in its configuration goes before `.editorconfig`. With `never`, each paragraph becomes one line.

**These stay as they are:** code, tables, headings, HTML, and line breaks that you made with two spaces or `\`. A link is never broken, so its line can be longer.

If you select text, only its paragraphs change. If the folder sets no length, the text stays as it is.

To wrap long lines only on the screen, use {wrapLines}.
