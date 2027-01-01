import Foundation
import KiriKit

/// A mail as the preview shows it: the subject, who it is from and to, when,
/// what is attached, and the message.
///
/// The message of an HTML mail keeps its own look, so the page's script puts
/// it in a shadow tree (`.mail-html`), where its styles reach nothing else on
/// the page. It is cleaned first (`RawHTML`), and the page's policy holds for
/// it too: no scripts, and no pictures from the internet until the person
/// lets them.
public enum MailPage {
    public static func html(_ text: String, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        let mail = MailMessage(text)
        var contents = Contents()
        contents.collect(mail.root)
        return head(mail, timeZone: timeZone, locale: locale) + attachments(mail, contents.attachments) + body(mail, contents)
    }

    /// The parts by what they are for.
    struct Contents {
        /// What to show, one after the other.
        var shown: [MailMessage.Part] = []
        var attachments: [MailMessage.Part] = []
        /// Pictures that the message shows itself, by their id.
        var pictures: [String: MailMessage.Part] = [:]

        mutating func collect(_ part: MailMessage.Part, isRelated: Bool = false) {
            if !part.children.isEmpty {
                switch part.type {
                case "multipart/alternative":
                    // The same message in several ways: the last is the best.
                    let best = part.children.last { Self.shows($0, "text/html") } ?? part.children.last { Self.shows($0, "text/plain") }
                    if let best { collect(best) } else { part.children.forEach { collect($0) } }
                    // What only one of them has isn't lost: an invitation.
                    for child in part.children where child.type == "text/calendar" { attachments.append(child) }
                case "multipart/related":
                    for (index, child) in part.children.enumerated() { collect(child, isRelated: index > 0) }
                default: part.children.forEach { collect($0) }
                }
                return
            }
            if part.type.hasPrefix("multipart/") { return }
            if let id = part.id, part.type.hasPrefix("image/") {
                pictures[id] = part
                if isRelated, part.disposition != "attachment" { return }
            }
            let isText = part.type == "text/plain" || part.type == "text/html"
            if isText, part.disposition != "attachment", part.fileName == nil || shown.isEmpty { shown.append(part) } else { attachments.append(part) }
        }

        private static func shows(_ part: MailMessage.Part, _ type: String) -> Bool {
            part.type == type && part.disposition != "attachment"
                || part.type.hasPrefix("multipart/") && part.children.contains { shows($0, type) }
        }
    }

    // MARK: Who and when

    private static func head(_ mail: MailMessage, timeZone: TimeZone, locale: Locale) -> String {
        let root = mail.root
        let subject = root.field("subject").map(MailText.decodeWords)?.trimmingCharacters(in: .whitespaces) ?? ""
        var facts = CalendarPage.Facts()
        let from = root.field("from")
        facts.add("From", people(from))
        if let reply = root.field("reply-to"), MailText.people(reply).map(\.address) != from.map({ MailText.people($0).map(\.address) }) { facts.add("Reply to", people(reply)) }
        facts.add("To", people(root.field("to")))
        facts.add("Cc", people(root.field("cc")))
        facts.add("Bcc", people(root.field("bcc")))
        facts.add("Date", root.field("date").map { field in
            guard let date = MailText.date(field) else { return MarkdownHTML.escape(field) }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = .full
            formatter.timeStyle = .short
            return MarkdownHTML.escape(formatter.string(from: date))
        })
        return "<header class=\"file-head\" data-line=\"1\"><h1\(PreviewDirection.attribute(subject))>\(subject.isEmpty ? "No subject" : MarkdownHTML.escape(subject))</h1>\(facts.html)</header>"
    }

    private static func people(_ field: String?) -> String? {
        guard let field else { return nil }
        let people = MailText.people(field)
        var shown = people.prefix(50).map { "<span class=\"person\">\(PreviewText.person(name: $0.name, address: $0.address))</span>" }
        if people.count > 50 { shown.append("<span class=\"quiet\">and \(people.count - 50) more</span>") }
        return shown.joined(separator: " ")
    }

    // MARK: What is attached

    private static func attachments(_ mail: MailMessage, _ parts: [MailMessage.Part]) -> String {
        guard !parts.isEmpty else { return "" }
        var out = "<section class=\"attachments\" aria-label=\"Attachments\"><h2>\(parts.count == 1 ? "1 attachment" : "\(parts.count) attachments")</h2><ul>"
        for part in parts.prefix(200) {
            let subject = part.type == "message/rfc822" ? MailMessage(String(decoding: mail.bytes[part.content], as: UTF8.self)).root.field("subject").map(MailText.decodeWords) : nil
            let name = part.fileName ?? subject ?? (part.type == "text/calendar" ? "Invitation" : "Without a name")
            out += "<li data-line=\"\(mail.line(at: part.content.lowerBound))\"\(PreviewDirection.attribute(name))><b>\(MarkdownHTML.escape(name))</b> "
                + "<span class=\"quiet\">\(MarkdownHTML.escape(part.type)) · \(size(mail.size(part)))</span></li>"
        }
        return out + "</ul></section>"
    }

