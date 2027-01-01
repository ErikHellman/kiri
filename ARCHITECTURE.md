# Architecture

This file describes how Kiri is built: its modules, its main objects, its data flows and the rules that keep it fast and safe. It is for people and for coding agents.

**Keep this file up to date.** When a change makes a statement or a diagram here wrong, correct it in the same pull request. See [How to keep this file correct](#how-to-keep-this-file-correct).

Other documents:

| Document | Content |
|---|---|
| [README.md](README.md) | What Kiri is, the keyboard shortcuts, the command line, how to build |
| [docs/FEATURES.md](docs/FEATURES.md) | How each feature behaves for the user |
| [docs/DESIGN.md](docs/DESIGN.md) | The design language: colors, type, glass, motion, components |
| [docs/TESTING.md](docs/TESTING.md) | Unit tests, self-tests and their flags |
| [docs/RELEASING.md](docs/RELEASING.md) | How to sign, notarize and publish a release |
| [AGENTS.md](AGENTS.md) | Working rules for coding agents, one file for each main folder |

## Contents

1. [Overview](#1-overview)
2. [Modules and dependencies](#2-modules-and-dependencies)
3. [Launch](#3-launch)
4. [Windows, tabs and documents](#4-windows-tabs-and-documents)
5. [Opening and saving files](#5-opening-and-saving-files), also [on a host](#files-on-a-host)
6. [The editor](#6-the-editor)
7. [Viewers and large files](#7-viewers-and-large-files)
8. [Previews](#8-previews)
9. [Git](#9-git)
10. [Folder windows](#10-folder-windows)
11. [Commands, shortcuts and the palette](#11-commands-shortcuts-and-the-palette)
12. [The `kiri` command](#12-the-kiri-command)
13. [Themes, settings and motion](#13-themes-settings-and-motion)
14. [Telemetry, feedback and updates](#14-telemetry-feedback-and-updates)
15. [Concurrency](#15-concurrency)
16. [Stored data](#16-stored-data)
17. [Security and privacy boundaries](#17-security-and-privacy-boundaries)
18. [Limits and timings](#18-limits-and-timings)
19. [Tests, CI and releases](#19-tests-ci-and-releases)
20. [Where to change what](#20-where-to-change-what)

## 1. Overview

Kiri is a native text editor for macOS 26. It is made for quick edits: open a file, change it, save it. It is not an IDE.

These decisions shape the code:

- **AppKit owns documents, windows and text. SwiftUI draws the chrome.** Documents are `NSDocument` objects. The editor is an `NSTextView` with TextKit 2. The tab strip, the status bar, the find bar, the palette and the settings are SwiftUI views.
- **The launch must be fast.** Nothing loads at launch unless the first window needs it. The video player is in a separate framework for this reason.
- **The file changes only when the user saves.** Unsaved text goes to recovery copies in a different folder.
- **Logic without UI goes into the KiriKit package.** It builds and has tests on Linux too, so CI checks it quickly.
- **Text stays on a solid surface. Only the chrome is glass.** See [docs/DESIGN.md](docs/DESIGN.md).

![The Kiri main window in light mode](docs/screenshots/01-editor-light.png)

## 2. Modules and dependencies

```mermaid
flowchart TD
    subgraph app["Kiri.app (App/)"]
        Kiri["Kiri<br/>App/Kiri"]
        Video["KiriVideo.framework<br/>App/KiriVideo"]
        AI["KiriAI.framework<br/>App/KiriAI"]
        Script["kiri shell script<br/>App/CLI/kiri"]
        Askpass["kiri-askpass<br/>App/CLI/kiri-askpass"]
        Notes["Release notes and help<br/>docs/release-notes, docs/help"]
    end
    subgraph pkg["KiriKit package (KiriKit/)"]
        KiriKit["KiriKit<br/>models, logic, Honey UI"]
        KiriSyntax["KiriSyntax<br/>Tree-sitter engine"]
        KiriMarkdown["KiriMarkdown<br/>Markdown to HTML"]
    end
    TS["SwiftTreeSitter<br/>and the grammars"]
    MD["swift-markdown"]
    Sparkle["Sparkle<br/>updates"]
    Vaka["Vaka<br/>crash reports, analytics"]
    AVKit["AVKit"]
    FM["FoundationModels"]

    Kiri --> KiriKit
    Kiri --> KiriSyntax
    Kiri --> KiriMarkdown
    Kiri -- "not in the App Store edition" --> Sparkle
    Kiri --> Vaka
    Kiri -. "loads at run time" .-> Video
    Kiri -. "loads at run time" .-> AI
    Kiri -. "bundles" .-> Script
    Kiri -. "bundles" .-> Askpass
    Kiri -. "bundles" .-> Notes
    Video --> AVKit
    AI --> FM
    KiriSyntax --> KiriKit
    KiriSyntax --> TS
    KiriMarkdown --> KiriKit
    KiriMarkdown --> MD
```

| Module | Folder | Responsibility | Platform |
|---|---|---|---|
| `Kiri` | `App/Kiri` | The app: documents, windows, editor, viewers, commands, settings | macOS 26 |
| `KiriVideo` | `App/KiriVideo` | The video player view and the MIDI player. It is the only code that uses AVKit | macOS 26 |
| `KiriAI` | `App/KiriAI` | Apple's language model for Ask AI. It is the only code that uses FoundationModels | macOS 26 |
| `KiriKit` | `KiriKit/Sources/KiriKit` | Text file model, search, git parsers, SFTP and ssh, layout arithmetic, fallback lexer, Honey tokens and components | macOS and Linux. SwiftUI code is behind `#if canImport(SwiftUI)` |
| `KiriSyntax` | `KiriKit/Sources/KiriSyntax` | Tree-sitter parsing and highlight queries | macOS. On Linux it builds without Tree-sitter |
| `KiriMarkdown` | `KiriKit/Sources/KiriMarkdown` | The HTML page of the Markdown preview, front matter, HTML cleaning, Mermaid, the pages of calendars and mails, the rules for the preview of an HTML file, and the articles and the search of the help | macOS and Linux |

Rules for dependencies:

- `KiriKit` does not depend on another module or on a third-party package.
- The app target links `KiriKit`, `KiriSyntax` and `KiriMarkdown`. It embeds `KiriVideo.framework` and `KiriAI.framework`, but **does not link them**. CI fails if a binary that loads at launch links one of them, `AVKit` or `FoundationModels`.
- `App/project.yml` (XcodeGen) defines the app project. `Kiri.xcodeproj` and both `Info.plist` files are generated and are not in git.
- `App/Package.resolved` and `KiriKit/Package.resolved` lock each package to a commit. `scripts/packages.sh` manages them.
- **Rule: a resource that is read after the launch comes from `ResourceBundle`, not from `Bundle.module`.** The user can move or delete the app while it runs, and an update can take it away. `Bundle.module` stops the app when its bundle is gone. `ResourceBundle` gives nil, and the feature works without the file: a diagram shows as text, and the fallback lexer colors the code.

### Two editions of the app

`App/project.yml` has two app targets. Both get their sources, resources, document types and frameworks from the target template `KiriApp`. Thus a change of the template changes both. Each product is `Kiri.app` with the bundle identifier `se.hellsoft.kiri`, so each edition builds into its own folder.

| | `Kiri` | `KiriAppStore` |
|---|---|---|
| For | GitHub and the website | The App Store. It is not released yet |
| Compile condition | None | `KIRI_APPSTORE` |
| App Sandbox | No | Yes, with the entitlements in `App/AppStore/KiriAppStore.entitlements` |
| Updates | Sparkle, with the `SU…` keys in `Info.plist` | The App Store. There is no Sparkle, no Check for Updates… and no switch in Settings |
| Double-click on the top bar with the setting Fill | `_zoomFill:` | Zoom |
| Names of Swift symbols in programs | `swift_demangle` | `demangle` of the module `Runtime` on macOS 27 or later, if the SDK has it. If not, the names as they are in the file |
| Picture in the feedback form | The window (`CGWindowListCreateImage`) | The editor |

- **Rule: the App Store edition makes no private calls.** Put such a call in `#if !KIRI_APPSTORE`, with a public call or nothing for the other edition.
- `scripts/check-appstore.py` checks the finished app: Sparkle, the private names and the entitlements. `scripts/build.sh --app-store` and the nightly build run it.
- Vaka imports `swift_demangle` itself. The check prints a note about it and does not fail.
- Git, the `kiri` command and the previews of Office documents do not work in the sandbox yet. For the previews, macOS refuses Quick Look to a sandboxed app that does not link `QuickLookUI`. `DocumentViewer` loads it by name.

### Files in KiriKit

| Area | Files |
|---|---|
| Text model | `TextFile`, `LineIndex`, `LineWidth`, `TextDirection` (how the lines of a language run, and the first letter of a line), `Language`, `Syntax` (token types and the fallback lexer), `SyntaxRuns` (spans as runs without overlap), `LineHighlighter` (the colors of formats that work line by line), `CommentToggle`, `TextEdits`, `MultiCaret`, `SelectionSteps` (the word, sentence, comment, paragraph, lines, quotes, brackets, indented block, section and XML element around a selection, and the way back for Shrink Selection), `MarkdownEditing` (Return, Tab, Backspace and Paste in the lists and quotes of Markdown), `MarkdownEmphasis` (Bold and Italic, and the marks of a paragraph), `Indentation` (what a file indents with, and why), `CharacterCount` (the column of the caret), `EditorConfig` (what `.editorconfig` files say about a file), `FoldRegion` (what can fold in a data file), `FoldedText` (what is folded, also after edits) |
| Format Document (`Format/`) | `TextFormatter` (the protocol, `TextFormatters` with one formatter for each language, `FormatRequest`: one run, `FormatProblem`), `FormatRules` (the rules of the folder), `JSONFormatter`, `YAMLParser`, `YAMLFormatter`, `TOMLFormatter`, `XMLFormatter`, `MarkdownBlocks`, `MarkdownFormatter` |
| Ask AI (`AI/`) | `AIMode` (the three modes, the state of Apple's model, `AINotice`), `AIRequest` (the rules and the prompt, the limits, `AIAnswer`), `AIPlacement` (where new text goes), `AIReview` (the lines and the words that change), `AIServerAddress`, `ChatAPI` (requests, `ChatMessage`, `ChatStream`, `AIProblem`), `AITool` (the tools, `AIWork` with the loop and its limits, `AIFiles`, `AIFolderRules`) |
| Marks on a PDF | `PageMarks` (kinds and colors of marks, the corners of a marked line, the PDFs that Kiri does not change, the check of a saved PDF), `PageNotes` (tools, the style of a text box, formatted text, places on turned pages and of the card), `PageInk` (the lines of the pen: smooth, with few points, cut at the edge of the page), `PDFFontLengths` (a repair of what macOS writes) |
| CSV tables | `CSVTable` (records, cells, separator, copied text), `TableNumber` (numbers and the format of a column), `TableOrder` (the sort), `TableColumn` (the different values of a column), `TableFilter` (conditions, value lists and the rows that pass) |
| Search | `TextSearch`, `PageSearch` (a PDF, page by page), `FuzzyMatch`, `LanguageSearch`, `SidebarSearch`, `LargeFileSearch` |
| Large files and other file kinds | `LargeFile`, `MediaKind`, `OfficeDocument` (the formats of Office and iWork, and the check for files that Quick Look cannot show), `DocumentGaps` (what Quick Look leaves out of a document), `Archive` (zip and tar), `SevenZip` (7z, with a decoder for LZMA), `InstallerPackage` (pkg), `MIDIFile`, `CertificateFile` (certificates and provisioning profiles) |
| Bytes and programs | `HexFile` (reads bytes, keeps the changes, saves), `HexText` (offsets, digits, copied text), `ProgramFile` (what a program is), `MachO`, `ELF`, `PE`, `StaticLibrary` (the readers), `SymbolList` (filter and sort) |
| Git | `GitBlame` (parser, repository lookup), `GitChanges` (line diff), `GitState` (branch and uncommitted changes), `GitStatus` (parser, the mark of each file and folder), `GitFilters` (the programs that a repository names) |
| Files on a host (`Remote/`) | `RemoteLocation` (host and path, `ShellQuote`), `SSHCommand` (the arguments of ssh), `SSHConnection` (one host: SFTP, scripts, sudo), `SSHPrompt` (what ssh asks), `SSHConfigHosts` (host names for the panel), `ByteChannel` (a subprocess as a stream), `SFTPMessage`, `SFTPClient` (SFTP version 3), `RemoteFiles` (read, compare, save), `RemoteScripts` (the shell scripts that run on the host) |
| Layout arithmetic | `TabLayout`, `SplitLayout`, `ScrollPlace` (a place in a text and in its preview), `LineScroll` (scrolling through wrapped lines in the viewer for large files), `SidebarLayout`, `TextZoomScale`, `StatusText`, `TitleBarAction` (what a double-click on a title bar does), `PrintLayout` (the place of a page on paper, and the rows of a printed text) |
| Folder and position | `FolderChanges`, `FolderChangeSet`, `RecentList`, `ExpandedFolders`, `FilePosition` (the selection, the scroll and the text direction of a file), `FileIcon` and `LinkBadge`, `SymbolicLink` (where a link goes), `LinkNotice` (the question about it) |
| Commands and texts | `KeyCombo` (key combinations and the shortcut table), `CommandLineHelp`, `ReleaseNotes`, `DefaultAppFiles` (the files that Kiri can become the default app for, and the apps for Undo) |
| Resources | `ResourceBundle` (the resource bundle of a module, or nil when the app is gone from its place) |
| Honey design system | `Honey` (tokens), `HoneyThemes` (generated), `HoneyUI`, `HoneyGlass`, `HoneyComponents`, `StyleGallery`, `Fonts/` |

## 3. Launch

```mermaid
sequenceDiagram
    participant Main as KiriApp.init
    participant Del as KiriAppDelegate
    participant AK as AppKit
    participant LD as LaunchDocument
    participant Win as DocumentNSWindow

    Main->>Main: Telemetry.start, register fonts, ThemeController.start, InterfaceFont.start
    AK->>Del: applicationWillFinishLaunching
    Del->>Del: KiriDocumentController is the shared controller
    Del->>Del: Install the kiri:// handler, FrontEditor, LastOpened, WhatsNew
    AK->>AK: Restore windows, open files from Finder
    AK->>Del: applicationDidFinishLaunching
    Del->>Del: FinderService.start
    Del->>LD: finishedLaunching
    Del->>Del: Start Updater, HelpMenuSearch (2 s later) and ZoomGestures
    LD->>LD: Wait for launch and restoration, then for all tabs
    LD->>LD: KeptCopies.reopen: kept text that no window brought back
    alt A file, a folder or a restored window is open
        LD-->>AK: Nothing to do
    else Nothing is open
        LD->>Win: LastOpened.reopen, or an empty document
    end
```

- `KiriApp` (`KiriApp.swift`) is the SwiftUI entry point. Its scenes are only the secondary windows: Settings, Keyboard Shortcuts and Command Line Tool. Debug builds also have the Style Gallery. These scenes do not open at launch.
- `AboutWindow`, `HelpWindow` and `FeedbackWindow` are not scenes. Each makes its `NSWindow` when the user opens it, so they add nothing to the launch.
- `KiriAppDelegate` creates the AppKit side. Editor windows are not SwiftUI scenes.
- `LaunchDocument` decides what a launch without a file shows. It acts only after the launch **and** the window restoration are complete.
- `ReopenAtLaunch` (`SessionRestore.swift`) is the setting Reopen at launch: All tabs, Last file or folder, or Nothing. See [Quitting and the next launch](#quitting-and-the-next-launch).
- The tab that shows comes back with its window. The other tabs open after the first editor is on screen, one in each turn of the run loop (`TabRestoration.windowShown`).
- If the user starts Kiri with a file, the last session also comes back. The file is a tab of the front window, and it shows (`DocumentWindow.joinRestored`).
- `FinderService` provides the macOS service "Open in Kiri" for folders. `NSServices` in `App/project.yml` declares it, and Finder shows it in the context menu of a folder. macOS starts Kiri for the service with the same event as a plain launch, but with a mark (`keyAELaunchedAsServiceItem`). `LaunchDocument.simplyOpened` reads the mark, so such a launch shows only the folder.
- SwiftUI makes all items of the menu bar at launch. Format ▸ Language is the longest list, so at launch it has only the language of the front document. `LanguageMenu` adds the others 0.1 seconds after the first window shows.
- `-KiriLaunchTiming YES` prints the launch times (`LaunchTimer`).

**Rule:** do not add work to the launch path. Load a feature when the user uses it first.

## 4. Windows, tabs and documents

Kiri does not use the system's window tabs. One `NSWindow` holds all its tabs. A file that opens never makes a window, so tiling window managers have nothing to move.

```mermaid
classDiagram
    class DocumentNSWindow {
        NSWindow, tabbing off
    }
    class WindowTabs {
        tabs
        selected tab
        beside: tab or preview
        splitFraction
    }
    class DocumentTab {
        one tab of the strip
    }
    class KiriDocument {
        NSDocument
        file, encoding, line ending
        isReadOnly
    }
    class EditorModel {
        observable state for the UI
    }
    class EditorController {
        text view delegate
        LineIndex
    }
    class EditorContainerView {
        gutters, text view, overlays
    }
    class Viewer {
        HexViewer
        LargeFileViewer
        MediaViewer
        TextPreview
    }
    class FolderSession {
        root folder, FileNode tree
    }

    DocumentNSWindow "1" --> "1" WindowTabs
    WindowTabs "1" --> "1..*" DocumentTab
    WindowTabs "1" --> "0..1" FolderSession
    DocumentTab "1" --> "1" KiriDocument
    DocumentTab "1" --> "1" EditorModel
    DocumentTab "1" --> "1" EditorController
    DocumentTab "1" --> "1" EditorContainerView
    DocumentTab "1" --> "0..1" Viewer
```

| Type | File | Responsibility |
|---|---|---|
| `KiriDocumentController` | `KiriDocument.swift` | Opens documents, keeps the recent files and folders |
| `DocumentNSWindow` | `DocumentWindow.swift` | The window. It also answers the menu actions for its tabs |
| `WindowTabs` | `WindowTabs.swift` | The tabs of one window: selection, split, moves, close questions |
| `DocumentTab` | `WindowTabs.swift` | One document with its own editor, selection, scroll position and find bar |
| `EditorScreen` | `EditorScreen.swift` | The SwiftUI content of the window: sidebar, top bar, editor panels |
| `titleBar(of:)` | `TitleBarGestures.swift` | A view modifier. It makes the empty top bar move the window, and zoom, fill or minimize it on a double-click (`TitleBarAction` in KiriKit reads the setting of macOS) |
| `TabEditorSlot` | `EditorPanels.swift` | An AppKit view for one side of the window. It shows the view of the tab on that side |
| `FrontEditor` | `FrontEditor.swift` | Tells the menus which window, tab, document and folder are in front |

Important points:

- **One window controller for each window.** The controller moves to the document that shows. Because of this, AppKit's title, edited dot, Save command and sheets always use the selected tab.
- **The top bar belongs to SwiftUI.** An empty unified toolbar only makes the title bar 52 pt tall, so that macOS centers the traffic lights in it. In full screen, AppKit draws a toolbar in a separate window over the content. `FullScreenDelegate` hides it with the menu bar (`.autoHideToolbar`), so that it does not cover the tabs.
- **A window has one or two slots.** The slots have fixed identities. A split shows a second tab, or the preview of the selected tab, in the second slot. `SplitLayout` in KiriKit holds the arithmetic.
- **A slot shows one view.** It takes the first one that the tab has: hex view, large-file viewer, media viewer, preview, editor.
- **Undo belongs to the document**, not to the window.
- **A closed document leaves the memory**, with its text. Thus nothing that a document keeps may hold the document strongly, for example an `onChange` of `withObservationTracking`. `-KiriClosedFilesTest` checks this.
- **The preview tab** (`PreviewTab.swift`) shows files that the user looks through in the sidebar. An edit, a save, a double-click or Return keeps the tab.
- **Restoration:** `TabRestoration` stores each tab as a bookmark, a path and a recovery copy, plus the split and the folder. It also stores the language and the text direction that the user selected, and the position in an untitled document. `FrameKeeper` stores the window frame.

New windows come only from: the first launch, `kiri -n`, a folder, Open in New Window, Move Tab to New Window, and a tab that the user drags out of the strip.

## 5. Opening and saving files

```mermaid
flowchart TD
    Start["File from Finder, sidebar, palette, kiri command or restoration"] --> Ctl["KiriDocumentController"]
    Ctl --> Open{"Already open?"}
    Open -- yes --> Select["Select its tab"]
    Open -- no --> Stream{"A stream from kiri - ?"}
    Stream -- yes --> LFV["LargeFileViewer, follows the stream"]
    Stream -- no --> Kind{"MediaKind.detect<br/>first bytes"}
    Kind -- "picture, video, PDF, document,<br/>archive, program, font, …" --> MV["MediaViewer<br/>read-only, but a PDF<br/>can be annotated"]
    Kind -- other --> Size{"50 MB or more?"}
    Size -- yes --> Ask{"Edit, or open it read-only?<br/>Above the limit for editing:<br/>only read-only"}
    Ask -- "read-only" --> LFV2["LargeFileViewer"]
    Ask -- cancel --> Stop["Nothing opens"]
    Ask -- edit --> TF
    Size -- no --> TF["TextFile: detect encoding,<br/>BOM and line ending"]
    TF -- text --> Ed["Editor"]
    TF -- "binary file" --> Hex["HexViewer"]
```

### Symbolic links

`NSDocument` cannot open a symbolic link, and a save would replace it. Thus Kiri follows a link first and opens the real file. `KiriDocument.fileURL` is never a link that the user opened.

- **The rule** is in KiriKit (`SymbolicLink`). It compares the real paths of the target and of the open folder, by path components.

  | Target | What Kiri does |
  |---|---|
  | In the open folder | Opens it |
  | Open in a tab already | Selects the tab |
  | In any other place | Asks (`LinkNotice`), then opens the path that the question showed. It does not follow the link again |
  | A folder in the open folder | Shows it in the tree (`FolderSession.reveal`) |
  | A folder in any other place | Asks, then opens a folder window |
  | Missing, or a loop | Shows a message. `kiri` makes no file there |

- **One function** does this for all places: `SymbolicLinks.follow`. The sidebar, the palette, `KiriCLI`, drops, `NoteLink` and `DocumentLink` use it. `KiriDocumentController.openDocument` also uses it, so that no other way in can reach the error of AppKit.
- Without an open folder, the folder of the link counts. Only the last part of a path counts as a link: `/tmp/a.txt` gives no question.
- The launch never asks. Files that the `kiri` script made keep their own checks.
- **Use `SymbolicLink.isLink` (`lstat`) before `standardizedFileURL`.** `standardizedFileURL` can ask the disk for the target.
- **The badge:** the read of a folder says which rows are links. `FolderLinks` finds where a link goes only for the rows on the screen, off the main thread. It asks again after a change on disk and when Kiri becomes active. A new answer draws only that row.
- **On a host:** SFTP says which entries are links, and the host says where they go (`SFTPClient.link`). `RemoteFile` and `RemoteTree` apply the same rule. The location of the document becomes the real path.

### Reading a file

- `KiriDocument` reads files of this Mac on the main thread. A text of 250 MB takes about 2 seconds.
- `KiriDocument.openLargeFile` decides how a file of 50 MB or more opens. It asks, with these exceptions:
  - A recovery copy always opens in the editor, so that unsaved text is never out of reach.
  - A file that the user edits already stays in the editor when Kiri reads it again.
  - A file that the user only looks at (the preview tab of the sidebar) opens read-only.
- `KiriDocument.editLimit` is the largest file that the editor opens. It depends on the memory of the Mac, because the editor holds all of the text. See [the limits](#18-limits-and-timings).
- `editLargeFile` changes a file from the viewer to the editor (the Edit button in the status bar).
- For a text of 50 MB or more (`holdsLongText`), previews, git blame and git changes are off. Each of them reads or copies all of the text.
- `TextFile` (KiriKit) detects the encoding in this order: BOM, UTF-16 without BOM, UTF-8, Windows Latin 1. It also finds the line ending. The editor always uses `\n`. A save writes the original encoding, line ending and BOM again.
- The file content selects the viewer. The file name does not. A PDF can have other bytes before its header, so `MediaKind` also accepts a header later in the first 512 bytes, but only with a second sign that the file is not text. A Word, Excel, PowerPoint or iWork document is a zip or an OLE file inside, as many other files are. For these two containers, the extension names the document. Without such an extension, a zip stays an archive.
- Fonts, programs, archives and MIDI files are found by their first bytes. A certificate has no clear sign at its start, so its extension also counts.
- SVG and RTF files are text. They open as a preview, and the user can switch to the text. Markdown, HTML, CSV, calendar and mail files open as text, and the user can switch to the preview.
- A zero byte means that a file is not text. The exception is one zero byte at the end of RTF.

### Saving

- `autosavesInPlace` and `preservesVersions` are `false`. **Only a Save command changes the file.**
- Five seconds after an edit, Kiri writes a recovery copy (`RecoveryCopies`) in `~/Library/Autosave Information`. A save, a revert or a close deletes the copy. After a crash, the next launch opens the document again with its unsaved changes.
- **A text of 4,194,304 UTF-16 units or more is saved off the main thread** (`canAsynchronouslyWrite`). `writeSafely` takes a copy of the text while the main thread waits. Then it calls `unblockUserInteraction`, and `writeOffMain` encodes the text and writes it. What the user types during the save stays an unsaved change.
- **A text on a slow disk is also saved off the main thread** (`isOnSlowDisk`). A disk is slow if it is a network volume, or if a save there held the main thread for more than 0.5 s. This rule also applies to a recovery copy: AppKit gives it the attributes of the file, and `KeptCopies.Stamp` asks for the date and the size of the file. A tab that the user closes during a save waits for the end of the save (`canClose`).
- **The main thread must not ask the disk again and again.** On a slow disk, each question can take seconds. `standardizedFileURL`, `resolvingSymlinksInPath` and `attributesOfItem` ask the disk. Code that runs with each change of tab uses `KiriDocument.standardPlace`, which asks once for each place. `FilePositions` makes the key of a file when the file opens, and keeps it. The previews ask for the folder of a file once, not with each rendering. `KiriDocument.fileBookmark` keeps the bookmark of a file on a slow disk for `TabRestoration`. Kiri makes it off the main thread, again after each save.
- **AppKit still asks the disk on the main thread.** Before a save, it checks if the file changed. After a save, after a recovery copy, and when another program changes the file, it reads the date, the name and the tags. Kiri cannot change this.
- AppKit counts the changes during such a save only for a class with `autosavesInPlace`. For other classes, it clears all changes when the save ends. Thus `KiriDocument` takes the change count token when the save starts (`changesInSave`) and gives it to AppKit when the save ends. A recovery copy does the same.
- `KiriDocument.text` follows the editor in `textDidChange`. On macOS 27, `NSTextView` with TextKit 2 does not call it after an undo or a redo of typing. Thus `EditorController` also listens to the undo manager (`undoneOrRedone`).
- A recovery copy that AppKit starts by itself waits while a save is being written. Without this, AppKit holds the main thread until that save is done. For a text of 50 MB or more, Kiri writes such a copy at most once in 30 seconds.
- Each save, recovery copy and reload ends the undo step of the typing (`KiriDocument.endTyping`). Without this, AppKit does not count the next typed characters as a change.
- When another program changes the file, `presentedItemDidChange` reads its date off the main thread, and reloads the file if there are no unsaved changes. If there are unsaved changes, the next Save asks before it overwrites the file. After it reloads a text of 50 MB or more, Kiri waits nine times as long as that took before it reloads again.
- `KiriDocument` has two properties for this. `holdsText` is true for text in the editor. `isReadOnly` is true if nothing can save the document. A PDF that can be annotated holds no text, but it is not read-only.
- A PDF is saved in a different way. See [section 7](#7-viewers-and-large-files).
- `CloseQuestion` asks about unsaved changes when a tab or a window closes. It also asks when Kiri quits, but not if Kiri can keep the text. See the next part.

### Quitting and the next launch

With **All tabs**, Kiri quits without a question. The next launch opens all tabs with their unsaved text. With the other two choices, AppKit asks about each changed document.

```mermaid
sequenceDiagram
    participant U as Kiri ▸ Quit, or the quit event of macOS
    participant SQ as SessionQuit
    participant D as KiriDocument
    participant KC as KeptCopies
    participant AK as AppKit
    U->>SQ: quit
    SQ->>SQ: Ask about documents that Kiri cannot keep
    SQ->>D: keepRecoveryCopy, one document after another
    Note over SQ: After 0.5 s: a panel with the progress and Cancel
    SQ->>KC: keep: the list of the copies
    SQ->>AK: terminate
    AK->>AK: Record the windows, with their copies
    AK->>SQ: reviewUnsavedDocuments: nothing to ask
    Note over AK,KC: The next launch
    AK->>AK: Restore the windows (TabRestoration)
    KC->>KC: reopen: open the copies that no tab has
```

- **The copies come before `terminate`.** AppKit records the windows as the first step of `terminate`. A copy that Kiri writes later is not in the record.
- **Two ways to quit go through `SessionQuit`.** One is the menu item, which replaces the item of SwiftUI. The other is the Apple event for quit: the Dock, a logout, a restart. For the event, Kiri installs its own handler before the one of AppKit. If the user cancels, the handler answers `userCanceledErr`, and a logout stops.
- **A direct call of `terminate`** goes to `KiriDocumentController.reviewUnsavedDocuments`. Kiri writes the copies then. AppKit has recorded the windows already, so `KeptCopies` brings the text back.
- **`SessionQuit.keeping`** is true while Kiri leaves. AppKit closes all documents at that time, and `close()` deletes the recovery copy. Thus `KiriDocument.close` does nothing while `keeping` is true.
- **What still asks** (`KiriDocument.asksAtQuit`): a file opened with sudo, a PDF or the bytes of a file above 50 MB, a file that `kiri -w` waits for, and a document whose copy failed. Kiri never writes the text of a file opened with sudo to the disk of this Mac.
- **What the session leaves out** (`KiriDocument.isPassing`): input that follows `kiri -`, and files that `kiri -w` waits for.
- **`KeptCopies` is the safety list.** It holds the path of each copy that the last quit kept. After the restoration, Kiri opens each copy that exists and that no document has. Each copy has a stamp with the bundle identifier of the app (`KeptCopies.Stamp`), because all apps use the same folder. Kiri does not open a copy without its own stamp. A copy that Kiri cannot open stays on the list, and each launch tries it one time. The other entries go. AppKit deletes a recovery copy that it cannot open, also after a crash. `KeptCopies.hold` gives such a copy another name during that time, and `putBack` restores its name.
- **A file that changed after the quit:** the stamp also has the date and the size of the file. If they are different at the next launch, `cameBack` gives the document the old date. AppKit then asks before the next Save overwrites the file.
- **A file that is gone:** its unsaved text comes back, and Save makes the file again. If the file was the tab that showed, AppKit restores no window. `TabRestoration.standIn` then makes the window.
- **`NSQuitAlwaysKeepsWindows`:** Kiri writes this key in its own preferences, so the setting of macOS does not decide.
- A launch with `-ApplePersistenceIgnoreState YES` keeps nothing, and a quit asks.

### Files on a host

Kiri opens files and folders on a host over SSH. It starts `/usr/bin/ssh` as a subprocess, so the configuration, the keys and the agent of the user apply. Kiri speaks SFTP version 3 over the input and output of ssh. Nothing is installed on the host.

```mermaid
flowchart LR
    Doc["KiriDocument<br/>no fileURL"] --> RF["RemoteFile<br/>one open file"]
    FS["FolderSession"] --> RT["RemoteTree<br/>one open folder"]
    Pal["PaletteController"] --> RB["RemoteBrowser<br/>Open Remote panel"]
    RF --> RL["RemoteLog<br/>a file that is followed"]
    RL --> RC["RemoteCopy<br/>private temporary file"]
    RC --> LFV["LargeFileViewer"]
    RF --> RH["RemoteHost<br/>one for each host"]
    RT --> RH
    RB --> RH
    RH --> SC["SSHConnection<br/>KiriKit"]
    SC --> SSH["ssh subprocesses"]
    SSH -- "SSH_ASKPASS" --> AP["kiri-askpass"]
    AP -- "socket" --> RA["RemoteAskpass"]
    RA --> Q["RemoteQuestions<br/>sheet"]
    Q --> Sec["RemoteSecrets<br/>memory, Keychain"]
```

- **Identity:** a file on a host has the URL `kiri-remote://host/path` (`RemoteLocation.url`). Only Kiri uses it, inside the app and in its saved state. Kiri does not register this scheme with macOS. The document has no `fileURL`, because AppKit reads and writes that itself. Use `KiriDocument.place` for the URL of a document on this Mac or on a host.
- **One connection for each host:** `RemoteHost` belongs to `RemoteHosts`. ssh shares one connection (`ControlMaster`) between the SFTP session and the scripts. The control socket is Kiri's own, in a private folder. When Kiri quits, it closes the connection.
- **Phases:** `RemoteFile.phase` is idle, connecting, loading, ready or failed. Until it is ready, `RemotePanel` shows in place of the editor.
- **Launch:** a restored tab or folder is idle. It connects when the user selects it or presses Connect.
- **Questions of ssh:** ssh starts `kiri-askpass` for a password, a passphrase, a code or the key of a new host. The script sends the text to `RemoteAskpass` through a socket. `RemoteQuestions` shows one sheet at a time. The script also sends the process number of the ssh that asks. With a jump host, more than one ssh can ask for the same secret. Kiri gives each of them the same answer. An answer was wrong only if the same ssh asks again.
- **Changes on the host:** nothing tells Kiri about them. `RemoteHosts` checks the open files when Kiri becomes active, and only over a connection that is open.

**Saving on a host** (`RemoteFiles.save`)

```mermaid
flowchart TD
    S["Save"] --> C{"Is the file on the host<br/>the one that Kiri read?"}
    C -- no --> Ask["Ask: overwrite, reload or cancel"]
    C -- yes --> W{"Can it be written?"}
    W -- no --> Sudo["Error. Offers sudo<br/>if the host has it"]
    W -- yes --> T["Send the text to a new file<br/>.kiri-xxxx beside it"]
    T --> Copy["The host copies it<br/>into the original file"]
    Copy --> Check["Check the size,<br/>delete .kiri-xxxx"]
```

- The host copies over the old text and then cuts the file to the new length. Thus the file is never empty during the copy. A host without the SFTP extension `copy-data` does the copy with `cat`, which empties the file first.
- A save sends the text as it was at ⌘S. Text that you type during the save stays unsaved. A second ⌘S during a save sends the text of that moment next. If the tab closes, `RemoteFile` sends until the host has all of the text.
- A connection that breaks while Kiri sends the text does not change the file. If the copy on the host fails, `.kiri-xxxx` stays, and the message names it. The next save that works deletes it.
- A file that is longer than the saved text is saved if it starts with that text: a program added to it during the save. Kiri then treats the addition as a change on the host.
- Kiri keeps `..` in a path. `RemoteFiles.resolve` asks the host where it leads, because the folder before it can be a link.
- Kiri never renames a file over the original. Thus the owner, the group, the permissions and the links stay.
- For a file of up to 1 MB Kiri compares the content before a save. For a larger file it compares the size and the time.
- **sudo:** `SSHConnection.elevatedFiles` starts the SFTP server of the host with `sudo`, on a channel of its own. The password goes through the input of ssh, never through the arguments. Only the file that the user selects uses this channel.
- **A document that closes or quits** waits for the save. Code that must run while the app quits never waits for the main actor. It uses `Task.detached` and `OnMain.run`.

**Logs on a host** (`RemoteLog`)

- For a file of 50 MB or more, `tail -c … -F` on the host sends the last 10 MB and then each new line. `RemoteCopy` writes this to a private temporary file, and `LargeFileViewer` follows that file.
- Load Whole File starts a second copy from the first byte. When it is complete, it replaces the first copy in the viewer. If no data comes for one second, Kiri asks the host for the size again. Thus the load also ends when the file becomes shorter.
- Kiri deletes the copy when the tab closes and when Kiri quits. After a crash, the next use of a host deletes what is left.

## 6. The editor

`EditorView.swift` connects SwiftUI and AppKit. `EditorTextView.swift` holds `KiriTextView`, an `NSTextView` on TextKit 2, and `EditorLayoutManager`, its `NSTextLayoutManager`.

**Rule: never read `layoutManager` on the text view.** AppKit then changes the view to TextKit 1 for the rest of its life. Use `textLayoutManager`.

```mermaid
flowchart LR
    Key["Key press"] --> TV["KiriTextView"]
    TV --> Storage["NSTextStorage<br/>the text"]
    Storage --> EC["EditorController"]
    EC --> LI["LineIndex<br/>updated for the edit"]
    EC --> Doc["KiriDocument.text"]
    EC --> Model["EditorModel"]
    Model --> SB["Status bar and menus"]
    EC --> SH["SyntaxHighlighter"]
    EC --> Find["FindController"]
    EC --> Blame["EditorBlame"]
    EC --> Changes["EditorChanges"]
    EC --> Carets["EditorCarets"]
    LI --> Gutter["LineNumberGutter"]
```

- **The text storage is the source of truth.** `EditorController` copies the text to the document after each edit.
- `LineIndex` maps offsets to lines. It changes only the lines that an edit touches. It reads the text in blocks, because the text of an editor is an `NSString`: in a release build, a walk through its `utf16` view, or a conversion to UTF-8, is much slower.
- `CharacterCount` counts the characters before the caret for the status bar, at each move of the caret. It also reads the text in blocks, for the same reason. While a text loads, `EditorController` does not count.
- **Long texts:** two defaults of AppKit make TextKit 2 lay out all lines of a long text, which takes seconds. Kiri changes both:
  - The text container is 10,000,000 points high by default, about 530,000 lines. Kiri gives it no limit. With the default, each step to the end of a taller text and each key there lays out the whole text.
  - With Wrap Lines off, AppKit lays out every line to find the widest one. From 5,000 lines on, Kiri calculates the width with `LineWidth` from the number of letters in each line.
- **The scroller in a long text:** a drag of the knob is many jumps to text that is far away. TextKit 2 keeps the layout of each piece that was on the screen. To find its way between the pieces, it can walk through all paragraphs, which takes seconds. Thus, in a text above 1,048,576 UTF-16 units, Kiri does two things while the scroller moves the text:
  - `KiriTextView.scrolledByHand` drops all layout at a jump of more than two screens.
  - `EditorLayoutManager` stops the search for the top of the screen after 500 paragraphs. `NSTextView` then uses the estimated heights.
  - Both are only for the scroller. With a mouse wheel, new estimates can move the text against the wheel. A command such as Go to Line needs the layout of the place that it goes to.
- `EditorModel` is the observable state that SwiftUI reads. It also owns the find, palette and Go to Line controllers of the tab.

### Text direction

`TextDirection` in KiriKit has the rules. Each tab has a choice (`EditorModel.direction`), and `TextDirection.lines(in:)` gives the direction of the lines for the language:

| Choice | Plain text and Markdown | All other languages |
|---|---|---|
| Automatic | Each line follows its first letter | Left to right |
| Left to Right | Left to right | Left to right |
| Right to Left | Right to left | Right to left |

- `EditorLook` (`EditorDirection.swift`) makes the paragraph style from this. `EditorController.textAttributes` gives it to the text together with the font, in one step, when the text loads. A later change sets the attributes of the whole text again, as a change of the font does. Thus Kiri does it only if the look really changes.
- Text that comes back with undo has the paragraph style of the time when it was deleted. `textStorage(_:willProcessEditing:…)` gives it the style of now.
- **Without line wrapping:** lines that follow their letters are aligned left, because the right edge of the text can be far out of sight. With Right to Left, the lines start at the right edge. The text container of AppKit has no right edge then, so Kiri calculates the width also for a short text. `EditorContainerView` keeps the distance from the right edge when a width changes.
- **Fonts:** in plain text and Markdown, Hebrew and Arabic letters come from the system font (`EditorFont.withSystemLetters`). To find these fonts takes a few milliseconds, so Kiri does it only for a text that has such letters (`TextDirection.usesHebrewOrArabic`). In code, macOS selects the font.
- The choice is a part of `FilePosition`. Kiri does not change the text or the file for it. The menu Writing Direction of AppKit, which changes one paragraph, is not in the context menu.
- **Large files:** `LargeFileViewer.directionChanged` gives the direction to `LargeFileView`. It finds the language from the file name, because a large file is plain text for the rest of Kiri. `LargeFileView` finds the direction of a line when it lays out the line.
  - A selection or a mark of find in a line with both directions has one rectangle for each part (`VisualLine.pieces`).
  - With Right to Left and no line wrapping, `scrollX` is the distance from the right edge. Thus nothing moves when a longer line comes into sight.
  - `FilePosition` keeps only the direction of a large file, not its position.
- **CSV table:** `TableBody` and `TableHeader` align a cell or a title right if its first letter is Hebrew or Arabic. They do not use the choice.
- **Print:** `TextPrintView` gets the direction from the look of the editor. Each row of a wrapped line has the direction of the whole line.
- Core Text puts the spaces at the end of a right-to-left line left of 0. The three views that draw with Core Text take this into account (`CTLineGetTrailingWhitespaceWidth`).

### Overlays

The effects are Core Animation layers above or below the text. They never change the text layout or the text storage.

**Rule: do not measure text far from the viewport while the text scrolls.** TextKit 2 only estimates the height of text that it did not lay out. To measure such text, it must lay it out. The real height then replaces the estimate, and the text on the screen moves. Before `layout()`, or code that it calls, measures the caret, its line or a bracket, it asks `caretIsNearViewport` or `isNearViewport`. A layer that is far away is hidden.

| Type | Draws |
|---|---|
| `EditorEffects` | The gliding caret, the current line, the matching bracket |
| `EditorMarks` | Find matches, only in the visible area |
| `CaretLayers` | The extra carets and selections of multi-line editing |
| `FoldBadges` | "⋯" at the end of a folded line, only in the visible area |

### Folding

`EditorFolding` folds the data files of a tab: JSON, YAML and the other formats with a `FoldStyle`.

- `FoldRegion` (KiriKit) finds the lines that can fold, off the main thread. `FoldedText` (KiriKit) keeps what is folded and moves it with each edit.
- **Folding never changes the text.** `FoldedLines`, a delegate of the content storage, tells TextKit 2 which paragraphs to leave out. Offsets, the selection, copy, find and undo use all of the text. The delegate is there only while something is folded, so other texts have no cost.
- Do not override `enumerateTextElements` of the content storage to jump over the hidden paragraphs. It is faster, but then TextKit 2 can lose the height of a long text without folds, also when the override only calls super.
- After a fold, `KiriTextView.foldsChanged` invalidates the layout of the changed lines with `invalidateLayout(for:)`. Do not use an attribute edit for this. After an attribute edit of all the text, TextKit 2 can need seconds to find a place again.
- The hidden lines make the height estimates of TextKit 2 wrong. This has two effects:
  - The drag of the scroller uses the same protection as a long text (`KiriTextView.scrolledByHand`), also in a short text.
  - In rare cases a scroll shows an empty screen, also after all is unfolded again. In a text where something was folded, `fillBlankScreen` looks for this after each layout, and lays out all of the text once. If that does not help, it unfolds all.
  - A layout can also scroll the text down, with an empty band above the first line. `stayBelowTop` corrects this.
- The limit is a number of lines (`EditorFolding.lineLimit`) because of the typing. A second limit (`limit`) is for texts with very long lines. A text that grows above it opens all of its folds. TextKit 2 remembers each paragraph that it has seen. With lines from both sides of a fold on the screen, each key makes it go through the hidden paragraphs that it remembers.
- Do not give the layout manager a new content storage (`replace(_:)`) to clear this memory. Typing is then fast, but TextKit 2 can stay in an endless loop in `ensureLayout(for:)`.
- Do not use `relocateViewport(to:)` with folds. It can take seconds. Use `scrollRangeToVisible` and correct the position, as `applyPendingPosition` does.
- A caret that goes into hidden lines opens them. The arrow keys pass over them (`EditorFolding.passing`). A caret at the end of the text also opens a fold that goes to the end, because no visible line can show it.

### Multi-line editing

`EditorCarets` keeps the extra carets. The first caret is the normal selection of the text view. `MultiCaret` and `TextEdits` in KiriKit calculate where the carets go and which edits one key makes. One group of edits is one undo step.

### Expand and shrink the selection

`EditorSelection` does Expand Selection and Shrink Selection. Each press collects the parts of the text around the selection, and `SelectionSteps.next` takes the smallest one that is larger than the selection. A caret that touches a word takes the word first, because the part after a name, such as `(x)`, can be shorter. Between two presses, only the way back is kept (`SelectionHistory`).

| Source | Gives | Used for |
|---|---|---|
| `SyntaxSnapshot.steps` (`SyntaxSteps.swift`) | The nodes of the syntax tree around the selection, the text in their brackets and quotes, and which of them is a comment, a string or the text of Markdown | A file with a grammar |
| `SelectionSteps` (KiriKit) | The word and the sentence | All files. A sentence only in plain text, Markdown and comments |
| `SelectionSteps` | All of a comment. For a grammar, each line of a `//` comment is a separate node | Comments in a file with a grammar |
| `SelectionSteps` | The paragraph in plain text and Markdown, the lines in other files | A file without a current tree. The line also where the parser failed (`SyntaxStep.needsLine`) |
| `SelectionSteps.pairs` (`SelectionStructure.swift`) | The text in quotes and brackets, without and with the marks | A file without a current tree, and the paragraph in Markdown: `[text]`, `(url)` and inline code are no nodes in its tree |
| `SelectionSteps.indentation` | The lines that are indented as much as the selection or more, then the same with the line above that is indented less | A file without a current tree, except plain text, Markdown and XML |
| `SelectionSteps.section` | A `[name]` line and the lines up to the next one | TOML and INI |
| `SelectionSteps.elements` | The content of an element, then the element with its tags | XML |
| The length of the text | All of the text | All files |

- The tree is the one that the colors come from. A press starts no parse, copies no text and keeps no cache. Thus the feature has no cost while the user types, scrolls or moves the caret.
- **Rule: use the tree only if it is of the text as it is now** (`SyntaxHighlighter.currentSnapshot`). If a parse is on its way, a press waits for it (`whenParsed`) for a short time, and then continues without the tree. If the text or the selection changes in the meantime, Kiri drops the press.
- **Rule: go down from the root one time with a cursor. Never use `Node.parent` in a loop.** Each call of `parent` starts at the root again, so a deep file takes seconds.
- The queries for the colors tell which node is a comment or a string. They run under the nearest nodes and only near the start of the selection. Over all of a large selection they take seconds.
- `SelectionSteps` reads the text in blocks, and only up to `proseLimit` to each side. A paragraph without an end in that distance is no step. Kiri then takes the line.
- The rules in `SelectionStructure.swift` do not know the grammar of a language. Only the names of sections are different in TOML and INI. The rules read up to `pairLimit` to each side. A bracket, a block, a section or an element without an end in that distance is no step. Quotes end on their line, and a bracket in quotes does not count.
- **Rule: a press looks only for the nearest pair or element, never for all levels.** The next press finds the next one from the new selection. All levels of a deep file take seconds.
- An edit, or a selection that comes from another place, clears the way back.
- macOS copies each new selection two times. Thus the press that selects all of a very large text takes as long as Select All.

### Indentation

`EditorModel.indentation` has all that Kiri knows about the indentation of the file. `Indentation.style` selects from it, in this order: the user's selection in the status bar, `.editorconfig`, the text, the language, the setting. Tab, ⇧Tab, Shift Right, Shift Left and the status bar use `EditorController.indent` or this style.

- `IndentStyle.detect` reads the start of the text when a file loads and when typing pauses. If a key needs the style before the pause, `EditorController.indent` reads the text first.
- An edit that only adds a wider step, such as 8 spaces in a file with 4, does not change the detected style (`Indentation.textEdited`). Thus a second Tab adds one level again. A text that replaces all of the text is read as a new one.
- `EditorConfig` reads the files off the main thread, so a file opens without a wait for them. Kiri reads them again when the document moves and when the editor gets the keyboard.
- The files can come from anywhere. The time to match a pattern is limited by its length and the length of the path.

### Lists and quotes in Markdown

`MarkdownEditing` in KiriKit calculates what Return, Tab, ⇧Tab, Backspace and Paste do in a list or a quote. `EditorController.markdown` makes one for each of these keys in a Markdown file. `KiriTextView` asks it for one caret, and `EditorCarets` asks it for each of several carets.

- **No other key pays for it.** Nothing is kept between two keys, and nothing runs while the user types text.
- It reads the start of the line of the caret, and of the lines above it that are in the same list (at most 500).
- `isCode` reads the text from the start of the file to the caret, to find an open code fence. It looks only at the start of each line, which `LineIndex` gives. This is the only part that takes longer in a longer text. It runs only if the line has a marker, and only up to `codeLimit`. After that limit, a line counts as not in code. Carets down the text share one read.
- It does not use the result of Tree-sitter. That result can be older than the text, and a large file has none.

### Bold and italic in Markdown

`MarkdownEmphasis.swift` in KiriKit calculates what Format ▸ Bold and Italic change. `EditorController.toggleEmphasis` calls it for one caret, and `EditorCarets` for several. `MultiCaret.emphasizing` gives the edits and the new carets.

- `MarkdownMarks` finds the marks of one paragraph with the rules of CommonMark, and the code, tags and addresses in it. Thus the command knows if text is bold in the same way as the preview. `MarkdownEmphasisMeaningTests` compares the two.
- A key reads only the paragraphs of its selection, and looks for an open code fence with `isCode`. Nothing is kept between two keys.
- The commands do not depend on the Smart Markdown setting. `EditorController.markdown` is nil with the setting off, so they use `markdownText`.

### Format Document

```mermaid
sequenceDiagram
    participant EC as EditorController (main)
    participant T as formatText task (off main)
    participant F as TextFormatter (own thread)
    EC->>T: text, language, selection, indentation
    T->>T: FormatRules: Prettier, .editorconfig
    T->>F: FormatRequest.run()
    F-->>T: new text or FormatError
    T-->>EC: one TextEdit, or a FormatProblem
    EC->>EC: replaceText (one undo step), caret
```

- `EditorFormat.swift` starts the run. An edit while it runs cancels it, so the result never goes over newer text.
- `FormatRequest` makes one edit from the first to the last line that differs. The git marks and the colors of the other lines stay.
- A formatter reads the text into a tree and prints it again. It never makes a value from a token, so numbers and texts stay letter for letter. A text that it does not understand is an error, and does not change.
- YAML has many forms. Thus `YAMLFormatter` reads its own result again, and gives an error if that does not say the same (`YAMLMeaning`).
- `MarkdownFormatter` changes only line breaks in paragraphs. `MarkdownBlocks` finds the paragraphs with the block rules of CommonMark, and returns only what is certainly one. All other lines are copied. A word that would start a block at the start of a line (`canStartLine`) stays in the line before it, so a second run reads the same paragraphs. `MarkdownFormatterMeaningTests` compares the result with the parser of the preview.
- For Markdown, a selection does not go alone to the formatter, because only the lines before it say if it is code. The formatter gets the whole text and `FormatSource.selection` (`FormatScope.blocks`).
- The formatters of data files call themselves for lists in lists. They run on a thread with a large stack (`onLargeStack`), and the depth has a limit.
- **`FormatRules` only reads values.** It never runs a configuration that is a program (`prettier.config.js`), because a folder can come from anywhere.
- To add a formatter, also for code, write a `TextFormatter` and add it to `TextFormatters`. `format` is async, so it can also start a program. The command, the rules, the selection, undo and the notice stay the same.

### Ask AI

```mermaid
sequenceDiagram
    participant P as AIPrompt
    participant A as AIAssistant (main)
    participant M as AppleModelPlugin or AIServerClient
    P->>A: instruction
    A->>A: AIRequest: rules, instruction, selection or document
    A->>M: ask(request)
    M-->>A: text in parts, then the answer or AIProblem
    A->>A: AIAnswer.text, AIPlacement, AIReview
    P->>A: Accept
    A->>A: replaceText (one undo step)
```

- Each editor has one `AIAssistant` (`EditorModel.ai`). Its phases are closed, notice, prompt, working and review.
- **The model writes only text. Kiri decides where the text goes.** The review comes from the document and the edit, never from what the model says about it.
- An edit of the document ends a request and a review, so an answer never goes over newer text.
- `AISettings` has the mode. No mode means that the user did not answer the notice. The menu item exists only while `AISettings.showsCommand` is true.
- `AppleModelPlugin` loads `KiriAI.framework` with `Bundle.load` when Ask AI or Settings ▸ AI needs it. `AIModelBridge` is an Objective-C protocol that both targets compile. Texts, numbers and names of errors go through it, no Swift types.
- `AIServerClient` uses a `URLSession` without a cache and cookies. It follows no redirect to another origin, so the text and the key go only to the address of the user.
- There is no change from one mode to another after an error.

**With a server and a folder on this Mac**, the model also gets three tools: `search_files`, `read_file` and `propose_change`. Apple's model has no tools.

```mermaid
sequenceDiagram
    participant A as AIAssistant (main)
    participant F as AIFolder
    participant W as AIWork
    participant S as Server
    A->>F: make(folder): the files that the model can see
    A->>W: run
    loop Until an answer without a tool
        W->>S: the conversation and the tools
        S-->>W: tool calls
        W->>F: paths, text(of:)
    end
    W-->>A: AIOutcome: text, or a list of AIFileChange
    A->>A: AIBatch: one review for each file, in its own tab
```

- **No tool writes, deletes, renames or starts anything.** `AIWork` keeps the proposed text of each file in memory. A file changes only with Accept, as an unsaved edit in its tab.
- `AIFolder` decides what is in reach: the files of `FolderIndex.read`, without hidden files and without the files that git ignores (`AIFolderRules.allowed`, `git ls-files`). In a repository, no file is in reach if git is not installed or gives an error. `text(of:)` also refuses files over 1 MB, binary files, and links to a file that is not allowed. The open document is always in reach.
- A file that is open in Kiri is read from its tab, also when it is not saved.
- `propose_change` must name text that is in the file exactly once. `AIWork` tells each mistake to the model, which can then correct it.
- An answer that starts with `CANNOT:` is a reason and not text for the document. The prompt shows it.
- If a server refuses the first request with tools, Kiri asks it again about the text alone.
- If a file changed after the model read it, its review does not open, and the request ends.

### Syntax highlighting

```mermaid
sequenceDiagram
    participant EC as EditorController (main)
    participant SH as SyntaxHighlighter (main)
    participant Q as Syntax queue (one for each editor)
    participant TS as SyntaxEngine

    EC->>SH: Edit: range and new length
    SH->>SH: Increase the text version, keep the edit
    SH->>Q: Immutable copy of the text and the edits
    Q->>TS: Load the grammar once, parse incrementally
    TS-->>Q: SyntaxSnapshot with its version
    Q-->>SH: Back on the main thread
    alt The version is still current
        SH->>SH: Color the visible text and a margin
    else The text changed in the meantime
        SH->>Q: Parse again
    end
```

- Only one parse runs at a time for each editor. New edits wait and go into the next parse.
- The visible text and a margin around it get their colors first. A scroll colors more.
- The rest of the text gets its colors when the text is at rest: no edit and no scroll for a short time, and no text that is still being composed. `SyntaxHighlighter.fill` finds the colors in pieces on its own queue, with a copy of the snapshot, the piece nearest to the viewport first. If the text changes in the meantime, it ignores the result. The reason is the rule in [Overlays](#overlays): new colors on text that scrolls into view cause a new layout, and the text moves. In a text above the limit, only the visible text gets colors. There, and before the colors are complete, a scroll up through new text still moves the text a little.
- `SyntaxRun` (KiriKit) makes runs without overlap from the spans. Kiri changes only the attributes that differ. Text that already has its colors keeps its layout.
- The `#` headings of Markdown are larger than the text. The query of the grammar gives their level (`HeadingSpan`), a `SyntaxRun` carries it, and `SyntaxRun.scale` has the sizes. All other measures use the font of the text (`KiriTextView.textFont`), not `font`, which is the font of the first character.
  - A size changes the height of the text. `SyntaxHighlighter.keepingTop` keeps the line at the top of the screen at its place while the sizes change.
  - A letter that is typed in a heading gets its size at once (`SyntaxHighlighter.typed`), before the next parse.
  - All text has one size if Settings ▸ Editor ▸ Larger Markdown headings is off, in a text above the limit for the colors out of sight, and in a long text that does not wrap, because `LineWidth` calculates with one width for all letters.
- After an edit, the colors out of sight move with the text. Only the parts that Tree-sitter reports as changed (`SyntaxSnapshot.changes`) get their colors again.
- Colors are not an edit. They do not go through undo and do not mark the document as edited.
- `FallbackHighlighter` (KiriKit) handles formats without a grammar, such as TOML, INI, XML, SQL and Dockerfile. It also handles files that are too large for Tree-sitter. For a range, it reads only the lines of that range (`TextLines`). Thus the time does not depend on the size of the file.
- Offsets in the app are UTF-16 code units. Tree-sitter uses bytes of UTF-16 text, so a byte offset is two times the UTF-16 offset.
- To add a language, follow the steps in [KiriKit/AGENTS.md](KiriKit/AGENTS.md).

### Find

`FindController` uses `TextSearch` in KiriKit. It searches a short text immediately on the main thread. It searches a longer text on a background queue after a short pause. A new query cancels the old search. In a text of more than 4,194,304 UTF-16 units, no search runs on the main thread: Find Next waits for the matches, and Replace All works on a copy of the text. If the text changes before Replace All is ready, nothing is replaced. The query is the system's shared find text.

In a PDF it uses `PageSearch`, one page at a time on the background queue, from the current page. A match is a page and an offset in the text of that page.

## 7. Viewers and large files

`KiriDocument.isReadOnly` is true when the document has a `largeFile` or a `media` value, or shows in hex without permission to change bytes. Nothing can save such a document.

```mermaid
flowchart LR
    Doc["KiriDocument"] --> LF["LargeFile<br/>KiriKit"]
    LF --> LFV["LargeFileViewer<br/>LargeFileView"]
    LF --> LFS["LargeFileSearch<br/>all cores"]
    Doc --> MV["MediaViewer"]
    MV --> IV["ImageViewer<br/>ImageIO"]
    MV --> VV["VideoViewer"]
    VV -. "Bundle.load" .-> KV["KiriVideo.framework"]
    MV --> AV["ArchiveViewer<br/>ArchiveReader"]
    MV --> DV["DocumentViewer<br/>DocumentCheck"]
    DV -. "by name" .-> QL["QLPreviewView<br/>QuickLookUI"]
    MV --> SV["ProgramViewer<br/>ProgramFile"]
    MV --> OV["MIDIViewer, FontViewer,<br/>CertificateViewer"]
    OV -. "MIDI: Bundle.load" .-> KV
    Doc --> HV["HexViewer<br/>HexView, HexFile"]
    Doc --> PF["PDFFile<br/>PDFKit"]
    MV --> PV["PDFViewer<br/>PageOverlay"]
    PV --> PF
```

**Large files**

- `LargeFile` reads with `pread`. It does not use `mmap`: if another program shortens a mapped file, the app gets `SIGBUS` and stops.
- It keeps a sparse line index, with one checkpoint for each group of lines. It counts the lines in the background on all cores.
- `LargeFileView` draws only the visible lines.
- With Wrap Lines on, a line is one or more visual lines. The view lays out only the lines on the screen, and the last ones to find the end. It never knows the height of the whole text.
- The scroll position is a line and the part of its height that is out of sight, for example 41.5. Thus it stays correct when the width changes. `LineScroll` (KiriKit) has the arithmetic.
- The viewer checks the file size at a fixed interval. If the file grew, it reads the new part. If the file became shorter, it starts again.

**Videos**

- `VideoPlugin` loads `KiriVideo.framework` when the first video opens. It finds the view with `NSClassFromString("KiriVideoView")` and uses selector names.
- The app and the framework share no Swift types. If you rename something in `KiriVideoView.swift`, change `VideoViewer.swift` also. The same is true for `KiriMIDIPlayer.swift` and `MIDIViewer.swift`.
- `MIDIViewer` uses the same framework, for `AVMIDIPlayer`. `MIDIFile` (KiriKit) reads the title, the tempo and the tracks.

**PDFs**

- `KiriDocument` owns the open PDF (`PDFFile`). The viewer only shows it. Thus the PDF stays when its tab moves to another window or side.
- `PDFFile` reads the file on a background queue. It keeps a file of up to 256 MB in memory, because PDFKit reads the pages later and another program can change the file in the meantime. It also reads the size of each page there, because `PDFView` asks for all of them at once.
- Find uses a second `PDFDocument` with the same bytes (`PDFPageText`). It never touches the one on the screen.
- `PageOverlay` draws find's matches and the annotations of the file over each page. PDFKit draws annotations at the size of the page and enlarges them, so they are not sharp. Highlights and matches multiply into the page.
- `PDFMarking.swift` marks the selected text, and selects an annotation with a click. `AnnotateController` holds the tool, the color and the state of the annotation bar (`AnnotateBar`).
- `PDFPlacing.swift` handles the mouse and the arrow keys on notes and text boxes. `PDFWriting.swift` opens the note card (`NoteCard`) and the text view over a text box. Places are those of the page as it shows (`TurnedPage` in KiriKit), so turned and cropped pages need no code of their own.
- `NoteAnnotation` and `TextBoxAnnotation` (`PDFItems.swift`) draw themselves, on the overlay and into the file. The text view, the overlay and the file use the same layout (`TextBoxLayout`), so the lines break at the same words. Kiri reads the notes of a file as `NoteAnnotation`.
- `PDFDrawing.swift` follows the mouse while the pen draws. `PagePen` (KiriKit) makes the line smooth with each event. It leaves out the points that do not change the shape. `LiveLine` shows the line in layers over the page, and only the last layer changes. Thus the time for each event does not depend on the length of the line or on the other annotations. The pressure is not used.
- A line becomes an `InkAnnotation` (`PDFInk.swift`), with the same curves as on the screen. A save first ends a line that is being drawn. A recovery copy does not: the next one has the line.
- `InkReader` reads how a drawing of another app looks. Kiri changes its color or width only if it knows the complete look. If not, PDFKit would lose a part, for example the pressure.
- PDFKit draws an annotation again when its color changes, also when the old color comes back. Thus a note keeps a copy of itself from before the first new color (`NoteAnnotation.keepLook`). After Undo, this copy draws the look into the file. It is never on a page.
- PDFKit loses the proportions of an annotation whose look is stretched to fit. Kiri does not move such an annotation, or change its color (`PDFDetails.isStretched`).
- A text box is never changed in place. Kiri puts a new one in its place (`PDFFile.replace`), so Undo brings back the original with all that the file says about it.
- `PDFTyping.swift` keeps the text that the user types. The annotation has the text after each key, so a save and a recovery copy have it too. The undo step comes when the typing ends or with ⌘S. Until then `KiriDocument` reports the change itself (`isDocumentEdited`, `hasUnautosavedChanges`).
- PDFKit does not tell about formatted text, replies, borders and callouts. `PDFDetails.swift` reads them with Core Graphics, for one page when it is needed.
- `PDFFile` makes each change of an annotation (`add`, `remove`, `recolor`, `move`, `setText`, `replace`) and registers it with the undo manager of the document. When Kiri reads the file again, it removes these undo steps, because they belong to the old `PDFDocument`.
- PDFKit writes the name of the Mac user into a new annotation. Kiri removes it.
- PDFKit loads at launch without Kiri, because macOS loads it for the text view. Thus the viewer is part of the app and not a framework, as the video player is.

**Saving a PDF** (`PDFSaving.swift`)

```mermaid
flowchart TD
    Save["Save, or a recovery copy"] --> Limit{"AnnotationLimit?"}
    Limit -- "too large, signed,<br/>encrypted, restricted" --> Refuse["Error, nothing is written"]
    Limit -- none --> Write["PDFKit writes a new temporary file"]
    Write --> Check{"Opens without a password?<br/>Same pages and annotations?"}
    Check -- no --> Error["Error, the original does not change"]
    Check -- yes --> Swap["The new file replaces the original"]
```

- PDFKit always writes the complete file. The check compares the annotations of each page with the document in memory: type, position, text, the color of each annotation that Kiri changed, and the points and the width of its lines.
- macOS writes the fonts of new text without their length, and a strict reader then reports a damaged file. Kiri adds the lengths before the check (`PDFFontLengths`).
- The check reads the page tree of the new file with Core Graphics. PDFKit needs seconds to find the pages of a file with thousands of pages.
- `AnnotationLimit` (KiriKit) names the PDFs that Kiri never changes. A file over 256 MB is one of them, because Kiri reads its pages from the file itself.
- A signature counts only if its byte range still fits the file (`PDFSignature`). "Annotate a Copy" writes a copy with PDFKit, so the signature in the copy is not valid.
- `PDFFile` keeps a SHA-256 hash of the file that it saved. Thus it does not read its own save again.

**Documents of Office and iWork** (`DocumentViewer.swift`)

- macOS Quick Look draws the document (`QLPreviewView`). Other processes of macOS read most files. Kiri has no reader for these formats.
- `QuickLookView` loads QuickLookUI and finds `QLPreviewView` by name when the first document shows. **The app does not link QuickLookUI**, because the link makes the launch slower. Kiri uses only its public API. It needs no framework of its own, as `KiriVideo` is, because no Kiri code depends on QuickLookUI types.
- The viewer reads a file only when its tab shows. When documents follow each other in less than 0.3 s (fast clicks in the sidebar), it waits 0.3 s. Thus it draws only the document that stays.
- Quick Look does not report a failure. It shows the icon of the file. Thus `DocumentCheck` (KiriKit) first looks for the known failures, off the main thread: a zip without a list of its parts, and files of Word 95, Excel 95 or older. It reads only the list of the zip or of the OLE file. If it is not sure, Quick Look tries.
- Quick Look leaves out parts of a document and does not say so: a sheet's rows after 4,096 and columns after IV, the charts of `.xlsx` files, and the charts of `.docx` files. `DocumentGaps` (KiriKit) finds this off the main thread while Quick Look draws, and `MediaStatus.notice` shows it above the document. For an `.xlsx` it looks for the chart parts in the list of the zip. It reads the XML of each sheet until it finds a cell with content after the limit. It stops at a limit of bytes and of time, and the notice then says "may". `SheetScan` reads only tag names and cell positions, and expands no entity. Kiri does not read `.xls` and `.xlt` files, so their notice always says "may". Slides show their charts.
- Quick Look shows its own progress and its own field for a password. Kiri does not get the password.
- When the file changes on disk, the viewer calls `refreshPreviewItem`. Slides stay at their place. Other documents go to the top.
- Word, Excel and most iWork documents are in a `WKWebView` inside `QLPreviewView`. The viewer finds it to zoom with ⌘+, ⌘− and ⌘-scroll. Slides have no such view and zoom only with a pinch.
- `DocumentShield` is above the preview. It takes dropped files, which the web view would take. See section 17 for its second task.
- Quick Look opens a clicked web link itself, and the main thread waits for it. Thus `DocumentLinks` puts a click listener into the page, in its own `WKContentWorld`, and `DocumentLink` opens the link. The web view gets the listener as a user script for all frames, because each sheet of a workbook is a frame of another origin. Quick Look does not tell when it adds the web view, so the viewer looks for it for 5 s after a file begins to show. `DocumentShield` also starts the listener at each press of the mouse. If a link gets past it, Quick Look opens the link.
- Do not use `NSWorkspace.open(_:)` for a link. The main thread waits in it. Use `open(_:configuration:)`.
- iWork documents that are a folder (a package) are not supported. They are folders in Kiri.

**Archives**

- `ArchiveReader` reads only the list of files: the central directory of a zip, the headers of a tar, the header at the end of a 7z, or the table of contents of a package. It never unpacks files.
- The list of a 7z is usually compressed itself. `SevenZip` has its own decoder for LZMA, because macOS has no public one for this form.

**Hex view** (`HexView.swift`, `HexViewer.swift`, `KiriDocument+Hex.swift`)

- `KiriDocument.hex` is the `HexFile` while the document shows its bytes. The document reads the file again when it goes to hex and when it goes back. Thus unsaved changes must be saved first.
- `HexFile` (KiriKit) reads with `pread` and never uses `mmap`. It keeps each changed page of 4 KB in memory. A change replaces bytes, and the length never changes. A save writes a new file in one step.
- A recovery copy of changed bytes has an extended attribute, so that it opens in hex again.
- `HexView` draws only the visible rows. `OverlayScroller` is the scroller of `HexView` and `LargeFileView`.

**Programs** (`ProgramViewer.swift`)

- `ProgramFile` (KiriKit) reads the headers and the symbol table of Mach-O, ELF, PE and COFF files and of static libraries. It never loads or runs a file. It treats each offset and size in the file as wrong until it has checked it.
- `Demangler` (app) makes the names of Swift and C++ readable. It uses the functions of the Swift and C++ libraries that every app has. The App Store edition uses a public function for Swift names ([section 2](#two-editions-of-the-app)).
- `SymbolList` (KiriKit) filters and sorts off the main thread.

**Fonts and certificates**

- `FontViewer` reads the font with CoreText from the data of the file. It does not register the font. `FontGrid` draws only the visible characters.
- `CertificateFile` (KiriKit) reads DER. The app adds the fingerprints with CryptoKit. Kiri does not check trust.

## 8. Previews

A preview shows the text of a tab in another way. The tab can switch between the text and the preview (⌃⌘P), or show them side by side.

- `TextPreview` (`TextPreview.swift`) is the protocol of a preview. `MarkdownPreview` shows Markdown, SVG, calendar and mail files. `HTMLPreview` shows HTML files. `TablePreview` shows CSV files. `RichTextPreview` shows RTF files. `TextPreviewKind` has the kinds.
- The same file has the part of `DocumentTab` that switches. It gives the preview the text and the line at the top, and gets the top line back.
- A tab makes its preview when the user switches for the first time, never at launch.
- Find, Go to Line, an edit by a command and another language go back to the text.

### Markdown and SVG

```mermaid
flowchart LR
    Text["Editor text"] --> HTML["MarkdownHTML.render<br/>background task"]
    FM["FrontMatter"] --> HTML
    RH["RawHTML<br/>cleans raw HTML"] --> HTML
    Syn["Tree-sitter<br/>colors code blocks"] --> HTML
    HTML --> Page["WKWebView<br/>page loaded once"]
    Page -- "kiri-preview: requests" --> PF["PreviewFiles<br/>checks each path"]
    PF --> Disk["Pictures in the document's folder"]
    Page -- "diagram in the file" --> Mer["Mermaid and DOMPurify<br/>loaded only then"]
```

- `MarkdownPreview.swift` owns the web view. `KiriMarkdown` makes the HTML and holds the page's stylesheet and script (`Page/`) and Mermaid and DOMPurify (`Web/`). The files of `Page/` are compiled into the program, so a preview needs no file of the app.
- The page loads once. Later changes replace the content through `kiriPreview.show`, so the scroll position and the zoom stay.
- `MarkdownDepth` asks cmark how deep the text goes before swift-markdown reads it. swift-markdown and the walkers of its tree call themselves for each level, and a full stack ends the app. A deep text is read on a thread with a large stack. A text past the limit shows as it is in the file. **Rule: parse Markdown only through `MarkdownDepth.read`.** `FrontMatter` has a limit of its own.
- Each block has a `data-line` attribute. Kiri uses it to keep the position when the user switches between text and preview.
- A preview beside its text renders again after a short pause in typing.
- `ScrollSync` makes a Markdown text and the preview beside it scroll together. The two sides send each other a `ScrollPlace`: the line at the top, with a fraction, and the distance to the end. The side that the person scrolled last leads, and a scroll that Kiri makes is never sent back. The page gets one place at a time, and only the latest place waits.
- A double-click on a word of a Markdown page goes to that word in the text. The page posts the line of the block, the word, and the number of times that the same word is before it in the block.
  - `MarkdownHTML.place` (`MarkdownPlace.swift`) reads the same block again and goes along its lines in the file. It passes over what the page does not show, such as the address of a link. It does not use the columns of cmark, which are wrong after a `\|` in a table and in an indented paragraph.
  - `PageWords` and `words` in `preview.js` cut a text into words with the same rule. Change them together.
  - If the text changed after the rendering, or the word is not found, the place is the start of the block.
  - `DocumentTab.showText` moves the caret. It shows the text first if only the preview shows.
- `WikiLink` (KiriMarkdown) reads links to notes (`[[Note]]`). `MarkdownHTML` finds them in the text that cmark returns, so a link of Markdown itself always wins. The link in the page has the address `kiri-preview://note/?<name>#<heading>`, which only the preview knows.
  - One search for `[[` in the file decides if the texts are looked through. Thus a file without links takes no more time.
  - The text of cmark has no backslashes. To keep `\[[Note]]` as text, `WikiLink.written` reads the line of the file, and the links of the line are compared in their order.
  - The rendering does not look at the disk. A click calls `NoteLink`: it looks beside the file, and then `WikiLink.find` looks in the paths of `FolderIndex`. Thus a preview costs no more memory or time in a large folder.
  - The first click in a folder window reads the index, if nothing else did. A name that is not in the index makes `NoteLink` read it again once (`FolderIndex.refreshed`).
- **Right to left:** `PreviewDirection` (KiriMarkdown) finds the first letter of each block. `MarkdownHTML` writes `dir` only on a block whose direction differs from the block around it. Thus a file without Hebrew or Arabic letters gives no `dir`.
  - A list and the lists in it have one direction, because their bullets are on one side.
  - Code, pictures and raw HTML do not count as a first letter.
  - `preview.css` uses logical properties (`padding-inline-start`), so the borders, bullets and boxes change sides. Code is always left to right.
  - The lines of plain text in a mail or a calendar use `unicode-bidi: plaintext`: each line follows its own first letter.
  - The previews do not use the choice in View ▸ Text Direction.
- `PreviewWidth` gives the maximum width of the page's column. A new width changes only the style of the page, and the line at the top stays.
- Section 17 lists the security rules of the preview.

### HTML

`HTMLPreview` shows an HTML file as a browser does, with the WebKit of macOS. Kiri does not change the HTML.

- `HTMLPageFiles` serves the page through the `kiri-preview:` scheme, at the path of the file. The page is the text of the editor, also before a save. The other files come from the disk. They are read off the main thread.
- `HTMLPage` (KiriMarkdown) has the rules: the content security policy, the list that blocks the internet, and the types of files that the page can load. Section 17 describes them.
- Each change of the text loads the page again (`WKWebView.reload`). WebKit keeps the scroll position. Only one load runs at a time, and the latest text waits for it.
- `Page/html.js` runs in Kiri's own JavaScript world. It tells Kiri when the page is there, and that content from the internet is held back. Before a reload it removes the `#part` from the address, because WebKit goes to that part again. It does not change the page.
- `HTMLScripts` (KiriMarkdown) reads the text of the page and finds its scripts for the notice. WebKit cannot tell this: with scripts off, its parser leaves the scripts out of the page. `HTMLScripts` does not decide what runs.
- `DocumentTab.answerPreviewNotice` sends the answer of the user to the preview. Kiri keeps the answer for the place of the document until it quits.
- A script that never ends blocks the web process. If the next load does not begin in 3 seconds, `HTMLPreview` makes a new web view.
- A line of the file has no place on the page. Thus `ScrollSync` is only for Markdown.
- `DocumentLink.openInBrowser` opens the file on the disk in the browser that opens web links.

### Calendars, mails and RTF

- `CalendarFile` and `MailMessage` (KiriMarkdown) read the text. `CalendarPage` and `MailPage` make the HTML, which shows in the same web view as Markdown.
- The message of a mail is in a shadow tree of the page, so its styles do not change the page. `RawHTML` cleans it as it cleans the HTML in Markdown, but keeps the styles.
- `RichTextPreview` is a read-only `NSTextView`. AppKit reads the RTF on a background thread.

### CSV tables

```mermaid
flowchart LR
    Text["Editor text"] --> Bytes["UTF-8 bytes"]
    Bytes --> CSV["CSVTable<br/>starts of the records"]
    CSV --> Content["TableContent<br/>names, number formats, widths"]
    Content --> View["TableView<br/>draws the cells in sight"]
    View -- "click on a header" --> Order["TableOrder.sorted<br/>order of the records"]
    Order --> Content
    View -- "filter button" --> Panel["TableFilterPanel"]
    Panel --> Columns["TableColumns<br/>records that pass, value lists"]
    Columns --> Content
```

- `CSVTable` (KiriKit) keeps the bytes of the text and where each record starts. It reads a cell only when something needs it. It finds the separator from the first records.
- A quote that never closes is plain text. `CSVTable` finds this in linear time, and a notice names the line.
- `TableNumber` (KiriKit) reads a number with a decimal point or a decimal comma. The decimal sign is the same for all cells of a column.
- `TableOrder` (KiriKit) sorts the numbers of the records, not the text. The sort is stable. It sorts all records.
- `TableColumn` (KiriKit) reads a column once, on all cores. It keeps each different value once, and a number for each record that names its value. Thus a condition examines each different value one time.
- `TableColumns` (KiriKit) keeps the columns that a filter or a value list needed. It gives the records that pass all filters, and the value list of a column. A value list uses the filters of the other columns only.
- `TableContent` is one state of the table and does not change. A sort or a filter makes a new one with the same `CSVTable`. It keeps the sorted order of all records and shows those that pass the filters. Thus a filter does not wait for a sort.
- `TableFilterPanel` is the card below a filter button. It is a SwiftUI view in the table. `TablePreview` has the filters, and applies each change at once.
- `TableView` is an `NSScrollView` whose document view (`TableBody`) draws the cells itself. An `NSTableView` with a view for each cell is too slow with hundreds of columns. `TableHeader.swift` has the header and the line numbers. They do not scroll with the rows.
- `TableBody` and `TableHeader` make their own accessibility elements for rows, column headers and filter buttons.
- `EditorModel.tableStatus` has the separator and the number of rows for the status bar.
- The separator, the header choice, the sort, the filters and the column widths belong to the tab. Kiri does not store them, and the file does not change.

### Printing

```mermaid
flowchart LR
    Cmd["File ▸ Print…"] --> Tab["DocumentTab.printShown<br/>Printing.swift"]
    Tab -- "text" --> TP["PrintedText, TextPrintView<br/>PrintRow in KiriKit"]
    Tab -- "preview" --> Web["WKWebView.printOperation<br/>print rules of the page"]
    Tab -- "PDF, picture" --> SP["SheetPrintView<br/>PrintLayout in KiriKit"]
    TP --> Op["NSPrintOperation<br/>print window of macOS"]
    Web --> Op
    SP --> Op
```

- `DocumentTab.printable` says what of a tab prints, or nil. The menu item is off for nil.
- `PrintedText` is a copy of the text with its colors, made off the main thread. `TextPrintView` cuts it into rows for the paper of the print window, and again for another paper. The letters of a font of the editor have one width, so `PrintRow` only counts them. Core Text measures only the rows with other characters. A page is drawn when macOS asks for it.
- A web preview prints the page that shows, so Kiri makes no second page. `MarkdownPage.Style.css` has the light colors in an `@media print` rule, and `preview.css` has the layout for paper. The colors of a Mermaid diagram cannot change with a style. Thus `kiriPreview.startPrinting` draws the diagrams of a dark theme again in light colors, for the paper only. It also marks the tables that are too wide for the paper, so that only these break their lines inside words.
- `WKWebView` prints empty pages if its print view has no frame, or if the operation starts with `run()`. `PrintRun` uses `runModal(for:)` for all jobs.
- A web view prints on a thread of its own, and macOS calls the end of the job there. Thus `PrintRun.didRun` is `nonisolated`.
- macOS does not scale a view that makes its own pages. `TextPrintView` and `SheetPrintView` apply the scale of the print window themselves.
- `SheetPrintView` draws a page of a PDF without the annotations of PDFKit, and then draws them with `AnnotationsView`, as the overlay on the screen does.
- The commands in `ShortcutCommand.late` got their key in a later version. If the user gave this key to another command before, `ShortcutTable` leaves it there.

## 9. Git

`GitRunner` starts git as a subprocess. KiriKit parses the output (`GitBlame`, `GitState`, `GitStatus`) and compares the lines (`GitChanges`).

| | Blame | Changes | Marks of the sidebar | Branch in the top bar |
|---|---|---|---|---|
| Controller | `EditorBlame` | `EditorChanges` | `FolderGit`, one for each `FolderSession` | `WindowBranch`, and `RepositoryState`, one for each repository |
| Scope | One tab, off by default | All windows, on by default | The same setting as Changes | All windows, always on |
| Git command | `git blame --porcelain` with the current text | `git cat-file blob HEAD:./<name>` | `git status --porcelain=v1 -z` in the folder of the window | `git status --porcelain=v2 --branch` |
| Runs when | The column shows, typing stops, Kiri becomes active | The file opens, Kiri becomes active | 0.2 s after the sidebar shows first, after a change that `FolderWatcher` reports, Kiri becomes active | A file of the repository shows, after a change that `FolderWatcher` reports, Kiri becomes active |
| Between runs | Changed lines show as not committed | Kiri compares the committed text with the editor text after each edit | The old marks stay | The old branch stays |

`FolderGit` and `RepositoryState` each run git once at a time. After an answer they wait at least 1 s, or five times as long as git needed. Changes during this time cause one more run.

Rules for `GitRunner`:

- It uses Homebrew's git, or Apple's git if the developer tools are installed. It never causes the macOS dialog that offers to install the tools.
- It sets `GIT_OPTIONAL_LOCKS=0` and `GIT_TERMINAL_PROMPT=0`, and `GitRunner.offline` adds `-c core.fsmonitor=false` to every command. Thus git does not write to the repository, ask for a password or start a program that the repository names.
- `git status` and `git blame` also compare files through the filters of the configuration (`filter.<name>.clean`). Kiri turns off the filters that the repository itself names (`filterOverrides`, `GitFilters`), and keeps the filters of the user, for example Git LFS. `git status` does not look into submodules, because git would start there with the configuration of the submodule.
- All git commands go through `GitRunner.offline`, so git connects to no server. Thus a partial clone has no changes and no blame for a file whose text is not on the Mac.
- `git show` gets the message of a commit with `--no-show-signature`, because git can start another program to check a signature.
- Each run has a time limit and can be cancelled.

**The branch in the top bar**

- `WindowBranch` belongs to `WindowTabs`. It finds the repository of the file that shows. Without a file, it uses the folder of the window. A file on a host has no branch.
- `RepositoryState` keeps the last `GitState`. `BranchLabel` shows it.
- `FolderWatcher` reports changes in the repository. `GitRepository.affectsState` ignores the objects of git and the folders that `FolderIndex` skips. In a worktree or a submodule, a second watcher follows the git folder.
- For a repository that contains the home folder, Kiri does not look for untracked files and watches only the git folder. Without this rule, macOS asks for access to Documents, Photos and other folders.

## 10. Folder windows

```mermaid
flowchart LR
    FSEvents --> FW["FolderWatcher"]
    FW --> FC["FolderChangeSet<br/>KiriKit"]
    FC --> FS["FolderSession<br/>FileNode tree"]
    FC --> FI["FolderIndex<br/>all file paths"]
    FE["FolderExpansion<br/>saved open folders"] <--> FS
    FC --> FG["FolderGit<br/>git status"]
    FG --> Side
    FS --> SR["SidebarRows<br/>flat list of lines"]
    SR --> Side["FolderSidebar"]
    SR --> SF
    FI --> SF["SidebarFind"]
    FI --> Pal["Command palette"]
```

- `FolderSession` belongs to the window. All tabs of the window use it.
- `FileNode` reads the content of a folder when the user opens that folder. For a folder on this Mac, that read and the sort run on the main thread. After a change on disk they run off the main thread.
- `SidebarRows` is the visible part of the tree as one flat list, from top to bottom. A folder with thousands of files must not block the main thread, so these rules apply:
  - Each line (`SidebarLine`) is exactly one view: a file or a folder, the field of New File…, or the state of a folder on a host. SwiftUI then makes only the views near the visible area. Do not put the rows of a folder into the view of that folder.
  - The identifier of a line is also the target of `scrollTo`. Thus the list can scroll to a line that has no view yet.
  - `FolderSession.rows` keeps the list. It makes the list again after a change of `expanded`, of `generation` or of a value in `FileNode` that the list uses: the content, `isReading` and `problem`. `FileNode.changes` counts the changes of these values. If the list uses a new value of `FileNode`, count its changes too.
  - The sidebar does not observe a `FileNode`, so a change there does not draw the sidebar again. A change of `expanded` or `generation` does. Thus code that reads a folder again calls `treeChanged()`.
  - The line reads the git mark of its file from `FolderGit`, and the list does not. Thus a new answer of git draws only the rows near the visible area whose mark changes.
  - `FileRow` gets plain values and does not read the session while it draws. Thus an arrow key draws two rows again. `-KiriSidebarRowsTest` checks this and the number of views.
- `FolderIndex` reads all paths in the background for the palette and for find in the sidebar. It skips `.git`, `node_modules`, build folders and similar folders.
- `FolderWatcher` uses FSEvents. The tree reads only the changed folders again. The index, if it is in use, reads the whole folder again.
  - A checkout or a build can change thousands of folders in a second. Thus the queue of the watcher does all work on their paths and puts them in one `FolderChangeSet`. The main thread gets no path.
  - The main thread follows one set at a time. Sets that come meanwhile join into one more (`WaitingChanges`).
  - `FolderSession` goes through the folders that the tree has read, and not through the changes. It reads the changed ones that show off the main thread. A closed one forgets its content and reads it when it opens.
  - The rows are made again only if the content of a folder is different.
- A click on a link to a note uses the index too (`NoteLink`).
- For symbolic links, see [section 5](#symbolic-links). `FolderLinks` belongs to the session, and the list of rows does not use it.
- The palette and the find of the sidebar also refresh the index when they open. The old index stays in use until the new one is ready.
- `SidebarMenu` has the context menu, New File and Rename.
- `FolderExpansion` opens the subfolders again that were open the last time, and saves the ones that are open. Each session has one. `ExpandedFolderStore` (KiriKit) keeps the paths.
  - The launch does not wait for it. After the first frame of the sidebar, it reads the saved list and the subfolders off the main thread. Then all of them open in one change, without animation.
  - `pending` contains the saved subfolders that are not open yet. A subfolder in a closed folder stays there until the user opens that folder. Kiri saves `pending` together with the open subfolders.
  - If the user opens or closes a folder during this work, the action of the user wins.
  - Changes from `FolderWatcher` in folders that are being read are applied after the subfolders open.
  - Settings ▸ Files ▸ Reopen subfolders turns it off (`Prefs.reopenSubfoldersKey`). Then `FolderExpansion` reads nothing and saves nothing. `FolderExpansion.turn(on:)` deletes the saved list when the user turns it off. When the user turns it on again, Kiri saves the open subfolders of the open windows.
  - Two windows on one folder have separate open subfolders. Kiri saves the last change in either window. A window whose sidebar never showed, or that never connected to its host, does not change the saved list.
- **A folder on a host** uses the same session, tree and index. `RemoteTree` reads the folders over SFTP. `FolderIndex` runs `find` on the host, or reads each folder over SFTP if the host runs no commands. There is no `FolderWatcher`: the tree reads its open folders again when Kiri becomes active, after a change that Kiri makes, and with the refresh button.
  - `FolderExpansion` starts when `RemoteTree` has read the root. It reads at most 8 folders at a time. A folder opens when its content is there.
  - A folder that the host refuses stays closed. After a lost connection or Cancel, the folders stay in `pending`. Kiri reads them after the next successful read of another folder.

**Recent files and folders**

- `RecentDocuments` has the list for File ▸ Open Recent, the first-run hint and the palette. macOS keeps the list of this Mac, and Kiri keeps a copy.
- Do not read `recentDocumentURLs` after Kiri notes a file. The main thread then waits until another process has written the list, which can take seconds. Kiri puts the file at the top of its copy (`RecentList` in KiriKit).
- Kiri reads the list of macOS at launch, and 2 s after it becomes active. It does not read the list if it noted a file in the last 10 s.
- `RemoteRecents` keeps the files and folders on hosts and puts them in their places in the list.

## 11. Commands, shortcuts and the palette

```mermaid
flowchart LR
    SC["ShortcutCommand<br/>all commands"] --> Store["ShortcutStore<br/>user changes"]
    Store --> Keys["Keys"]
    Keys --> Menu["KiriCommands<br/>menu bar"]
    Keys --> Tips["Tooltips"]
    Keys --> Help["Keyboard Shortcuts window"]
    Menu --> MC["MenuCommands<br/>reads the menu bar"]
    MC --> Pal["PaletteController"]
```

- The menu bar is the list of commands. `MenuCommands` reads the palette's rows from the menus, so a new menu item is in the palette automatically.
- `ShortcutCommand` names each command that can have a key. `ShortcutStore` stores only the keys that the user changed. `KeyCombo` and `ShortcutTable` in KiriKit parse keys and find conflicts.
- `PaletteController` has six modes: everything, commands only (`>`), articles of the help (`?`), go to line (`:`), languages, and places on a host (Open Remote, with `RemoteBrowser`).
- Menu actions go to `FrontEditor` to find the window and the tab in front.

To add a command, follow the steps in [App/AGENTS.md](App/AGENTS.md).

### The help

```mermaid
flowchart LR
    MD["docs/help/*.md<br/>in the app bundle"] --> Lib["HelpLibrary<br/>HelpBook, HelpSearch"]
    Lib --> Win["HelpWindow<br/>Help ▸ Kiri Help"]
    Lib --> Pal["PaletteController"]
    Lib --> HM["HelpMenuSearch<br/>Help menu"]
    HC["HelpCommands<br/>keys of the menu bar"] --> Win
```

- Each article is a Markdown file in `docs/help`. `docs/help/README.md` is the index: it gives the sections and the order. `HelpArticle` and `HelpBook` (KiriMarkdown) read them. The front matter has the questions, the phrases, the command and the related articles.
- The pictures of the articles are in `docs/help/images`. `scripts/help/shots.sh` makes them with the Debug build (`HelpShots`).
- `HelpLibrary` reads the articles in the background, the first time that something needs them. It never does this at launch.
- `HelpSearch` (KiriMarkdown) ranks the articles with BM25. A word counts more in the title than in the questions and the phrases, and less in the first paragraph. It strips the endings of words, finds the beginnings of words, and accepts one typing mistake. There is no language model: in our tests, the phrases found more than the text embeddings of macOS.
- An article writes `{save}` for the key of a command. `HelpCommands` puts in the key that the menu bar has now, or the place in the menus if the command comes without a key. It also runs the command of an article.
- `HelpPage` shows an article on the page of the Markdown preview. The page runs no script and loads only pictures of the help folder. The web view exists only while an article is open.
- `HelpSearchLog` decides when a search is over, and `HelpSearch.report` which text can be sent. See section 14.

## 12. The `kiri` command

`App/CLI/kiri` is a POSIX shell script in the app bundle. `CLIInstaller` links `/usr/local/bin/kiri` to it.

```mermaid
sequenceDiagram
    participant T as Terminal
    participant S as kiri script
    participant D as Per-user temporary folder
    participant K as Kiri (KiriCLI)

    T->>S: kiri -w notes.md:12
    S->>D: Write the request file
    S->>K: open kiri://open?id=request.XXXX
    K->>K: Check the format of the id
    K->>D: Read and delete the request
    K->>K: Open the tabs
    loop Only with -w
        S->>D: Is the marker file there?
    end
    K->>D: Delete the marker when the tabs close
    S-->>T: Exit
```

- The URL has only the id of a request. A web page can open a `kiri://` URL, but it cannot write a request file. Thus it cannot make Kiri open a path.
- `KiriCLI` accepts input files and streams only from the request folder.
- `kiri host:/path` writes a line with the word `remote`. A file on this Mac with that exact name has priority.
- `kiri -` reads standard input. Short output becomes an untitled document. Longer output becomes a stream that the large-file viewer follows.
- `CommandLineHelp` in KiriKit has the help text of the app. A test compares it with `kiri --help`.

## 13. Themes, settings and motion

- `Honey.swift` has the design tokens. `HoneyThemes.swift` has the six themes. **`scripts/themes/make-themes.py` generates `HoneyThemes.swift`. Do not edit it by hand.**
- `ThemeController` watches the two theme preferences and sets `Honey.theme`. `ThemeFade` crossfades the windows. `ThemePreview` shows a theme without a change to the preference.
- `InterfaceFont` reads and saves the font of the interface, and sets `Honey.typeface`. SwiftUI views read it through `Font.honey` and draw again. AppKit views that keep a font, and the pages of the previews, listen to `honeyTypefaceDidChange`.
- `Prefs` in `Settings.swift` has the names and defaults of the preferences. Views read them with `@AppStorage`.
- `SettingsView` has six panes. `GeneralPane`, `AppearancePane`, `EditorPane` and `FilesPane` are in `SettingsPanes.swift`. `PaneStack` makes all panes as tall as the tallest one, so the window keeps its size.
- The Shortcuts pane has a row for each command. `SettingsView` makes it a moment after the rest of the window, or when the user selects it. `EditorFont` reads the list of fonts off the main thread when Settings opens.
- `DefaultApps` makes Kiri the default app for a type of file, but only when the user presses a button in Settings ▸ Files ▸ Default app. `Info.plist` declares all types with the rank Alternate or None, so Kiri never takes a type by itself. This includes folders, which are declared so that the Dock icon accepts them. `DefaultApps` finds the type of an extension when the Files pane shows, because it depends on the installed apps. It changes one type after the other, because macOS can ask the user about each. It reads the result back, and keeps the previous app for Undo. Test launches use `PretendApps` in place of `LaunchServices`.
- `HoneyMotion` combines the Motion setting with the system's Reduce Motion. Each animation must use it.
- `ZoomGestures` has one event monitor for pinch and for scroll with ⌘. It sends the gesture to the nearest `ZoomTarget` around the pointer. The editor, a large file, a CSV table and an archive's list then change the text size of the app (`TextZoom`). Pictures, videos, PDFs, documents and diagrams zoom themselves.

## 14. Telemetry, feedback and updates

| Type | Service | Notes |
|---|---|---|
| `Telemetry` | Vaka (`https://vaka.hellman.cloud`) | Crash reports and usage counts, each with its own switch in Settings. A launch with a `-Kiri…` argument sends nothing. The environment is `production` only for a release. A Release build with the version of `App/project.yml` is `development`, and a Debug build is `debug` |
| `FeedbackWindow` | Vaka | The user's note, plus an email address and a screenshot if the user adds them. The address is only in the feedback, never in an event or in the preferences |
| `AboutWindow` | None | Kiri ▸ About Kiri. Shows the version and opens the website, the issues on GitHub or `FeedbackWindow` |
| `FeedbackAsk` | None | Asks "What is missing in Kiri?" one time, over the editor. The answer goes through `FeedbackWindow`, with the tag `prompt = missing` |
| `Updater` | Sparkle, from GitHub releases | Checks once a day. The feed and the disk image must have a valid signature. In the App Store edition it has only the version |
| `WhatsNew` | None | Shows the bundled release notes once after an update |

`FeedbackAskPlan` in KiriKit has the rules of the question. It counts the days on which a file opens, also a file on a host. On the third day, `FeedbackAsk` waits 20 s after a file opens. Then it shows the question if the moment is suitable. If not, the next file that opens tries again. The question counts as asked when it shows, so it never shows two times.

The event `ask_ai` has the mode (`apple` or `server`) and the result (`accepted`, `discarded` or `failed`).

**Rule:** never send file names, paths, host names or text. Kiri does not report files or folders on hosts. There is one exception: the event `help_search` has the text that the user types in the search of the help. In the palette, this is only the text after `?`. `HelpSearch.report` drops a text that can contain personal data: an address, a path, a long number or a key. When you add or change an event, update the table in `site/privacy.html` in the same pull request.

## 15. Concurrency

The app targets use Swift 6 with the main actor as the default isolation. Code that runs elsewhere is marked `nonisolated` or `@concurrent`. KiriKit has no default isolation.

| Work | Where it runs | How the result returns |
|---|---|---|
| Typing, layout, drawing, reading documents and writing short ones | Main thread | – |
| Writing a long text, or a text on a slow disk (a save or a recovery copy) | A thread of AppKit (`canAsynchronouslyWrite`) | The completion of `NSDocument` |
| The date of a changed file, the kind of its disk, and the bookmark of a file on a slow disk | `@concurrent` functions | An answer for an old place or an old date is not used |
| Tree-sitter parsing | Queue `se.hellsoft.kiri.syntax`, one for each editor | A snapshot with a version. An old version is not used |
| The colors of the text out of sight | Queue `se.hellsoft.kiri.syntax.fill`, one for each editor | Runs for one piece of the text. A version and a number stop an old answer |
| Find and Replace All in long texts | Queue `se.hellsoft.kiri.find` | Matches, or the new text. A cancel token stops an old search |
| Line count and search in large files | Queue `se.hellsoft.kiri.large-file` and all cores | Progress and results in steps |
| Markdown, a calendar or a mail to HTML | Detached task | HTML for the web view |
| Reading Mermaid and DOMPurify from the app, for the first diagram | Detached task, one for the app | The scripts go into the page. A page that loads again cancels the wait |
| Finding a word of the Markdown preview in the text | `@concurrent` function | A line and a column. A number stops an old answer |
| Finding the note of a link, and its heading | Detached task | The file, or a message. A number stops an old answer |
| The symbols of a program | Queue `se.hellsoft.kiri.program` | A list, or the reason that there is none. A cancel token stops an old reading |
| Fonts, certificates, MIDI files and RTF | A global queue | The content. A number stops an old answer |
| CSV text to a table, sort, filter, value lists, and the width of a column | Detached task. The filter also uses all cores | A new `TableContent`. A cancel token stops an old one |
| Git | Subprocess, off the main thread | Parsed result for the tab or the repository |
| Installing the `kiri` command with an administrator password | `osascript` in a subprocess, because the system can wait for the password for a long time | `OnMain.run` |
| Files on a host | ssh subprocesses. `SSHConnection` is an actor, `SFTPClient` has a lock. Detached tasks | `OnMain.run`, which also works while the app quits. An attempt number stops an old answer |
| Copy of a followed log | The reading thread of the channel writes the file | The size check of `LargeFileViewer` |
| Requests of Ask AI | `URLSession`, or the task of `KiriAI` | Parts of the text on the main actor. A cancelled task gives no result |
| Keychain | Queue `se.hellsoft.kiri.keychain` | `OnMain.run` |
| Folder index | Background task | Paths for the palette and for find |
| Where a symbolic link goes, when it opens | Queue `se.hellsoft.kiri.links` | The real file, or the question. A request for a closed window is not used |
| Where the links of the sidebar go | Operation queue of `FolderLinks`, 4 at a time | The badge of a row |
| Saved open subfolders on this Mac: the list and their content | `@concurrent` functions | One change of the tree |
| Pictures | Decoded off the main thread | An image for the viewer |
| The check of a document of Office or iWork, and the search for missing parts | `@concurrent` functions | The problem or the notice, or none. The task is canceled when the tab closes |
| Reading and unlocking a PDF | Queue `se.hellsoft.kiri.pdf`, one for each file | The open document. A cancel token stops an old reading |

Rules:

- Give background work an immutable copy of the text. Never give it the text storage.
- When a result returns, check that it still belongs to the current text, file or tab. If it does not, ignore it.
- Code on a dispatch queue returns with `DispatchQueue.main.async` and `MainActor.assumeIsolated`.

## 16. Stored data

| Data | Location |
|---|---|
| Settings (`Prefs`) | `UserDefaults` of `se.hellsoft.kiri` |
| Changed shortcuts | `UserDefaults`, key `keyboardShortcuts` |
| The app that each type of file had before Kiri became its default app | `UserDefaults`, key `defaultAppsBefore`. Type identifiers and bundle identifiers. Kiri does not send them |
| The question for feedback: number of days, last day, asked | `UserDefaults`, keys `feedbackAskDays`, `feedbackAskLastDay` and `feedbackAsked`. Kiri does not send the first two |
| Position and text direction of each file, and page and zoom of each PDF | `UserDefaults`, key `KiriFilePositions`. The key of an entry is the SHA-256 hash of the path |
| Open subfolders of each folder | `UserDefaults`, key `KiriExpandedFolders`. The key of an entry is the SHA-256 hash of the folder's path. The entry contains relative paths in plain text. Kiri deletes the list when the user turns off Reopen subfolders |
| Last file or folder | `UserDefaults`, key `KiriLastOpened` |
| Reopen at launch | `UserDefaults`, key `reopenChoice`. Kiri also sets `NSQuitAlwaysKeepsWindows` in its own preferences |
| Recovery copies | `~/Library/Autosave Information` |
| The copies that the last quit kept | `UserDefaults`, key `KiriKeptCopies`: the path of each copy, and the path and a bookmark of its file. The next launch removes each copy that is open, that is gone or that is not from Kiri. A copy that it cannot open stays on the list |
| The app, and the date and size of the file, of a recovery copy | The extended attribute `se.hellsoft.kiri.copy` of the copy |
| Restored windows | The saved state of AppKit |
| Crash reports, reports about freezes and feedback that wait | `~/Library/Application Support/<bundle id>/Vaka` |
| Requests of the `kiri` command | `kiri-cli/` in the per-user temporary folder |
| Recent files and folders on hosts | `UserDefaults`, key `KiriRemoteRecents` |
| Place of a recovery copy whose file is on a host | The extended attribute `se.hellsoft.kiri.remote` of the copy |
| Passwords and passphrases with Remember | The Keychain of the user, service `se.hellsoft.kiri.ssh` |
| Ask AI: the mode, the address and the model | `UserDefaults`, keys `aiMode`, `aiServer` and `aiModel`. Kiri does not send the last two |
| API keys for Ask AI | The Keychain of the user, service `se.hellsoft.kiri.ai`, one for each origin |
| Sockets for ssh and `kiri-askpass` | A private folder (0700) in the per-user temporary folder, while Kiri runs |
| Copies of followed logs from hosts | `kiri-logs/` (0700, files 0600) in the per-user temporary folder, while the tab is open |

Kiri never writes extra files beside the user's files on this Mac. On a host, a save uses the temporary file `.kiri-xxxx` beside the file and then deletes it.

## 17. Security and privacy boundaries

Kiri opens files that the user did not write. Treat their content as untrusted.

| Boundary | Protection |
|---|---|
| Markdown preview | The scripts of the file never run. `RawHTML` cleans the HTML. The content security policy starts with `default-src 'none'`. The web view stores nothing |
| Pictures from other places | Kiri does not load them until the user accepts. The answer belongs to the place of the document (`KiriDocument.place`), on this Mac or on a host. The setting has Ask, Always Deny and Always Allow |
| Files that the preview asks for | `PreviewFiles` serves only pictures (up to 64 MB) and the Nunito font through the `kiri-preview:` scheme. A picture outside the folder needs the user's permission |
| HTML preview | Until the user accepts the file, its scripts do not run and nothing goes to the internet. Three layers do this: JavaScript is off in the web view, the content security policy is a header of each file, and a `WKContentRuleList` blocks `http` and `ws`. The list is necessary because the policy does not cover `<link rel="preconnect">`. After Accept, the page is still in a sandbox with its own origin, so a script cannot read other files. The page cannot navigate, and the web view stores nothing. Always Allow in the settings is only for pictures: an HTML file always asks |
| Files that an HTML page asks for | `HTMLPageFiles` serves only the types in `HTMLPage.type(of:)`, up to 64 MB. A file outside the folder needs the user's permission. A document without a folder gets no files |
| Mails | The same page and rules as the Markdown preview. The scripts, forms and frames of a mail are removed. Pictures from the internet wait for the user |
| Programs, fonts, certificates and other files that Kiri reads itself | The readers check each offset, size and count, and have limits. The unit tests give them damaged files. A program never runs. Fonts go to CoreText, which is part of macOS |
| Symbolic links | A link that leads out of the open folder asks first, with the full path of the real file. Kiri opens exactly that path. The question shows control characters and direction marks as `�` |
| Links in a preview | A link that opens another app, or a program, asks first (`DocumentLink`). A link to a note (`[[Note]]`) finds only files beside the document and in the folder of the window. If the file is not Markdown, the rules of `DocumentLink` apply |
| PDFs | Kiri never changes a signed, encrypted or restricted PDF. It writes no user name into an annotation. A web link opens in the browser. A link to a file or an app asks first. Scripts, forms to send, programs and print commands of the PDF never run. Kiri respects the permissions to copy and to print. It never stores a password |
| Documents of Office and iWork | Quick Look draws them, and macOS decides what it loads. In tests it loaded no picture and no template from the network. A web link opens in the browser without a question. Links to files, to mail and to other apps did nothing. Kiri opens the web links that its listener sees (`http` and `https` only, and only after a real click). Kiri does not see other links before they open, because the public API has no call for it. An iWork file from before 2013 shows a PDF in another process: `DocumentShield` takes all clicks on it. Kiri does not get the password |
| The help | Its page has the policy of the Markdown preview and runs no script. A web link opens in the browser |
| Mermaid diagrams | DOMPurify cleans the result. The page shows it as an image |
| Git | No file-system monitor, no text conversion programs, no filters, no server, no signature programs and no prompts from the repository's configuration. See section 9 |
| Hosts | ssh of macOS checks the key of the host. Kiri shows the fingerprint of a new host and refuses a changed key. A host name cannot start with `-`, and `--` comes before it. Each path in a script is quoted. Agent, X11 and port forwarding are off. Kiri never writes to `~/.ssh/config` |
| Text from a host | SFTP messages have a size limit. Kiri ignores text that the shell of the host prints first. Control characters are removed from messages |
| Passwords for hosts and sudo | In memory until Kiri quits, or in the Keychain with Remember. Kiri keeps a password or a passphrase only when it is sure that ssh or sudo accepted it. ssh asks again for a wrong one, up to `NumberOfPasswordPrompts` (`ssh -G`). If there are jump hosts (`ProxyJump`), the smallest number counts. Thus Kiri does not keep the answer to the last try. It never keeps a one-time code. `kiri-askpass` reaches Kiri only through a socket in a private folder |
| Files opened with sudo | No recovery copy, also not when Kiri quits: Kiri asks. The copy of a followed log is in a private folder and Kiri deletes it when the tab closes |
| Ask AI | Nothing goes to a model before the user turns it on. With a server, Kiri sends the request, the selected text or the document, and the API key of that origin. If a folder of this Mac is open, it also sends the name of the document and of the folder, and the names and the text of the files that the model asks for. Hidden files, files that git ignores and files outside of the folder are not in reach. The text of a file is data: the rules say this to the model, no tool writes or starts anything, and the user sees each change before it is made. A file opened with sudo is not available |
| `kiri://` URL | Only the id of a request that the script wrote. See section 12 |
| Archives | Kiri reads only the list. It does not unpack files |
| Updates | Signed feed, signed disk image, notarized app |
| Crash reports, analytics and feedback | They go over HTTPS to `vaka.hellman.cloud`, a name under a domain of Hellman Software. Never use a name under a shared domain of a hosting service, because another person could claim it later. The release workflow stops if `VAKA_URL` and `Telemetry.endpoint` are different |
| Dependencies | Locked to commits. A moved tag does not change the build |

To report a vulnerability, see [SECURITY.md](SECURITY.md).

## 18. Limits and timings

These values are in the code. Search for the name before you change one, and correct this table.

| Limit | Value | Where |
|---|---|---|
| Kiri asks whether to edit a file or to open it in the large-file viewer | 50 MB | `KiriDocument` |
| Largest file that the editor opens | 250 MB, 500 MB with 16 GB of memory, 1 GB with 32 GB | `KiriDocument.editLimit` |
| Memory for a text in the editor: normal / for a moment in Replace All | about 4 / 15 times the size of the file | measured |
| Text that is saved off the main thread | 4,194,304 UTF-16 units | `KiriDocument` |
| A save on the main thread that makes the next one run off it | 0.5 s | `KiriDocument.slowSave` |
| Time between two recovery copies of a text of 50 MB or more | 30 s | `KiriDocument` |
| Lines from which Kiri calculates the width of a text that does not wrap. Its headings are as large as the text | 5,000 | `EditorController` |
| Text over the caret in which Return looks for a code fence / lines in which it looks for the list, and Bold and Italic for the paragraph | 262,144 UTF-16 units / 500 | `MarkdownEditing` |
| Tree-sitter limit, then the fallback lexer | 10 MB | `SyntaxHighlighter`, `PrintedText` |
| Time limit for one parse | 2 s | `SyntaxEngine` |
| Colors out of sight, and larger headings: largest text / one piece of colors | 1,048,576 / 16,384 UTF-16 units | `SyntaxHighlighter` |
| Colors out of sight after typing and scrolling stop | 0.25 s | `SyntaxHighlighter` |
| Paragraphs that TextKit 2 keeps laid out. Above it, a fast scroll up can go too far | about 2,000 | macOS, measured |
| Long text, for the scroller: length / a far jump / paragraphs in one search | 1,048,576 UTF-16 units / 2 screens / 500 | `KiriTextView`, `EditorLayoutManager` |
| Find on the main thread: while the user types a query / for Find Next and Replace All | 300,000 / 4,194,304 UTF-16 units | `FindController` |
| Marked matches in the visible area | 3,000 | `EditorMarks` |
| Text that Kiri reads to find the indentation | 65,536 UTF-16 units or 200 indented lines | `IndentStyle` |
| Indentation again after typing stops | 0.3 s | `EditorController` |
| Text to each side of the selection where Expand Selection looks for the end of a word, a sentence or a paragraph | 262,144 UTF-16 units | `SelectionSteps` |
| Text to each side of the selection where Expand Selection looks for the ends of brackets, an indented block, a section or an element | 1,048,576 UTF-16 units | `SelectionSteps.pairLimit` |
| Brackets and lines that Expand Selection reads to each side / tags of XML. With more, there is no such step | 500,000 / 400,000 | `SelectionSteps.bracketLimit`, `tagLimit` |
| Expand Selection waits for the parse of an edit | 0.2 s | `EditorSelection` |
| One press of Expand Selection: 10 MB of JSON or Markdown / JSON with 20,000 levels / a log of 100 MB | about 0.1 ms / 5 ms / 0.3 ms | measured |
| One press of Expand Selection without a tree: 10 MB of TOML, XML or Ruby, or 12 MB of JSON / a text of only brackets or tags | 0.1 to 8 ms / up to 13 ms | measured |
| Expand Selection or Select All selects all of a text of 100 MB | about 0.1 s | macOS, measured |
| Largest text that folds. Above it, a text folds again below 95% of the limits | 10,000 lines and 1,000,000 UTF-16 units | `EditorFolding` |
| Parts that can fold, found again after typing stops / at once for a command, up to | 0.3 s / 300,000 UTF-16 units | `EditorFolding` |
| Deepest part that can fold | 100,000 levels | `FoldScanner` |
| Levels of a Markdown text (quotes, lists, marks) that the preview reads: on the thread that asks / at most | 24 / 500 | `MarkdownDepth` |
| Maps and lists in one another in front matter | 50 | `FrontMatter` |
| Largest `.editorconfig` or Prettier configuration / longest pattern in it | 128 KB / 1,024 characters | `EditorConfig` |
| Largest text that Format Document takes | 32 MB | `FormatRequest` |
| Lists in lists that it takes: JSON and XML / YAML | 200 / 100 | `JSONParser`, `XMLParts`, `YAMLParser` |
| Matches kept for a large file | 1,000,000 | `LargeFileSearch` |
| Bytes shown of one line in a large file | 10,000 | `LargeFile` |
| Columns of a CSV table | 16,384 | `CSVTable` |
| Text shown of one cell | 1,000 bytes | `CSVTable` |
| Rows that give the first column widths | 300 | `TableMeasure` |
| Values in the list of a filter panel | 1,000. The search reaches all | `TableFilterPanel` |
| Width of a column: first / after a double-click on its edge | 44 to 360 pt / up to 1,200 pt | `TableMeasure` |
| A preview beside the text follows after typing stops | 0.15 s | `TextPreview` |
| Largest file that an HTML page loads from the disk | 64 MB | `HTMLPageFiles` |
| Wait for an HTML page before the next change loads / before a blocked web view is replaced | 2 s / 3 s | `HTMLPreview` |
| Size check of a followed file | 0.25 s | `LargeFileViewer` |
| Largest PDF that Kiri keeps in memory, and can annotate | 256 MB | `AnnotationLimit` |
| Largest PDF with a recovery copy | 50 MB | `KiriDocument` |
| Marked matches on one page of a PDF | 2,000 | `PDFViewer` |
| Read a PDF again after a failure while another program writes it | 0.3, 0.7, 1.5 and 3 s | `PDFFile` |
| Wait before a document that quickly follows another | 0.3 s | `DocumentViewer` |
| Zoom of a document | 50% to 400% | `DocumentViewer` |
| Symbols that Kiri lists of one program | 1,000,000 | `ProgramFile` |
| Events in the preview of a calendar | 2,000 | `CalendarPage` |
| The compressed or unpacked list of a 7z / of a package | 128 MB / 64 MB | `SevenZip`, `InstallerPackage` |
| A font / a certificate / a MIDI file that Kiri reads | 512 MB / 16 MB / 64 MB | `FontViewer`, `CertificateViewer`, `MIDIFile` |
| Pictures of a mail in its preview, together | 64 MB | `MailPage` |
| Files that Kiri lists of one archive | 1,000,000 | `ArchiveReader` |
| Rows and columns of a sheet that Quick Look shows | 4,096 and 256 | `DocumentGaps` |
| Search for missing parts of an `.xlsx` | 256 MB of XML, 3 s | `DocumentGaps` |
| Files in the folder index | 20,000 | `FolderIndex` |
| File positions kept | 500 | `FilePosition` |
| Open subfolders kept for one folder. The ones nearest to the top stay | 100 | `ExpandedFolders` |
| Folders with open subfolders kept. The one with the oldest use goes first | 50 | `ExpandedFolders` |
| The list of recent files is read again after Kiri becomes active / not if a file was noted in the last | 2 s / 10 s | `RecentDocuments` |
| Open subfolders are saved after the last change | 1 s | `FolderExpansion` |
| Saved subfolders of a host that Kiri reads at a time | 8 | `FolderExpansion` |
| A window reads the state of its tabs again, only while Kiri is the active app. Notifications keep the tabs current; this is a second check | 2 s | `WindowTabs` |
| Recovery copy after an edit | 5 s | `KiriAppDelegate` |
| The panel shows while a quit writes the copies, after | 0.5 s | `SessionQuit` |
| A quit waits for a save that goes to a host. The text also has a recovery copy | 10 s | `SessionQuit` |
| The other tabs of a restored window wait for the first editor | 1 s at most | `TabRestoration` |
| Days of use before the question for feedback / pause after a file opens | 3 / 20 s | `FeedbackAskPlan` |
| Git time limit | 20 s | `GitRunner` |
| Pause between two runs of `git status` | 1 s, or 5 times the last run | `FolderGit`, `RepositoryState` |
| Part of a log on a host that shows first | 10 MB | `RemoteLog` |
| Free disk space that must stay after Load Whole File | 500 MB | `RemoteCopy` |
| A lost connection to a host is known after | 10 to 15 s | `SSHCommand` |
| The shared connection stays after its last use | 60 s | `SSHCommand` |
| Content comparison before a save on a host | 1 MB | `RemoteVersion` |
| Output of `find` on a host, then SFTP | 8 MB | `RemoteTree` |
| Time for sudo to answer | 20 s | `SSHConnection` |
| Recent places on hosts | 20 | `RemoteRecents` |
| Blame again after typing stops | 0.8 s | `EditorBlame` |
| Ask AI: a request to a server / to Apple's model / without any answer | 600 s / 180 s / 120 s | `AIRequest` |
| Ask AI: tool calls / files with changes in one request | 60 / 20 | `AIWork` |
| Ask AI: one reading of a file / a file that can be read | 400 lines or 30,000 characters / 1 MB | `AIWork`, `AIFolderRules` |
| Ask AI: a search in the files | 60 lines, 10 s | `AIWork` |
| Ask AI: the text for a server / for Apple's model | 400,000 characters / what fits in `contextSize` with room for the answer | `AIRequest` |
| Text zoom | 60% to 300% | `TextZoomScale` |
| Sidebar width | 180 to 400 pt | `SidebarLayout` |
| Smallest width of an editor beside the sidebar or in a split | 220 pt | `SidebarLayout` |

## 19. Tests, CI and releases

There are two kinds of tests. [docs/TESTING.md](docs/TESTING.md) has the details.

- **Unit tests** in `KiriKit/Tests`. They run with `swift test` on macOS and on Linux.
- **Self-tests** in `App/Kiri/*SelfTest.swift`. They run inside the real app with a `-Kiri…Test YES` argument. Release builds do not contain them.

```mermaid
flowchart TD
    PR["Pull request"] --> CI["ci.yml<br/>lint, linux, macos"]
    CI --> Main["main"]
    Main --> Night["nightly.yml<br/>universal Release build<br/>of both editions"]
    Main -- "site/ or docs/promo/ changed" --> Pages["pages.yml<br/>kiri.hellsoft.se"]
    Main -- "tag vX.Y.Z" --> Prep["release.yml<br/>prepare"]
    Prep --> Build["build<br/>no secrets"]
    Build --> Sign["sign<br/>waits for approval"]
    Sign --> Pub["publish<br/>GitHub release, appcast"]
    Pub --> Sym["symbols<br/>dSYMs to Vaka"]
    Pub -. "Sparkle reads the appcast" .-> Users["Installed copies"]
```

[docs/RELEASING.md](docs/RELEASING.md) describes each step.

The website is the static folder `site/`. Three scripts in `scripts/promo` make its images (`promo.mjs`), its clips (`videos.sh`) and its press kit (`press-kit.sh`). `pages.yml` runs `press-kit.sh` before it publishes, so the zip is not in git. [site/AGENTS.md](site/AGENTS.md) describes them. The site counts visits with Vaka (`site/analytics.js`), without cookies and without storage in the browser.

No script makes `docs/promo/ad.webp`, the animated picture at the top of the README: it is the 20-second ad, 1280 pixels wide at 15 frames per second. GitHub does not play an MP4 file from the repository in a README.

## 20. Where to change what

| Task | Start here |
|---|---|
| Change what only one edition has | `App/project.yml`, `#if KIRI_APPSTORE`, `scripts/check-appstore.py` |
| Add a menu command or a key | `Shortcuts.swift`, `ShortcutStore.swift`, `KiriCommands.swift` |
| Add or change an article of the help | `docs/help/`. The rules are in [AGENTS.md](AGENTS.md#help-articles) |
| Change the help window or its search | `HelpWindow.swift`, `HelpPage.swift`, `HelpLibrary.swift`, `HelpSearch.swift` |
| Add a language | `KiriKit/Package.swift`, `SyntaxEngine.swift`, `KiriSyntax/Queries`, `Language.swift` |
| Change how a file opens | `KiriDocument.swift`, `TextFile.swift`, `MediaKind.swift` |
| Add a read-only viewer | `MediaViewer.swift` (protocol `MediaContent`), `MediaKind.swift` |
| Change tabs or the split | `WindowTabs.swift`, `EditorPanels.swift`, `TabLayout.swift`, `SplitLayout.swift` |
| Change the folder sidebar | `FolderSidebar.swift`, `SidebarRows.swift`, `FolderGit.swift`, `FolderExpansion.swift`, `SidebarMenu.swift`, `SidebarFind.swift`, `RemoteTree.swift` |
| Change the status bar | `StatusBar.swift`, `StatusText.swift` |
| Change the folding, or add a format to it | `FoldRegion.swift`, `FoldedText.swift`, `EditorFolding.swift` |
| Change what Expand Selection selects | `SyntaxSteps.swift`, `SelectionSteps.swift`, `SelectionStructure.swift`, `EditorSelection.swift` |
| Change the direction of the lines | `TextDirection.swift`, `EditorDirection.swift`, `EditorView.swift`, `LargeFileView.swift`, `TableBody.swift`, `TextPrintView.swift` |
| Change the direction of the blocks in a preview | `KiriMarkdown/PreviewDirection.swift`, `KiriMarkdown/Page/preview.css` |
| Change the indentation | `Indentation.swift`, `EditorConfig.swift`, `EditorView.swift` |
| Change the lists and quotes of Markdown in the editor | `MarkdownEditing.swift`, `EditorView.swift`, `EditorCarets.swift` |
| Change Bold and Italic in Markdown | `MarkdownEmphasis.swift`, `EditorView.swift`, `EditorCarets.swift` |
| Change Ask AI | `KiriKit/Sources/KiriKit/AI/`, `AIAssistant.swift`, `AIPrompt.swift`, `AIModels.swift`, `AIFolder.swift`, `AIPane.swift`, `App/KiriAI/` |
| Change or add a formatter | `KiriKit/Sources/KiriKit/Format/`, `EditorFormat.swift` |
| Change the Markdown page | `KiriMarkdown/MarkdownHTML.swift`, `KiriMarkdown/Page/` |
| Change where a double-click in the Markdown preview goes | `KiriMarkdown/MarkdownPlace.swift`, `KiriMarkdown/Page/preview.js`, `MarkdownPreview.swift` |
| Change how symbolic links open, or their badge | `SymbolicLink.swift`, `SymbolicLinks.swift`, `FolderLinks.swift`, `LinkBadgeView.swift`, `RemoteFile.swift` |
| Change the links to notes | `KiriMarkdown/WikiLink.swift`, `NoteLink.swift` |
| Change the preview of HTML files | `HTMLPreview.swift`, `KiriMarkdown/HTMLPage.swift`, `KiriMarkdown/HTMLScripts.swift`, `KiriMarkdown/Page/html.js` |
| Change what prints, and how | `Printing.swift`, `TextPrintView.swift`, `SheetPrintView.swift`, `PrintLayout.swift`, the `@media print` rules of `KiriMarkdown/Page/preview.css` |
| Change the CSV table | `CSVTable.swift`, `TableOrder.swift`, `TableColumn.swift`, `TableFilter.swift`, `TableFilterPanel.swift`, `TablePreview.swift`, `TableView.swift`, `TableBody.swift`, `TableHeader.swift` |
| Add a preview of a text | `TextPreview.swift` |
| Add a setting | `Settings.swift` (`Prefs`), `SettingsPanes.swift` |
| Change the files that Kiri can become the default app for | `DefaultAppFiles.swift`, `DefaultApps.swift`, `DefaultAppsView.swift` |
| Add or change a color | `Honey.swift`, then `scripts/themes/make-themes.py`, then `docs/DESIGN.md` §3 |
| Change the terminal command | `App/CLI/kiri`, `KiriCLI.swift`, `CommandLineHelp.swift` |
| Change files on a host | `RemoteFile.swift`, `RemoteHost.swift`, `RemoteTree.swift`, `RemoteLog.swift`, `KiriKit/Sources/KiriKit/Remote/` |
| Add an analytics event | `Telemetry.swift`, `site/privacy.html` |
| Change a dependency | `App/project.yml` or `KiriKit/Package.swift`, then `scripts/packages.sh update` |

## How to keep this file correct

Update this file in the same pull request when you:

- add, remove, rename or move a module, a main type or a file that this document names;
- change a data flow, a diagram, a thread or a queue;
- change where Kiri stores data, or what it sends;
- change a limit or a timing in section 18;
- add a dependency, a CI job or a release step.

Update the root [README.md](README.md) in the same pull request when a change affects what the user sees, a shortcut, the command line or the build.

Write in Simplified Technical English: short sentences, active voice, one term for one thing. Describe the current state, not the history. Do not copy code into this file. Name the type or the file instead.
