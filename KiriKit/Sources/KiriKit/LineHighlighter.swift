import Foundation

/// Colors formats whose every line says what it is: patches, the scripts of
/// Windows, and the fields of calendars and mails.
enum LineHighlighter {
    /// Spans in `lines` of `text`, as offsets in the units of `lines`, or nil
    /// for a language that `FallbackHighlighter` colors itself.
    static func spans(in lines: TextLines, of text: String, language: Language) -> [SyntaxSpan]? {
        let color: (inout Line) -> Void
        switch language {
        case .diff: color = diff
        case .batch: color = batch
        case .powershell: color = powerShell
        case .calendar: color = calendar
        case .email: color = email
        default: return nil
        }
        let units = lines.units, lower = lines.range.lowerBound, upper = lines.range.upperBound
        // The lines of a mail before the first empty one are its fields.
        var isInHeader = language == .email && isInHeader(text, lines.start)
        var start = 0
        var spans: [SyntaxSpan] = []
        while start < upper {
            var end = start
            while end < units.count, units[end] != 0x0A { end += 1 }
            var line = Line(units: units[start..<end])
            if line.units.allSatisfy({ $0 == 0x0D }) || lines.start + start >= headerLimit { isInHeader = false }
            line.isInHeader = isInHeader
            color(&line)
            spans += line.spans
            start = end + 1
        }
        return spans.filter { $0.range.upperBound > lower }
    }

    private struct Line {
        let units: ArraySlice<UInt16>
        var isInHeader = false
        var spans: [SyntaxSpan] = []

        func starts(_ prefix: String) -> Bool { units.starts(with: prefix.utf16) }

        mutating func add(_ range: Range<Int>, _ kind: SyntaxKind) { if !range.isEmpty { spans.append(SyntaxSpan(range, kind)) } }
        mutating func add(_ kind: SyntaxKind) { add(units.startIndex..<units.endIndex, kind) }

        /// The place of the first `character` outside of quotes.
        func first(_ character: Character) -> Int? {
            guard let wanted = character.utf16.first else { return nil }
            var quoted = false
            for i in units.indices {
                if units[i] == 0x22 { quoted.toggle() } else if units[i] == wanted, !quoted { return i }
            }
            return nil
        }
    }

    private static func diff(_ line: inout Line) {
        if line.starts("@@") { return line.add(.function) }
        if line.starts("+++ ") || line.starts("--- ") || line.starts("diff ") || line.starts("Index: ") { return line.add(.heading) }
        if line.starts("+") { return line.add(.string) }
        if line.starts("-") { return line.add(.tag) }
        let notes = ["index ", "similarity ", "rename ", "copy ", "new file ", "deleted file ", "old mode ", "new mode ", "Binary files ", "\\ ", "====="]
        if notes.contains(where: line.starts) { line.add(.comment) }
    }

    /// `NAME;PARAMETER=value:text`, and lines that go on with a space.
    private static func calendar(_ line: inout Line) {
        guard let first = line.units.first, first != 0x20, first != 0x09, let colon = line.first(":") else { return }
        let name = line.first(";").map { min($0, colon) } ?? colon
        let isBlock = line.starts("BEGIN:") || line.starts("END:")
        line.add(line.units.startIndex..<name, isBlock ? .keyword : .property)
        line.add(name..<colon, .attribute)
        line.add(colon..<colon + 1, .punctuation)
        if isBlock { line.add(colon + 1..<line.units.endIndex, .type) }
    }

    private static func email(_ line: inout Line) {
        guard line.isInHeader || line.starts("Content-") else {
            // The mark between the parts of a mail, and what it answers.
            if line.starts("--"), line.units.count > 8, !line.units.contains(0x20) { line.add(.comment) } else if line.starts(">") { line.add(.comment) }
            return
        }
        guard let first = line.units.first, first != 0x20, first != 0x09, let colon = line.first(":"),
              !line.units[..<colon].contains(0x20) else { return }
        line.add(line.units.startIndex..<colon, .property)
        line.add(colon..<colon + 1, .punctuation)
    }

    /// Fields are short: a line this far into the text is in none.
    private static let headerLimit = 1 << 16

