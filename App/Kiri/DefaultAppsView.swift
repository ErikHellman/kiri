import KiriKit
import SwiftUI

/// The rows of Settings ▸ Files ▸ Default app: a group of files each, with what
/// opens them now, a button that gives them to Kiri (or back), and
/// Choose… for one kind of file at a time (`DefaultAppsSheet`).
struct DefaultAppsRows: View {
    /// Settings shows the pane they are in.
    let isShown: Bool
    @State private var apps = DefaultApps.shared
    @State private var chosen: DefaultAppGroup?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(apps.mustMove
                 ? "Move Kiri to the Applications folder first. Then it can become the default app."
                 : "What a double-click in Finder opens in Kiri. macOS asks you about each type of file. Your other apps stay in Finder's Open With menu.")
                .font(.honey(.caption)).foregroundStyle(Color.honeyMuted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(DefaultAppGroup.all) { group in row(group) }
        }
        .onAppear { apps.follow(isShown) }
        .onChange(of: isShown) { apps.follow(isShown) }
        .onDisappear { apps.follow(false) }
        .sheet(item: $chosen) { DefaultAppsSheet(group: $0) }
    }

    private func row(_ group: DefaultAppGroup) -> some View {
        let states = apps.states(of: group)
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).font(.honey(.body, weight: .bold))
                Text(DefaultAppText.summary(states)).font(.honey(.caption)).foregroundStyle(Color.honeyMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = apps.notes[group.id] { DefaultAppNote(note) }
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                if group.asOne { wholeGroup(group, states) }
                Button("Choose…") { chosen = group }
                    .buttonStyle(.honeyGlass)
                    .accessibilityLabel("Choose for \(group.title)")
            }
            .fixedSize().layoutPriority(1)
        }
    }

    /// Use Kiri until Kiri has them all, then Undo if there is an app to go
    /// back to.
    @ViewBuilder private func wholeGroup(_ group: DefaultAppGroup, _ states: [DefaultAppState]) -> some View {
        if states.contains(where: { !$0.isKiri }) {
            Button("Use Kiri") { Task { await apps.use(group.files, in: group) } }
                .buttonStyle(.honeyGlass)
                .disabled(!apps.working.isEmpty || apps.mustMove)
                .accessibilityLabel("Use Kiri for \(group.title)")
        } else if states.contains(where: { $0.previous != nil }) {
            Button("Undo") { Task { await apps.undo(group.files, in: group) } }
                .buttonStyle(.honeyGlass)
                .disabled(!apps.working.isEmpty)
                .accessibilityLabel("Undo for \(group.title)")
                .help("Gives these files back to the apps that opened them before")
        }
    }
}

/// What macOS left as it was.
private struct DefaultAppNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "info.circle")
            .font(.honey(.caption, weight: .semibold))
            .foregroundStyle(Color.honeyAccentInk)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Choose…: every file of a group, with the app that opens it and a button
/// of its own.
struct DefaultAppsSheet: View {
    static let width: CGFloat = 480
    /// The list scrolls when it is taller.
    static let tallestList: CGFloat = 400
    private static let rowHeight: CGFloat = 47

    let group: DefaultAppGroup
    @State private var apps = DefaultApps.shared
    @State private var listHeight: CGFloat = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(group.title).font(.honey(.title3, weight: .heavy)).accessibilityAddTraits(.isHeader)
                Text(explanation)
                    .font(.honey(.subheadline)).foregroundStyle(Color.honeyMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView(.vertical) {
                list.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(listHeight > 0 ? listHeight : CGFloat(group.files.count) * Self.rowHeight, Self.tallestList))
            .background(Color.honeySurface, in: shape)
            .overlay { shape.strokeBorder(Color.honeyLine, lineWidth: 1) }
            HStack(alignment: .center, spacing: 10) {
                if let note = apps.notes[group.id] { DefaultAppNote(note) }
                Spacer(minLength: 0)
                Button("Done") { dismiss() }
                    .buttonStyle(.honeyProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: Self.width)
        .honeyCanvas()
        .escapeCloses { dismiss() }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous) }

    private var explanation: String {
        let asks = "macOS asks you to confirm each change."
        guard group.id == DefaultAppGroup.code.id else { return asks }
        return asks + " TypeScript is not in the list, because macOS uses .ts for a video format."
    }

    private var list: some View {
        let states = apps.states(of: group)
        return VStack(spacing: 0) {
            ForEach(states) { state in
                if state.id != states.first?.id { Rectangle().fill(Color.honeyLine).frame(height: 1) }
                row(state)
            }
        }
        .padding(.horizontal, 14)
    }

    private func row(_ state: DefaultAppState) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(state.file.name).font(.honey(.subheadline, weight: .bold))
                    Text(state.extensionList).font(.honeyMono(size: 11)).foregroundStyle(Color.honeyMuted)
                }
                Text(state.app.map { "Opens in \($0)" } ?? "No app opens it")
                    .font(.honey(.caption)).foregroundStyle(Color.honeyMuted)
            }
            Spacer(minLength: 12)
            control(state).fixedSize()
        }
        .padding(.vertical, 8)
        .frame(minHeight: Self.rowHeight - 1)
    }

    @ViewBuilder private func control(_ state: DefaultAppState) -> some View {
        if !state.isKiri {
            Button("Use Kiri") { Task { await apps.use([state.file], in: group) } }
                .buttonStyle(.honeyGlass)
                .disabled(!apps.working.isEmpty || apps.mustMove)
                .accessibilityLabel("Use Kiri for \(state.file.name)")
        } else if let previous = state.previous {
            Button("Undo") { Task { await apps.undo([state.file], in: group) } }
                .buttonStyle(.honeyGlass)
                .disabled(!apps.working.isEmpty)
                .accessibilityLabel("Undo for \(state.file.name)")
                .help("\(previous) opens it again")
        } else {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold)).foregroundStyle(Color.honeyMuted)
                .padding(.trailing, 14)
                .accessibilityHidden(true)
        }
    }
}
