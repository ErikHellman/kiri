---
title: Save files on a server, also with sudo
questions:
  - Save a file as root
  - Permission denied when I save
  - What happens if I lose the connection?
  - Edit a file in /etc
phrases: sudo, root, permission denied, not writable, owned by root, connection lost, offline, wifi, upload, etc
command: save
related: [remote-open, remote-login]
---

# Save files on a server, also with sudo

Press {save}. Kiri sends the text to the server. The file keeps its owner and its permissions.

**If you have no permission,** Kiri offers Save with sudo. It asks for your sudo password if the server needs it. This applies only to that file.

**If you lose the connection,** your text stays in Kiri. Save again when the server is available. A broken connection does not damage the file.

If somebody changed the file on the server, Kiri asks before it overwrites it.
