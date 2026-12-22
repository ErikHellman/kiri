import KiriKit
import SwiftUI

/// In the text's place while a file on a host isn't here: that Kiri is
/// connecting, what went wrong and what can be done, or, in a tab that came
/// back at launch, a button that connects.
struct RemotePanel: View {
    let remote: RemoteFile
    /// What takes a moment says so only after a moment: a file that comes
    /// at once shows no word of it.
    @State private var isSlow = false
    @Environment(\.honeyOffscreen) private var offscreen

    var body: some View {
        VStack(spacing: 10) {
            switch remote.phase {
            case .idle:
                symbol("network")
                heading(remote.location.name)
                message("It is on \(remote.host.shortName). Kiri connects when you ask for it.")
                Button("Connect") { remote.load() }
                    .buttonStyle(.honeyProminent)
                    .padding(.top, 6)
            case .connecting, .loading:
                VStack(spacing: 10) {
                    if !offscreen { ProgressView().controlSize(.small) }
                    Text(remote.phase == .connecting ? "Connecting to \(remote.host.shortName)…" : "Opening \(remote.location.name)…")
                        .font(.honey(.body, weight: .semibold)).foregroundStyle(Color.honeyMuted)
                    if let notice = remote.host.notice { message(notice) }
                    Button("Cancel") { remote.cancel() }
                        .buttonStyle(.honeyGlass)
                        .padding(.top, 6)
                }
                .opacity(isSlow || offscreen ? 1 : 0)
                .task {
                    try? await Task.sleep(for: .milliseconds(300))
                    isSlow = true
                }
            case .failed(let failure):
                symbol("exclamationmark.triangle")
                heading(failure.title)
                message(failure.text)
                if let detail = failure.detail {
                    ScrollView {
                        Text(detail).font(.honeyMono(size: 11)).foregroundStyle(Color.honeyMuted)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(maxWidth: 520, maxHeight: 180)
                    .background(Color.honeySurface2, in: RoundedRectangle(cornerRadius: Honey.Radius.small.value, style: .continuous))
                }
                HStack(spacing: 10) {
                    if failure.canRetry {
                        if failure.offersSudo {
                            Button("Try Again") { remote.load() }.buttonStyle(.honeyGlass)
                            Button("Open with sudo") { remote.load(elevated: true) }.buttonStyle(.honeyProminent)
                        } else {
                            Button("Try Again") { remote.load() }.buttonStyle(.honeyProminent)
                        }
                    }
                }
                .padding(.top, 6)
            case .ready:
                EmptyView()
            }
        }
        .padding(24)
        .padding(.bottom, 40) // clear of the status bar
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.honeySurface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(remote.location.description)
        .onChange(of: remote.phase) { _, phase in
            if case .failed(let failure) = phase { AccessibilityNotification.Announcement(failure.title + ". " + failure.text).post() }
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 34, weight: .semibold))
            .foregroundStyle(Color.honeyMuted)
            .accessibilityHidden(true)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.honey(.title3, weight: .heavy)).multilineTextAlignment(.center)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.honey(.body)).foregroundStyle(Color.honeyMuted).multilineTextAlignment(.center)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 420)
    }
}
