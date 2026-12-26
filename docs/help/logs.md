---
title: Follow a log or the output of a command
questions:
  - Watch a log live
  - Like tail -f
  - Show only the lines that match, like grep
  - Pipe adb logcat into Kiri
phrases: tail, tail -f, live, stream, real time, log file, follow, grep, only matching lines, adb, stdin, stdout, command output, pipe
related: [large-files, remote-logs, cli]
---

# Follow a log or the output of a command

Open the log and go to its end. If the log has 50 MB or more and is read-only, Kiri shows new lines as they arrive.

![A log with the search text WARN. Only the lines with this word show](images/logs.webp)

To follow the output of a command, use the terminal:

```sh
adb logcat | kiri -
```

**To see only some lines,** press {find}, type a text and turn on **Only matching lines**.

Scroll up to stop at a place. Go back to the end to follow again. A smaller log also loads again when it changes.
