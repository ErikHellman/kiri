# App

The macOS app. Everything here needs macOS 26 and Xcode 26. `ARCHITECTURE.md` in the root folder describes how the parts work together.

- `project.yml` is the XcodeGen spec. `Kiri.xcodeproj`, `Kiri/Info.plist` and `AppStore/Info.plist` are generated from it and are not in git: `cd App && xcodegen && ../scripts/packages.sh lock`.
- `scripts/build.sh` makes a Release build.
- There are two editions: `Kiri` for GitHub and `KiriAppStore` for the App Store. Put what both need in the target template `KiriApp`. Code for one edition is in `#if KIRI_APPSTORE`. The App Store edition must not use Sparkle or a private call. CI builds it only at night, so build it with `scripts/build.sh --app-store` after you change such code.

| Folder | Content |
|---|---|
| `Kiri/` | The app: `NSDocument` documents as tabs (`KiriDocument`, `DocumentWindow`, `WindowTabs`), the TextKit 2 editor (`EditorTextView`, `EditorView`, `Editor*.swift`), the viewers, the palette, the sidebar, the settings and the menus |
| `KiriVideo/` | The video player. The app embeds this framework but does not link it. See [Launch time](#launch-time) |
| `KiriAI/` | Apple's language model for Ask AI. It is the only code that imports FoundationModels. The app embeds this framework but does not link it. `AIModelBridge.swift` is in both targets |
| `AppStore/` | The entitlements of the App Store edition |
| `CLI/kiri` | The `kiri` command, a POSIX shell script in the bundle. `CommandLineHelp` in KiriKit must match its `--help`, and a test checks this. Change both together |
| `CLI/kiri-askpass` | The script that ssh starts to ask a question. It sends the question to Kiri (`RemoteAskpass`) |

## Documentation

Update `ARCHITECTURE.md` and the root `README.md` in the same pull request as the code. The table in the root `AGENTS.md` says which change needs which file. In this folder, check these most often:

- a new, renamed or removed type or file that `ARCHITECTURE.md` names;
- a change to the launch, to how a file opens or saves, or to work on a queue;
- a new preference or other stored data (section 16);
- a changed limit or delay (section 18).

## Files on a host

- A document on a host has no `fileURL`. Use `KiriDocument.place` where code needs the URL of any document, and `document.remote` for the host.
- Never test against a real host, a real `~/.ssh` or a real `sudo`. Use `scripts/test-remote.sh`.

## Launch time

Kiri must launch fast. **No change may make the launch slower.**

- Do not load a framework or do work at launch for something that the user opens later. Load it when the user needs it first.
- `KiriVideo` is the example: it is embedded with `link: false`, loaded with `Bundle.load`, and reached only by name. Thus AVKit never loads at launch. `KiriAI` is the same for FoundationModels. CI checks that no binary links them.
- `-KiriLaunchTiming YES` prints the time to the first window. Compare a Release build of `main` with a Release build of your branch, over many runs.

## Commands and keys

A `@CommandsBuilder` body, such as that of `KiriCommands`, takes at most 10 items in the Xcode of CI. A newer Xcode permits more.

A new menu command needs:

1. A `ShortcutCommand` case in `ShortcutStore.swift`, with its `Info` (title, menu, search keywords) and its default key in `ShortcutCommand.defaults`. Settings ▸ Shortcuts reads it from there.
2. A `Keys` accessor and an item in `ShortcutGroup.all` in `Shortcuts.swift`, for the Keyboard Shortcuts window.
3. A menu item in `KiriCommands.swift` that uses `Keys`. The command palette reads its rows from the menu bar.
4. A line in the keyboard shortcuts of the root `README.md`, and its behavior in `docs/FEATURES.md`.
5. Its name in an article of the help (`docs/help`), as `{command}`. A test checks this.

## Preferences, motion and look

- The keys of the preferences are in `Prefs` (`Settings.swift`).
- Colors, type, spacing and timing come from the Honey tokens of KiriKit (`Honey.*`, `docs/DESIGN.md`). Never use literal values. Then the six themes and light and dark work.
- Animations follow the Motion setting and Reduce Motion (`HoneyMotionLevel`). With motion off, the end state shows immediately.
- Telemetry (`Telemetry.swift`) is anonymous. Never send the name, the path or the text of a file. The search of the help is the only text that an event has. `site/privacy.html` lists each event and its content. Change that page together with the events.

## Self-tests

Debug builds, and Release builds with `KIRI_SELFTEST`, contain self-tests that run the real app through the event loop. They are in `*SelfTest.swift`, inside `#if DEBUG || KIRI_SELFTEST`.

- Each feature gets a self-test with a `-Kiri<Name>Test YES` flag. Most start from `SelfTest.run`. Describe what it checks in `docs/TESTING.md`.
- To run one: `Kiri.app/Contents/MacOS/Kiri <file> -Kiri<Name>Test YES -ApplePersistenceIgnoreState YES`. Without the last argument, a test launch refuses to run.
- Each check prints `SELFTEST PASS …` or `SELFTEST FAIL …` (`SelfTest.report`). The run ends with `SELFTEST DONE`.
- **A test must not touch the user's data.** It uses its own files in the temporary folder and its own pasteboard. It writes nothing to the saved preferences, and checks this. It stays in the background.
