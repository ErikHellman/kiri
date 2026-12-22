import AppKit
import KiriKit
import SwiftUI

/// A question of ssh's, or for the password of sudo, and what hears the answer.
@Observable final class RemoteQuestion {
    @ObservationIgnored let host: RemoteHost
    /// ssh's question; nil for the password of sudo.
    let prompt: SSHPrompt?
    /// What was given before was wrong.
    let again: Bool
    /// What is typed. It is handed on and let go of (`answer`).
    var text = ""
    /// Keep it in the Keychain. Off until the person says so.
    var remember = false
    @ObservationIgnored private var reply: ((String?, Bool) -> Void)?

    init(host: RemoteHost, prompt: SSHPrompt?, again: Bool, reply: @escaping (String?, Bool) -> Void) {
        self.host = host
        self.prompt = prompt
        self.again = again
        self.reply = reply
    }

    var isHostKey: Bool {
        if case .hostKey = prompt?.kind { return true }
        return false
    }
    var canBeRemembered: Bool { prompt?.canBeRemembered ?? true }
    var canAnswer: Bool { isHostKey || !text.isEmpty }

    /// Nil is Cancel. Only the first answer counts.
    func answer(_ answer: String?) {
        let reply = reply
        self.reply = nil
        text = ""
        reply?(answer, remember && canBeRemembered)
    }

    var title: String {
        let name = host.shortName
        switch prompt?.kind {
        case nil: return "Password for sudo on \(name)"
        case .password: return "Sign in to \(name)"
        case .passphrase: return "Unlock your key"
        case .hostKey(let fingerprint): return fingerprint == nil ? "\(name) needs your permission" : "Connect to \(name)?"
        case .code, .notice: return "\(name) asks"
        }
    }

    var explanation: String {
        switch prompt?.kind {
        case nil:
            return "Kiri uses sudo for this one file only."
        case .password(let account):
            return "Type the password of \(account ?? host.name)."
        case .passphrase(let key):
            return "Type the passphrase of \(TabNames.abbreviatingHome(key, home: NSHomeDirectory())). The key stays on this Mac."
        case .hostKey(let fingerprint):
            guard fingerprint != nil else { return prompt?.text ?? "" }
            return "This Mac has not connected to this host before, so nothing proves yet that it is the right one. "
                + "Connect only if this is the fingerprint of its key."
        case .code, .notice:
            return prompt?.text ?? ""
        }
    }

    var placeholder: String {
        switch prompt?.kind {
        case nil, .password: "Password"
        case .passphrase: "Passphrase"
        default: "Answer"
        }
    }
    var wrong: String { prompt.map { if case .passphrase = $0.kind { true } else { false } } == true ? "That passphrase is wrong." : "That password is wrong." }
}

/// The questions that wait for the person: one sheet at a time, on a window
/// that shows something of the host.
final class RemoteQuestions {
    static let shared = RemoteQuestions()

    private var waiting: [RemoteQuestion] = []
    private(set) var current: RemoteQuestion?
    private var sheet: NSWindow?

    func ask(_ question: RemoteQuestion) {
        waiting.append(question)
        showNext()
    }

    /// The try to connect to `host` is over: what it asked needs no answer.
    func drop(from host: RemoteHost) {
        waiting.removeAll { question in
            guard question.host === host else { return false }
            question.answer(nil)
            return true
        }
        if let current, current.host === host { answer(current, nil) }
    }

    private func showNext() {
        guard current == nil, !waiting.isEmpty else { return }
        let question = waiting.removeFirst()
        guard let window = DocumentWindow.window(showing: question.host) else {
            question.answer(nil)
            showNext()
            return
        }
        current = question
        let view = RemoteQuestionView(question: question) { [weak self] in self?.answer(question, $0) }
        let hosting = NSHostingController(rootView: AppearanceRoot { view })
        hosting.sizingOptions = [.preferredContentSize]
        let sheet = NSWindow(contentViewController: hosting)
        sheet.styleMask = [.titled, .fullSizeContentView]
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.setAccessibilityLabel(question.title)
        self.sheet = sheet
        window.makeKeyAndOrderFront(nil)
        window.beginSheet(sheet)
    }

    /// The sheet's buttons: nil is Cancel.
    func answer(_ question: RemoteQuestion, _ answer: String?) {
        guard question === current else { return }
        if let sheet { sheet.sheetParent?.endSheet(sheet) }
        sheet = nil
        current = nil
        question.answer(answer)
        // (After what the answer leads to.)
        OnMain.run { self.showNext() }
    }
}

/// The sheet: what is asked and by whom, and a field or two buttons.
struct RemoteQuestionView: View {
    static let width: CGFloat = 420
    @Bindable var question: RemoteQuestion
    let answer: (String?) -> Void
    @FocusState private var focused: Bool
    @Environment(\.honeyOffscreen) private var offscreen

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.honeyAccentInk)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(question.title)
                        .font(.honey(.title3, weight: .heavy))
                        .accessibilityAddTraits(.isHeader)
                    Text(question.explanation)
                        .font(.honey(.subheadline)).foregroundStyle(Color.honeyMuted)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if case .hostKey(let fingerprint?) = question.prompt?.kind {
                Text(fingerprint)
                    .font(.honeyMono(size: 12, weight: .medium))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.honeySurface2, in: shape)
                    .accessibilityLabel("Fingerprint \(fingerprint)")
            }
            if !question.isHostKey { fields }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("Cancel") { answer(nil) }
                    .buttonStyle(.honeyGlass)
                    .keyboardShortcut(.cancelAction)
                Button(question.isHostKey && question.prompt?.kind == .hostKey(fingerprint: nil) ? "Allow" : "Connect") { submit() }
                    .buttonStyle(.honeyProminent)
                    // (Not for the key of a new host: a Return held a little
                    // too long in the Open Remote panel would accept it.)
                    .keyboardShortcut(question.isHostKey ? nil : .defaultAction)
                    .disabled(!question.canAnswer)
            }
        }
        .padding(22)
        .frame(width: Self.width)
        .honeyCanvas()
        .onAppear { focused = true }
    }

    private var symbol: String {
        switch question.prompt?.kind {
        case nil: "lock.shield"
        case .hostKey: "questionmark.key.filled"
        case .passphrase: "key.fill"
        case .password: "lock.fill"
        case .code, .notice: "number"
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous) }

    @ViewBuilder private var fields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if offscreen {
                    Text(question.placeholder).foregroundStyle(Color.honeyMuted).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    SecureField(question.placeholder, text: $question.text)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .onSubmit(submit)
                }
            }
            .font(.honey(.body))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color.honeySurface, in: shape)
            .overlay {
                shape.strokeBorder(focused ? Color.honeyFocus : question.again ? Color.honeyDanger : Color.honeyLine,
                                   lineWidth: focused ? 2 : 1)
            }
            .accessibilityLabel(question.placeholder)
            if question.again {
                Label(question.wrong, systemImage: "exclamationmark.circle")
                    .font(.honey(.footnote, weight: .semibold))
                    .foregroundStyle(Color.honeyDanger)
            }
            if question.canBeRemembered {
                Toggle(isOn: $question.remember) {
                    Text("Remember in my Keychain").font(.honey(.subheadline))
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private func submit() {
        guard question.canAnswer else { return }
        answer(question.isHostKey ? "yes" : question.text)
    }
}
