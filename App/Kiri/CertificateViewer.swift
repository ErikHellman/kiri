import AppKit
import CryptoKit
import KiriKit
import SwiftUI

/// A certificate or a provisioning profile (`MediaKind.certificate`): whose
/// it is, who made it, until when, and its fingerprint. Kiri only reads
/// what it says; whether to trust it is for the Keychain.
final class CertificateViewer: MediaContent {
    let model = CertificateModel()
    private let format: MediaKind.CertificateFormat
    private let host: ReadingHost<CertificateView>
    var onDetails: (([String]) -> Void)?
    private var generation = 0

    init(format: MediaKind.CertificateFormat) {
        self.format = format
        host = ReadingHost(rootView: CertificateView(model: model))
        host.sizingOptions = []
    }

    var view: NSView { host }
    var keyView: NSView { host }

    func load(_ url: URL) {
        generation += 1
        let generation = generation, format = format
        model.url = url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let content = CertificateContent(url: url, format: format)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.model.content = content
                    self.model.failed = content == nil
                    self.onDetails?(content.map { [CertificateText.state(starts: $0.starts, expires: $0.expires).text] } ?? [])
                }
            }
        }
    }

    func stop() { generation += 1 }
    func zoom(_ step: MediaZoom) -> Bool { false }

    func zoomGesture(_ event: NSEvent) -> Bool? {
        TextZoom.gesture(event)
        return true
    }
}

/// Takes the keyboard, so that the keys go to the file that shows.
final class ReadingHost<Content: View>: NSHostingView<Content> {
    override var acceptsFirstResponder: Bool { true }
}

/// What a file holds, read off the main thread.
nonisolated struct CertificateContent: Sendable {
    struct Item: Sendable, Identifiable {
        let id: Int
        let certificate: Certificate
        let sha256: String
        let sha1: String

        init(id: Int, certificate: Certificate) {
            self.id = id
            self.certificate = certificate
            sha256 = Certificate.hex(SHA256.hash(data: certificate.bytes))
            sha1 = Certificate.hex(Insecure.SHA1.hash(data: certificate.bytes))
        }
    }

    let profile: ProvisioningProfile?
    let items: [Item]
    var starts: Date? { profile == nil ? items.first?.certificate.starts : profile?.created }
    var expires: Date? { profile == nil ? items.first?.certificate.expires : profile?.expires }

    init?(url: URL, format: MediaKind.CertificateFormat) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // (One is a few thousand bytes; a profile, some tens of thousands.)
        guard let data = try? handle.read(upToCount: 16 << 20) else { return nil }
        switch format {
        case .certificate:
            guard let certificate = Certificate(data) else { return nil }
            profile = nil
            items = [Item(id: 0, certificate: certificate)]
        case .profile:
            guard let profile = ProvisioningProfile(data) else { return nil }
            self.profile = profile
            items = profile.certificates.enumerated().map { Item(id: $0.offset, certificate: $0.element) }
        }
    }
}

@Observable final class CertificateModel {
    var url: URL?
    var content: CertificateContent?
    var failed = false
}

enum CertificateText {
    static func date(_ date: Date?) -> String { date?.formatted(date: .long, time: .shortened) ?? "—" }

    /// "Valid until 24 December 2027", and whether that is good news.
    static func state(starts: Date?, expires: Date?, now: Date = Date()) -> (text: String, isValid: Bool) {
        let day = { (date: Date) in date.formatted(date: .abbreviated, time: .omitted) }
        if let expires, expires < now { return ("Expired \(day(expires))", false) }
        if let starts, starts > now { return ("Not valid until \(day(starts))", false) }
        return (expires.map { "Valid until \(day($0))" } ?? "Doesn’t say when it expires", true)
    }
}

struct CertificateView: View {
    let model: CertificateModel
    @AppStorage(Prefs.textScaleKey) private var textScale = 1.0

    private var scale: CGFloat { CGFloat(textScale) }

