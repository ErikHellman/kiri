---
title: See and change the bytes of a file
questions:
  - Open a binary file
  - Hex editor
  - Change a byte
  - See the raw data of a file
  - Why does my file open as numbers?
phrases: hexadecimal, hex dump, bytes, binary file, raw, patch, xxd, offset, edit bytes, unreadable file
command: hex
related: [programs, go-to-line, find]
---

# See and change the bytes of a file

Press {hex} to see the bytes of a file. Press it again to go back. A file that Kiri cannot show in another way opens in this view.

![Bytes as numbers, with their text beside them](images/hex.webp)

- **Find:** {find} finds text, or bytes such as `FF D8 FF`.
- **Go to an offset:** {goToLine}, then a number or `0x1F0`.
- **Between the numbers and the text:** Tab.

**To change bytes,** use {enableHexEditing} and read the warning. New bytes replace old bytes, so the file keeps its length. Only a save changes the file. Work on a copy, because a wrong byte can damage the file.