    /// Whether the line of `text` that starts at `start` can be a field: no
    /// line before it is empty, in either line ending.
    private static func isInHeader(_ text: String, _ start: Int) -> Bool {
        guard start < headerLimit else { return false }
        var length = 0
        for unit in text.utf16.prefix(start) {
            if unit == 0x0A {
                if length == 0 { return false }
                length = 0
            } else if unit != 0x0D { length += 1 }
        }
        return true
    }

    // MARK: Scripts

    private static let batchWords: Set<String> = [
        "assoc", "break", "call", "cd", "chcp", "chdir", "cls", "color", "copy", "date", "defined", "del", "dir", "do", "echo", "else", "endlocal",
        "equ", "erase", "errorlevel", "exist", "exit", "for", "ftype", "geq", "goto", "gtr", "if", "in", "leq", "lss", "md", "mkdir", "mklink", "move",
        "neq", "not", "path", "pause", "popd", "prompt", "pushd", "rd", "ren", "rename", "rmdir", "set", "setlocal", "shift", "start", "time", "title",
        "type", "ver", "verify", "vol",
    ]

    private static func batch(_ line: inout Line) {
        let text = String(decoding: line.units, as: UTF16.self).trimmingCharacters(in: .whitespaces).lowercased()
        let bare = text.hasPrefix("@") ? String(text.dropFirst()) : text
        if text.hasPrefix("::") || bare == "rem" || bare.hasPrefix("rem ") { return line.add(.comment) }
        if text.hasPrefix(":") { return line.add(.heading) }
        words(&line, variable: 0x25, keywords: batchWords, isCaseSensitive: false, quotes: [0x22])
    }

    private static let powerShellWords: Set<String> = [
        "begin", "break", "catch", "class", "continue", "data", "do", "dynamicparam", "else", "elseif", "end", "enum", "exit", "filter", "finally",
        "for", "foreach", "from", "function", "hidden", "if", "in", "param", "process", "return", "static", "switch", "throw", "trap", "try", "until",
        "using", "var", "while",
    ]

    private static func powerShell(_ line: inout Line) {
        words(&line, variable: 0x24, keywords: powerShellWords, isCaseSensitive: false, quotes: [0x22, 0x27], comment: 0x23)
    }

    private static func isWord(_ u: UInt16) -> Bool {
        (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F
    }

    /// Strings, numbers, keywords, `-Options`, and variables: `%NAME%` and
    /// `%%i`, or `$name`.
    private static func words(_ line: inout Line, variable: UInt16, keywords: Set<String>, isCaseSensitive: Bool, quotes: Set<UInt16>, comment: UInt16? = nil) {
        let units = line.units, end = units.endIndex
        var i = units.startIndex
        while i < end {
            let u = units[i]
            var j = i + 1
            if u == comment { return line.add(i..<end, .comment) }
            if quotes.contains(u) {
                while j < end, units[j] != u { j += 1 }
                j = min(end, j + 1)
                line.add(i..<j, .string)
            } else if u == variable {
                let isPercent = variable == 0x25
                while j < end, isPercent && units[j] == 0x25 || units[j] == 0x7E || units[j] == 0x3A { j += 1 }
                while j < end, isWord(units[j]) { j += 1 }
                if isPercent, j < end, units[j] == 0x25 { j += 1 }
                if j > i + 1 { line.add(i..<j, .property) }
            } else if isWord(u) {
                while j < end, isWord(units[j]) || units[j] == 0x2D && comment != nil { j += 1 }
                let word = String(decoding: units[i..<j], as: UTF16.self)
                if keywords.contains(isCaseSensitive ? word : word.lowercased()) {
                    line.add(i..<j, .keyword)
                } else if u >= 0x30, u <= 0x39 {
                    line.add(i..<j, .number)
                } else if comment != nil, word.contains("-") {
                    // Get-Item, Write-Host.
                    line.add(i..<j, .function)
                }
            } else if u == 0x2D || u == 0x2F, i == units.startIndex || units[i - 1] == 0x20, j < end, isWord(units[j]) {
                while j < end, isWord(units[j]) { j += 1 }
                line.add(i..<j, .attribute)
            }
            i = j
        }
    }
}
