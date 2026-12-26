---
title: Open files on a server with SSH
questions:
  - Edit a file on my server
  - Connect with ssh
  - Open a remote folder
  - Edit a config file on a Raspberry Pi
  - Use SFTP
phrases: ssh, sftp, scp, vps, server, linux box, another machine, other computer, host, nginx, config on server, remote folder, ftp, raspberry pi
command: openRemote
related: [remote-login, remote-save, remote-logs]
---

# Open files on a server with SSH

Press {openRemote}. Select a host and look through its folders, or type a path such as `myhost:/etc/hosts`. A file opens as a tab, and a folder opens in its own window.

![The Open Remote panel with the hosts garden, hive and weather-station](images/remote-open.webp)

The list has the places that you used last, and the hosts of `~/.ssh/config`.

In a terminal on your Mac:

```sh
kiri me@myhost:~/site
```

The server needs only OpenSSH with SFTP. Kiri installs nothing there.

Only text files open from a server. Git marks are not available for them.