    var body: some View {
        if model.failed {
            ViewerMessage(symbol: FileIcon.certificate.symbol, title: "Kiri can’t read this certificate",
                          detail: "The file is damaged, or isn’t a certificate.", url: model.url)
        } else if let content = model.content {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if let profile = content.profile { self.profile(profile) }
                    ForEach(content.items) { item in
                        if content.profile != nil, item.id == 0 { FactsLabel(content.items.count == 1 ? "Certificate" : "Certificates", scale: scale) }
                        certificate(item, isWhole: content.profile == nil)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, 32)
                // Clear of the status bar.
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity)
            }
        } else {
            Color.clear
        }
    }

    private func title(_ name: String, _ detail: String, starts: Date?, expires: Date?, isWhole: Bool) -> some View {
        let state = CertificateText.state(starts: starts, expires: expires)
        return VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.honey(isWhole ? .title2 : .headline, weight: .bold, scale: scale)).foregroundStyle(Color.honeyFg)
            Text(detail).font(.honey(.subheadline, weight: .semibold, scale: scale)).foregroundStyle(Color.honeyMuted)
            Label(state.text, systemImage: state.isValid ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.honey(.subheadline, weight: .bold, scale: scale))
                .foregroundStyle(state.isValid ? Color.honeyMuted : Color.honeyFg)
                .padding(.top, 2)
        }
    }

    private func certificate(_ item: CertificateContent.Item, isWhole: Bool) -> some View {
        let certificate = item.certificate
        return VStack(alignment: .leading, spacing: 16) {
            title(certificate.name, certificate.isSelfSigned ? "Signed by itself" : "Issued by \(certificate.issuerName)",
                  starts: certificate.starts, expires: certificate.expires, isWhole: isWhole)
            FactsTable("Belongs to", certificate.subject.map { ($0.name, $0.value) }, scale: scale)
            if !certificate.names.isEmpty { FactsTable("Is for", [("Names", certificate.names.joined(separator: "\n"))], scale: scale) }
            if !certificate.isSelfSigned { FactsTable("Issued by", certificate.issuer.map { ($0.name, $0.value) }, scale: scale) }
            FactsTable("Details", [
                ("Valid from", CertificateText.date(certificate.starts)), ("Expires", CertificateText.date(certificate.expires)),
                ("Key", certificate.key), ("Signature", certificate.signature), ("Can sign others", certificate.isAuthority ? "Yes" : "No"),
                ("Serial number", certificate.serial), ("SHA-256", item.sha256), ("SHA-1", item.sha1),
            ], scale: scale)
        }
    }

    private func profile(_ profile: ProvisioningProfile) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            title(profile.name, "Provisioning profile", starts: profile.created, expires: profile.expires, isWhole: true)
            FactsTable("Details", [
                ("App", profile.appID ?? "—"), ("Team", profile.team ?? "—"),
                ("Platforms", profile.platforms.map { $0 == "OSX" ? "macOS" : $0 }.joined(separator: ", ")),
                ("Devices", profile.allDevices ? "All" : profile.devices.map { $0.formatted() } ?? "—"),
                ("Made", CertificateText.date(profile.created)), ("Expires", CertificateText.date(profile.expires)), ("UUID", profile.uuid ?? "—"),
            ], scale: scale)
            if !profile.entitlements.isEmpty { FactsTable("What the app may do", profile.entitlements.map { ($0.name, $0.value) }, scale: scale) }
        }
    }
}

struct FactsLabel: View {
    let text: String
    let scale: CGFloat

    init(_ text: String, scale: CGFloat) {
        self.text = text
        self.scale = scale
    }

    var body: some View {
        Text(text).font(.honeySectionLabel(scale: scale)).textCase(.uppercase).tracking(0.7).foregroundStyle(Color.honeyMuted)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Names and values under a label, a line between each.
struct FactsTable: View {
    let title: String
    let rows: [(name: String, value: String)]
    let scale: CGFloat

    init(_ title: String, _ rows: [(String, String)], scale: CGFloat) {
        self.title = title
        self.rows = rows.filter { !$0.1.isEmpty }
        self.scale = scale
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FactsLabel(title, scale: scale).padding(.bottom, 6)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(row.name).foregroundStyle(Color.honeyMuted).frame(width: 170 * scale, alignment: .leading)
                    Text(row.value).foregroundStyle(Color.honeyFg).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.honey(.body, scale: scale))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 7)
                .overlay(alignment: .bottom) { Color.honeyLine.frame(height: 1) }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
