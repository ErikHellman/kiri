---
title: Link Markdown notes to each other
questions:
  - Link to another note
  - Use wiki links
  - Open a linked note
  - Keep a knowledge base
phrases: wikilink, wiki link, double brackets, square brackets, obsidian, zettelkasten, vault, backlinks, internal link, notes
command: markdownPreview
related: [markdown, markdown-more, folder]
---

# Link Markdown notes to each other

Write the name of a note in double brackets. In the preview ({markdownPreview}), click the link to open that note.

```markdown
[[Plan]]
[[Plan|a different text]]
[[Plan#Next steps]]
[[Work/Plan]]
[[#A heading in this file]]
```

You do not need the extension or the capitals. Kiri looks beside the file first, and then in the open folder. If two notes have the same name, write the folder too. If there is no such note, a message tells you.

Open the folder of your notes with {openFolder}. Without an open folder, Kiri looks only beside the file.

To show the brackets as text, write `\[[Plan]]`. Kiri has no list of the notes that link to a note.
