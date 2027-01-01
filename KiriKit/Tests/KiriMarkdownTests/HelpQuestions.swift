/// What people may type in the help, and the article that answers it. This
/// list was written before the search was tuned, so it is a fair test:
/// add to it, but do not change a question to make it pass.
enum HelpQuestions {
    /// `article: question; question`.
    static let answered = #"""
        start: getting started guide; first steps
        open-file: choose a file from disk; cmd+o (also start)
        palette: command palette; cmd shift p like vscode (also shortcuts)
        reopen: launch with a blank window; remember last session
        cli: subl command equivalent; pipe stdin into editor (also logs)
        finder: open directory from finder context menu; finder extension
        default-app: set as default editor; file association for txt
        save: write file :w; unsaved indicator
        print: print a document; print on paper; export as pdf; print preview
        recover: restore after power failure; revert file
        changed-outside: reload from disk; git pull changed my open file
        encoding: utf-16; dos to unix newlines
        large-files: huge json is slow; memory limit for big files
        logs: follow mode; stream stdout into a window
        tabs: tear off tab; cmd+w
        split: side by side; vertical split like vscode
        status-bar: what do the items in the footer mean; word count
        folder: open workspace; toggle explorer
        preview-tab: tab gets replaced when i click another file; pin a tab
        find-file: fuzzy file search (also palette); cmd+p go to file
        manage-files: new file in sidebar; reveal in finder
        symbolic-links: symlink; what is the arrow on the icon; broken link
        find: search and replace; highlight all occurrences
        regex: grep pattern in search box; $1 in replace
        go-to-line: cmd+g line number; goto offset
        move: jump word by word; shortcut for start of file
        select-more: expand selection like vscode; select the whole function; extend selection by syntax node; select everything between the brackets
        multi-caret: cmd+d select next occurrence; option click to add cursor
        indent: tabs vs spaces; reindent selection
        comment: toggle comment; block comment shortcut
        format: json beautifier; reformat document like prettier
        format-markdown: rewrap paragraph at 80 columns; max_line_length markdown not respected
        case: lowercase selection; title case
        ask-ai: translate selection; use chatgpt; connect ollama; summarize my text
        language: syntax coloring wrong; choose language mode
        wrap: soft wrap; line runs past the window edge
        line-numbers: hide line numbers; numbers in the left margin
        text-direction: rtl support; persian text is mirrored; hebrew lines start on the left
        fold: code folding; collapse all; expand json node
        git-changes: gutter markers; show uncommitted edits
        git-revert: discard hunk; undo my edit to this block since commit
        git-sidebar: file names in orange; untracked files
        git-blame: gitlens; last commit for this line
        git-branch: current branch name; detached head
        remote-open: open file over sftp; remote ssh like vscode
        remote-login: ssh password prompt; private key authentication
        remote-save: sudo save; upload changes to server
        remote-logs: tail -f on server; monitor production log
        markdown: live preview; render md file; double click preview to edit source
        markdown-more: mermaid; yaml front matter
        wiki-links: obsidian links; double square brackets
        html: preview web page; open html in browser
        markdown-lists: auto bullet on enter; new list item
        markdown-bold: bold text shortcut; how to write italics
        blocked-images: pictures don't show up in readme; external images privacy
        csv: view csv in columns; tsv file
        csv-filter: sort table; only show matching rows in csv
        mail-calendar: .ics file; open .eml
        media: play mp4; image viewer
        archives: browse zip contents; open .pkg
        office: docx viewer; keynote slides
        pdf-read: pdf search; open password protected pdf
        pdf-mark: highlighter; underline pdf
        pdf-notes: annotate pdf; freehand drawing on pdf
        pdf-locked: cannot edit pdf; digitally signed pdf read only
        hex: hex dump; edit bytes
        programs: symbol table of a dylib; inspect .exe
        fonts-certs: open .pem file; font preview
        theme: dark theme; match macos appearance
        text-size: increase font size; change editor font
        motion: disable animations; caret moves too slowly
        shortcuts: keybindings; remap key
        updates: check for updates; changelog
        privacy: opt out of tracking; what data is collected
        feedback: contact support; feature request
        not-in-kiri: find in files; plugins
        """#

    /// Kiri doesn't have these, and no article says so.
    static let unanswered = """
        record a macro
        generate a uuid
        dictate text with my voice
        sync settings through icloud
        connect to a mysql database
        connect bluetooth headphones
        share the document with a colleague for live editing
        take a screenshot of my screen
        set a breakpoint and debug
        free up disk space
        change my mac login password
        convert a video to gif
        """
}
