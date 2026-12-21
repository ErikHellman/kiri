# App

The macOS app. `project.yml` is the XcodeGen spec: `Kiri.xcodeproj` and `Kiri/Info.plist` are generated from it and not checked in (`cd App && xcodegen && ../scripts/packages.sh lock`). `scripts/build.sh` makes a Release build. Everything here needs macOS 26 and Xcode 26.

- `Kiri/` the app: `NSDocument` documents as tabs (`KiriDocument`, `DocumentWindow`, `WindowTabs`), the TextKit 2 editor (`EditorTextView`, `EditorView`, `Editor*.swift`), the viewers, palette, sidebar, settings and menus.
- `KiriVideo/` the video player, a framework the app embeds but does not link (see Launch time).
- `CLI/kiri` the `kiri` command, a POSIX shell script in the bundle. KiriKit's `CommandLineHelp` must match its `--help` (a test checks this), so change both together.

## Launch time

Kiri must launch fast, and no change may make launch slower. Do not load a framework or do work at launch for something people open later: load it the first time it is needed. `KiriVideo` shows how: embedded with `link: false`, loaded with `Bundle.load` and reached by name only, so AVKit never loads at launch (CI checks that no binary links it). `-KiriLaunchTiming YES` prints the time to the first window; compare a Release build of `main` and of the branch over many runs.

## Commands and keys

A new menu command needs:

- a `ShortcutCommand` case in `ShortcutStore.swift`, with its `Info` (title, menu, search keywords) and its default key in `ShortcutCommand.defaults` (Settings ▸ Shortcuts lists it from there);
- a `Keys` accessor and an item in `ShortcutGroup.all` (the Help ▸ Keyboard Shortcuts window) in `Shortcuts.swift`;
- a menu item in `KiriCommands.swift` that uses `Keys` (the command palette reads its rows from the menu bar);
- a line in the README's Keyboard shortcuts.

## Preferences, motion and look

- Preference keys live in `Prefs` (`Settings.swift`).
- Colors, type, spacing and timing come from KiriKit's Honey tokens (`Honey.*`, `docs/DESIGN.md`), never literal values, so the six color themes and light and dark work.
- Animation follows the Motion setting and Reduce Motion (`HoneyMotionLevel`): with motion off, the end state shows at once.
- Telemetry (`Telemetry.swift`) is anonymous: never send a file's name, path or text. Each analytics event and what it carries is listed on `site/privacy.html`: change that page with them.

## Self-tests

Debug builds (and Release with `KIRI_SELFTEST`) have launch-time smoke tests that drive the real app through the event loop, in `*SelfTest.swift`, inside `#if DEBUG || KIRI_SELFTEST`. A feature gets one, with a `-Kiri<Name>Test YES` flag (most start from `SelfTest.run`), and the README's Tests section describes what it checks.

Run one as `Kiri.app/Contents/MacOS/Kiri <file> -Kiri<Name>Test YES -ApplePersistenceIgnoreState YES`. Without the last argument a test launch refuses to run. Each check prints `SELFTEST PASS …` or `SELFTEST FAIL …` (`SelfTest.report`), and the run ends with `SELFTEST DONE`.

A test must not touch the person's things: it works in files and folders of its own in the temporary folder, uses a pasteboard of its own, writes nothing to the saved preferences (and checks that), and stays in the background.
