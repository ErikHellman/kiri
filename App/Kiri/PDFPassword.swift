import AppKit
import KiriKit
import SwiftUI

/// What the password field of a locked PDF shows. The password is handed on
/// (`PDFFile.unlock`) and let go of at once: it is never stored or logged.
@Observable final class PasswordModel {
    /// What is typed.
    var text = "" {
        didSet { if !text.isEmpty { isWrong = false } }
    }
    /// The last one didn't open the file.
    private(set) var isWrong = false
    /// One is being tried.
    private(set) var isTrying = false
    /// Bumped to put the keyboard in the field.
    private(set) var focusRequest = 0
    @ObservationIgnored private let open: (String) -> Void

    init(open: @escaping (String) -> Void) { self.open = open }

    func submit() {
        guard !text.isEmpty, !isTrying else { return }
        let password = text
        text = ""
        isWrong = false
        isTrying = true
        open(password)
    }

    func failed(_ wrong: Bool) {
        isTrying = false
        isWrong = wrong
        if wrong { focus() }
    }

    func focus() { focusRequest += 1 }
}

/// A locked PDF: a field for its password, on the paper in the pages' place.
struct PDFPasswordView: View {
    @Bindable var model: PasswordModel
    @FocusState private var focused: Bool

    static let wrong = "That password doesn’t open this PDF."

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.doc")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color.honeyMuted)
                .accessibilityHidden(true)
            Text("This PDF is locked").font(.honey(.title3, weight: .heavy)).multilineTextAlignment(.center)
            Text("Type its password to read it. Kiri doesn’t keep the password.")
                .font(.honey(.body)).foregroundStyle(Color.honeyMuted).multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            HStack(spacing: 8) {
                field
                Button("Open") { model.submit() }
                    .buttonStyle(.honeyGlass)
                    .disabled(model.text.isEmpty || model.isTrying)
            }
            .frame(maxWidth: 340)
            .padding(.top, 6)
            // (Its room is kept, so nothing moves when it comes.)
            Label(Self.wrong, systemImage: "exclamationmark.circle")
                .font(.honey(.footnote, weight: .semibold))
                .foregroundStyle(Color.honeyDanger)
                .opacity(model.isWrong ? 1 : 0)
                .accessibilityHidden(!model.isWrong)
        }
        .padding(24)
        .padding(.bottom, 40) // clear of the status bar
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.focusRequest) { focused = true }
        .onChange(of: model.isWrong) { _, wrong in
            if wrong { AccessibilityNotification.Announcement(Self.wrong).post() }
        }
    }

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous)
        return SecureField("Password", text: $model.text)
            .textFieldStyle(.plain)
            .font(.honey(.body))
            .focused($focused)
            .onSubmit { model.submit() }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color.honeySurface, in: shape)
            .overlay {
                shape.strokeBorder(focused ? Color.honeyFocus : model.isWrong ? Color.honeyDanger : Color.honeyLine,
                                   lineWidth: focused ? 2 : 1)
            }
            .accessibilityLabel("Password")
    }
}

/// The password view in a `ViewerContainer`: given the keyboard, it puts it
/// in the field.
final class PasswordHost: NSHostingView<PDFPasswordView> {
    private let model: PasswordModel

    init(model: PasswordModel) {
        self.model = model
        super.init(rootView: PDFPasswordView(model: model))
        sizingOptions = []
    }

    @available(*, unavailable) required init(rootView: PDFPasswordView) { fatalError("made with its model") }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        // (Once this has the keyboard, not while it is being given it.)
        DispatchQueue.main.async { [model] in MainActor.assumeIsolated { model.focus() } }
        return took
    }
}
