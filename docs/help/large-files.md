---
title: Open very large files
questions:
  - Open a file of several gigabytes
  - Edit a big file
  - Why is my file read-only?
  - Why are there no colors in a big file?
phrases: huge file, gigabytes, 1 gb, big dump, read only, cannot type, slow file, memory, limit, size
related: [logs, find]
---

# Open very large files

Open the file as usual. If it has 50 MB or more, Kiri asks if you want to edit it or open it read-only.

![Buttons: Edit, Open Read-Only](images/large-files.webp)

- **Open Read-Only** is best for a quick look and for logs. A file of many GB opens immediately. To edit it after all, click Edit in the status bar.
- **Edit** needs memory of about four times the size of the file. The limit is 250 MB, 500 MB on a Mac with 16 GB of memory, and 1 GB with 32 GB.

In a file of more than 10 MB, the colors are simpler. From 50 MB, previews and git marks are off.
