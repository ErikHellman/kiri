---
title: Use Kiri from the terminal
questions:
  - How do I open a file from Terminal?
  - Install the kiri command
  - Use Kiri as my git editor
  - Set EDITOR to Kiri
  - Open a file at a line from the shell
phrases: command line, shell, zsh, bash, command not found, core.editor, commit message editor, code command, subl, stdin, pipe, path
command: installCommandLineTool
related: [logs, remote-open, finder]
---

# Use Kiri from the terminal

Install the command with {installCommandLineTool}. Then type `kiri` and a file name.

```sh
kiri notes.md            # open a file
kiri main.swift:42       # open at line 42
kiri ~/project           # open a folder
git diff | kiri -        # open the output of a command
kiri myhost:/etc/hosts   # open a file on a server
```

To write commit messages in Kiri:

```sh
git config --global core.editor "kiri -w"
```

{commandLineHelp} shows all options and more examples.
