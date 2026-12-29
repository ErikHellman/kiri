---
title: Diagrams, tables and task lists in Markdown
questions:
  - Draw a Mermaid diagram
  - Make a table in Markdown
  - Show a flowchart
  - Checkbox list
  - Show the YAML at the top as a table
phrases: mermaid, diagram, flowchart, sequence diagram, chart, table, checkbox, todo, task list, front matter, alert, callout
command: markdownPreview
related: [markdown, markdown-lists]
---

# Diagrams, tables and task lists in Markdown

Type one of these in a Markdown file, and open the preview with {markdownPreview}.

![The preview of a file with a flowchart and a table](images/markdown-more.webp)

A diagram:

````markdown
```mermaid
flowchart LR
  Open --> Edit --> Save
```
````

A table and a task list:

```markdown
| Name | Size |
|---|---|
| Kiri | Small |

- [x] Done
- [ ] To do
```

You can zoom a diagram with a pinch. A click on a task in the preview does not change the file. Front matter at the top of the file shows as a table.
