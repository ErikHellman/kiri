# Security

Kiri opens files from any source and updates itself. A vulnerability in it is therefore serious. Thank you for each report.

## Reporting a vulnerability

Report it privately with [**Report a vulnerability**](https://github.com/ErikHellman/kiri/security/advisories/new) (the Security tab of the repository ▸ Advisories). Only the maintainer sees the report. Do not open a public issue or pull request.

Include:

- the version of Kiri (Kiri ▸ About Kiri) and of macOS;
- what an attacker can do, and what the user must do for the attack to work (open a file, click a link, or nothing);
- the steps, and a file that shows the problem if you have one.

The fix is released as a new version, which Kiri installs automatically. The advisory is published with it. It includes your name if you want this.

## Supported versions

Only the [latest release](https://github.com/ErikHellman/kiri/releases/latest) gets fixes. Kiri updates itself, so use that version.

## Scope

Report anything that lets a file, a link, an update or the `kiri` command do more than it should. For example:

- it runs code;
- it reads or writes files that the user did not ask for;
- it sends data from the Mac without permission;
- it puts a build on a Mac that the release workflow did not make;
- it crashes Kiri with a prepared file.

[ARCHITECTURE.md](ARCHITECTURE.md#17-security-and-privacy-boundaries) lists the protections in the code.
