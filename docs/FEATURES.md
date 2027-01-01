# Features

This file describes how each feature of Kiri behaves. The [README](../README.md) has the short list and the keyboard shortcuts. [DESIGN.md](DESIGN.md) describes how the features look. [ARCHITECTURE.md](../ARCHITECTURE.md) describes how they work in the code.

The keys in this file are the default keys. You can change them in Settings ▸ Shortcuts.

- [Launch](#launch)
- [Files, encodings and saving](#files-encodings-and-saving)
- [Tabs and windows](#tabs-and-windows)
- [Side by side](#side-by-side)
- [Folder sidebar](#folder-sidebar)
- [Files on a host (SSH)](#files-on-a-host-ssh)
- [Editing](#editing)
- [Ask AI](#ask-ai)
- [Folding](#folding)
- [Syntax highlighting](#syntax-highlighting)
- [Find and replace](#find-and-replace)
- [Command palette, language picker and Go to Line](#command-palette-language-picker-and-go-to-line)
- [Help](#help)
- [Git blame](#git-blame)
- [Git changes](#git-changes)
- [Git branch](#git-branch)
- [Markdown preview](#markdown-preview)
- [HTML preview](#html-preview)
- [CSV files as a table](#csv-files-as-a-table)
- [Calendars, mails and RTF](#calendars-mails-and-rtf)
- [Hex view](#hex-view)
- [Programs and libraries](#programs-and-libraries)
- [Large files and live logs](#large-files-and-live-logs)
- [Pictures, videos, sounds and archives](#pictures-videos-sounds-and-archives)
- [Fonts and certificates](#fonts-and-certificates)
- [Office and iWork documents](#office-and-iwork-documents)
- [PDFs](#pdfs)
- [Print](#print)
- [Zoom](#zoom)
- [Status bar](#status-bar)
- [Themes and animations](#themes-and-animations)
- [Settings](#settings)
- [Updates, feedback and privacy](#updates-feedback-and-privacy)

## Launch

- Kiri shows its first window after about half a second on a MacBook Pro with M1 Max. `-KiriLaunchTiming YES` measures this.
- All tabs come back after you quit, also with unsaved text and in all windows. Settings ▸ Files ▸ Reopen at launch has three choices:
  - **All tabs** (the default): quitting does not ask about unsaved changes. The next launch opens each window with its tabs, the unsaved text, the selected language and the position in the text. The setting of macOS for windows has no effect on this.
  - **Last file or folder:** Kiri opens the last folder or file that it showed. This occurs only when you start Kiri without a file: from the Dock, from Finder, or with `kiri` alone. For a folder, the file that was in front opens too. If the file or folder is gone, Kiri shows an empty editor. Quitting asks about unsaved changes.
  - **Nothing:** Kiri starts with an empty editor. Quitting asks about unsaved changes.
- If you start Kiri with a file, the tabs of the last session also come back. The file that you open is in front.
- If a file changed while Kiri was closed, your unsaved text comes back, and Save asks before it overwrites the file. If the file is gone, your unsaved text also comes back, and Save makes the file again.
- The undo steps do not come back. Input that goes on (`kiri -` with a command that still runs) and files that `kiri -w` waits for do not come back.
- A folder comes back with its open subfolders. See [Folder sidebar](#folder-sidebar).
- An empty untitled document shows a hint with these lines: Open a file, Open a folder, Everything else (the command palette), and Install the kiri command (until it is installed). Below them are the five most recent files and folders. Each line is a button. The hint goes away when you type.

## Files, encodings and saving

- Kiri opens all text files: plain text, Markdown, JSON, YAML, TOML, XML, CSV, logs and source code.
- It detects the encoding: UTF-8, UTF-16 or UTF-32 (with or without BOM), or Windows Latin 1. It detects the line endings: LF, CRLF or CR. A save keeps both. You can change them in the status bar or in the Format menu.
- **Only a save changes the file.** Use ⌘S, the Save button, or File ▸ Save As….
- The Save button is a small glass circle when there is nothing to save. It becomes an amber Save pill when the document has unsaved changes. The tab then shows a dot.
- When you close a tab or a window, Kiri asks about unsaved changes.
- When you quit, Kiri keeps the unsaved text for the next launch and does not ask ([Reopen at launch](#launch) is All tabs). If this takes more than half a second, a small panel shows the progress and has a Cancel button. Kiri still asks about text that it cannot keep: a file that you opened with sudo, a PDF or the bytes of a file above 50 MB, a file that `kiri -w` waits for, and a document whose recovery copy failed.
- Five seconds after an edit, Kiri writes a recovery copy to `~/Library/Autosave Information`. For a text of 50 MB or more, it writes one at most every 30 seconds. It never writes one beside your file. After a crash or a quit, the next launch opens the document with its unsaved changes. A save, a revert or a close deletes the copy.
- File ▸ Revert to Saved goes back to the content of the file.
- If another program changes the file (for example git or a formatter), Kiri loads the new content when the document has no unsaved changes. If it has unsaved changes, Save asks before it overwrites the file.
- File ▸ Open Recent has the last five files and folders. A folder opens in a folder window.
- When you open a file again, also after a restart, Kiri shows the same selection and the same top line. Kiri keeps this for the 500 files that you used last. It stores a hash of each path, not the path.
- **Drag and drop:** files that you drop on a Kiri window open as tabs of that window, in the same order. A folder opens in its own window. Kiri does not have to be the active app. Text that you drop goes into the document.

## Tabs and windows

- Documents open as tabs in one window. The tabs are Kiri's own, not the window tabs of macOS. Thus a file that opens never makes a window, and window managers (AeroSpace, yabai, Rectangle) have nothing to move.
- In full screen, the tabs and the buttons of the top bar stay visible above the editor.
- The empty part of the top bar works as a title bar. Drag it to move the window. Double-click it to zoom the window, or to do what you selected in System Settings ▸ Desktop & Dock: Fill, Zoom, Minimize or Do Nothing.
- Each tab keeps its own selection, scroll position and find bar.
- Drag a tab out of the strip to give it its own window. Drag it onto the strip of another window to move it there. Window ▸ Move Tab to New Window and Window ▸ Merge All Windows do the same.
- The selected tab shows its full name. The other names become shorter in the middle ("Greet….swift"). If the tabs do not fit, the strip scrolls, and a menu at its end lists all tabs.
- The tooltip of a tab is the path of its file. Files with the same name also show their folder ("index.ts · api").

## Side by side

A window can show two tabs next to each other, under one tab strip.

- View ▸ Split Editor (⌘\\) shows the tab that you used before beside this one. ⌘\\ again closes the split. If the window has only one tab, Go to File opens, and you select a file.
- **Open to the Side** shows a file or a tab on the other side. You can use:
  - ⌥-click on a file in the sidebar or on a tab;
  - ⌥↩ in the sidebar or in the palette;
  - the first item in the context menu of a sidebar file or a tab;
  - a drag of a tab, or of a file from Finder, onto the left or right side of the editors. A file that you drop in the middle opens as a normal tab.
- The side with the keyboard has a thin accent edge. The top bar, the window title and the menus apply to that side. To move to the other side, click it, click its tab, or press ⌥⌘← or ⌥⌘→.
- ⌘W, ⌘1–⌘9 and ⌃⇥ act on the side with the keyboard. ⌃⇥ does not stop at the tab on the other side.
- Drag the gap between the sides to change their widths. Double-click it to make them equal.
- View ▸ Swap Sides and Window ▸ Move Tab to Other Side change the order.
- View ▸ Preview to the Side (⌥⌃⌘P) shows the text of a Markdown, HTML, SVG, CSV, calendar, mail or RTF file with its preview beside it. The preview follows your typing. While only the preview shows, a button beside the Text / Preview switch does the same. Click it again to show only the text.
- The text of a Markdown file and the preview beside it scroll together. Scroll either side, and the other side follows. To scroll them separately, turn off View ▸ Sync Scrolling.
- If the window is too narrow, it becomes wider. A split window is split again at the next launch.

## Folder sidebar

Open a folder with `kiri <folder>` or File ▸ Open Folder…. Its files show in a sidebar beside the editor.

**From Finder and the Dock**

- Right-click a folder in Finder and select Open in Kiri. The folder opens in its own window, and Kiri comes to the front. If you select more than one folder, each folder gets a window.
- If Kiri is not running, it starts and shows only the folder. It does not open the last file or folder again.
- You can also drop a folder on the Kiri icon in the Dock.
- Open in Kiri is a macOS service. After you install or update Kiri, it can take a few seconds until Finder shows it. To turn it off, use System Settings ▸ Keyboard ▸ Keyboard Shortcuts… ▸ Services.
- Finder stays the default app for folders.

**Preview tab**

- A click on a file, or Space, shows the file in the preview tab. The title of this tab is slanted. The next file that you click replaces it, so you can look through a folder with only one tab. These files do not go into Open Recent.
- To keep the tab, edit or save the file, double-click its row or its tab, or press Return on its row.
- A click on a file that is already open selects its tab.

**Rows**

- Each file has an icon for its type, in the color of its language. Folders are amber.
- The name of an open file is bold. The name of the file in the preview tab is also slanted. A file with unsaved changes has an amber dot.
- In a git repository, a file that differs from the last commit has a color and a letter. See [Git changes](#git-changes).
- The context menu has Open in New Window, Reveal in Finder, Copy Path and Copy Relative Path. A file also has Open to the Side and Rename…. A folder and the empty area have New File….
- You type a new name in the row itself. Return accepts the name and Escape cancels. Kiri refuses a name that exists. The tab of a renamed file changes with it.

**Symbolic links**

- An arrow on the icon marks a symbolic link. The help tag of the row says where the link goes. A broken link has a red cross, and its name is gray.
- Kiri opens the real file. The tab has the name of that file, a save keeps the link, and a file never has two tabs.
- If the real file is in the open folder or in a subfolder, it opens immediately. If it is in any other place, Kiri shows its full path and asks first. If the file is already open, Kiri selects its tab and does not ask.
- A link to a folder in the open folder shows that folder in the sidebar. For a folder in any other place, Kiri asks, and then opens it in a new window.
- For a broken link, and for links that go in a circle, Kiri shows a message.
- The same rule applies to the command palette, Open…, a drop, links in a preview and the `kiri` command. Without an open folder, the folder of the link counts. For example, `kiri ~/.zshrc` asks if the real file is in `~/dotfiles`.
- Kiri does not ask if only a folder above the file is a link, as in `/tmp`.
- Rename…, Copy Path and Reveal in Finder act on the link itself.

**Keyboard**

- If you open a folder together with a file, the keyboard is in the editor. If you open only a folder, the keyboard is in the sidebar.
- ⌘F in the sidebar finds a file or folder by its name, anywhere in the folder. It also looks in closed folders and opens them for a match.
- ⌘G and ⇧⌘G (or ↓ and ↑) go to the next and the previous match. Return keeps the keyboard on the match. Escape goes back to the row where you started.
- The sidebar has its own search text. It is not the text of the editor's find bar.

**Open subfolders**

- When you open a folder again, the subfolders that were open in its sidebar open too. This applies after a relaunch, and with Open Recent, Open Folder…, Open in Kiri, Open Remote… and `kiri <folder>`.
- The top of the folder shows first. The subfolders open immediately after it.
- If a subfolder is in a closed folder, it opens when you open that folder.
- Kiri ignores a subfolder that was deleted or renamed.
- If a folder is open in two windows, each window has its own open subfolders. Kiri remembers the last change in either window.
- Kiri remembers up to 100 open subfolders for each folder, for the 50 folders that you used last.
- To turn this off, use Settings ▸ Files ▸ Reopen subfolders. Folders then open with only their top level, and Kiri deletes the list of open subfolders.

**Changes and width**

- The sidebar shows files that Finder, git, a build or another editor creates, renames or deletes.
- Drag the edge to change the width (180 to 400 pt). Double-click the edge for the default width (230 pt). Kiri remembers the width. In a narrow window the sidebar becomes narrower, so that the editor keeps its space.

## Files on a host (SSH)

Kiri opens files and folders on another computer that you can reach with `ssh`. The host needs only OpenSSH with SFTP, as Linux and macOS have it. Kiri installs nothing there.

**Opening**

- File ▸ Open Remote… (⌥⌘O) opens a panel. It lists the places that you used last and the hosts in `~/.ssh/config`. Select a host to look through its folders, or type `host:/path`. A file opens as a tab, and a folder opens in its own window with a sidebar.
- In a terminal on your Mac: `kiri myhost:/etc/hosts`, `kiri me@myhost:~/site`, or `kiri myhost:/var/log/syslog:120` for a line.
- The tab shows the name of the host. Tabs of this Mac and of hosts can share a window.
- A path that does not exist opens as an empty file. The first save creates it.
- Only text files open from a host. For other files, such as pictures, PDFs, archives and programs, Kiri shows a message. The hex view is not available.
- Git blame, git changes and the git branch are not available for files on a host.

**Signing in**

- Kiri uses the `ssh` of macOS, with your configuration, your keys and your agent.
- If the host needs a password, the passphrase of a key or a one-time code, Kiri asks in a sheet. **Remember in my Keychain** keeps a password or a passphrase. Without it, Kiri forgets them when it quits. Kiri never keeps a one-time code. It also does not keep the answer to the last try that ssh permits (usually the third), because another key can give access after it.
- Kiri shows the fingerprint of a host that is new to your Mac, and connects only if you accept it. If the key of a known host changed, Kiri does not connect.

**Saving**

- ⌘S sends the text to the host. The file keeps its owner, its permissions and its links. A connection that breaks during a save does not damage the file.
- Text that you type while Kiri sends a save is not part of that save. It stays unsaved until you press ⌘S again.
- If the file changed on the host since you opened it, Kiri asks before it overwrites the file. When you return to Kiri, it loads a changed file again if you have no unsaved changes.
- If the connection is lost, your text stays. Save again when the host is available.
- Unsaved text survives a crash and a quit, as for a file on your Mac.

**sudo**

- If the host does not let you read or write a file, Kiri offers **Open with sudo** or **Save with sudo**. This applies to that file only. The tab then also shows "sudo".
- Kiri asks for your sudo password if the host needs it. It writes no recovery copy of a file that you opened with sudo, so quitting asks about its unsaved changes.

**Folders**

- The sidebar works as for a folder on your Mac: the preview tab, find, New File… and Rename…. Reveal in Finder is not available.
- ⌘K finds the files of the folder by name.
- [Symbolic links](#folder-sidebar) have the same badge and the same rule as on your Mac. The host says where a link goes.
- After a restart, a folder window comes back without a connection. When you select Connect, the folder shows, and then the subfolders that were open open again.
- If the host refuses to show a subfolder, that subfolder stays closed. Open it to see the reason. If the connection is lost or you cancel the sign-in, the subfolders open after the next successful connection.
- Kiri does not see changes on the host immediately. It reads the open folders again when you return to Kiri, or with the button at the top of the sidebar. If you use the button and the host is not available, a message tells you why, and the rows stay.

**Logs**

- A file of 50 MB or more opens read-only and shows its last 10 MB. Kiri follows new lines, also after the log rotates. The line numbers count from the start of the part that shows.
- **Load Whole File** in the status bar copies the complete file to your Mac, with its progress and Cancel. Kiri then continues to follow it.
- View ▸ Follow File does the same for a smaller file. Select it again to edit the file.
- If the connection is lost, the text stays, and the status bar has Try Again.
- The copy on your Mac is private. Kiri deletes it when you close the tab.

**After a restart**

- The tabs and folders of a host come back, but Kiri does not connect and asks no password. Select a tab or press Connect to load it. A file that was open with sudo opens without it.

## Editing

- The editor has line numbers, a current-line highlight and optional line wrapping.
- View ▸ Show Line Numbers, or the switch in Settings ▸ Editor, hides the line numbers in all windows and in the viewer for large files. The marks for git changes and the arrows for folding stay. The offsets of the hex view and the line numbers of a CSV table also stay. The command has no key. You can set one in Settings ▸ Shortcuts.
- When wrapped text gets another width, the line at the top stays at the top.
- View ▸ Text Direction sets the side where the lines start, for text in Hebrew, Arabic, Persian or Urdu:
  - **Automatic** is the default. In plain text and Markdown, each line follows its first letter. Digits and punctuation do not count. In all other languages, each line goes from left to right.
  - **Left to Right** and **Right to Left** apply to all lines of the file, in any language.
  - With Wrap Lines off, lines start at the left edge. With Right to Left, they start at the right edge, and the editor shows that edge first.
  - Kiri keeps the choice with the position in the file, and does not change the file. The command palette also has the three choices. They have no keys.
  - The line numbers, the sidebar and the tabs stay on the left.
  - Large files that open read-only and printed text follow the same rules.
- In plain text and Markdown, Hebrew and Arabic letters use the system font.
- Tab types one level of indentation: a tab, or the spaces to the next level. If the selection holds a whole line or more than one line, Tab indents these lines.
- ⇧Tab removes one level from each selected line: one tab, or up to that number of spaces.
- Shift Right (⌘]) and Shift Left (⌘[) do the same for each selected line, wherever the caret is.
- ⌥Tab always types a tab character.
- Toggle Comment (⌘/) uses the comment style of the language. It is off for formats without comments, such as plain text, JSON and CSV.

**Lists and quotes in Markdown**

- Return at the end of an item starts the next item. This works for bullets (`-`, `*`, `+`), numbers (`1.`, `1)`), tasks and quotes (`>`), and for lists in quotes. A new task is open. A number goes up by one. If all items have the same number, it stays the same.
- Return in the middle of an item moves the rest of its text to a new item.
- Return on an item without text ends the list. If the item is nested, it goes one level out. Return on an empty quote line ends the quote.
- Tab on an item without text nests it in the item above. ⇧Tab moves it out again. If there is no item above to nest in, Tab does nothing. In an item with text, both keys work as in other files.
- Backspace directly after a marker removes the marker.
- If you paste a web address on selected text, the text becomes a link. If the selected text is itself an address, the new address replaces it.
- ⌥Return always types only a line break. ⇧Return does the same as Return.
- In a fenced code block, these keys work as in other files. In a very long file, Kiri looks for code blocks only for lines in the first 262,144 characters.
- With several carets, each caret uses its own list.
- Kiri does not change the numbers of the items below. The preview shows the correct numbers.
- Settings ▸ Editor ▸ Smart Markdown turns all of this off.

**Bold and italic in Markdown**

Format ▸ Bold (⌘B) writes `**` and Format ▸ Italic (⌘I) writes `*`. The commands are on only for a Markdown text that shows and that you can edit. They do not depend on Smart Markdown.

- With a selection, the marks go around it, and the text stays selected. Spaces at its ends stay outside the marks.
- Without a selection, the marks go around the word of the caret. In no word, the key writes both marks with the caret between them, and the same key removes them again.
- If the text is already bold or italic, the key removes the marks. This also works for a part of a longer bold text: the marks of the whole bold text go. `__` and `_` are marks too. Each key removes only its own marks, so ⌘I changes `***both***` to `**both**`.
- With a selection over several lines, each line gets its own marks after its bullet, number, `>` or `#`. In a table, each cell does. Empty lines stay as they are. If only some of the lines are bold, the others also become bold.
- If a selection holds only a part of some marked text, the new marks go around all of it, because marks cannot cross.
- Nothing changes in a code block, in code in a line, in a tag and in the address of a link. A link to a note (`[[Note]]`) gets the marks around it.
- One press is one undo. With several carets, each caret changes its own word or selection.

**Headings in Markdown**

- The `#`, `##` and `###` headings are larger than the text. The `#` marks have the size of their heading.
- Smaller headings, and headings with a line of `===` or `---` below them, are bold and have the size of the text.
- In a very long file (more than 1,048,576 characters, or 5,000 lines or more with Wrap Lines off), all text has one size.
- Print uses one size for all text of a Markdown file that prints as text.
- Settings ▸ Editor ▸ Larger Markdown headings turns this off.

**Indentation**

Kiri uses the first of these that gives an answer:

1. The indentation that you select in the status bar. It applies to this tab until you close it.
2. `.editorconfig` files: `indent_style`, `indent_size` and `tab_width`. Kiri reads the file in the folder of the document and in the folders above it, up to a file with `root = true`. It does not do this for files on a host.
3. The first indented lines of the text. If at least half of them start with a tab, the file uses tabs. If not, Kiri uses the most common step from one line to a deeper line.
4. The usual style of the language, for example 4 spaces for Swift and Python, 2 spaces for JSON, YAML and JavaScript, and tabs for Go and Makefiles.
5. Settings ▸ Editor ▸ Indentation.

A level has at most 8 spaces. A new selection does not change the text that is there.

**Format Document**

Format ▸ Format Document (⌥⌘J) lays out JSON (also with comments, and JSON5), YAML, TOML, XML (also SVG and property lists) and Markdown. It formats the selection, or the whole text if nothing is selected.

- Only the layout changes: spaces, line breaks, and a comma after the last item where the format permits it. Keys, their order, numbers, texts and comments stay letter for letter. If the folder uses Prettier, the quotes in YAML also follow it.
- The change is one undo step, and the caret stays at its letter.
- If the text has an error, it does not change. A notice says what is wrong, with the line and the column. "Go There" puts the caret there. The notice goes with the next edit.
- In plain text, Kiri formats a text that starts as JSON or XML, and sets the language.

Kiri reads the rules when you use the command. The first of these that gives an answer counts:

1. For the indentation: what you select in the status bar.
2. The nearest Prettier configuration in the folder of the file or above it: `tabWidth`, `useTabs`, `printWidth`, `endOfLine`, `bracketSpacing`, `singleQuote`, `trailingComma`, `proseWrap` and `overrides`. The layout is then the layout of Prettier. A configuration in JavaScript, TypeScript or TOML, or in a package, is not read. Kiri then uses the layout of Prettier with its usual values, and takes the indentation from the next sources.
3. `.editorconfig`: the indentation, `max_line_length`, `insert_final_newline` and `end_of_line`.
4. The indentation of the text, then 2 spaces. A line has at most 80 columns.

A new document in a window with a folder uses the rules of that folder. A file on a host has no folder rules.

| Format | Layout |
|---|---|
| JSON | One member on each line. A list stays on one line if it fits. With Prettier, a short object can stay on one line. |
| YAML | A list under a name stays indented, or not indented, as in the file. |
| TOML | `name = value` without indentation. A list that does not fit gets one item on each line. |
| XML | One element on each line. An element that contains text does not change, because spaces can be a part of the text. |
| Markdown | Paragraphs, list items and quotes get lines of the maximum length. See below. |

In Markdown, only line breaks and spaces between words change:

- Kiri fills the lines of a paragraph up to `max_line_length` of `.editorconfig`. It joins short lines and breaks long lines. The text of a list item stays under its first word, and each line of a quote gets its `>`.
- `proseWrap` of Prettier goes before that. `always` fills the lines up to `printWidth`, `never` makes one line of each paragraph, and `preserve` keeps the lines.
- Without `max_line_length` and `proseWrap`, the text stays as it is, and a notice says so. `max_line_length = off` also keeps the lines.
- These stay as they are: headings, code, tables, HTML, front matter, math, the addresses of reference links, and rows of pictures.
- A link, a picture, inline code or a tag is never broken. It can thus be longer than the line.
- A line break that shows stays: two spaces, a `\` or a `<br>` at the end of the line. The line breaks between Chinese, Japanese or Thai letters also stay, because these have no spaces between words.
- A block after `<!-- prettier-ignore -->` stays, and also all blocks between `<!-- prettier-ignore-start -->` and `<!-- prettier-ignore-end -->`.
- With a selection, Kiri formats each paragraph that has a part of the selection.

Kiri does not format these, and says so: JSON Lines, YAML templates with `{{ }}`, YAML with `?` keys, a data file with a `prettier-ignore` comment, and a text of more than 32 MB.

**Multi-line editing**

- ⌃⇧↑ and ⌃⇧↓ (Edit ▸ Add Caret Above, Add Caret Below) add a caret in the same column on the line above or below. The opposite key removes the last caret.
- ⌃⇧-click adds a caret at any position, or removes it.
- These actions then apply at every caret: type, delete, move, select, copy, paste, Tab, ⇧Tab, Shift Left, Shift Right, Toggle Comment and the case changes. One undo removes a run of typing at all carets.
- If the text on the clipboard has as many lines as there are carets, each caret gets one line.
- ⌃⌘M (Edit ▸ Multi-Line Editing) turns the mode on. In this mode ⇧↑ and ⇧↓ also add carets.
- To go back to one caret, press Esc or ⌃⌘M, or click "Multi-line · 4 lines" in the status bar.

**Expand and shrink the selection**

- ⌃⌘→ (Edit ▸ Expand Selection) selects the word at the caret. Each more press selects the smallest part around the selection that is larger, up to the whole file.
- ⌃⌘← (Edit ▸ Shrink Selection) goes back the same way, one step for each press. The last step is the caret where it was.

| Format | The steps |
|---|---|
| Markdown | Word, sentence, paragraph, list item, list (or quote, code block, table), section, each outer section, document |
| Plain text, logs | Word, sentence, paragraph, document. A line, if no empty line is near |
| Code | Word, then each larger part of the code: for example the argument, the call, the statement, the body, the function, the type, the file |
| JSON, YAML, Terraform, OpenTofu, HCL | Word, value, key with its value, all entries, the object or list with its brackets, each outer level, document |
| Comments in code | Word, sentence, comment, then the code around it |
| Strings in code | Word, the text in the quotes, the text with the quotes, then the code around it |
| TOML, INI | Word, the text in quotes or brackets, line, the indented block, section, document |
| XML | Word, the text in quotes or brackets, line, the content of the element, the element with its tags, each outer element, document |
| Other formats, such as Ruby and Makefiles, and files that are too large for the syntax tree (10 MB) | Word, the text in quotes or brackets, line, the indented block, the block with the line above it, document |

- The text in quotes or brackets is one step before the text with them. In Markdown this includes the text and the address of a link, and inline code.
- In a file without a syntax tree, quotes, brackets, blocks, sections and elements are steps only if they end less than about 1 million characters from the selection.
- Line comments (`//`, `#`) directly one below the other are one comment. A sentence can go over more than one of these lines. An empty comment line, a tag such as `@param` and a list item end it.
- Where a file has a syntax error, the line is also a step.
- Shrink Selection does nothing after you select text by hand. After an edit, or a new selection by mouse or key, Expand Selection starts again from there.
- A sentence ends at `.`, `!`, `?` or `…` before a space, but not before a small letter. Thus "e.g. this" is in one sentence, and "Mr. Smith" is in two.
- The view does not scroll. A selection that ends in folded lines opens them.
- The commands are off with two or more carets, while an input method composes a character, and in a tab without a text editor, such as a preview, a PDF or the large-file viewer.

## Ask AI

Edit ▸ Ask AI… (⌥⌘K) changes text in the way that you describe, or writes new text.

1. Select text, or select nothing to ask about the whole document.
2. Write what to do, such as "correct the spelling" or "make this a table". Return sends it.
3. Kiri shows the change: the lines that go and the lines that come, with the changed words marked. Accept makes the change, Discard keeps the text, and Ask Again goes back to the prompt.

- **The document does not change before Accept.** Accept is one undo step, and it selects the new text.
- With a selection, the model gets only the selected text. The prompt says what it gets, and who answers.
- For the whole document, Kiri decides if the answer replaces the document or is new text for the top, the caret or the end. A menu in the review changes the place.
- Escape stops a request, and closes the prompt or the review. If you edit the document during a request, the request stops.
- An answer that is cut, empty or too long gives a message, and never a part of a change.
- Ask AI works in each text that you can edit, also in a file on a host. It is not available for a file opened with sudo, in a preview or in a viewer.

**The first time,** Kiri asks before it uses a model. If Apple's model is available, Turn On selects it. If not, the notice says why, and Open Settings shows the choices. Not now or Escape turns the feature off: the command then goes from the menus and the palette. Settings ▸ AI brings it back.

| Settings ▸ AI | Who answers |
|---|---|
| Off | Nobody. The command is not in the menus |
| Apple's model | The model of Apple Intelligence on this Mac. The text stays on the Mac. You can select it only when macOS says that it is available. If it is not, the row says why: the Mac cannot run it, Apple Intelligence is off, or the model still downloads |
| My server | Any server with an OpenAI compatible API, such as llama.cpp, Ollama, LM Studio or a service on the internet |

**Apple's model** reads and writes a limited length together, and macOS decides this limit. A longer text gives a message. Its safety filter can refuse a text, and Kiri then says so.

**My server:**

- The address can be short (`macmini:8080`). Kiri adds `http://` for a local name and `https://` for others, and `/v1`.
- Kiri lists the models of the server.
- The API key is optional. It is in the Keychain, and belongs to one server: another address does not get it.
- Test sends a short request, and says if the model can use tools.
- macOS refuses `http://` to a server on the internet. On the local network it works, and Kiri warns if an API key goes over it.
- If the server does not answer, Kiri says so. It never asks another model in its place.
- Without an open folder, Kiri sends the server the request, the text that it is about, and nothing more.

**My server and a folder:** if the window has a folder of your Mac in its sidebar, the model can also search its files, read them and propose changes in them. An example is "rename this function everywhere". The prompt names the folder, and shows what the model does.

- Each file with a change opens as a tab, one after the other, with the same review ("File 2 of 3"). Accept and Discard go to the next file. Discard All leaves this file and all that follow.
- An accepted change is an edit that is not saved. It has its own undo step in its file.
- The model cannot make, delete, rename or save files, and it cannot start programs.
- The model cannot see hidden files such as `.env`, files that git ignores, files over 1 MB, files that are not text, and files outside of the folder. In a git repository, Kiri needs git for this: without it, the model sees only the open document.
- The model gets open files as they are in Kiri, also when they are not saved.
- Kiri sends the server the names of the document and the folder, and the names and the text of the files that the model asks for.
- One request can use at most 60 tools and change at most 20 files.
- It needs a model that can use tools. Test says if yours can. With other models, and with files or folders on a host, Ask AI works on the open document only.

## Folding

In a data file, Kiri can hide the lines of an object, a list, a key, a section or an element. The first line stays, with "⋯" at its end. If the last line only closes the part, for example `}` or `</dict>`, it stays too.

| Format | What folds |
|---|---|
| JSON | Objects and arrays |
| YAML | A key or a list item with deeper lines below it, block texts |
| TOML, INI | A section up to the next one. In TOML also arrays of more than one line |
| XML, property lists | Elements and comments of more than one line |
| Terraform, OpenTofu, HCL | Blocks, objects and lists |

- Move the pointer over the line numbers, or over the left edge if they are hidden, to see the arrows. A folded line always shows its arrow. Click the arrow or "⋯" to fold or to open.
- Fold (⌥⌘[) folds the smallest part around the caret. Press it again to fold the part around that. Unfold (⌥⌘]) opens the line of the caret.
- Fold All (⌥⇧⌘[) folds all parts, but not one that contains all the others: the outer `{ }` of a JSON file stays open. Unfold All (⌥⇧⌘]) opens all. The four commands are in the View menu.
- Folding does not change the text, and there is nothing to save or to undo. Copy and Select All include the hidden lines.
- The arrow keys pass over hidden lines. Find, Go to Line, undo and an edit open the part that they go to.
- Kiri does not keep the folded parts when a file closes or loads again.
- The commands are off for other formats, and for texts of more than 10,000 lines or 1,000,000 characters. In a larger text, folding would make typing slow. A text that grows above the limit opens all folded parts.

## Syntax highlighting

- Tree-sitter colors Swift, JSON, YAML, Markdown, JavaScript, TypeScript, TSX, Python, shell, HTML, CSS, Go, Rust, Java, Kotlin, C#, C, C++, Zig, Terraform, OpenTofu and HCL.
- Terraform is `.tf`, `.tfvars`, `.tfbackend`, `.tftest.hcl` and its other `.tf….hcl` files, `.terraformrc` and `.terraform.lock.hcl`. OpenTofu is `.tofu`, `.tofutest.hcl` and `.tofurc`. All other `.hcl` files (Terragrunt, Packer) and `.nomad` are HCL. State files (`.tfstate`) are JSON.
- A small built-in lexer colors other formats, for example TOML, INI, XML, CSV, SQL, Ruby, Objective-C, Makefile, Dockerfile, patches and diffs, PowerShell, batch files, calendars and mails. It also colors files larger than 10 MB.
- Kiri colors the visible text first, and the rest when you pause. In a text of more than about one million characters it colors only the visible part, so large files stay fast. In a file of more than 10 MB, the colors are simpler: strings, numbers, line comments and common keywords.

## Find and replace

- The find bar (⌘F, or ⌥⌘F with replace) floats over the top of the editor. The text does not move down.
- Matches highlight while you type, with a count ("3 of 12").
- Options: match case, and regular expressions (ICU syntax, `$1` in the replacement).
- Replace and Replace All are one undo step each. In a very long text, Replace All works in the background, and the find bar shows “Replacing…”. If you change the text before it is ready, it replaces nothing.
- The search text is the shared find text of macOS. If you press ⌘E in another app, Kiri uses that text.
- Kiri searches long files in the background.

## Command palette, language picker and Go to Line

**Command palette** (⌘K)

- One field finds a file in the folder of the window, another tab, a recent file or folder, or a command. Type some of its letters: "grsw" finds Greeter.swift and "tc" finds Toggle Comment. The matching letters are marked.
- The palette reads its commands from the menu bar. Each command shows its menu and its key.
- Without text, it lists the other tabs, then the recent files, then the commands.
- ↑ and ↓ select a row. Return opens the file or runs the command. Esc or ⌘K closes the palette.
- `>` shows only commands. `:` goes to a line. `?` shows only articles of the [help](#help). Without `?`, up to three articles show below the files and commands, if they are a good match.
- When you select a theme, light or dark, or a language, the window shows it immediately. Return keeps it. Esc or another row restores the previous one.
- Kiri reads the files of the folder in the background, up to 20,000 files. It ignores `.git`, `node_modules`, build folders and similar folders.

**Language picker** (⌃⌘L, or the language in the status bar)

- It shows only the languages. You can search by name, file extension or file name: "rs" finds Rust, "yml" finds YAML and "Gemfile" finds Ruby.
- ↑ and ↓ show the language in the document. Return keeps it. Esc restores the previous one.

**Go to Line** (⌘L)

- This is the palette with a colon in the field. `:42` shows line 42 while you type. `:42:7` also sets the column. Return keeps the position. Esc goes back.
- In a PDF it is **Go to Page**: `:5` shows page 5.

## Help

Help ▸ Kiri Help opens a window with short articles about all features.

- **Search:** type what you want to do, such as "save as root" or "multiple cursors". You can also type a key, such as "cmd+w". ↑ and ↓ select an article and Return opens it. A typing mistake is no problem.
- If no article is a good match, the window shows the nearest ones and a button for the feedback form.
- The articles show the keys that Kiri has now, also after you change a key.
- Most articles have a picture.
- Many articles have a button that runs the command. A command for a document acts on the last document window.
- Esc clears the search. If the search is empty, Esc closes the window.
- The palette also finds articles: type `?` first. The search field of the Help menu finds them too.
- Kiri has all articles in the app. It needs no internet connection for them.
- With usage analytics on, Kiri sends what you type in this search. See [Updates, feedback and privacy](#updates-feedback-and-privacy).

## Git blame

Use the button in the top bar, View ▸ Git Blame, or ⌃⌘B. The file must be in a git repository.

- A column left of the line numbers shows who last changed each line: name and email. It applies to the current tab only.
- Rest the pointer on a name to see a card with the date, the hash and the full message of the commit. ⌥⌃⌘B (View ▸ Show Blame for Line) shows the card for the line of the caret. Escape closes it.
- Lines that you change show as not committed yet. Kiri runs git again when you stop typing and when you return to Kiri.
- Kiri runs git for blame only while the column shows. It uses an installed git: from Homebrew, or from Apple's developer tools.

## Git changes

View ▸ Git Changes is on by default. It marks the lines that differ from the last commit, to the right of the line numbers:

| Mark | Meaning |
|---|---|
| Green bar | Added lines |
| Amber bar with round ends | Changed lines |
| Red wedge between two lines | Deleted lines |

- The marks follow your typing, before you save.
- Click a mark, or press ⌥⌃⌘C (View ▸ Show Change), to see the committed lines below the change. **Revert** puts them back as one edit that you can undo.
- ⌃⌥↓ and ⌃⌥↑ go to the next and the previous change. View ▸ Revert Change reverts the change at the caret.
- Kiri reads the committed file when the file opens and when you return to Kiri. A file that git does not track has no marks.

**In the sidebar**

If the folder of the window is in a git repository, the sidebar shows which files differ from the last commit:

| Name and letter | Meaning |
|---|---|
| Amber, `M` | Changed |
| Green, `A` | Added: a new file that is part of the next commit |
| Green, `U` | Untracked: a new file that git does not know |
| Red, `!` | A conflict from a merge |

- The color for changed files is the accent color of the theme. Thus it is amber only in Honey.
- A folder has a small ring and the color of what is in it. If it contains different kinds, a conflict comes first, then a change, then a new file. A deleted file counts as a change of its folder.
- The marks follow a save, `git add`, a commit and a checkout, usually in less than two seconds. If the repository of the folder is above the folder of the window, some of them show when you return to Kiri.
- Ignored files have no mark. The files in a submodule have no marks, and neither do the files of a repository inside a folder that is not in a repository.
- View ▸ Git Changes turns these marks off together with the marks in the text.

## Git branch

The top bar shows the git branch of the file, for a file in a git repository.

- **A dot after the name** means that the repository has uncommitted changes: changed, staged or new files. Files that git ignores do not count. Text that you did not save does not count.
- The branch and the dot follow a commit, a checkout or a change in another program after a moment. In build and package folders, such as `node_modules`, Kiri sees a change when you return to Kiri.
- Without a branch, for example during a rebase, the top bar shows "Detached" and the commit.
- A long name loses its middle. The tooltip has the full name. A narrow window shows only the symbol and the dot.
- In a folder window without a file, it is the branch of the folder.
- A submodule counts as changed only if another commit of it is checked out.

## Markdown preview

Use the Text / Preview switch in the top bar, View ▸ Markdown Preview, or ⌃⌘P. To see the text and the preview at the same time, click the side-by-side button left of the switch, or press ⌥⌃⌘P.

- The preview uses the colors of the theme and the font of the interface.
- It supports GitHub's tables, task lists, strikethrough and alerts (`> [!NOTE]`). You can tick the boxes of a task list in the preview. This does not change the file.
- Code blocks have the same colors as in the editor, and a Copy button.
- Front matter shows as a table at the top: YAML between `---` lines, or TOML between `+++` lines.
- ```` ```mermaid ```` blocks become diagrams in the colors of the theme. Mermaid is part of the app. It loads only when a file has a diagram.
- When you switch, Kiri keeps your position in the file.
- A heading, a paragraph, a list, a quote, an alert or a table whose first letter is Hebrew or Arabic goes from right to left, with its bullets, boxes, border and columns. Code stays left to right. The values of front matter, mails and calendars do the same. View ▸ Text Direction does not change the preview.
- A file with about 500 quotes, lists or marks in one another is too deep for the preview. The preview then shows its text as it is in the file.
- Double-click a word in the preview of a Markdown file to go to it in the text. If only the preview shows, Kiri switches to the text first. Beside the preview, the text scrolls only if the word is not in sight.
  - The caret goes to the start of the word, and the text gets the keyboard.
  - In front matter, the caret goes to line 1. In HTML of the file, it goes to the block before it.
  - A double-click on a link, a button, a task box, a picture or a diagram does not do this.
- `[[Note]]` is a link to a note. See [Links to notes](#links-to-notes).
- Settings ▸ Editor ▸ Preview width sets the width of the column. Standard is easy to read. Wide uses 75% of the panel, and Full uses all of it. In a narrow panel, all three look the same. The setting also applies to calendars and mails.

**Links, pictures and safety**

- Links open in the browser. A link to a text file opens in Kiri. Kiri asks before a link opens another app, a file in another app, or a program.
- Pictures from the folder of the file load immediately.
- Pictures and media from the internet, or from outside the folder, do not load until you accept them in a notice at the top. The reason is that a server can see that you opened the file. Your answer is for this file only, until you quit Kiri. Settings ▸ General ▸ Privacy has the options Ask, Always Deny and Always Allow.
- The scripts in the file never run.

### Links to notes

In the preview, a name in double brackets is a link to the note with that name:

| Text | Link |
|---|---|
| `[[Note]]` | The file `Note.md` |
| `[[Note\|label]]` | The same, but the link shows "label" |
| `[[Note#Heading]]` | A heading in the note |
| `[[#Heading]]` | A heading in the same file |
| `[[Folder/Note]]`, `[[../Note]]` | A note in that folder |

- A click opens the note in a tab, on its preview. If the note is already open, Kiri shows its tab.
- The extension and the capitals are not necessary. A file of another type needs its full name, for example `[[Plan.pdf]]`. Kiri asks before another app opens it.
- Kiri looks beside the file first. In a folder window, it then looks in the whole folder, but never outside it. If more than one note has the name, a note at that place from the top of the folder wins, then the one nearest to the top.
- If there is no such note, a message shows for a few seconds above the preview. Kiri does not make the note.
- Kiri looks for a note only when you click. Thus the preview does not show that a note is missing.
- This works for files on a host too, while Kiri is connected to it.
- To show the brackets as text, write `\[[Note]]`. Code and `![[Note]]` also stay as you wrote them.

**SVG files** open as a picture, with the same switch to edit the XML text.

## HTML preview

An HTML file (`.html`, `.htm`, `.xhtml`) opens as text. Use the Text / Preview switch in the top bar, View ▸ HTML Preview, or ⌃⌘P to see the page. To see the text and the page at the same time, press ⌥⌃⌘P.

- WebKit of macOS draws the page, as in Safari. Kiri has no browser of its own.
- The page follows your typing, also before you save. It keeps its scroll position.
- The styles, pictures, fonts and frames in the folder of the file load immediately. They come from the disk, so save a changed stylesheet to see it. Then press ⌃⌘P two times, or right-click the page and select Reload.
- ⌘+ and ⌘− change the size of the page, together with the text size.
- The text and the page do not scroll together.
- **View ▸ Open in Browser** opens the file in your browser. The browser shows the saved file. You can set a key for this command in Settings ▸ Shortcuts.

**Scripts, links and safety**

- Until you accept the file, its scripts do not run, and nothing loads from the internet or from outside the folder. A notice at the top says what the page wants to do.
- **Accept** permits all of this for the file until you quit Kiri. **Deny** hides the notice.
- With Always Deny in Settings ▸ General ▸ Privacy, there is no notice and no script runs. Always Allow is only for pictures in the other previews. An HTML file always asks.
- After Accept, a script cannot read other files, and it cannot use local storage or cookies. For a page that needs these, or a local server, use a browser.
- Links open as in the Markdown preview: a web page in the browser, and another HTML file in Kiri. The page itself cannot go to another address.
- A file on a host, or a file that is not saved yet, has no folder on your Mac. The page shows without its other files.

## CSV files as a table

A CSV or TSV file opens as text. Use the Text / Table switch in the top bar, View ▸ Table Preview, or ⌃⌘P to see it as a table. The table is read-only. It never changes the file.

- The first row is the header and stays at the top.
- The column on the left shows the line of each row in the file, also after a sort.
- Kiri finds the separator: comma, semicolon, tab or `|`. The status bar shows it, and the number of rows. Its menu changes the separator, and has First Row Is Header. These choices stay while the tab is open.
- **Sort:** click a header to sort ascending, click again to sort descending, and click again for the order of the file. Numbers come before text in the ascending order. Empty cells are always last. Rows with equal cells keep their order.
- **Filter:** click the filter button at the right end of a header. The panel has these parts:
  - Sort A to Z and Sort Z to A.
  - One condition. For text: contains, does not contain, is, starts with, ends with. For numbers: =, ≠, <, ≤, >, ≥ and between. For both: is empty and is not empty. Text conditions ignore case and accents. Numbers use the decimal sign of the column.
  - A list of the values of the column, with a checkbox and the number of rows for each. The search field finds values. **All** and **None** change the values that the search shows. The list shows the first 1,000 values, and the search reaches all of them.
  - **Clear Filter**, for this column.
- Each change applies immediately. A row shows if it passes the filters of all columns. The value list of a column has the values of the rows that pass the filters of the other columns.
- While a filter is on, its button is filled. The status bar shows "499 of 1,204 rows" and **Clear Filters**.
- **Keyboard:** ⌥↓ goes from the rows to the filter buttons. ← and → select a button, and Space opens the panel. ↓ in the search field goes to the list, and Space changes a checkbox. Escape closes the panel.
- **Numbers** can have thousands separators, and a decimal point or a decimal comma. A column with only numbers aligns right. A cell always shows the exact text of the file.
- A cell or a header whose first letter is Hebrew or Arabic aligns right. The columns keep their order.
- Each row has one line. A cell with line breaks shows its first line and "…". The tooltip has the full text.
- Drag the edge of a header to change the width of a column. Double-click the edge to fit the cells.
- Select rows with a click, ⇧-click, ⌘-click, a drag, or the arrow keys. ⌘C copies them with tabs between the cells, for a spreadsheet. Rows that a filter hides are not selected and not copied. A right-click has Copy Row and Copy Cell.
- When you switch, Kiri keeps your position in the file. The sort and the filters stay until you close the tab, or change the header row or the separator. Kiri does not store them.
- Find, Go to Line and commands that edit go to the text.
- Rows with too few or too many cells show too. If a quote never closes, Kiri shows it as plain text, and a notice names its line.
- A file of 50 MB or more has no table.

## Calendars, mails and RTF

These files are text. The Text / Preview switch, the View menu and ⌃⌘P show them as a person reads them. The preview is read-only.

- **Calendars** (`.ics`) open as text. The preview shows each event with its day, time, place, people, reminders and description. It shows the times in the time zone of your Mac, and says in words how an event repeats. The first 2,000 events show.
- **Mails** (`.eml`) open as text. The preview shows the subject, the people, the date, the message and the names of the attachments. The scripts of a mail never run. Pictures from the internet do not load until you accept them, as in the Markdown preview. The reason is that a server can see that you read the mail.
- **RTF** opens as a preview, with its fonts, colors and tables. Switch to Text to change the RTF code. RTF that ends with a zero byte, as some programs write it, also opens, and a save keeps the byte.

## Hex view

View ▸ Hex (⌃⌘X) shows the bytes of a file: their offset, their value in hex, and the same bytes as text. ⌃⌘X again goes back. A file that Kiri cannot show in another way opens in hex.

- It works for all files on this Mac, of any size. Kiri reads only the part on the screen.
- If the file has unsaved changes, Kiri asks to save them first.
- Move with the arrow keys, Page Up and Page Down. Tab goes between the hex values and the text. Select with ⇧ or a drag. ⌘C copies in the form of the column that has the keyboard.
- **Find** (⌘F) finds text, or bytes in hex, such as `FF D8 FF`. **Go to Offset** (⌘L) takes a number, or hex with `0x`.
- **To change bytes**, use View ▸ Enable Hex Editing… and read the warning. Then type hex digits, or text in the text column. New bytes replace old bytes, so the file keeps its length. Changed bytes have a mark. Undo works, and only a save changes the file.

## Programs and libraries

A program or a library shows a list of its symbols: functions and data. The Symbols / Hex switch in the top bar shows its bytes.

- **Formats:** Mach-O (macOS and iOS), ELF (Linux, and `.so` of Android), PE (Windows `.exe` and `.dll`), object files, and static libraries (`.a`, `.lib`).
- The top shows the type, the processor and the libraries that the file needs. If the file has code for more than one processor, you can select one.
- Filter by name, and by exported, imported or internal symbols. Click a header to sort. Names from Swift and C++ show in readable form.
- Double-click a symbol to see its bytes in hex. ⌘C copies the names of the selected symbols.
- Many programs have no internal symbols. Kiri then says so. On Windows they are in a separate `.pdb` file, which Kiri does not read.
- Kiri only reads the file. It never runs or loads it.

## Large files and live logs

- For a file of 50 MB or more, Kiri asks: **Edit** or **Open Read-Only**.
- **Edit** reads the whole file into the editor. This works for files of up to 250 MB, up to 500 MB on a Mac with 16 GB of memory, and up to 1 GB with 32 GB. The memory that Kiri uses is about four times the size of the file.
  - You can type while Kiri saves the file.
  - Previews, git blame and the marks for git changes are off. The colors are the simpler ones for files of more than 10 MB.
- **Open Read-Only** is best for logs and for a quick look. The viewer reads only the lines on the screen. Thus a file of many GB opens immediately and scrolls smoothly. To change the file after all, click **Edit** in the status bar.

In the read-only viewer:

- The status bar shows the size. Kiri counts the lines in the background.
- Long lines wrap at the edge of the window, or scroll sideways when View ▸ Wrap Lines is off, as in the editor. The viewer shows the first 10,000 bytes of a longer line.
- Find searches the whole file on all processor cores, with match case and regular expressions. **Only matching lines** shows only the lines with a match, as `grep` does.
- You can use Go to Line, select text and copy text as in the editor.
- Kiri follows a file that grows. If you are at the end, you stay at the end, as with `tail -f`. If the file becomes shorter or a log rotates, the viewer starts again.
- Output that continues, such as `adb logcat | kiri -`, opens in the same viewer and is followed live.

## Pictures, videos, sounds and archives

These files open read-only in place of the editor. Kiri uses the first bytes of a file to find its type, not its name. A binary file of another type opens in the [hex view](#hex-view).

- **Pictures** (JPEG, PNG, GIF, WebP, HEIC, TIFF, AVIF, BMP and other formats of macOS) open at their actual size, or smaller to fit. Animated GIF, PNG and WebP files play.
- **Videos and sounds** (MPEG-4, QuickTime, MPEG and other formats of macOS) play in the system's player. The player loads only when a video opens, so the launch stays fast.
- **Sounds** play in the same player: MP3, AAC, M4A, WAV, AIFF, FLAC, CAF, Ogg (Vorbis, Opus and FLAC), AC-3, AU and other formats of macOS. WMA does not play and opens in hex.
- **MIDI files** (`.mid`) play with the instruments of macOS. Kiri shows the title, the length, the tempo and the tracks. Space plays and pauses. ← and → go 5 seconds back and forward.
- **Archives** (zip, also `.jar`, `.apk` and similar; tar; tar.gz; 7z; installer packages, `.pkg`) show their files as a tree. Each file shows its unpacked size, and each folder shows its total. Kiri does not unpack anything.

## Fonts and certificates

These files open read-only.

- **Fonts** (TrueType, OpenType, collections, WOFF and WOFF2) show a sample text in six sizes, the version, the designer and the license, and all characters. Click a character to see its name and code in the status bar. ⌘C copies it. If the file has more than one font, a menu selects one. Kiri does not install the font.
- **Certificates** (`.cer`, `.crt`, `.der`) show whose they are, who issued them, their dates, their key and their SHA-256 and SHA-1 fingerprints. A certificate in PEM form is text and opens in the editor.
- **Provisioning profiles** (`.provisionprofile`, `.mobileprovision`) show the app, the team, the dates, the number of devices, the entitlements and the certificates.
- Kiri shows what a certificate says. It does not check whether you can trust it.

## Office and iWork documents

Documents of Word, Excel, PowerPoint, Pages, Numbers and Keynote open read-only, in place of the editor. macOS Quick Look draws them, as in Finder. You do not need the app that made them.

- **Formats:** `.docx`, `.docm`, `.dotx`, `.dotm`, `.doc`, `.dot`, `.xlsx`, `.xlsm`, `.xltx`, `.xltm`, `.xls`, `.xlt`, `.pptx`, `.pptm`, `.ppsx`, `.ppsm`, `.potx`, `.potm`, `.ppt`, `.pps`, `.pot`, `.pages`, `.numbers` and `.key`. A text file with such a name opens as text.
- The status bar shows the app and the size ("Word · 38 KB").
- ⌘+, ⌘− and ⌘0, a pinch, or ⌘ and a scroll zoom a document. Slides zoom only with a pinch.
- A document with a password asks for it. Kiri does not get the password.
- When another program changes the file, Kiri shows it again. Slides stay at their place. Other documents go to the top.
- A web link opens in the browser. In an iWork file from before 2013, links do not work.
- A document that is damaged, or from Word 95, Excel 95 or older, shows a message. "Open in …" opens it in its own app, if you have one.
- Finder shows Kiri in Open With for these documents. Kiri does not become the default app.

macOS does not show all of some files. A line above the document then says what is missing, with "Open in …" if you have another app for the file:

- **Excel** (`.xlsx` and similar): rows after 4,096, columns after IV, and charts.
- **Old Excel** (`.xls`, `.xlt`): Kiri cannot check these files. The line always says that rows, charts and pictures can be missing.
- **Word** (`.docx` and similar): charts.

Other limits of Quick Look:

- The pages are white in all themes.
- You cannot select or copy text, and find does not open.
- Links to a file or to a mail address do nothing.
- The layout can be different from the app that made the document. A Word document shows without page breaks.
- An iWork document that is a folder (a package) does not open as a document.
- If a document is damaged in a way that Kiri does not see, Quick Look shows only its icon.

## PDFs

A PDF opens in place of the editor. You cannot change its text, but you can mark it, and add notes and text boxes. The pages are one below the other, as wide as the window, and white in all themes.

- The status bar shows the current page ("PDF · Page 3 of 12 · 2.4 MB"). ⌘L goes to a page.
- You can select and copy text, unless the file does not permit it.
- Find looks through all pages in the background, with match case, regular expressions and whole words. If a PDF has no text, for example a scan, the find bar shows "No text to find".
- A link in the file goes to its page. A web link opens in the browser. A link to a file or an app asks first. Scripts, programs, forms to send and print commands in a PDF never run.
- Form fields of the file show, but you cannot change them.
- A PDF with a password asks for it. Kiri never keeps the password.
- A PDF opens at the page and the zoom where you left it. It stays there when another program changes the file.
- Finder shows Kiri in Open With for PDFs. Kiri does not become the default app.

### Marks, notes and text boxes

The tools are in the Format menu and in the annotation bar. The button in the top bar and View ▸ Annotation Bar open the bar.

**Marks on the text**

Highlight (⌃⌘H), Underline (⌃⌘U) and Strikethrough are also in the menu of a right click on selected text.

- With text selected, a tool marks this text. Without a selection, the tool stays on and marks the text that you drag over.
- A mark can have a note. Select the mark and use Note. The mark then shows a small sign, and a click on it opens the note.

**Notes** (⌃⌘N)

- Turn on Note and click on the page. A card opens next to the icon, and you can type immediately. Escape or a click beside the card closes it. A click on the icon opens it again.
- An empty note disappears.
- The card also shows who wrote the note of another app, and the replies to it.

**Text boxes** (⌃⌘T)

- Turn on Text Box and click where the text starts, or drag to set the width. The text shows in its place, in Helvetica. The annotation bar has six sizes, from 10 to 36 points.
- The lines break at the same words while you type, after that, and in other apps.
- An empty text box disappears.
- Click a text box to select it, and click it again (or press Return) to change its text. Drag the handle on its left or right side to change its width.

**Pen** (⌃⌘I)

- Turn on Pen and draw on the page. The pen stays on until you turn it off or press Escape. A click makes a dot.
- The annotation bar has three widths: thin, medium and thick. Kiri uses the last one again.
- Kiri makes the line smooth while you draw. The line does not change when you release the mouse button.
- A line stays on the page where it starts. The part outside the page is cut.
- Each line is one annotation and one step for Undo. Click near a line to select it. Then you can move it, or change its color or its width.
- You can scroll and zoom while the pen is on.
- Kiri does not use the pressure of a pen or a trackpad.

**All annotations**

- There are five colors. Kiri uses the last one again for the next annotation.
- Click an annotation to select it, also one that another app made. Then select another color, or press ⌫ to delete it. You cannot change the color where Kiri could lose a part of the look, for example of a stamp, a transparent shape or a drawing with pressure. A deleted note takes the replies to it along.
- Drag a note, a text box or a drawing to move it, or use the arrow keys (with ⇧, ten times as far). It cannot leave its page. You cannot move the few from other apps that would get another shape in the file. You also cannot change their color, or the text of such a text box.
- Undo of a new color brings back the old color. A highlight or a shape of another app can then look a little different in the file, for example with rounder ends.
- In a few PDFs, an annotation of another app has no stored look, and each app draws it in its own way. When you change such an annotation, or delete it and use Undo, macOS stores a look for it. This look can be without a part, for example the line of a text box to a place on the page.
- Kiri does not change text that has a look that it cannot keep, for example a bold word or a border. A card says this. You can move and delete such notes and text boxes. A text box with a line to a place on the page can only be deleted.
- In a PDF that Kiri does not annotate, you can still open and read the notes.
- Escape first releases the selected annotation. Then it closes the bar and turns the tool off.
- Undo and Redo work for each change. A mark over several pages is one step, and so is all that you type in one note or text box until you close it. While you type, ⌘Z works on the text.
- The status bar shows the number of annotations ("PDF · Page 3 of 12 · 4 annotations · 2.4 MB").

### Saving a PDF

- Only a save changes the file, as for text. Kiri writes standard PDF annotations, so other apps show them. It does not write your name into them.
- Links, form values, notes, the outline and the annotations of other apps stay in the file.
- Kiri writes a new file and checks it first. If the new file is not correct, Kiri shows a message and your file does not change.
- ⌘S also saves the text that you are typing. You can continue to type.
- Unsaved annotations survive a crash, for a PDF of up to 50 MB. This includes text that you were typing.
- If another program changes the file, unsaved annotations stay, and the next save asks. Revert does not replace unsaved annotations with a file that is empty or is not a PDF.

Kiri does not annotate these PDFs. The annotation bar shows the reason.

| PDF | Reason |
|---|---|
| Signed | A change makes the signature invalid. **Annotate a Copy** opens a copy that is not saved yet and has no valid signature |
| Encrypted, also if it opens without a password | A save could remove the encryption |
| Its author does not permit annotations | Kiri respects this |
| Larger than 256 MB | Kiri does not keep it in memory |

## Print

File ▸ Print… (⌘P) prints what the front tab shows. The print window is the one of macOS. It shows the pages before they print, and has the printer, the paper, the direction of the paper, the scale, the pages, and Save as PDF. The paper is white and has the colors of the light theme, also when Kiri is dark.

- **Text and code:** with the syntax colors, in the font of the editor at 9 pt. Each page has the name of the file and the number of the page at the top. A long line wraps at the margin. Folded parts print too. The line numbers print if View ▸ Show Line Numbers is on. Each line starts at the same side as in the editor.
- **Previews** of Markdown, HTML, SVG, calendars, mails and RTF: the page as it shows, also with the tasks that you ticked in it. Code wraps. Mermaid diagrams print whole and at their own size, also if you zoomed them. A picture or a diagram stays on one page if it fits. A wide table breaks its lines, so that all of its columns are on the paper. A table row can continue on the next page. The size of the text in the editor changes nothing on the paper of a Markdown preview. An HTML file uses its own styles for print, and prints no background colors, as in a browser.
- **The preview beside the text:** the side that has the keyboard prints.
- **PDFs** print page by page, with their marks, notes, text boxes and drawings, also those that you did not save yet. A page keeps its size. A page that is larger than the paper becomes smaller, and a wide page is turned on tall paper. If the author of the PDF does not permit it, Print… is off.
- **Pictures** print on one page, at their own size or smaller. The paper starts wide for a wide picture.

Print… is off for a CSV table, Office and iWork documents, videos, sounds, archives, programs, fonts, certificates, the hex view, and texts of 50 MB or more. The text of a CSV file prints. Kiri cannot print only the selected text.

If you gave ⌘P to another command in Settings ▸ Shortcuts, that command keeps it, and Print… has no key.

## Zoom

Pinch on the trackpad, or scroll with ⌘.

- **Text** (the editor, a large file, the hex view, the lists of an archive and of a program, a preview, a font, a certificate, a CSV table): the text size changes in all windows, from 60% to 300%. ⌘+ and ⌘− change it in steps. ⌘0 restores it.
- **Pictures, videos and SVG pictures** zoom around the pointer. ⌘+, ⌘− and ⌘0 also work. Double-click to fit the picture again. Drag to move a zoomed picture.
- **PDFs** zoom around the pointer. ⌘+ and ⌘− also work, and ⌘0 shows the actual size. Double-click beside the text to fit the width again.
- **Mermaid diagrams** zoom separately from the page. Pinch or ⌘-scroll over the diagram, or use the buttons that appear when the pointer is on it. Drag or scroll to move a zoomed diagram. Double-click it, or click the percentage, to restore it. If the diagram has the keyboard (Tab), use +, −, 0 and the arrow keys.

## Status bar

The status bar floats over the bottom of the text.

- It shows the language, the position of the caret, the indentation, the encoding and the line endings.
- Click the language for the language picker. Click the position for Go to Line. The indentation, the encoding and the line endings are menus.
- In the hex view it shows the offset, the number of selected bytes, and whether typing changes the bytes.
- For a CSV table it shows the language, the separator (a menu), the number of rows, and Clear Filters while a filter is on.
- A selection shows its length ("Ln 12, Sel 5").
- The bar fades to about one third while you type or scroll. It returns after one second, or when the pointer comes near. It does not fade with Reduce Motion or Increase Contrast.

## Themes and animations

- Kiri has six color themes: Honey, Matcha, Sakura, Tide, Lavender and Graphite. Each theme has a light mode and a dark mode, and both have a high-contrast version. The Dock icon follows the theme.
- In Settings, point at a theme to see it in all windows. Click to keep it.
- A change of the theme, or between light and dark, fades over a quarter of a second.
- **Typing animations** (on by default): the caret glides, the current line moves smoothly, the matching bracket pulses, and new syntax colors fade in.
- Kiri follows Reduce Motion, Reduce Transparency and Increase Contrast. With Reduce Motion, items fade but do not move. Motion: Off turns off all animations.

## Settings

Settings (⌘,) has six panes. ⌘1 to ⌘6 and ⌃⇥ change the pane. The window keeps its size.

| Pane | Group | Settings |
|---|---|---|
| General (⌘1) | Updates | Automatic checks, What's new |
| | Privacy | Crash reports, usage analytics, pictures from elsewhere in previews, Send Feedback… |
| Appearance (⌘2) | Colors and font | Theme, light or dark, interface font |
| | Motion | Motion, typing animations |
| Editor (⌘3) | Text | Font, text size, wrap lines, show line numbers, indentation |
| | Markdown and previews | Smart Markdown, larger Markdown headings, preview width |
| Files (⌘4) | Reopen | Reopen at launch, reopen subfolders |
| | Default app | Which files Finder opens in Kiri. See [Default app](#default-app) |
| | Command line tool | The state of the `kiri` command, and Install… |
| Shortcuts (⌘5) | | See below |
| AI (⌘6) | | See below |

- **Interface font:** Nunito (the default) or System, the font of macOS. It changes all windows and the previews of Markdown, calendars and mails immediately. The text that you edit and the preview of an HTML file do not change.
- **Font:** the font of the text that you edit. You can use each installed monospaced font. The default is SF Mono.

**Shortcuts** lists all menu commands with their keys.

- Search by name, by menu or by key ("⌘K").
- Click a key, or press Return on its row, then press the new key. ⌫ removes the key, Return restores the default, and Escape cancels.
- Kiri refuses a key that types text and a key that macOS uses (⌘Q, ⌘Space). If another command has the key, Kiri asks first.
- A changed key has an amber outline and a reset arrow. Reset All… restores all defaults.
- The menus, the palette, the tooltips and Help ▸ Keyboard Shortcuts show the new keys immediately.

**AI** selects who answers [Ask AI](#ask-ai): Off, Apple's model or My server. For My server it has the address, the model, the API key and Test.

### Default app

Kiri never becomes the default app by itself. In Settings ▸ Files ▸ Default app, you select the files that a double-click in Finder opens in Kiri. The other apps stay in Open With.

| Group | Files |
|---|---|
| Text and Markdown | Plain text, Markdown, logs |
| Data files | CSV, JSON, YAML, XML, TOML, TSV, INI |
| Source code | C, C++, C#, CSS, diffs, Go, HCL, Java, JavaScript, JSX, Kotlin, Objective-C, OpenTofu, Python, Ruby, Rust, shell scripts, SQL, Swift, Terraform, Terraform variables, TSX, Zig |

- Each group shows the apps that open its files now.
- **Use Kiri** changes all files of the group. macOS can ask you about each type of file. If you select Keep, that type does not change, and Kiri tells you.
- **Choose…** shows each type of file with its app and its own button. Source code has only this list.
- **Undo** gives the files back to the apps that opened them before. macOS can ask again. There is no Undo for a type that you gave to Kiri in Finder, that had no app before, or whose app is gone.
- PDFs, pictures, videos, archives, Office documents and HTML are not in the groups. You can change their app in Finder: select a file, press ⌘I, and use Open with ▸ Change All….
- TypeScript (`.ts`) is not in the list. macOS uses this extension for a video format, so Kiri would open these videos too.
- If Kiri runs from its disk image, the buttons are off. Move Kiri to the Applications folder first.

## Updates, feedback and privacy

- Kiri checks for updates once a day. Kiri ▸ Check for Updates… checks immediately. Kiri verifies the signature of a new version and installs it when you quit.
- If you move or delete the app while Kiri runs, your files, previews and colors continue to work. New diagrams can show as text until you start Kiri again.
- After an update, the first editor shows what changed, one time. You can turn this off in the notice or in Settings ▸ General ▸ Updates. Help ▸ What's New in Kiri shows it again.
- Kiri ▸ About Kiri shows the version. Its buttons open the website, the issues on GitHub and the feedback form. You can select and copy the version.
- Help ▸ Send Feedback… sends a note. The note is anonymous, unless you add your email address to get an answer. It includes a screenshot only if you turn that on, and you see the screenshot first.
- Kiri asks "What is missing in Kiri?" one time, over the editor, on the third day that you open a file. Answer… opens the feedback form. Not now, Escape or an edit closes the question. Kiri does not ask if you already sent feedback with version 1.0.1 or later, or if crash reports and usage analytics are both off.
- Help ▸ Discuss Kiri on GitHub opens the public discussion "What is missing in Kiri?" in the browser. You need a GitHub account to write there.
- Anonymous crash reports and usage counts each have a switch in Settings ▸ General ▸ Privacy. They never contain file names, paths or the text of a file. The usage counts contain one text: what you type in the search of the help, in its window or after `?` in the palette. Kiri does not send it if it looks like an address, a path, a long number or a key. [Ask AI](#ask-ai) with your own server sends text to that server and to no other place. See [what Kiri collects](https://kiri.hellsoft.se/privacy.html).
