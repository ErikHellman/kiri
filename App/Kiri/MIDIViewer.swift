import AppKit
import KiriKit
import SwiftUI

/// A MIDI file (`MediaKind.midi`): the notes of a piece of music, which the
/// Mac's own instruments play. It shows the title, the length, the tempo and
/// the tracks (`MIDIFile`), with a button to play and a place to seek. Space
/// plays and pauses, and the left and right arrows go five seconds.
///
/// What plays is in `KiriVideo.framework` (`VideoPlugin`), which loads the
/// first time that something is to be played.
final class MIDIViewer: MediaContent {
    let model = MIDIModel()
    private let host: MIDIHost
    var onDetails: (([String]) -> Void)?
    private var player: NSObject?
    private var generation = 0
    private var timer: Timer?
    nonisolated(unsafe) private var observer: NSObjectProtocol?

    init() {
        host = MIDIHost(rootView: MIDIView(model: model))
        host.sizingOptions = []
        host.viewer = self
        model.toggle = { [weak self] in self?.toggle() }
        model.seek = { [weak self] in self?.seek(to: $0) }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var view: NSView { host }
    var keyView: NSView { host }

    func load(_ url: URL) {
        stop()
        generation += 1
        let generation = generation
        model.url = url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let file = MIDIFile(url: url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.show(file, url)
                }
            }
        }
    }

    private func show(_ file: MIDIFile?, _ url: URL) {
        guard let file else { return failed("The file is damaged, or isn’t MIDI.") }
        model.file = file
        model.duration = file.duration
        onDetails?([MediaText.duration(file.duration), file.tracks.count == 1 ? "1 track" : "\(file.tracks.count) tracks"])
        guard let player = player ?? makePlayer() else {
            return failed("Kiri’s player is missing from the app. Installing Kiri again puts it back.")
        }
        player.perform(NSSelectorFromString("openURL:"), with: url as NSURL)
    }

    private func makePlayer() -> NSObject? {
        guard let made = VideoPlugin.midiClass?.init() else { return nil }
        player = made
        observer = NotificationCenter.default.addObserver(forName: Notification.Name("KiriMIDIInfo"), object: made, queue: .main) { [weak self] note in
            let error = note.userInfo?["error"] as? String, ended = note.userInfo?["ended"] != nil
            MainActor.assumeIsolated {
                guard let self else { return }
                if let error { return self.failed(error) }
                if ended {
                    self.pause()
                    self.model.position = 0
                    self.player?.setValue(0.0, forKey: "position")
                } else {
                    self.model.isReady = true
                    if let duration = self.player?.value(forKey: "duration") as? Double, duration > 0 { self.model.duration = duration }
                }
            }
        }
        return made
    }

    private func failed(_ why: String) {
        stop()
        model.failure = why
        onDetails?([])
    }

    // MARK: Playing

    func toggle() { model.isPlaying ? pause() : play() }

    private func play() {
        guard model.isReady, let player else { return }
        player.perform(NSSelectorFromString("play"))
        model.isPlaying = true
        // Only while it plays.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let position = self.player?.value(forKey: "position") as? Double else { return }
                self.model.position = min(position, self.model.duration)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func pause() {
        timer?.invalidate()
        timer = nil
        player?.perform(NSSelectorFromString("pause"))
        model.isPlaying = false
    }

    func seek(to seconds: Double) {
        guard model.isReady else { return }
        let to = min(max(0, seconds), model.duration)
        player?.setValue(to, forKey: "position")
        model.position = to
    }

    func stop() {
        generation += 1
        pause()
        player?.perform(NSSelectorFromString("stop"))
        model.isReady = false
        model.failure = nil
        model.position = 0
    }

    func zoom(_ step: MediaZoom) -> Bool { false }

    func zoomGesture(_ event: NSEvent) -> Bool? {
        TextZoom.gesture(event)
        return true
    }
}

/// Takes the keys, and pauses the music when the tab is put away.
private final class MIDIHost: NSHostingView<MIDIView> {
    weak var viewer: MIDIViewer?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard let viewer, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return super.keyDown(with: event) }
        switch event.specialKey {
        case .leftArrow: viewer.seek(to: viewer.model.position - 5)
        case .rightArrow: viewer.seek(to: viewer.model.position + 5)
        default:
            guard event.charactersIgnoringModifiers == " " else { return super.keyDown(with: event) }
            viewer.toggle()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { viewer?.pause() }
    }
}

@Observable final class MIDIModel {
    var url: URL?
    var file: MIDIFile?
    var failure: String?
    var isReady = false
    var isPlaying = false
    var position = 0.0
    var duration = 0.0
    @ObservationIgnored var toggle: (() -> Void)?
    @ObservationIgnored var seek: ((Double) -> Void)?
}

struct MIDIView: View {
    let model: MIDIModel
    @AppStorage(Prefs.textScaleKey) private var textScale = 1.0

    private var scale: CGFloat { CGFloat(textScale) }

    var body: some View {
        if let failure = model.failure {
            ViewerMessage(symbol: FileIcon.midi.symbol, title: "Kiri can’t play this", detail: failure, url: model.url)
        } else if let file = model.file {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    title(file)
                    controls
                    if !file.tracks.isEmpty { tracks(file) }
                }
                .frame(maxWidth: 560, alignment: .leading)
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

    private func title(_ file: MIDIFile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(file.title ?? model.url?.deletingPathExtension().lastPathComponent ?? "MIDI")
                .font(.honey(.title2, weight: .bold, scale: scale))
                .foregroundStyle(Color.honeyFg)
                .textSelection(.enabled)
            Text([file.tempoText, file.timeSignature.map { "\($0) time" }].compactMap(\.self).joined(separator: " · "))
                .font(.honey(.subheadline, weight: .semibold, scale: scale))
                .foregroundStyle(Color.honeyMuted)
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { model.toggle?() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.honeyAccentFg)
                    .frame(width: 44, height: 44)
                    .background(Color.honeyAccent, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(model.isReady ? 1 : 0.5)
            .disabled(!model.isReady)
            .help(model.isPlaying ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            time(model.position)
            Slider(value: Binding(get: { model.position }, set: { model.seek?($0) }), in: 0...max(0.1, model.duration)) { Text("Position") }
                .labelsHidden()
                .tint(Color.honeyAccent)
                .disabled(!model.isReady)
                .accessibilityValue(MediaText.duration(model.position))
            time(model.duration)
        }
        .padding(14)
        .background(Color.honeySurface2.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func time(_ seconds: Double) -> some View {
        Text(MediaText.duration(seconds.rounded(.down))).font(.honey(.subheadline, weight: .semibold)).monospacedDigit().foregroundStyle(Color.honeyMuted)
    }

    private func tracks(_ file: MIDIFile) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Tracks").font(.honeySectionLabel(scale: scale)).textCase(.uppercase).tracking(0.7).foregroundStyle(Color.honeyMuted)
                .padding(.bottom, 6)
            ForEach(Array(file.tracks.enumerated()), id: \.offset) { index, track in
                HStack {
                    Text(track.name ?? "Track \(index + 1)").foregroundStyle(Color.honeyFg).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(track.notes == 1 ? "1 note" : "\(track.notes.formatted()) notes").foregroundStyle(Color.honeyMuted).monospacedDigit()
                }
                .font(.honey(.body, scale: scale))
                .padding(.vertical, 7)
                .overlay(alignment: .bottom) { Color.honeyLine.frame(height: 1) }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
