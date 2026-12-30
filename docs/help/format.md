---
title: Format JSON, YAML, TOML and XML
questions:
  - Pretty print JSON
  - Beautify a minified file
  - Format only the selected lines
  - Does Kiri use my Prettier settings?
  - Why does Format Document not change my file?
phrases: formatter, beautifier, prettify, reformat, clean up, layout, minified, one line, prettier, prettierrc, json formatter, validate json, invalid json, xml, yml
command: formatDocument
related: [format-markdown, indent, language, encoding]
---

# Format JSON, YAML, TOML and XML

Press {formatDocument}. Kiri lays out the selection, or the whole text if you select nothing. Only the layout changes, and one undo takes it all back.

**The rules** come from the folder of the file: `.editorconfig` and the Prettier configuration. Without them, Kiri keeps the indentation of the file. Kiri does not run a configuration that is a program, such as `prettier.config.js`.

**If the text has an error,** it stays as it is. A line at the top says what is wrong and where.

The command also works for JSON that you paste into a new document.

Kiri does not format code, or YAML templates with `{{ }}`.
