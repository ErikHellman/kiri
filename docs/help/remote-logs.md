---
title: Follow a log on a server
questions:
  - Tail a log on my server
  - Watch a remote log file
  - Load the whole remote file
  - Read /var/log over ssh
phrases: tail on server, syslog, remote log, var log, live log, linux, real time, follow file, journal
command: followFile
related: [logs, remote-open]
---

# Follow a log on a server

Open the log on the server and use {followFile}. Kiri shows new lines as they arrive. Select it again to edit the file.

![The end of a log. The status bar shows Following](images/remote-logs.webp)

A file of 50 MB or more follows by itself. Kiri shows the last 10 MB of it. To get all of it, click **Load Whole File** in the status bar.

To see only some lines, press {find} and turn on **Only matching lines**.

If the connection is lost, click Try Again in the status bar. If you have no permission to read the log, Kiri offers Open with sudo.
