import KiriKit
import SwiftUI

/// Settings ▸ AI: off, Apple's model, or a server of the person's own. The
/// pane is made when it is chosen: only then is FoundationModels loaded, to
/// ask macOS whether Apple's model is there.
struct AIPane: View {
    @State private var settings = AISettings.shared
    @State private var apple = AppleModelState.unavailable
    @State private var isAsked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            choice(.off, "Off", "No Ask AI in the menus.")
            line
            choice(.apple, "Apple’s model", isAsked ? apple.status : "")
                .disabled(isAsked && apple != .available && settings.mode != .apple)
            line
            choice(.server, "My server", "Any server with an OpenAI compatible API. Kiri sends it your request and the text it is about. If a folder is open, the model can also search and read its files.")
            if settings.mode == .server {
                AIServerRows(settings: settings).padding(.top, 14).padding(.leading, 30)
            }
            line
            Text("Edit ▸ Ask AI… changes the selected text, or the document, the way you say. You see each change before it is made, and Undo takes it back.")
                .font(.honey(.caption)).foregroundStyle(Color.honeyMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(width: 600)
        .honeyPanel()
        .task { ask() }
        // (Apple Intelligence may have been turned on meanwhile.)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in ask() }
    }

    private func ask() {
        apple = AppleModelPlugin.state
        isAsked = true
    }

    private var line: some View { Rectangle().fill(Color.honeyLine).frame(height: 1).padding(.vertical, 14) }

    private func choice(_ mode: AIMode, _ title: String, _ detail: String) -> some View {
        let isOn = settings.mode == mode
        return Button { settings.choose(mode) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isOn ? Color.honeyAccentInk : Color.honeyMuted)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.honey(.body, weight: .bold)).foregroundStyle(Color.honeyFg)
                    Text(detail).font(.honey(.caption)).foregroundStyle(Color.honeyMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The server's address, model and API key, and a button that tries them.
private struct AIServerRows: View {
    @Bindable var settings: AISettings
    @State private var address = ""
    @State private var key = ""
    @State private var hasKey = false
    @State private var models: [String] = []
    @State private var test = Test.none
    @State private var testing: Task<Void, Never>?

    private enum Test: Equatable {
        case none, running, good(String), bad(String)
    }

    private var server: AIServerAddress? { AIServerAddress(address) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Address") {
                TextField("http://localhost:8080", text: $address)
                    .onSubmit(tryIt)
                    .accessibilityLabel("The server's address")
            }
            field("Model") {
                HStack(spacing: 6) {
                    TextField("Test lists the models of the server", text: $settings.model).accessibilityLabel("The model")
                    if !models.isEmpty {
                        Menu("Choose") { ForEach(models, id: \.self) { id in Button(id) { settings.model = id } } }
                            .fixedSize()
                            .tint(Color.honeyAccentInk)
                    }
                }
            }
            field("API key") {
                HStack(spacing: 6) {
                    SecureField(hasKey ? "Saved in your Keychain" : "Only if the server needs one", text: $key)
                        .onSubmit(tryIt)
                        .accessibilityLabel("The API key")
                    if hasKey { Button("Remove", action: removeKey).buttonStyle(.honeyGlass) }
                }
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.honey(.caption, weight: .semibold))
                    .foregroundStyle(Color.honeyAccentInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button("Test", action: tryIt).buttonStyle(.honeyGlass).disabled(server == nil || test == .running)
                    .accessibilityLabel("Test the server")
                result
                Spacer(minLength: 0)
            }
        }
        .textFieldStyle(.roundedBorder)
        .onAppear { address = settings.address }
        .onChange(of: address) {
            settings.address = address
            models = []
            test = .none
            testing?.cancel()
        }
        // (Each server has a key of its own.)
        .task(id: server?.origin) {
            key = ""
            hasKey = if let server { await AIKeychain.key(for: server) != nil } else { false }
        }
        .onDisappear {
            testing?.cancel()
            keepKey()
        }
    }

    private func field(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(.honey(.subheadline, weight: .bold)).frame(width: 64, alignment: .leading).accessibilityHidden(true)
            content()
        }
    }

    private var warning: String? {
        guard !address.isEmpty else { return nil }
        guard let server else { return "This isn’t an address of a server." }
        if server.isRefusedByMacOS { return AIProblem.insecure(server.name).text }
        guard !server.isEncrypted, !server.isThisMac, hasKey || !key.isEmpty else { return nil }
        return "This address isn’t encrypted. Others on your network can read the API key."
    }

    @ViewBuilder private var result: some View {
        switch test {
        case .none: EmptyView()
        case .running: ProgressView().controlSize(.small).accessibilityLabel("Testing")
        case .good(let text): words(text, "checkmark.circle.fill", .honeyOK)
        case .bad(let text): words(text, "exclamationmark.triangle.fill", .honeyDanger)
        }
    }

    private func words(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label { Text(text).foregroundStyle(Color.honeyFg) } icon: { Image(systemName: symbol).foregroundStyle(color) }
            .font(.honey(.caption, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Doing it

    private func keepKey() {
        guard !key.isEmpty, let server else { return }
        let key = key
        Task { _ = await AIKeychain.keep(key, for: server) }
    }

    private func removeKey() {
        guard let server else { return }
        key = ""
        hasKey = false
        Task { _ = await AIKeychain.keep(nil, for: server) }
    }

    /// Lists the models, takes the first if none is chosen, and tries a call
    /// of a tool with the chosen one.
    private func tryIt() {
        guard let server else { return }
        testing?.cancel()
        test = .running
        let typed = key
        testing = Task {
            if !typed.isEmpty {
                guard await AIKeychain.keep(typed, for: server) else {
                    test = .bad("The Keychain didn’t take the API key.")
                    return
                }
                hasKey = true
                key = ""
            }
            let client = AIServerClient(address: server, key: await AIKeychain.key(for: server))
            do {
                let found = try await client.models()
                guard !Task.isCancelled else { return }
                models = found
                if settings.model.isEmpty, let first = found.first { settings.model = first }
                guard !settings.model.isEmpty else {
                    test = .bad("The server lists no models. Type the name of one.")
                    return
                }
                let model = settings.model
                let tools = try await client.callsTools(model: model)
                guard !Task.isCancelled else { return }
                test = .good(tools ? "\(model) answers, and can call tools." : "The server answers. \(model) can’t call tools, which Ask AI doesn’t need for one document.")
            } catch {
                guard !Task.isCancelled else { return }
                test = .bad((error as? AIProblem)?.text ?? error.localizedDescription)
            }
        }
    }
}
