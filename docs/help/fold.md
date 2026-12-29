---
title: Fold parts of a data file
questions:
  - Collapse a JSON object
  - Hide the inside of an array
  - Fold a section of a YAML file
  - Show folded lines again
  - Why can't I fold this file?
phrases: code folding, collapse, expand, unfold, arrow in the margin, outline, hide lines, nested, json, yaml, toml, xml, plist
command: fold
related: [language, large-files, find]
---

# Fold parts of a data file

Move the pointer over the line numbers. An arrow shows beside each object, list or section. Click it to fold the lines below, and click it again to open them.

- {fold} folds the part around the caret. Press it again to fold the part around that.
- {unfold} opens the line with the caret.
- {foldAll} folds everything inside the outer level. {unfoldAll} opens it.

Folding only hides lines. Your file does not change, and Find opens a folded part that has a match.

You can fold JSON, YAML, TOML, INI, XML and Terraform. In a file with more than 50,000 characters, folding is off, so that typing stays fast.
