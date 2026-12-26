---
title: Sign in to a server
questions:
  - Kiri asks for a password
  - Remember my server password
  - Use my SSH key
  - What is the fingerprint question?
  - The host key changed
phrases: password, passphrase, ssh key, ssh-agent, keychain, fingerprint, authenticity of host, known hosts, two factor, one-time code, connection refused, log in
related: [remote-open, remote-save]
---

# Sign in to a server

Kiri uses the `ssh` of macOS, with your keys and your `~/.ssh/config`. If `ssh myhost` works in a terminal, it also works in Kiri.

![Kiri asks for the password of a server](images/remote-login.webp)

- **Password or passphrase:** Kiri asks if the server needs it. Turn on **Remember in my Keychain** to keep it.
- **Fingerprint:** Kiri shows it when the server is new to your Mac. Compare it with the one from the owner of the server, and accept it only if they are equal.
- **The key of the host changed:** Kiri does not connect. Ask the owner why. Then remove the old key with `ssh-keygen -R myhost`.
