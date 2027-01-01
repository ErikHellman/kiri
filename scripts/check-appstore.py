#!/usr/bin/env python3
"""Checks a finished Kiri.app of the App Store edition.

  scripts/check-appstore.py <Kiri.app>

Fails if the app contains Sparkle or one of its keys in Info.plist, makes one
of the private calls that only the GitHub edition makes, or is not signed with
exactly the entitlements of App/AppStore/KiriAppStore.entitlements.
scripts/build.sh --app-store and the nightly build run it.
"""
import array
import os
import plistlib
import re
import struct
import subprocess
import sys

# What the GitHub edition calls and the store edition must not.
PRIVATE = ["_zoomFill:", "swift_demangle", "CGWindowListCreateImage"]
# Vaka (the crash reports) links this one itself. Remove it from here when
# App/project.yml has a version of Vaka without it.
IMPORTED_BY_VAKA = {"_swift_demangle"}

ENTITLEMENTS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../App/AppStore/KiriAppStore.entitlements")
MACH_O = {b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"}


def run(*command):
    return subprocess.run(command, check=True, capture_output=True).stdout


def binaries(app):
    for folder, folders, names in os.walk(app):
        folders[:] = [n for n in folders if "sparkle" not in n.lower()]
        for name in names:
            path = os.path.join(folder, name)
            if os.path.islink(path):
                continue
            with open(path, "rb") as file:
                if file.read(4) in MACH_O:
                    yield path


def moves(code):
    """The constants that arm64 code puts in a register, 16 bits at a time
    (movz and movk), with the offset of each instruction."""
    found = {}
    words = array.array("I", code[:len(code) // 4 * 4])
    for i, word in enumerate(words):
        if word & 0xDF800000 == 0xD2800000:
            found.setdefault((word >> 5) & 0xFFFF, []).append(i * 4)
    return found


def contains(name, data, constants):
    """If a binary has `name` as text. Swift keeps a string of up to 15 bytes
    in the code that makes it, where `strings` can't see it."""
    text = name.encode()
    # Whole words: the symbol table has its own (see `imports`).
    if re.search(rb"(?<![\w$])" + re.escape(text) + rb"(?![\w$])", data):
        return True
    if len(text) > 15:
        return False
    parts = [text[i:i + 2].ljust(2, b"\0") for i in range(0, 8, 2)]
    # x86_64: the first eight bytes, in one move to a register.
    if re.search(rb"[\x48\x49][\xb8-\xbf]" + re.escape(text[:8]), data):
        return True
    # arm64: two at a time, in instructions that are near each other.
    places = [constants.get(struct.unpack("<H", part)[0], []) for part in parts]
    return any(all(any(abs(p - start) <= 64 for p in place) for place in places[1:]) for start in places[0])


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: scripts/check-appstore.py <Kiri.app>")
    app = sys.argv[1]
    problems, notes = [], []

    for folder, folders, names in os.walk(app):
        place = os.path.relpath(folder, app)
        sparkle = [n for n in folders + names if "sparkle" in n.lower()]
        problems += [f"{os.path.join(place, n)} is a part of Sparkle" for n in sparkle]
        # (What is in them needs no lines of its own.)
        folders[:] = [n for n in folders if n not in sparkle]
        if "Info.plist" in names:
            with open(os.path.join(folder, "Info.plist"), "rb") as file:
                keys = [key for key in sorted(plistlib.load(file)) if re.match(r"SU[A-Z]", key)]
            if keys:
                problems.append(f"{os.path.join(place, 'Info.plist')} has keys of Sparkle: {', '.join(keys)}")

    found = list(binaries(app))
    if not found:
        problems.append("it has no program")
    for path in found:
        place = os.path.relpath(path, app)
        libraries = run("otool", "-L", path).decode()
        if "Sparkle" in libraries:
            problems.append(f"{place} links Sparkle")
        with open(path, "rb") as file:
            data = file.read()
        constants = moves(data)
        imports = set(run("nm", "-u", "-j", path).decode().split())
        for name in PRIVATE:
            symbol = "_" + name
            if symbol in imports:
                if symbol in IMPORTED_BY_VAKA:
                    notes.append(f"{place} imports {name}, for Vaka")
                else:
                    problems.append(f"{place} imports {name}, which is private")
            if contains(name, data, constants):
                problems.append(f"{place} has the name {name}, which is private")

    with open(ENTITLEMENTS, "rb") as file:
        wanted = plistlib.load(file)
    signed = run("codesign", "-d", "--entitlements", "-", "--xml", app)
    signed = plistlib.loads(signed) if signed.strip() else {}
    if signed.get("com.apple.security.app-sandbox") is not True:
        problems.append("it is not in the App Sandbox")
    # (A build that Apple's profile signs has the ids of the app and the team.)
    extra = {key for key in signed if key not in wanted
             and key not in ("com.apple.application-identifier", "com.apple.developer.team-identifier")}
    problems += [f"it lacks the entitlement {key}" for key in sorted(wanted) if signed.get(key) != wanted[key]]
    problems += [f"it has the entitlement {key}, which is not in the file" for key in sorted(extra)]

    for note in notes:
        print(f"note: {note}")
    for problem in problems:
        print(f"{app}: {problem}", file=sys.stderr)
    if problems:
        sys.exit(1)
    print(f"{app} is right for the App Store: {len(found)} binaries checked")


main()
