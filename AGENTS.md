# Kiri

A native macOS text editor for quick edits (SwiftUI and AppKit, TextKit 2, macOS 26).

Read these first:

- `ARCHITECTURE.md`: modules, main objects, data flows, threads, storage and limits.
- The AGENTS.md of the folder that you change: `App/`, `KiriKit/` and `site/` each have one.
- `docs/DESIGN.md` before you change UI.

## Keep the documentation up to date

**A pull request that changes the code also updates the documentation that describes it.** Do this in the same pull request, not later. Before you open the pull request, compare your diff with these files:

| File | Update it when you change |
|---|---|
| `ARCHITECTURE.md` | A module, a main type or a file that it names; a data flow or a diagram; a thread or a queue; stored data; a limit or a timing; a security rule; a dependency; CI or the release process |
| `README.md` (root) | A feature in its list, a keyboard shortcut, the `kiri` command, the build, the folder layout |
| `docs/FEATURES.md` | Any behavior that a user can see |
| `docs/help/` | Any behavior that an article of the help describes, or a new feature. See [Help articles](#help-articles) |
| `docs/DESIGN.md` | A color, a size, an animation, a component or a new UI pattern |
| `docs/TESTING.md` | A unit test file, a self-test or a `-Kiri…` flag |
| `docs/RELEASING.md` | The release process, a secret or an update setting |
| `site/privacy.html` | An analytics event, or any data that Kiri sends |
| `AGENTS.md` files | A rule or a convention of the repository |

- If the change makes nothing in `ARCHITECTURE.md` and `README.md` wrong or incomplete, do not edit them. Say in the pull request that you checked them.
- If you find an old mistake in a document, correct it.

### Help articles

`docs/help` has the articles of the help in the app (Help ▸ Kiri Help). **A pull request that changes a feature also changes its article. A new feature gets an article, or a part of one.** `HelpTests` checks the rules below.

- Each file is one article about one thing that a user wants to do. The name of the file is its id. `docs/help/README.md` lists all articles in their sections.
- The front matter has these keys:
  - `title`: the same text as the heading and the index.
  - `questions`: what a user asks, in the words of a user. At least two.
  - `phrases`: more words that find the article, with commas between them. At least five. Add the terms of other editors, such as "multi cursor". Do not repeat the title.
  - `command`: a `ShortcutCommand`. The article gets a button that runs it. Optional.
  - `related`: the ids of one to four other articles.
- The first paragraph is the answer. An article has at most 120 words and one picture (WebP, in `docs/help/images`).
- `scripts/help/shots.sh <article>` makes the picture of an article (`docs/help/images/<article>.webp`) from the Debug build and made-up files. Run it after you change what the picture shows, and look at the result. The words of the alt text count.
- Write `{save}` for the key of a command, never the key itself, because the user can change it. A command that has no key becomes its place in the menus.
- Each command of the menus is in at least one article.
- After you change `phrases` or `HelpSearch`, run `HelpTests`. The right article must be in the first three results for 90% of the questions in `HelpQuestions.swift`.

### How to write documentation

The readers are experienced software engineers. Many are not native English speakers. Write in Simplified Technical English:

- Use short sentences, with one idea in each sentence.
- Use the active voice and the present tense.
- Use one term for one thing, and the same term as the code.
- Use lists and tables for more than two parallel facts.
- Do not use idioms, jokes or long subordinate clauses.
- Describe the current state, not the history.

Comments in the code are plain prose that says what a thing is for and why.

## What builds where

| Code | Where it builds |
|---|---|
| `KiriKit` and `KiriMarkdown` (in `KiriKit/`) | macOS and Linux: `cd KiriKit && swift test` with Swift 6.2. The `linux` job in CI does the same |
| `KiriSyntax` (Tree-sitter) and `App/` | macOS 26 with Xcode 26. If you have no Mac, the `macos` job in CI is the build check |
| SwiftLint | Anywhere that its pinned image runs (the `lint` job in `.github/workflows/ci.yml`) |

## Changes

- Work on a branch and open a pull request to `main`. `main` accepts no direct pushes. The CI jobs `lint`, `linux` and `macos` must pass.
- `App/Package.resolved` and `KiriKit/Package.resolved` lock each Swift package to a commit. After you change a version in `App/project.yml` or `KiriKit/Package.swift`, run `scripts/packages.sh update` on a Mac and commit both files.
- Dependabot updates only the lockfile of KiriKit. Its pull requests fail the `macos` job until you update `App/Package.resolved` in the same way.
- A change that a user can see gets a self-test. See `App/AGENTS.md`.

## Concurrency

- **The app targets** (Kiri, KiriVideo) use the main actor by default (`SWIFT_DEFAULT_ACTOR_ISOLATION: MainActor` in `App/project.yml`). They need no `@MainActor`.
- **Work off the main thread** is marked `nonisolated`, or `@concurrent` for an async function. Examples: reading files and folders, the index and the search of large files, highlighting, find, archives, image decoding, the Markdown render. The types that this work receives and returns (tokens, results) are also `nonisolated`.
- **Callbacks** from AppKit or a queue (`@Sendable` closures, KVO) are not on the main actor. They keep `MainActor.assumeIsolated`.
- **Approachable concurrency stays off.** Thus a `nonisolated async` function runs off the main actor.
- **KiriKit** has no default actor. It is plain logic that also builds on Linux.

## Lint and warnings

- Warnings are errors in CI: in the Debug build, in the nightly Release builds of both editions and in the tests of KiriKit. To do the same on your machine:
  - `KIRI_WARNINGS_AS_ERRORS=YES scripts/build.sh`
  - `KIRI_WARNINGS_AS_ERRORS=YES swift test` in `KiriKit/`
  - `xcodebuild … KIRI_WARNINGS_AS_ERRORS=YES`. Here it must be a build setting argument, because `App/project.yml` sets it to NO.
- Run `swiftlint lint --strict` in the root folder before you push (`brew install swiftlint`). The rules are in `.swiftlint.yml`. CI uses the version that `.github/workflows/ci.yml` names. `KiriKit/Tests/.swiftlint.yml` permits force unwraps in tests.
- For a justified exception, use `// swiftlint:disable:next <rule> - <reason>`. Only the self-test files turn off a rule (force unwrapping) for the whole file.

## Periphery

`scripts/periphery.sh` finds unused code. It needs `brew install xcodegen periphery`. It builds the app and the tests of KiriKit in its own generated project (`App/periphery.yml`, `.periphery.yml`).

- Run it before you tag a release, after you remove or replace a feature, and after a large refactor. It is not in CI.
- It also lists code that is reached only by name at run time: `NSClassFromString`, `@objc` names in Info.plist, selectors, `$binding` uses. Search for a name with grep before you delete it.
- To keep such code, write `// periphery:ignore - <why>` or `// periphery:ignore:parameters <names> - <why>` above the declaration. The configuration keeps `@objc` declarations.

## Releases

Follow `docs/RELEASING.md`.

1. Write `docs/release-notes/<version>.md`. Include each change since the previous tag that a user can see, as one short bullet of one or two sentences.
2. Merge it to `main`.
3. Tag the merged commit.

The release workflow stops without the notes. The same text is the GitHub release, the update window of Sparkle and the What's new notice in Kiri. The app bundles the folders `docs/release-notes/` and `docs/help/`, so do not put other files in them.