    static func size(_ bytes: Int) -> String {
        if bytes < 1000 { return bytes == 1 ? "1 byte" : "\(bytes) bytes" }
        let (value, unit) = bytes < 1_000_000 ? (Double(bytes) / 1000, "KB") : (Double(bytes) / 1_000_000, "MB")
        return value < 10 ? "\((value * 10).rounded() / 10) \(unit)" : "\(Int(value.rounded())) \(unit)"
    }

    // MARK: The message

    private static func body(_ mail: MailMessage, _ contents: Contents) -> String {
        var out = ""
        for part in contents.shown {
            let text = mail.text(part), line = mail.line(at: part.content.lowerBound)
            if part.type == "text/html" {
                let html = withPictures(RawHTML.sanitize(text, keepsStyle: true), mail, contents.pictures)
                // As an attribute: nothing in it can end it and go on in the page.
                out += "<div class=\"mail-html\" data-line=\"\(line)\" data-html=\"\(MarkdownHTML.escape(html))\"></div>"
            } else {
                let isFlowed = part.parameters["format"]?.lowercased() == "flowed"
                let message = plain(text, isFlowed: isFlowed, joins: part.parameters["delsp"]?.lowercased() == "yes")
                if !message.isEmpty { out += "<div class=\"mail-text\" data-line=\"\(line)\">\(message)</div>" }
            }
        }
        if !out.isEmpty { return out }
        let isLocked = contents.attachments.contains { $0.type.contains("pkcs7-mime") || $0.type.contains("encrypted") } || mail.root.type == "multipart/encrypted"
        return "<p class=\"quiet\">\(isLocked ? "This message is encrypted." : "This mail has no message.")</p>"
    }

    /// The most that the pictures in a message may be together.
    private static let pictureLimit = 64 << 20

    /// `cid:` addresses are pictures in the mail itself.
    private static func withPictures(_ html: String, _ mail: MailMessage, _ pictures: [String: MailMessage.Part]) -> String {
        guard html.contains("cid:") else { return html }
        var html = html, left = pictureLimit
        // (The longest first: an id can start with another.)
        for (id, part) in pictures.sorted(by: { $0.key.count > $1.key.count }) {
            guard !id.isEmpty, html.contains("cid:\(id)"), part.type.allSatisfy({ $0.isLetter || $0.isNumber || "/+-.".contains($0) }) else { continue }
            let size = mail.size(part)
            guard size <= left else { continue }
            left -= size
            html = html.replacingOccurrences(of: "cid:\(id)", with: "data:\(part.type);base64,\(Data(mail.data(part)).base64EncodedString())")
        }
        return html
    }

    /// A message without HTML: as it is written, with what it answers
    /// (`>`) set apart.
    static func plain(_ text: String, isFlowed: Bool = false, joins: Bool = false) -> String {
        var lines: [(depth: Int, text: String)] = []
        var goesOn = false
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var rest = line, depth = 0
            while rest.first == ">" {
                depth += 1
                rest = rest.dropFirst()
                if !isFlowed, rest.first == " ", rest.dropFirst().first == ">" { rest = rest.dropFirst() }
            }
            if depth > 0 || isFlowed, rest.first == " " { rest = rest.dropFirst() }
            if goesOn, let last = lines.last, last.depth == depth { lines[lines.count - 1].text += rest } else { lines.append((depth, String(rest))) }
            // A space at the end of a line: the line goes on.
            goesOn = isFlowed && rest.last == " " && rest != "-- "
            if goesOn, joins { lines[lines.count - 1].text.removeLast() }
        }
        while lines.last?.text.isEmpty == true { lines.removeLast() }
        var out = "", depth = 0, block: [String] = []
        func flush() {
            if !block.isEmpty { out += "<div class=\"lines\">\(PreviewText.linked(block.joined(separator: "\n")))</div>" }
            block = []
        }
        // The direction of what the next line is in, and of each quote around it.
        var directions = [PreviewDirection.Outside()]
        for (index, line) in (lines + [(0, "")]).enumerated() {
            let wanted = min(line.depth, 6)
            if wanted != depth {
                flush()
                while depth > wanted {
                    out += "</blockquote>"
                    directions.removeLast()
                    depth -= 1
                }
                while depth < wanted {
                    depth += 1
                    // (Each line has its own, and the quote the one of its first letter.)
                    let first = lines[index...].lazy.prefix { min($0.depth, 6) >= depth }.compactMap { TextDirection.isRightToLeft($0.text) }.first
                    var inside = directions[directions.count - 1]
                    out += "<blockquote\(inside.enter(first))>"
                    directions.append(inside)
                }
            }
            block.append(line.text)
        }
        block.removeLast()
        flush()
        return out
    }
}
