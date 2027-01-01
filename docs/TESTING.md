# Testing

Kiri has two kinds of tests:

- **Unit tests** of the KiriKit package. They are fast and need no window.
- **Self-tests** in the app. They start the real app and send events through its event loop.

[ARCHITECTURE.md](../ARCHITECTURE.md#19-tests-ci-and-releases) shows where the tests run in CI.

## Unit tests

```sh
cd KiriKit && swift test
```

`KiriKitTests` and `KiriMarkdownTests` run on macOS and Linux. `KiriSyntaxTests` runs only on macOS.

| Subject | Test file |
|---|---|
| Color tokens, contrast, themes, the font of the interface, the Save button's shape | `HoneyTests` |
| Encodings, line endings, line index, line widths, languages, fallback lexer | `DocumentModelTests` |
| Find and replace | `TextSearchTests` |
| Find in a PDF | `PageSearchTests` |
| Marks on a PDF: colors, corners, limits, signatures, the check of a saved file | `PageMarksTests` |
| Notes and text boxes on a PDF: the style in the file, formatted text, places on turned and cropped pages | `PageNotesTests` |
| The lines of the pen: smooth, few points, the edge of the page, how near a click is | `PageInkTests` |
| The font lengths that macOS leaves out of a PDF | `PDFFontLengthsTests` |
| The column of the caret: characters, not UTF-16 units | `CharacterCountTests` |
| Toggle Comment | `CommentToggleTests` |
| Multi-line editing | `MultiCaretTests` |
| Expand and Shrink Selection: words, sentences, paragraphs, the way back / quotes, brackets, indentation, sections, XML elements / the parts of the syntax tree | `SelectionStepsTests` / `SelectionStructureTests` / `SyntaxStepsTests` |
| Folding | `FoldRegionTests`, `FoldedTextTests` |
| CSV: records, cells, quotes, the separator, copied text; and speed | `CSVTableTests` |
| CSV: numbers, and the sort | `TableOrderTests` |
| CSV: conditions, value lists, and the rows that pass the filters | `TableFilterTests` |
| Palette matching | `FuzzyMatchTests` |
| Language picker search | `LanguageSearchTests` |
| Key combinations and the shortcut table | `KeyComboTests` |
| Printing: the place of a page on the paper, and the rows of a text | `PrintLayoutTests` |
| Tab names and widths | `TabLayoutTests` |
| Split window arithmetic | `SplitLayoutTests` |
| Sidebar width | `SidebarLayoutTests` |
| The macOS setting for a double-click on a title bar | `TitleBarActionTests` |
| Default app: the files on offer, the texts, the apps for Undo | `DefaultAppFilesTests` |
| Find in the sidebar | `SidebarSearchTests` |
| Folder changes from outside Kiri | `FolderChangesTests` |
| Kept open folders of the sidebar | `ExpandedFoldersTests` |
| File icons, and the badge of a link | `FileIconTests` |
| Symbolic links: the rule, the texts of the question, names with control characters | `SymbolicLinkTests` |
| Large files: index and search | `LargeFileTests` |
| Large files: scrolling through wrapped lines | `LineScrollTests` |
| File kinds and archives | `MediaTests` |
| 7z archives and installer packages, also damaged ones; fonts and certificates by their first bytes | `PackedListTests` |
| Certificates and provisioning profiles, also damaged ones | `CertificateFileTests` |
| The bytes of a file: reading, changing, finding, saving | `HexFileTests` |
| Programs and libraries of macOS, Linux and Windows, also damaged ones | `ProgramFileTests`. `ProgramFixtures` has the files |
| The list of symbols: filter and sort | `SymbolListTests` |
| MIDI files, and the colors of patches, batch files, PowerShell, calendars and mails | `MIDIFileTests` |
| Documents of Office and iWork: their formats, damaged and old files | `OfficeDocumentTests` |
| Missing rows, columns and charts of a document, also in damaged files | `DocumentGapsTests` |
| Kept file positions, and pages of PDFs | `FilePositionTests` |
| Text direction: the rule for each language, the first letter of a line, Hebrew and Arabic letters in a text | `TextDirectionTests` |
| Files on a host: SFTP messages, and a server that answers incorrectly or slowly | `SFTPClientTests` |
| Files on a host: places, quoting, questions of ssh, names in `ssh_config`, scripts | `RemoteTextTests` |
| Files on a host: reading, saving, conflicts, the shared connection, sudo, following a file. They start `scripts/test-sshd.sh` | `RemoteHostTests` |
| Git blame parser | `GitBlameTests` |
| Git changes | `GitChangesTests` |
| Git branch and uncommitted changes | `GitStateTests` |
| Git marks of the sidebar: what git writes, folders, colors, 20,000 files | `GitStatusTests` |
| Filters that a repository names | `GitFiltersTests` |
| Status bar texts | `StatusTextTests` |
| Indentation: reading it from a text, and the order of its sources | `IndentationTests` |
| `.editorconfig`: patterns, sections, nearer files | `EditorConfigTests` |
| Lists, quotes and links in Markdown: Return, Tab, Backspace, Paste, and their speed | `MarkdownEditingTests` |
| Bold and Italic in Markdown | `MarkdownEditingTests`. `MarkdownEmphasisMeaningTests` compares the marks with the parser of the preview |
| The formatters: the layout, comments, errors and their place, deep nesting, time limits | `JSONFormatterTests`, `YAMLFormatterTests`, `TOMLXMLFormatterTests` (TOML and XML), `MarkdownFormatterTests` |
| Markdown says the same after Format Document, for the parser of the preview | `MarkdownFormatterMeaningTests` |
| Format Document: the selection, the smallest edit, the caret, the text of a problem | `FormatRequestTests` |
| Format Document: the rules of `.editorconfig` and Prettier, and their order | `FormatRulesTests` |
| Ask AI: the notice, the request and its limits, the place of the answer, the review, the address of a server, its answers and errors | `AITests` |
| Ask AI with tools: the conversation, search, read and propose, mistakes of the model, the limits, the files that it can see | `AIToolTests` |
| Text zoom | `TextZoomScaleTests` |
| Release notes | `ReleaseNotesTests` |
| The resources of an app that is gone from its place | `ResourceBundleTests` |
| Recent files: order, folders, limit | `RecentListTests` |
| Changes on disk in thousands of folders | `FolderChangeSetTests` |
| The question for feedback: days, time zones, a wrong clock, each reason not to ask. The email address in the form | `FeedbackAskTests` |
| Command line help, compared with `kiri --help` | `CommandLineHelpTests` |
| Markdown to HTML, and the widths of the preview | `MarkdownHTMLTests` |
| Markdown and front matter with many parts in one another: quotes, lists, emphasis, pictures | `MarkdownDepthTests` |
| The place in the text of a word in the preview: repeated words, tables, links, code, brackets that do not close, and random texts | `MarkdownPlaceTests` |
| Links to notes: reading them, their address, the file that they mean, and the time for many brackets or files | `WikiLinkTests` |
| The place that the text and the preview tell each other | `ScrollPlaceTests` |
| Front matter | `FrontMatterTests` |
| The direction of the blocks in the previews | `PreviewDirectionTests` |
| Calendars: dates, time zones, how an event repeats | `CalendarPageTests` |
| Mails: parts, encodings, attachments, safety | `MailPageTests` |
| Safety of the preview: links, pictures, raw HTML | `PreviewSafetyTests` |
| The preview of HTML files: the policy, the types of files, the frames, the notice | `HTMLPageTests` |
| The scripts that Kiri finds in the text of an HTML file | `HTMLScriptsTests` |
| The help: the rules for its articles, the search with 130 questions, what is sent | `HelpTests`, `HelpQuestions` |
| Tree-sitter highlighting | `SyntaxTests`, `SyntaxRunTests` (spans as runs, the levels of headings, colors that move with an edit) |

The scripts have tests in `scripts/tests`. The `linux` job in CI runs them.

## Self-tests

Debug builds contain the self-tests. A Release build contains them only with `SWIFT_ACTIVE_COMPILATION_CONDITIONS=KIRI_SELFTEST`. For a Release build of the App Store edition, use `SWIFT_ACTIVE_COMPILATION_CONDITIONS='KIRI_SELFTEST KIRI_APPSTORE'`.

```sh
Kiri.app/Contents/MacOS/Kiri <file> -Kiri<Name>Test YES -ApplePersistenceIgnoreState YES
```

- **The last argument is necessary.** It stops AppKit from restoring your windows and unsaved documents into the test. It also puts the recovery copies of the test in the temporary folder. A launch with a `-Kiri…` flag refuses to run without it.
- Each check prints `SELFTEST PASS …` or `SELFTEST FAIL …`. The run ends with `SELFTEST DONE`.
- A self-test does not change your saved preferences, and it sends no telemetry.
- `<file>` can be any small file, unless the table says something else.

| Flag | Subject |
|---|---|
| [`-KiriSelfTest`](#-kiriselftest) | Typing, saving, recovery, revert, `kiri -w` |
| [`-KiriBehaviorTest`](#-kiribehaviortest) | The main window and its features |
| [`-KiriPaletteTest`](#parts-of--kiribehaviortest) | Command palette, language picker, Go to Line. The file is a Swift file with the word "name" and text on line 12 |
| [`-KiriSidebarTest`](#parts-of--kiribehaviortest) | Folder sidebar |
| [`-KiriSidebarRowsTest`](#-kirisidebarrowstest) | Folder sidebar with thousands of files |
| [`-KiriSidebarGitTest`](#-kirisidebargittest) | Git marks of the folder sidebar |
| [`-KiriSettingsTest`](#parts-of--kiribehaviortest) | General, Appearance, Editor and Files in Settings |
| [`-KiriPositionTest`](#parts-of--kiribehaviortest) | Kept file positions |
| [`-KiriReopenTest`](#parts-of--kiribehaviortest) | The last file or folder, Open Recent |
| [`-KiriFinderServiceTest`](#parts-of--kiribehaviortest) | Open in Kiri in Finder, the event of a launch |
| [`-KiriShortcutsTest`](#-kirishortcutstest) | Settings ▸ Shortcuts |
| [`-KiriBlameTest`](#-kiriblametest) | Git blame |
| [`-KiriChangesTest`](#-kirichangestest) | Git changes |
| [`-KiriBranchTest`](#-kiribranchtest) | Git branch |
| [`-KiriTitleBarTest`](#-kirititlebartest) | The toolbar in full screen, and a double-click on the top bar |
| [`-KiriIndentTest`](#-kiriindenttest) | Tab, ⇧Tab and the indentation of a file |
| [`-KiriFoldTest`](#-kirifoldtest) | Folding in data files |
| [`-KiriLineNumbersTest`](#-kirilinenumberstest) | Show Line Numbers |
| [`-KiriTextDirectionTest`](#-kiritextdirectiontest) | Text Direction: Hebrew and Arabic text |
| [`-KiriFoldPerfTest`](#-kirifoldperftest) | Cost of folding in a large file |
| [`-KiriMarkdownEditingTest`](#-kirimarkdowneditingtest) | Lists, quotes and links in Markdown, bold and italic |
| [`-KiriFormatTest`](#-kiriformattest) | Format Document |
| [`-KiriAITest`](#-kiriaitest) | Ask AI |
| [`-KiriMultiCaretTest`](#-kirimulticarettest) | Multi-line editing |
| [`-KiriSelectionTest`](#-kiriselectiontest) | Expand Selection and Shrink Selection |
| [`-KiriSplitTest`](#-kirisplittest) | Side by side |
| [`-KiriScrollTest`](#-kiriscrolltest) | A fast mouse wheel in a long file, and the colors out of sight |
| [`-KiriHeadingTest`](#-kiriheadingtest) | The larger headings of a Markdown text |
| [`-KiriLongTextTest`](#-kirilongtexttest) | Long texts: going to the end, lines that do not wrap, saving, find, the limits for editing, and drags of the scroller |
| [`-KiriSlowDiskTest`](#-kirislowdisktest) | Files on a slow disk: tabs, the caret, changes on disk, saves and previews |
| [`-KiriClosedFilesTest`](#-kiriclosedfilestest) | The memory of files that closed |
| [`-KiriAppMovedTest`](#-kiriappmovedtest) | The app is moved away while it runs. Needs a copy of the app in the temporary folder |
| [`-KiriMarkdownTest`](#-kirimarkdowntest) | Markdown preview. Needs a special Markdown file |
| [`-KiriNoteLinkTest`](#-kirinotelinktest) | Links to notes in the Markdown preview |
| [`-KiriLinksTest`](#-kirilinkstest) | Symbolic links |
| [`-KiriHTMLTest`](#-kirihtmltest) | HTML preview |
| [`-KiriPrintTest`](#-kiriprinttest) | Print… |
| [`-KiriTableTest`](#-kiritabletest) | CSV files as a table |
| [`-KiriViewerTest`](#-kiriviewertest) | Pictures, videos, archives, SVG |
| [`-KiriHexTest`](#-kirihextest) | The hex view, and changing bytes |
| [`-KiriProgramTest`](#-kiriprogramtest) | The symbols of programs |
| [`-KiriFormatsTest`](#-kiriformatstest) | MIDI, calendars, mails, fonts, 7z, pkg, RTF, certificates |
| [`-KiriDocumentTest`](#-kiridocumenttest) | Word, Excel, PowerPoint and iWork documents |
| [`-KiriPDFTest`](#-kiripdftest) | PDFs |
| [`-KiriPDFAnnotateTest`](#-kiripdfannotatetest) | Marks, notes, text boxes and drawings on a PDF, and saving it |
| [`-KiriLargeFileTest`](#-kirilargefiletest) | Large files |
| [`-KiriRemoteTest`](#-kiriremotetest) | Files, folders and logs on a host. Use `scripts/test-remote.sh` |
| [`-KiriAboutTest`](#-kiriabouttest) | About Kiri |
| [`-KiriHelpTest`](#-kirihelptest) | Kiri Help, and its articles in the palette and in the Help menu |
| [`-KiriFeedbackTest`](#-kirifeedbacktest) | Send Feedback |
| [`-KiriFeedbackAskTest`](#-kirifeedbackasktest) | The question "What is missing in Kiri?" |
| [`-KiriWhatsNewTest`](#-kiriwhatsnewtest) | What's new. Needs a notes file and no `<file>` |
| [`-KiriPerfTest`](#-kiriperftest) | Cost of typing, scrolling and find. Use a large file |
| [`-KiriRelaunchTest <phase>`](#-kirirelaunchtest) | What only a second launch shows |

### `-KiriSelfTest`

- Typing through the event loop, the unsaved state, undo, revert, and highlighting after a revert.
- A save writes the exact bytes. It keeps files of all types in place.
- Nothing changes the file before a save: not its bytes, its date or its inode, also after an autosave.
- The recovery copy: Kiri writes it automatically, outside the folder of the file. Save, Revert and close delete it.
- The close question: Cancel, Don't Save and Save.
- Revert to Saved, a file that another program changed (also one that gets much shorter while its end shows), Save on an untitled document, and File ▸ Open Recent. Files that open go to the top of Open Recent, and Kiri does not ask macOS for its list then.
- `kiri -w` waits through Cancel, Save, Don't Save and a cancelled quit.

### `-KiriBehaviorTest`

The checks look for words and lines in `<file>`. Use a Swift file with this text:

```swift
import Foundation

/// A greeter that keeps count and greets warmly.
struct Greeter {
    let name: String
    var count = 0

    mutating func greet() -> String {
        count += 1
        return "Hello, \(name)"
    }
    func total() -> Int { count }
}

var greeter = Greeter(name: "Kiri")
print(greeter.greet())
print(greeter.total())
```

- **Focus** at launch.
- **Find bar:** the Edit ▸ Find keys, the count, next and previous, highlights, Replace and Replace All with undo, and Return, Tab and Escape in the field.
- **Status bar:** the names of its items, the position button, a width that stays the same when the caret moves, and the fade while you type and scroll.
- **Save button:** it saves, and its text and shape follow the unsaved changes.
- **Tabs:** open, select and close. A file that opens makes no window. The strip follows edits, saves and renames.
- **Menus** act on the window in front: Find, Save, Revert to Saved.
- **Toggle Comment** (⌘/): comment, uncomment, undo, the selection. It is off for plain text.
- **Help windows:** Keyboard Shortcuts (⌘?) and Help ▸ Command Line Tool.
- **Drag and drop** of files, folders and text on the text, the tab strip and the sidebar, also in a window that is not in front.
- **Theme crossfade:** it starts, a second change replaces it, and it ends, also if the window closes. With reduced motion there is none.
- **Theme preview** (`ThemePreview`): a theme shows but is not saved.
- **First-run hint:** only in a new untitled document. It goes away with the first key and does not return after undo. Its lines have names and react to clicks. Kiri does not wait for the program that installs the `kiri` command.
- **Wrapping** of lines.
- The parts below, and the tests for blame and changes.

### Parts of `-KiriBehaviorTest`

Each of these flags runs one part alone.

**`-KiriPaletteTest`**

- The keys ⌘K and ⌘L, and File ▸ Go to File…. The palette and the find bar are never open together.
- The rows from the menu bar, and the menu items that the palette leaves out.
- Typing, the arrows, Return and Escape. After a command the keyboard is in the editor again.
- Files, tabs and recent files.
- A theme, an appearance and a language show while they are selected. Nothing is saved.
- The language picker with ⌃⌘L and from the status bar: all languages, search by name, extension and file name, the preview, Escape and Return. ⌘K changes it into the palette.
- Go to Line: the preview, Return, Escape, and a deleted colon.

**`-KiriSidebarTest`** (uses its own folder in the temporary folder)

- The preview tab: one tab for many files. The title and the text change together. Each action that keeps the tab. Find and Go to Line across a change. What VoiceOver reads.
- Find: ⌘F, ⌘G and ⇧⌘G go to the sidebar only when it has the keyboard. A match in a closed folder opens it. The order, and the wrap at the ends. The arrows, Return and Escape in the field.
- The marks on open, previewed and unsaved files.
- The position of the keyboard when a folder window opens.
- The context menus: their items and when they are off, both Copy items, New File…, Rename…, refused names, and Open in New Window. The test never selects Reveal in Finder.
- The edge: a drag, the limits, a narrow window. The width is remembered but not saved in the preferences.
- Files that another program creates, renames or deletes.
- The subfolders that open again with their folder, as the accessibility tree shows them: after a close, with a deleted subfolder, and in two windows. During the read: a folder that the user opens and closes, a new file on the disk, find, New File… and Refresh. The setting Reopen subfolders: off, off during the read, and on again. The test saves nothing in the preferences.

**`-KiriSettingsTest`**

- ⌘1 to ⌘5 change the pane. General, Appearance, Editor and Files have their groups, no control has the keyboard, and the window keeps its size.
- Default app: Use Kiri, Keep in the question of macOS, Undo, the sheet of Choose…, a type that Finder changed, an app that is gone. It reads the apps again when Kiri comes to the front, but only while Files shows. **All test launches use `PretendApps` in place of macOS**, so no test changes the default apps of your Mac.
- The switch Reopen subfolders.
- The switch Show line numbers follows the setting.
- Interface font: each choice changes the open window and the fonts of the AppKit views. To run any self-test in the font of macOS, add `-interfaceFont system`.
- The theme swatches: a theme shows under the pointer or the keyboard, and the chosen theme comes back. A press selects one. The window changes the pane, or closes, with the pointer on a swatch.
- The Font menu has only monospaced families. The open window follows a new font. A missing font becomes SF Mono.

**`-KiriPositionTest`**

- A file opens again at its selection and top line. The key is a hash of the path.
- `kiri file:12` has priority over the kept position.
- A tab that never showed does not change the kept position of its file.
- The preview tab keeps the position of each file.

**`-KiriReopenTest`**

- Kiri notes a folder window as its folder and the file in front. An untitled tab does not change this.
- Items that are gone are ignored. With Reopen at launch at Nothing, no item opens.
- Open Recent lists five items with their symbols. A folder opens in a folder window. The palette does the same.

**`-KiriFinderServiceTest`**

- `Info.plist` declares the service for folders, and its message is the method of `FinderService`. Folders have the rank Alternate.
- One folder opens one folder window. Two folders open two. Text, a file or a folder that is gone opens nothing and gives macOS an error.
- A launch for the service, a file or a `kiri://` request does not open the last file. A plain launch does.
- A test launch does not provide the service, so it never takes a folder that you send to your own Kiri.

The test does not use the Finder menu or the Dock. Test these by hand: right-click a folder with Kiri closed and with Kiri open, and drop a folder on the Dock icon. A build that you start registers its own Open in Kiri with macOS. It also adds a Kiri 0.1.0 to Open With. To remove both, run `scripts/clean-open-with.sh`. It moves all builds except `/Applications/Kiri.app` to the Trash.

### `-KiriShortcutsTest`

- Each command is a menu item with the key from the store. The keys that you cannot change belong to macOS.
- A changed key works immediately and the old key does nothing. This includes commands that had no key, and commands whose key is removed.
- Help ▸ Keyboard Shortcuts and the tooltips follow.
- ⌘5 shows the pane. The keyboard is in the search field. Search by name, menu and key. ↑, ↓ and Return.
- Recording: a free key is accepted. For a key of another command, Kiri asks, and Return moves it. Kiri refuses keys that type text and keys that macOS or Kiri keep. It asks about ⌃A. Escape cancels and does not close the window. ⌘W is recorded and does not close the window. Delete removes the key. Return restores the default.
- A shared key is marked on both rows, and the conflicts filter shows them. Reset All.

| Picture flag | Effect |
|---|---|
| `-KiriSettingsPane <pane>` | Shows the pane: `general`, `appearance`, `editor`, `files`, `shortcuts` or `ai` |
| `-KiriShortcutsQuery <text>` | Fills the search field |
| `-KiriShortcutsSelect <command>` | Selects a row |
| `-KiriShortcutsRecord <command>` | Starts to record. Add `-KiriShortcutsPress <key>`, with the key as stored, for example `cmd+g` |
| `-keyboardShortcuts '{save = "ctrl+cmd+j";}'` | Starts with changed keys |

### `-KiriBlameTest`

The test makes its own repository in the temporary folder. It is also part of `-KiriBehaviorTest`.

- View ▸ Git Blame (⌃⌘B) is available only for a file in a repository, and it is off at first.
- The column shows the author, email, date and summary of each line. The menu item has a tick, and the button in the top bar has its name.
- An edited line shows as not committed immediately. An added line moves the lines below it. Git runs again when typing stops. Undo works.
- The card for the line of the caret (⌥⌃⌘B): the full message and what VoiceOver reads. It opens sideways and then down, or immediately with Motion: Off. Escape closes it.
- The card for the line under the pointer: the next line shows immediately, and the card goes away with the pointer.
- Another tab has its own setting. A new file has only uncommitted lines.

| Picture flag | Effect |
|---|---|
| `-KiriBlameShow YES` | Turns the column on |
| `-KiriBlameCard <line>` | Shows the card of a line |
| `-KiriBlameCardSnapshot <png>` | Draws the card to a file |
| `-KiriBlameCardSlow <factor>` | Opens the card slower |

### `-KiriChangesTest`

The test makes its own repository in the temporary folder. It is also part of `-KiriBehaviorTest`.

- A committed file has no marks, also with CRLF in the commit. Next Change is then off.
- Changed, added and deleted lines get their marks while you type.
- Next Change and Previous Change (⌃⌥↓, ⌃⌥↑) go around all changes.
- The peek (⌥⌃⌘C): the committed line, the title, the position and what VoiceOver reads. Next Change moves it. Escape or Show Change closes it. A click on a marked row opens it.
- Revert is one edit with the name Revert Change, and Undo restores it. When all changes are reverted, the text is the committed text.
- View ▸ Git Changes off and on. There are no marks for an untracked file or a file outside a repository.

`-KiriChangesPeek <line>` opens the peek of a line for a picture.

### `-KiriBranchTest`

The test makes its own repositories in the temporary folder. It is also part of `-KiriBehaviorTest`.

- The top bar has the branch of the file, without a dot.
- These changes outside Kiri show: a changed file, a commit, a checkout, a new file and a detached HEAD. An ignored file is no change. A save in Kiri shows too.
- A file outside a repository has no branch. The branch comes back with the first tab.
- No program that the configuration of the repository names runs: for the branch, the changes, blame and the message of a commit.
- A long name is shortened. The narrow form has only the symbol and the dot.

### `-KiriSidebarGitTest`

The test makes its own repository in the temporary folder. It is also part of `-KiriBehaviorTest`.

- The marks of a changed, an added, an untracked and a conflicting file, and of the folders that they are in. A deleted file marks its folder.
- Git does not run a filter that the configuration of the repository names.
- What VoiceOver reads for a file and for a folder.
- The marks follow a change on the disk and a commit.
- View ▸ Git Changes off and on. A folder outside a repository has no marks.

### `-KiriTitleBarTest`

The window must not be covered, or the test skips the checks of the double-click. The test is also part of `-KiriBehaviorTest`. It does not change the setting of macOS.

- In full screen, the empty toolbar hides with the menu bar. The test asks the delegate of the window for its options. It does not enter full screen, because that brings the app to the front. To check the real change by hand, open a file and press ⌃⌘F: the tabs and Save stay visible during and after the animation, and you can click them. Leave full screen: the traffic lights are level with the tabs.
- A double-click on the empty part of the top bar zooms the window, and another one brings the size back. With Fill, another one leaves the window filled, as macOS does. In the App Store edition, Fill zooms too.
- With Do Nothing, the window stays as it is. With Minimize, it goes to the Dock.
- One click changes nothing.

### `-KiriIndentTest`

- Tab, ⇧Tab and ⌥Tab through the event loop: with one caret, a selection over two lines, one whole line, and two carets. Each is one undo.
- The indentation of a file without indented lines, and after a line with a tab is added.
- An indentation that is selected for the tab, an `.editorconfig` that changes while the file is open, and the setting.

### `-KiriFoldTest`

The test writes its own JSON and YAML files to the temporary folder.

- Fold, Unfold, Fold All and Unfold All in the View menu: which lines show after each, the height of the text, and the line of the caret.
- Folding does not change the text, the unsaved state or undo. Select All includes the hidden lines.
- A click on "⋯" and on the arrow in the gutter.
- As plain text, nothing is folded and the commands are off.
- ↑, ↓, ← and → pass over the hidden lines. ⇧↓ selects them and they stay folded.
- An edit above a folded part, and its undo. An edit into the part opens it. Go to Line and a match of find also open it.
- Each `move…` command with and without selection, from both sides of the hidden lines. No caret stops in them.
- A part that goes to the end of the text, with and without a last line ending. The caret at the end opens it.
- Format Document in a folded text shows the right lines.
- A text that grows above the limit of lines or characters opens its folds. When it is shorter again, it folds. Typing at the limit turns folding off once.
- Drags of the scroller in a short text, with half of it folded and with each record folded.
- Folds, scrolls and keys at random. The screen is never empty and shows the correct lines. `-KiriFoldSteps <number>` runs only this part, with that number of steps. `-KiriFoldSeed <number>` changes the sequence. `-KiriFoldLines <number>` gives the length of the text.

### `-KiriLineNumbersTest`

The test writes its own files to the temporary folder. It changes the setting only for the launch.

- View ▸ Show Line Numbers off and on: the state of the menu item, the width of the gutter, and whether it draws numbers.
- The line at the top of the text stays there.
- The arrows of folding are still beside the text.
- A file that opens while the setting is off shows no numbers.

### `-KiriTextDirectionTest`

The test writes its own files to the temporary folder. It changes Wrap Lines only for the launch, and keeps the positions of the files in memory.

- **Prose:** the side of each line, the caret at both ends of a line and on the last empty line, the mark of find, and the three choices of View ▸ Text Direction. The letters come from the system font, no letter is a box, and the lines have the same height. An empty file.
- **Code and data** in Swift, YAML, CSV, HTML and shell: each line is on the left. The same text as plain text and as Swift again.
- **Folding:** the badge is beside the text of its line, on the correct side.
- **Edits:** undo, redo, paste, Replace All, Format Document, a change of the theme and a file that another program writes keep the direction.
- **Wrap Lines off**, with fewer and with more than 5,000 lines: the side of the lines, and that they are in sight. A match at the end of a long line, a narrower window, and typing at the right edge.
- **The choice** comes back when the file opens again and when the window comes back. Another file in the same tab is automatic.
- **Large files:** the side of each line and of all its visual lines, and the pixels that are drawn there. Clicks, double-clicks and drags on Hebrew words, a selection over both directions, the marks of find, and ← and ⌘←. The three choices, the wheel with Wrap Lines off, and the choice when the file or the window comes back.
- **CSV table:** the side of Hebrew, English and number cells, of a cell that is cut, and of the headers.
- The text, the file and the preferences stay as they are. The context menu has no Writing Direction.

### `-KiriFoldPerfTest`

`-KiriFoldPerfMB <size>` or `-KiriFoldPerfKB <size>` gives the size of the text that the test makes: JSON, or YAML with short lines with `-KiriFoldPerfYAML YES`. `-KiriFoldPerfLines <number>` gives the number of lines instead. With `-KiriFoldPerfWide YES`, each line of the JSON has about 100 characters. It prints a `FOLDPERF` line with the median and the longest time on the main thread for typing, scrolling, going to the end, jumps and drags of the scroller, folding, unfolding and a layout of all the text. It does so without folding, with nothing folded, with half of the text folded and with each record folded. `-KiriFoldPerfPart half` or `all` runs only that part. `json` leaves out only the part without folding. The test ignores the limits. Use a Release build with `KIRI_SELFTEST`. The limit in [ARCHITECTURE.md](../ARCHITECTURE.md#18-limits-and-timings) comes from these numbers.

### `-KiriMarkdownEditingTest`

- Return in each kind of list, in a quote, in the middle of an item, on an item without text and in a code block. Each is one undo. ⌥Return is a line break.
- Tab and ⇧Tab on an item without text and in text. Backspace after a marker.
- A web address that is pasted on selected text, on a separate pasteboard.
- The same keys at several carets.
- Text that an input method composes, a file that is not Markdown, and the setting off.
- Bold and Italic with ⌘B and ⌘I: a selection, a word, an empty pair, several lines and several carets. Each is one undo with its name. They work with the setting off, and are off for a file that is not Markdown and while only the preview shows.
- The cost of Return in a long text, with the setting on and off.

### `-KiriFormatTest`

- The menu item: on for YAML, off for Swift.
- A YAML file: the layout, the caret, one undo, redo, a second run without an edit, and a selection.
- An edit while the formatter works ends the run.
- Wrong JSON stays as it is. The notice has the line and the column, and goes with the next edit.
- JSON in a plain text file gets its language. Other plain text gets a notice.
- An `.editorconfig` with an indentation and line endings, and a Prettier configuration that goes before it.
- A Markdown file with a `max_line_length`: the lines, the caret after a quote, one undo, and a selection. Without a length, it stays, with a notice.

### `-KiriAITest`

No real model answers. A function answers in place of Apple's model, and a small server on 127.0.0.1 in place of the server of the user. The API key goes to a Keychain service of the test, which it deletes.

- `KiriAI.framework` is not loaded at launch.
- The notice: it comes with the first use, Escape removes the command from the menu, Turn On goes to the prompt, and without Apple's model it goes to Settings.
- A selection: the place of the prompt, what the model gets, the marked words, no change before Accept, Discard, Accept, one undo.
- The whole document: new text at the caret and at the end, and a changed document that replaces only the lines that differ.
- Problems: a refusal, the same text again, Escape during a request, an edit during a request, a preview.
- The server: an answer in parts and at once, exactly what it gets, a wrong key, a wrong address, its own error, an answer that is cut, a redirect to another server, and a server that is off.
- A folder with a repository: the model can search and read its files, but not hidden files, ignored files, large files, binary files, links that lead out, and paths outside of the folder. A server that refuses tools gets the text alone.
- Changes of three files: the order, the tabs, Accept, Discard, Discard All, one undo in each file. Nothing goes to disk, and the model reads the text that is not saved.
- The saved preferences do not change.

### `-KiriMultiCaretTest`

- The Edit menu items (⌃⌘M, ⌃⇧↑, ⌃⇧↓), the count in the status bar and the marked line numbers.
- Carets are added and removed. ⇧↓ adds a caret only in the mode.
- Letters, Return, Tab, ⌫, ⌦, ⌥⌫ and ⌘⌫ at each caret.
- A run of typing is one undo. The carets return with undo and redo. An edit after a save marks the document as edited.
- ⌥← and ⌥→ use the same words as with one caret. A short line keeps the column. Carets that meet become one.
- Selections, case changes, and Copy, Cut and Paste on a separate pasteboard.
- A dead key, composed text and the accent menu.
- ⌃⇧-click, a plain click, Escape, find and Go to Line. A change from another source.
- Shift Right, Shift Left and Toggle Comment.
- The drawing with typing animations on, reduced and off.
- Each side of a split has its own carets. The mode is off in a preview.
- The cost of a key with 1,000 carets.

For a picture, use `-KiriCaretsBelow <n>` with `-KiriForceCaret YES` and `-KiriCaretAt <n>`.

### `-KiriSelectionTest`

- The Edit menu items (⌃⌘→, ⌃⌘←). They are off with two carets, in a preview and while text is composed.
- The steps in Markdown, plain text, Swift, JSON and YAML, and the way back.
- The steps without a syntax tree in TOML, INI, XML, Ruby and a Makefile, and in a Markdown link.
- A caret after a name, a comment of more than one line, and a file with a syntax error.
- An edit, a click and a hand-made selection clear the steps. A press directly after an edit waits for the parse. A change in the meantime drops the press.
- A selection that ends in folded lines opens them.
- The caret at the start, at the end, in an empty text, beside an emoji and in a file with CRLF.
- The time of a press in 10 MB of JSON and Markdown, in JSON with 20,000 levels, in a log of 100 MB, in one long line, and without a syntax tree in 10 MB of TOML, XML and Ruby and 12 MB of JSON. The limit is 16 ms. The press that selects all may take 16 ms more than Select All. The view does not scroll.

The Debug build uses files of 1 MB (`large.log`: 10 MB, `huge.json`: 12 MB) and a limit of 250 ms, because the package and the grammars there have no optimization. For the real times, make a Release build with the self-tests: `xcodebuild … -configuration Release SWIFT_ACTIVE_COMPILATION_CONDITIONS=KIRI_SELFTEST`. `-KiriSelectionFile <name>` measures only one file: `large.json`, `large.md`, `deep.json`, `large.log`, `large.toml`, `large.xml`, `large.rb`, `huge.json`, `line.rb` or `line.txt`.

### `-KiriSplitTest`

- Split Editor and Close Split with their key.
- The keyboard moves between the sides with a click, ⌥⌘← and ⌥⌘→, and the tab in the strip. The title and the menus follow. The palette of the other side closes.
- Swap Sides and Move Tab to Other Side. Each editor stays in its slot.
- ⌃⇥ and ⌘1–⌘9 with a tab on the other side. ⌘W shows the neighbour. The other tab closes. The last tab gets the full window.
- Open to the Side from ⌥-click, the context menus, ⌥↩ in the palette, and Split Editor with one tab.
- The preview tab moves to the side with the keyboard. A file that shows already gets the keyboard.
- Tabs and Finder files that are dropped on a side, the drop zone and the middle third.
- A narrow window becomes wider. A tab that moves out ends the split. A restored window is split again.
- Preview to the Side follows typing and can have the keyboard. ⌃⌘P or another tab ends it.
- The button for the preview beside the text: when the top bar has it, what it does, and the position in the file.
- Sync Scrolling: the preview follows the text, and the text follows the preview, also at both ends. The side that follows does not move the other side. With Sync Scrolling off, each side stays. The text keeps its top line when the split makes it narrower. After a split, the preview alone keeps its line when its width changes.
- The group in the Keyboard Shortcuts window.

### `-KiriSlowDiskTest`

Run it with `scripts/test-slow-disk.sh <path of Kiri.app>`. The script builds a library (`scripts/slow-disk.c`) and loads it into Kiri. The library holds up each question about the test's files, and about the preview scripts in the app, for 0.3 s. It counts the questions of the main thread, and separately those that Kiri's own code asks. Build Kiri with `ENABLE_HARDENED_RUNTIME=NO`, or macOS does not load the library. `KIRI_SLOW_DISK_LOG=1` prints the stack of each question. `-KiriSlowDiskFolder <folder>` puts the files of the test in another folder, for example on a network volume.

- Another tab and a move of the caret ask the disk nothing on the main thread.
- News of a file that did not change makes only AppKit ask: at most 8 questions. Kiri still reloads a file that did change.
- After a slow save, the next save holds the main thread for less than half of that time, and only for the questions of AppKit. The file has the text of the moment of the save. A key that is pressed during the save makes an unsaved change.
- A recovery copy is written in the background, and only AppKit asks the disk on the main thread. A key that is pressed at any moment of a copy or a save is in it, or stays to be written.
- During slow saves: undo and redo, a second save, Save As and closing the tab lose no text. A tab that is closed during a save asks only about text that is typed after the start of the save. A save that fails leaves the file and the changes. The file keeps its permissions and extended attributes.
- A save by Kiri does not reload the file. The undo steps stay.
- A change of the text in a Markdown preview, with its first Mermaid diagram, asks the disk nothing on the main thread, and the diagram is drawn. A change in the preview of an HTML file also asks nothing there.

### `-KiriLongTextTest`

The test writes its own files to the temporary folder. `-KiriLongTextStage <name>` runs one stage alone: `end`, `width`, `save`, `find`, `limit` or `drag`.

- **`end`, a text of 600,000 lines, with Wrap Lines on and off:** ⌘↓, three keys at the end, a line up and undo each take less than one second. The caret shows at the end of the text.
- **`width`, 5,000 lines that do not wrap:** the widest line (tabs, Chinese characters) is on one row and fits in the width of the text. A line that grows makes the text wider, and the editor scrolls to the caret. A text with short lines is as wide as the editor, also after the window changes its width.
- **`save`:** a long text is saved off the main thread. The file has the text of the moment of the save, and what is typed during the save stays an unsaved change, also with key events that come all through the save and after it. The test also saves twice in a row, with an encoding that cannot hold the text, to a folder without write permission and under a new name, and it closes the tab during a save. A recovery copy waits for a save. In a short text, a save after Undo and after Redo writes what the editor shows.
- **`find`:** Find Next with the bar closed and Replace All run off the main thread. Replace All is one undo step. If the user types before it is ready, it changes nothing.
- **`limit`, with small limits for the test:** Edit and Open Read-Only, the Edit button in the status bar, a file above the limit, a change on disk, and a recovery copy above the limit.
- **`drag`, a Markdown text of 12 MB with paragraphs of all lengths:** five drags of the knob of the scroller, up, down and a part of the way. No step holds the main thread for a second. Go to Line then shows its line, and the text stays there. If the screen is locked, the test skips this stage.

### `-KiriScrollTest`

The test writes its own Markdown files to the temporary folder. It posts the events of a mouse wheel that spins freely, 120 each second, from its own thread. After each frame it compares how far the text went with how far the wheel asked. It runs with typing animations on and off.

- **A file of 3,000 lines, down and up again:** the text never goes against the wheel. The test does not check if the text goes too far in the direction of the wheel. TextKit 2 causes this in a text of more than about 2,000 paragraphs.
- **A new file of 1,900 lines, up from the end:** the text goes as far as the wheel asks, in both directions.
- The tolerance is 60 pt, about three lines. The wheel moves the text by up to 30 or 60 lines with one event.
- At rest, all of the text gets its colors. The text on the screen stays at its place. The document is not edited, and there is nothing to undo.
- A caret far away is not drawn. When it scrolls back, the caret and its line are immediately at the correct place. Typing scrolls to a caret that is out of sight.
- After an edit, all of the text has its colors again. A code block that opens at the top changes the colors at the end. New colors that change the height of the text do not count as a scroll, so they do not delay the next ones.
- The window is above all others, almost transparent, and ignores the pointer. If the screen is locked, the test skips its checks.

### `-KiriHeadingTest`

The test writes its own Markdown files to the temporary folder, also in a git repository of its own.

- **Sizes:** `#`, `##` and `###` headings are larger, also in a quote. Smaller headings, headings with `===` and comments in a code block are not. The marks have the regular weight. Sizes are not an edit.
- **Places:** line numbers, blame, change marks, the caret, its line, find marks and several carets are at the correct text.
- **Typing:** a letter in a heading is large before the next parse, and the layout has its width. A letter on the line after a heading is small. Undo returns all sizes.
- **The setting:** off and on again, and another language and back.
- **The top of the screen:** the text there moves by less than 1 pt when the headings get their size.
- **Limits:** long texts with Wrap Lines off, and texts above the limit for the colors out of sight, have one size. A text that goes over the limit loses all large headings.

### `-KiriClosedFilesTest`

The test writes its own files to the temporary folder. It keeps only weak references to the documents and their texts.

- **Closed tabs:** a text, a text that was edited and saved, a Markdown preview, an HTML preview, a CSV table, a folded JSON file, a picture and a file in hex open in tabs, and close with the close button of the tab. Each document and each text leaves the memory.
- **The preview tab:** files that the sidebar shows one after another leave the memory when the next file takes the tab.
- **A closed window:** the documents of its tabs leave the memory.
- macOS keeps a view for some time after it closes. Thus the test opens and closes one more tab, and waits up to 20 seconds.

### `-KiriAppMovedTest`

The test moves its own app away while it runs, and moves it back at the end. Thus it runs only from a copy of `Kiri.app` in the temporary folder or in `/tmp`. Then it uses resources for the first time:

- **`svg`:** text that is typed into an untitled tab and saved as an SVG shows its picture in the preview.
- **`code`:** a Python file has its colors.
- **`diagram`:** a Markdown preview shows the text of a diagram. With the app in its place, it draws the diagram.

`-KiriAppMovedStage <name>` runs one stage alone. `-KiriAppMovedStay YES` leaves the app in its place, to compare.

### `-KiriMarkdownTest`

The Markdown file must have:

- front matter with `tags`, and a nested map that contains `ErikHellman`;
- a Swift code block;
- a picture that is 240 px wide;
- two correct Mermaid diagrams and a broken one;
- a paragraph that starts with `Text between`;
- links to `https://example.com/kiri` and `notes.md`;
- several screens of text.

The test checks:

- **Switching:** ⌃⌘P, the menu item, and the position in the file in both directions, also after Mermaid draws.
- **The page:** front matter first, the font of the interface, colored code with a Copy button, GitHub's table, tasks, alert and strikethrough, a picture from the folder, and a transparent background. Dark mode changes the page and the diagrams.
- **Task boxes:** a click and Space tick a box only in the page. A new rendering keeps the tick.
- **Diagrams:** two are drawn, and the broken one shows its error. Each one zooms separately, with a pinch, ⌘-scroll, the buttons and the keyboard. A new rendering keeps the zoom. A double-click and the percentage restore it. A pinch over the text changes the text size.
- **Preview width:** the column at Standard, Wide and Full. The line at the top stays.
- **Interface font:** the text, the titles and the diagrams change to the other font and back. The line at the top stays.
- **Safety:** no script of the file runs. Links do not change the page. A link to an app, a folder or another app's kind of link asks first, and Cancel opens nothing. Pictures from the internet and from outside the folder wait for Accept. Deny, Always Deny and Always Allow work.
- Another language closes the preview.
- **A double-click on a word**, with a file of its own: each word that a grid of points over the page finds is where the text has it. Links, buttons, task boxes and diagrams do nothing. With events of the mouse: the preview gives way to the text, and beside the text the caret moves and neither side scrolls. Without Sync Scrolling, only the text scrolls to a word out of sight. For a text that changed, the caret goes to the start of the block. `-KiriMarkdownStage words` runs only this part.
- **A Hebrew file,** of its own: the side of each kind of block, of bullets, task boxes, borders and columns. Code and its tokens go from left to right. A click ticks a box. Each word is where the text has it, a double-click moves the caret to it, and Sync Scrolling works. The lines of a mail. `-KiriMarkdownStage direction` runs only this part.

| Picture flag | Effect |
|---|---|
| `-KiriMarkdownPreview YES` | Only shows the preview. Add `-KiriMarkdownLine <n>` for a position |
| `-KiriMarkdownZoom <percent>` | Zooms the first diagram and shows its buttons |
| `-KiriMarkdownSnapshot <png>` | Writes the page as WebKit draws it. A window capture of a test launch in the background can miss the page |

### `-KiriNoteLinkTest`

The test makes a folder of notes in the temporary folder and clicks links in the page.

- **A file without a folder:** a link opens the note beside the file, on its preview and in the same window. A link to a heading opens the note there, also if the note is already open. A heading of the same file scrolls the page. A note in another folder is not found, and the message shows. A PDF asks first.
- **A folder window:** nothing reads the files of the folder before the first click. A click finds a note in a subfolder, and a link there leads back. A link cannot leave the folder. The message shows for a missing note. A note that was made a moment ago is found.

### `-KiriLinksTest`

The test makes a folder with links in the temporary folder. A hook (`SymbolicLinks.askedForTests`) answers the questions, and one part shows the real sheet.

- **In the folder:** a link opens the real file without a question. A link to a folder opens the tree down to it.
- **Outside the folder:** Kiri asks once, also for a double-click. Cancel opens nothing. Open opens the path that the question showed. A file that is open already gets no question.
- **Broken links and loops:** a message, and no new file.
- **All the other ways in:** the palette, the document controller, `kiri`, `kiri --wait` (also with Cancel and a broken link), a drop, links in a preview, and Open in New Window.
- **The link itself:** a save keeps it, and a rename does not move the real file.
- **The sheet:** its buttons and their keys. A test launch stays in the background, where a window gets no Return. Thus the test clicks the default button.

For a picture, use `-KiriLinksShow sidebar|file|folder|broken|palette`. It makes sample files, shows the state and prints `SHOW <window> <sheet>`, the numbers of its windows. It deletes the files when it quits.

### `-KiriHTMLTest`

The test makes a small site in the temporary folder. A server in the test, on `127.0.0.1`, takes the place of the internet and counts the connections.

- **Before Accept:** the page has the stylesheet, the picture and the font of its folder. No script runs, and the server gets no connection, also not from a `preconnect`. The notice names the scripts, the internet and the files outside the folder.
- **Links:** a web link, a link to another file, and a link to a part of the page. A form goes nowhere. Open in Browser opens the file.
- **After Accept:** inline scripts, files, modules and `onload` run. Files outside the folder and content from the server load. A script cannot read another file or a frame.
- **Beside the text:** the page follows an edit that is not saved, and keeps its scroll position. The text does not move.
- **An endless script** does not block the next change.
- **Deny, Always Deny and Always Allow:** no script runs and nothing connects.

### `-KiriPrintTest`

The test makes its own files in the temporary folder and prints each one to a PDF there, as Save as PDF does. It shows no print window and uses no printer. It reads the text and the pixels of the pages.

- **Text:** the number of pages, all of the words, the line numbers, the name and the page number, the light colors on white paper from a dark window, the margins, a long line, tabs and other scripts. Wide paper, half the size, and one page. An empty text. Hebrew text and code: the side of each row, also of the rows of a long line.
- **Markdown** in a light and a dark window: all of the page, the colors, the diagram, no buttons. The preview is the same after that. Beside the text, the side with the keyboard prints.
- **HTML, SVG, a calendar, a long mail and RTF:** all of the text on white paper.
- **PDFs:** pages of different sizes, a turned page, the marks, a note, and the words under a highlight. A PDF that forbids printing.
- **Pictures:** a wide one and a small one.
- **What does not print:** a table, the hex view, an archive, and no window.
- **Long texts** of 1 MB and 10 MB: the time for the colors and for the pages.

`-KiriPrintKeep <folder>` copies the PDFs to a folder, to look at them.

### `-KiriTableTest`

The test makes its own CSV files in the temporary folder and opens them in a folder window.

- **Switching:** a CSV file opens as text and makes no table. ⌃⌘P and View ▸ Table Preview show the table, with the keyboard. ⌃⌘P again brings the text back.
- **Content:** the header, rows with too few and too many cells, line numbers after a cell with two lines, and the status bar.
- **Sort:** ascending, descending and the order of the file, with numbers, text and empty cells. Equal rows keep their order. The sort stays after a switch to the text. VoiceOver reads it, and can press a header.
- **Selection:** click, ⇧-click, ⌘-click, arrow keys and Select All. The same rows stay selected after a sort. Copy, Copy Cell, the context menu and the tooltip.
- **Filters:** the filter button, the value list and its counts, ticks, conditions, All and None with a search, the count in the status bar, Clear Filters, and a table without rows. A filter works with a sort, with the selection, with Copy and after a switch to the text.
- **Filter panel:** the keyboard, Escape, a click outside, and what VoiceOver reads. A column with 1,500 values shows 1,000, and the search finds the others.
- **Columns:** a drag on an edge, a double-click on it, and the text size.
- **Separator and header:** both choices, and the file does not change.
- **Back to the text:** Find, Go to Line, Undo and another language.
- **Position:** in both directions, also in a sorted or filtered table. When the filters go, the table returns to its position. The header follows the horizontal scroll.
- **Side by side:** the table follows the typing and stays sorted and filtered. A changed header ends the sort and the filters.
- **Other files:** the preview tab goes to another CSV file and to a Markdown file. A quote that never closes shows the notice. A table with 3,000 columns shows in less than one second.

These flags show the table of the file for a picture or a measurement. They print the times.

| Flag | Effect |
|---|---|
| `-KiriTablePreview YES` | Shows the table |
| `-KiriTableSort <column>` | Sorts by a column. 1 is the first. `<column>:down` sorts descending |
| `-KiriTableFilter <column>:<text>` | Shows the rows with this text in the column |
| `-KiriTablePanel <column>` | Opens the filter panel of the column |
| `-KiriTableLine <n>` | Scrolls to a line of the file |
| `-KiriTableSelect <n>` | Selects the first rows |
| `-KiriTableQuit YES` | Quits after that |

For a measurement, use an optimized build with self-tests.

### `-KiriViewerTest`

- A PNG, an animated GIF, a zip, a tar.gz and an SVG open in their viewers. The status bar shows their details. Nothing saves them.
- Zoom: ⌘+, ⌘0, a pinch and ⌘-scroll around the pointer. A drag moves a zoomed picture. The momentum of a scroll does not zoom. The SVG picture is in the middle of its preview.
- A pinch changes the text size, also from 200%, and does not save it.
- Two pictures, clicked one after the other in the sidebar, both show in the preview tab.
- The GIF plays. A click opens a folder in an archive. Find does not open on a picture.
- A text file with the name `.png` opens as text.
- AVKit and the video player do not load until a video opens.

| Flag | Effect |
|---|---|
| `-KiriViewerVideo <file>` | Adds a video to the test |
| `-KiriZoom <percent>` | Zooms a picture for a screenshot |

### `-KiriHexTest`

- A file that is no text opens in hex, read-only. The arrow keys, copy, find (text and hex), Go to Offset and a change on disk work.
- Typing does nothing before the user accepts the warning. Then it changes bytes, never the length. Undo, redo, paste, revert and save work. A program stays executable after a save.
- A text file with unsaved changes asks before it goes to hex, and comes back at the same place. A picture goes to hex and back.
- The recovery copy of changed bytes opens in hex again.

| Flag | Effect |
|---|---|
| `-KiriHexSelect <from>:<to>` | Selects bytes, for a picture |
| `-KiriHexType <digits>` | Changes bytes, for a picture |

### `-KiriProgramTest`

- Kiri's own library lists its functions with readable names. The filter, the sort, ⌘F and copy work.
- A symbol shows at its place in hex, and the list comes back as it was.
- `/bin/ls` has more than one processor. A damaged program shows a message and opens in hex.

### `-KiriFormatsTest`

The test makes its own files in the temporary folder. The font is one of macOS.

- A MIDI file plays, pauses and seeks. A closed tab stops it. Its notes are almost silent.
- A calendar and a mail open as text and show their previews. The script of the mail does not run, and its picture from the internet does not load.
- A font collection shows its fonts, a sample and the characters. A character says its name.
- A 7z archive and a package from `bsdtar` list their files.
- RTF with a zero byte at its end opens as a preview. The preview follows an edit, and a save keeps the byte.
- A certificate shows its name and its fingerprint. A damaged one shows a message.

### `-KiriDocumentTest`

The test makes its own documents in the temporary folder.

- Kiri makes no Quick Look view at launch, or for a text file. (macOS itself loads QuickLookUI at launch, so the test cannot check the library.)
- A Word document opens read-only and shows its text. The status bar shows its format. Find does not open. ⌘+ and ⌘0 zoom it.
- A file that is dropped on a document goes to Kiri, not to the web view of Quick Look.
- A change on disk shows in the same viewer.
- Kiri gets a click on a web link, also after a change on disk and in a workbook with two sheets. The test does not open the link.
- A document that does not show makes no view. A tab that comes back does not load again. A closed tab releases its view.
- Six fast clicks in the sidebar draw at most two documents, and the last one shows.
- A sheet of 5,000 rows has the notice about missing rows. A short sheet has none.
- A damaged file shows a message. A text file with the name `.docx` opens as text.

| Flag | Effect |
|---|---|
| `-KiriDocumentSamples <folder>` | Opens each file of the folder. Prints the time until it shows, the longest time that the main thread was busy, and the memory of Kiri |
| `-KiriDocumentHold <seconds>` | Keeps each of these files open for a picture. The log has the number of the window |

### `-KiriPDFTest`

The test makes its own PDFs in the temporary folder.

- **Opening:** a PDF opens without text to edit, as wide as the panel. The status bar shows the page and follows the scroll. The last page scrolls clear of the bar. Kiri draws the highlight and the square of the file.
- **Zoom:** ⌘+, ⌘− and ⌘0, a pinch and ⌘-scroll around the pointer. A double-click beside the text fits the width.
- **Text:** select and copy work, but not in a file that does not permit it.
- **Links:** a link in the file, a web link, and a link to a file that asks first. A program, a script and a print command never run.
- **Find:** its options, the position of its marks, ⌘G and ⌘E, and a PDF without text.
- **Go to Page:** the preview of the page, and Escape.
- **Changes on disk:** a file that changes, is empty for a moment, or becomes shorter.
- **Position:** another window, the side and the preview tab open the PDF where it was.
- **Password:** a wrong and a correct one. Kiri does not keep it.
- A damaged file shows a message. A text about PDFs opens as text.
- A PDF with 3,000 pages opens, and find searches it, while the window continues to react.

### `-KiriPDFAnnotateTest`

The test makes its own PDFs in the temporary folder.

- **Marks:** by selection, over lines and pages, and by a drag with a tool on. The corners and the color of a mark. No user name in it. The same text marked again, and a longer mark.
- **Annotations:** a click selects one, also one of another app. Its color, Delete, Escape, and what VoiceOver reads.
- **Undo and Redo** of each change, also after a save.
- **Annotation bar:** the bar and the find bar are never open together. The menu items and their keys. No two commands have the same key. Two rows in a narrow panel. The first mark keeps the preview tab.
- **Saving:** the permissions and the attributes of the file, links, a form, a note, a drawing, the outline and the text stay. The page and the zoom stay.
- **A save that fails:** the original stays the same, byte for byte, and the marks stay open.
- **Limits:** Kiri does not write a signed, an encrypted or a restricted PDF. Annotate a Copy.
- **Recovery copy:** it opens again on the correct file. A very large PDF gets none. Duplicate.
- **Changes on disk:** with and without unsaved marks. Save asks first. Revert, also to an empty file and to a file that is not a PDF.
- **Other places:** another window, Save As, and the close question.
- **Notes:** the card, its place near the edges, long text, color, a move, the note of a mark, save and open again.
- **Text boxes:** by a click and by a drag, the same line breaks while typed and drawn, size, color, width, the arrow keys, the foot of the page, save and open again.
- **Turned and cropped pages:** each kind is where the mouse was, moves in the direction of the key, and stays on the page.
- **Other apps' notes and text boxes:** replies, formatted text, a callout, a border, a stretched look, a locked note, a file that Kiri does not annotate.
- **Looks in the file:** a new color for a note, Undo, Redo and a second Undo, in a recovery copy and in the saved file. Kiri's own note and one of another app, also on a turned page.
- **Saving while text is typed:** ⌘S, the recovery copy, Undo after the save, and the close question.
- **Around a card:** scroll and zoom, find, VoiceOver, a narrow panel at the side, and another window.
- **Pen:** a line, a dot, the widths and the colors, one undo step for each line, no user name. The line looks the same after the mouse button is released. Select near the line, move, color, width, Delete, save and open again.
- **Pen on turned and cropped pages:** the line is where the mouse was, and is cut at the edge.
- **Other apps' drawings:** several lines, pressure, dashes, two colors, a transparent and a stretched one. The look stays after a move and a save.
- **Saving while a line is drawn:** ⌘S, the recovery copy, and a file that changes at that time.
- **Around the pen:** scroll and zoom, find, the page keys, VoiceOver, a narrow panel.
- **Speed of the pen:** lines of 2,000 and 10,000 points on a large page, and a page with 500 lines. It prints the time for each event and each frame.

| Flag | Effect |
|---|---|
| `-KiriPDFStage <name>` | Runs one part: `mark`, `bar`, `kept`, `failed`, `limit`, `recovery`, `disk`, `places`, `notes`, `boxes`, `turned`, `others`, `looks`, `typing`, `around`, `pen`, `lines`, `penturned`, `ink`, `pensave`, `penaround` or `penspeed` |
| `-KiriPDFKeep <folder>` | Copies the saved PDFs there, to check them with another program |

These flags prepare a screenshot of a PDF:

| Flag | Effect |
|---|---|
| `-KiriPDFMark "highlight yellow word; underline blue other"` | Marks words on the current page |
| `-KiriPDFBar YES` | Opens the annotation bar |
| `-KiriPDFTool <kind>` | Turns a tool on |
| `-KiriPDFWrite "note blue 380 560 words; text pink 60 300 words"` | Puts notes and text boxes on the current page, in points from its bottom left corner. The last one stays open |
| `-KiriPDFDraw "blue medium 60,300 80,320 100,300; pink thick 60,200"` | Draws lines on the current page, in points from its bottom left corner. One point is a dot |
| `-KiriPDFWritten YES` | Closes the last one too |
| `-KiriPDFSelect <n>` | Selects an annotation of the page. The first one is 0 |
| `-KiriPDFSaveTo <path>` | Saves as another file and prints the time |

### `-KiriLargeFileTest`

- A file above the limit opens read-only after the question, and not at all after Cancel. A file below the limit opens in the editor.
- The viewer counts the lines. Nothing saves the file.
- Find counts the matches and goes to them. Go to Line works.
- The viewer follows a file that grows, and starts again when the file becomes shorter.
- A large file that replaces another one in the preview tab shows there.
- Wrap Lines reaches the viewer, also when it changes while the file is open. Wrapped lines contain all the text and fit the width. The end, a match and Go to Line deep in a long line come into sight. The arrow keys go by visual line. The top line stays when the width or the setting changes, and a view at the end stays at the end.
- Show Line Numbers reaches the viewer. Without the numbers, wrapped lines have more room.

| Flag | Effect |
|---|---|
| `-KiriLargeFileAnswer edit\|readOnly\|cancel` | Answers the question that Kiri asks for a large file |
| `-KiriFind <word>` | Opens find. Add `-KiriFindCase`, `-KiriFindRegex` or `-KiriFindNext <n>` |
| `-KiriGoToLine <n>` | Goes to a line |

### `-KiriRemoteTest`

This test needs an SSH server. A script starts one, runs the test and stops the server:

```sh
scripts/test-remote.sh <path of Kiri.app>          # all stages
scripts/test-remote.sh <path of Kiri.app> folder   # one stage
```

`scripts/test-sshd.sh` runs `/usr/sbin/sshd` as your user, on 127.0.0.1 and a high port, with its own keys and configuration in a temporary folder. It does not read or change `~/.ssh`, and it does not need Remote Login. This server cannot check a password. Thus a script that replaces ssh asks for passwords and codes, and a script that replaces sudo has its own password. The test uses its own Keychain service and deletes it.

| Stage | Check |
|---|---|
| `open` | A file opens with its host in the tab. Encoding, a new file, a folder, a missing host, pictures and other files that Kiri refuses |
| `save` | The bytes, the permissions and the links after a save. Text that you type during a save, a second ⌘S during a save, and a second save that fails |
| `conflict` | A file that changed on the host: overwrite, reload and cancel |
| `lost` | The connection breaks before and during a save. Try again |
| `recovery` | The recovery copy, and the document that opens from it |
| `close` | The close question for a tab |
| `restore` | A restored tab does not connect until it is selected |
| `signin` | A passphrase, a wrong one, Cancel, Remember, a jump host with the same key, a new host and a changed host key |
| `panel` | Open Remote: hosts, folders, typing a path, recent places |
| `cli` | Requests of `kiri host:/path` |
| `folder` | The sidebar: reading, create, rename, find, the palette, a lost connection. The answer to the notice of a Markdown preview belongs to one file. The state of a folder on the screen: "Reading…", the reason of a failure, and its rows |
| `links` | Symbolic links in a folder on the host: the badge, in the folder, out of it with Open and Cancel, a broken link, a link to a folder, a save, and links by name |
| `folder-restore` | A restored folder window does not connect by itself. Then its subfolders open again: at most 8 reads at a time, a refused and a deleted subfolder, a lost connection, Cancel, and the setting Reopen subfolders off |
| `sudo` | Open and save with sudo, a wrong password, Cancel |
| `log` | The last 10 MB, new lines, rotation, Load Whole File, Follow File, a lost connection, the private copy |
| `password` | Passwords and one-time codes. It needs a launch of its own |
| `quit` | Quit with unsaved text on a host. It needs a launch of its own |

| Flag | Effect |
|---|---|
| `-KiriRemoteFolder <folder>` | The folder of `scripts/test-sshd.sh`. Kiri then uses only the configuration in it |
| `-KiriRemoteStage <stage>` | Runs one stage |
| `-KiriRemoteSSH <program>` | Starts this program in place of ssh |
| `-KiriRemoteShow <state>` | Shows one state for a picture and prints the number of its window: `hosts`, `panel`, `signin`, `hostkey`, `folder`, `sudo`, `refused`, `idle` or `log` |

### `-KiriAboutTest`

- Kiri ▸ About Kiri is the first item of its menu. It opens one window, also when you select it again.
- The own items of Kiri in this menu are in their order and have their keys. Quit Kiri is last.
- The window shows the version and is as tall as its content.
- The two links open the website and the issues on GitHub. The test reads the addresses and does not start the browser.
- Send Feedback… opens the feedback form and closes the window. Escape closes the window.

For a picture, use `-KiriShowAbout YES`.

### `-KiriHelpTest`

- The app does not read the articles at launch.
- Help ▸ Kiri Help is the first item of its menu. The app has all articles, and each command in them exists.
- Typing finds an article and Return opens it. Its page shows the keys that Kiri has now. A link opens another article.
- The button of an article runs its command in the document window. It says so when the command is off for the file.
- A search is counted one time: with the article, or without one when it is given up. An email address and a path are not counted. A test launch sends nothing.
- Escape clears the search and then closes the window.
- The palette: `?` lists all articles. Without `?`, articles are below the other rows and the search is not counted.
- The search of the Help menu finds and opens an article.

For a picture, use `-KiriShowHelp <article>`, or `-KiriShowHelp YES` for the window without an article.

### Pictures of the help articles

`scripts/help/shots.sh [article …]` makes `docs/help/images/<article>.webp` from the Debug build. It makes the sample files and starts one app for each picture. The app stays in the background, shows no alert and saves no preference. The screen must be unlocked. The script needs `cwebp` and ImageMagick (`brew install webp imagemagick`). `HelpShots.swift` reads these flags:

| Flag | Effect |
|---|---|
| `-KiriHelpShots <folder>` | Writes `<article>.png` in this folder, 2 pixels for a point, and quits |
| `-KiriHelpShot <article>` | The article. Some articles have a state that no other flag reaches |
| `-KiriHelpShotWait <seconds>` | How long the state needs. 3 seconds is the minimum |
| `-KiriHelpShotSize <width>x<height>` | The size of the document window. The default is 720x460 |
| `-KiriHelpShotCut "<x> <y> <width> <height>"` | The part to keep, in points from the top left. A negative y counts from the bottom |
| `-KiriHelpShotLog <path>` | The log that `logs`, `remote-logs` and `remote-login` open |

With `-KiriShowHelp <article>`, the picture is of the help window.

The parts of Settings (`default-app`, `text-size`, `privacy`) have fixed positions in the script. After you change the panes Files, Editor or General, look at these pictures.

### `-KiriFeedbackTest`

- Help ▸ Discuss Kiri on GitHub opens the page of the discussion. The test reads the address and does not start the browser.
- Help ▸ Send Feedback… opens the window. The screenshot of the document window is not empty, and it is off until you turn it on.
- ⌘Return sends only when there is text. A click makes the screenshot larger. Escape and Cancel close the window.
- With an email address, the form does not say that the feedback is anonymous. An address with a mistake is not sent.
- A test launch never sends anything.

For a picture, use `-KiriShowFeedback general|crash|missing` with `-KiriFeedbackText <text>`, `-KiriFeedbackEmail <address>`, `-KiriFeedbackScreenshotOn YES`, `-KiriFeedbackPreview YES`, `-KiriFeedbackThanks YES` or `-KiriFeedbackShot <path>`.

### `-KiriFeedbackAskTest`

The test gives Kiri two days of use, and then opens files. It waits less than 20 s.

- The question shows a moment after a file opens on the third day. The keyboard stays in the text.
- Escape closes the question, also over a picture. The first typed character closes it. A different tab takes it along.
- It does not show over unsaved changes, find, the palette or a `kiri -w` document. The next file that opens tries again.
- It never shows two times, and never after feedback was sent.
- Answer… opens the feedback window with the question as its title.
- The test writes none of the three preferences.

For a picture, use `-KiriShowFeedbackAsk YES`.

### `-KiriWhatsNewTest`

Give it a notes file, for example `docs/release-notes/1.0.0.md`, and no document. With a document there is no first-run hint, and without the notes there is nothing to show. Checks then fail.

```sh
Kiri.app/Contents/MacOS/Kiri -KiriShowWhatsNew <notes file> -KiriWhatsNewTest YES -ApplePersistenceIgnoreState YES
```

- The first tab shows the notice in place of the first-run hint, with Close and the "Don't show after updates" box. Other tabs do not show it.
- Escape closes it. Help ▸ What's New in Kiri shows it again. The first typed character ends it.
- A document from `kiri -w`.

### `-KiriSidebarRowsTest`

The test makes its own folders in the temporary folder: one with 5,000 files, and one with 100 subfolders of 20 files. It is not part of `-KiriBehaviorTest`.

- **The checks count rows.** `SidebarProbe` counts the rows that SwiftUI makes or draws again. An open folder makes only the rows near the visible area. ↓ draws two rows. Find, Home and End make only the rows near their path.
- All 5,000 files have a git mark. When the marks go and come back, only the rows near the visible area are drawn.
- The list scrolls to the match of find, also in a closed folder, and each time to the first and the last row.
- 200,000 changed folders, in 10 batches: the open folder shows its new file and the main thread reads no folder. Batches that come while the main thread is busy are followed in one round.
- **The times are information.** The lines with `SELFTEST INFO` show the longest block of the main thread, and separately the time to read and sort the folder. They do not fail the test. Use a Release build with `KIRI_SELFTEST` for them.
- SwiftUI draws only a visible window. Thus the test puts its windows above all others. They are almost transparent and ignore the pointer. If the screen is locked, the test skips its checks.

### `-KiriPerfTest`

It measures the cost of typing, scrolling and the find bar on the open file.

### `-KiriRelaunchTest`

These tests need two launches, one for each phase.

| Phases | Check |
|---|---|
| `crash`, then `recover` | Unsaved documents return after `kill -9` |
| `pdf-crash` or `pdf-quit` (with a PDF that contains "apple"), then `pdf-recover` | Unsaved marks and drawings on a PDF, and the text of an open note, return after `kill -9`, and after a quit |
| `frame-set`, then `frame-check` | The window keeps its frame |
| `restore-quit`, then `restore-check` | A window that was open returns one time |
| `tabs-quit` (three files), then `tabs-check` | The window returns with its three tabs in order, and the same tab in front |
| `split-quit` (three files), then `split-check` | A split window returns with the same sides, keyboard and edge |
| `position-quit` (three files of 400 lines or more), then `position-check` | The tabs return at their scroll positions, also a tab that did not show |
| `folder-quit`, then `folder-check` | A folder window returns with its open subfolders. The test uses its own folder in the temporary folder |
| `empty-check` | With nothing to restore, Kiri starts with one empty document |

The phases that start with `session-` check a quit with All tabs, and the launch after it. They use the files in `-KiriSessionFolder <folder>`:

| Phases | Check |
|---|---|
| `session-keep-quit`, then `session-keep-check` | Two windows with unsaved files, untitled text and piped text return without a question: the text, the order, the front tab, the language and the caret |
| `session-event-quit`, then `session-event-check` | The same, with the Apple event that macOS sends |
| `session-direct-quit`, then `session-direct-check` | A direct `terminate` loses no text |
| `session-lost-quit`, then `session-lost-check` | macOS has no record of the windows. The safety list returns the text, and does not open a file of another app |
| `session-unreadable-quit`, then `session-unreadable-check` two times (the second time with `-KiriSessionReadable YES`), then `session-unreadable-end` | A recovery copy that Kiri cannot read stays on the list, without an alert or a tab. When it is readable again, its text returns one time. Also after `session-unreadable-crash`, with `kill -9` |
| `session-files-quit`, then `session-changed-check` | The files changed between the launches. The text returns, and Save asks |
| `session-files-quit`, then `session-deleted-check` | The files are gone. The text returns, and Save makes the files again |
| `session-files-quit`, then `session-open-check` | Kiri starts with a file. The session returns, and the file is in front |
| `session-ask-quit`, then `session-ask-check` | What still asks, and Cancel |
| `session-slow-quit`, then `session-slow-check` | The panel, its Cancel, and that Kiri does not write a current copy again |
| `session-long-quit`, then `session-long-check` | A text that Kiri writes off the main thread |
| `session-format-quit`, then `session-format-check` | Text and line endings that Format Document changed return unsaved, also with a quit immediately after it. A format that was undone leaves the file saved |
| `session-last-quit`, `session-last-check`, and the same for `nothing` | The other two choices ask, and do not return the text |
| `session-settings` | The choice, the change from the old switch, and what macOS gets |
| `session-host-quit`, then `session-host-check` (with `-KiriRemoteFolder`) | Files on the test host return without a connection. A file opened with sudo asks |

`scripts/test-session.sh <path of Kiri.app> [case …]` runs all pairs of this section, up to four at a time. Each case has its own copy of the app with a different bundle identifier and name. The script deletes the copies and their data at the end. `KEEP=1` keeps the logs. The host case uses `scripts/test-sshd.sh`.

These tests need the restoration of AppKit, so run them **without** `-ApplePersistenceIgnoreState YES`. For this reason they run only in a copy of the app with a different bundle identifier and name. The saved state of that copy is separate from your Kiri.

Not covered: a logout, a restart and a shutdown of the Mac. They send the same Apple event as `session-event-quit`.

### More flags

The code has more flags for pictures and for debugging, such as `-KiriPalette <text>`, `-KiriWindowSize <width>x<height>` and `-KiriStatusShow <item>:hover`. A comment in the code describes each one. To list them:

```sh
grep -rn 'forKey: "Kiri' App/Kiri
```

## Launch time

`-KiriLaunchTiming YES` prints the time to the first window. Compare a Release build of `main` with a Release build of your branch, over many runs. See the launch rule in [App/AGENTS.md](../App/AGENTS.md#launch-time).

## Fake logs

Two scripts make logs to test the viewer for large files. They need Python 3.9 or later and no packages.

```sh
scripts/fake-log.py | kiri -                 # a live stream; --cpu and --rate set the speed
scripts/fake-log.py -o /tmp/app.log          # append to a file, to follow it
scripts/fake-logfile.py /tmp/huge.log -s 10G # one large file; --span sets the time range
```

Both have `-f logcat|server|nginx|json|syslog` and `--help`.
