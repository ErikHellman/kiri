# KiriKit

A Swift package (tools 6.2, macOS 26) with the logic of the app. It is separate so that it can have tests without the app. It has no default actor.

| Module | Content | Platform |
|---|---|---|
| `KiriKit` | The Honey design system, the text model, find, fuzzy matching, layout arithmetic, large files, archives, git blame and changes, multi-line edits, CSV tables | macOS and Linux |
| `KiriSyntax` | Tree-sitter highlighting. The grammars are linked only on macOS | macOS |
| `KiriMarkdown` | The HTML of the Markdown preview (with swift-markdown), front matter, the page's own `preview.css` and `preview.js` in `Page/` (compiled into the program), and copies of `mermaid.min.js` and `purify.min.js` in `Web/` | macOS and Linux |

- Put logic here, with tests, if it can be tested without a window. Do not put it in `App/`.
- `KiriKit` and `KiriMarkdown` use only Foundation. Put SwiftUI and AppKit code in `#if canImport(SwiftUI)`. Put calls that exist only in Darwin in `#if canImport(Darwin)`, with a branch for Glibc.
- To read a resource after the launch, use `ResourceBundle.find`, not `Bundle.module`. `Bundle.module` stops the app if the user moved or deleted it while it runs.

## Documentation

Update `ARCHITECTURE.md` and the root `README.md` in the same pull request as the code. The table in the root `AGENTS.md` says which change needs which file. In this folder, check these most often:

- a new, renamed or removed file (section 2 of `ARCHITECTURE.md` lists the files of KiriKit);
- a changed limit (section 18);
- a new language (the list in `README.md` and in `docs/FEATURES.md`).

## Tests

- The tests use Swift Testing (`import Testing`, `@Test`, `#expect`).
- `swift test` runs all suites on macOS. On Linux it runs all suites except `KiriSyntaxTests`.
- A speed test uses `timeLimit(_:)` (`TimeLimit.swift`) for its limit. This gives the slower machines of CI three times as long.
- A speed test of work that takes a second or more measures `processorTime(of:)` (`KiriKitTests/TimeLimit.swift`), not the clock on the wall. All tests run at the same time, and the clock also counts the time that the work waits for a processor.
- Tests may force unwrap (`Tests/.swiftlint.yml`).
- Add each new test file to the table in `docs/TESTING.md`.

## Generated and copied files

- `scripts/themes/make-themes.py` generates `Sources/KiriKit/HoneyThemes.swift` and `scripts/themes/themes.json`. Change the script and run it again. Do not edit the output.
- `Sources/KiriSyntax/Queries/<id>/*.scm` are copies from the pinned grammars. Their licenses are in `Queries/LICENSES.txt`, which also names the queries that Kiri changed. SwiftLint ignores them.

## Adding a Tree-sitter language

1. **`Package.swift`:** add the grammar to `grammars`, pinned to an exact release. Then run `scripts/packages.sh update` on a Mac and commit both `Package.resolved` files.
2. **`Sources/KiriKit/Language.swift`:** add the `Language` (id, name, extensions, comment) and its place in `Language.all`. Add its icon in `FileIcon.swift`.
3. **`Sources/KiriSyntax/SyntaxEngine.swift`:** add the id to `supportedIDs` and the grammar to the switch. Copy `Queries/<id>/highlights.scm` from the grammar, and add its license to `LICENSES.txt`. Languages can share a grammar and a query (`queries:`, as Terraform, OpenTofu and HCL do).
4. **Tests:** add a sample with its expected spans to `KiriSyntaxTests/SyntaxTests.swift`, and the detection of the file name to `KiriKitTests/DocumentModelTests.swift`.
5. **Documentation:** add the language to the lists in `README.md` and `docs/FEATURES.md`.

Without a Mac, you can check a query on Linux. Compile the `parser.c` (and `scanner.c`) of the grammar into a shared library with gcc. Load it with py-tree-sitter and run the query.
