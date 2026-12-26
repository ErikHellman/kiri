---
title: See the symbols of a program or a library
questions:
  - Which functions are in this library?
  - Open an exe or a dll
  - Look inside a dylib
  - Which architecture is this binary?
phrases: executable, exe, dll, so, dylib, mach-o, elf, exported functions, symbols, nm, objdump, arm64, x86, intel, architecture, app binary, demangle
related: [hex, archives]
---

# See the symbols of a program or a library

Open the file. Kiri lists its functions and data, and shows the type and the processor at the top, for example arm64 or x86-64.

![A list of functions](images/programs.webp)

This works for programs and libraries of macOS, iOS, Linux, Android and Windows, and for static libraries.

- **Filter:** type a name, or show only exported, imported or internal symbols.
- **See the bytes of a symbol:** double-click it.
- **More than one processor:** select one at the top.

To look into a macOS app, open the file in its Contents/MacOS folder.

Kiri only reads the file and never runs it. Many programs contain no internal symbols.
