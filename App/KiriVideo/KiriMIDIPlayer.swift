import AVFoundation

// Plays MIDI files with the Mac's own instruments. (The video player plays
// only sound that was recorded.) It lives here so that AVFoundation is not
// loaded at launch. The app talks to it by name (App/Kiri/MIDIViewer.swift):
// `openURL:`, `play`, `pause`, `position`, `duration` and `isPlaying`, and the
// `KiriMIDIInfo` notification that says whether the file plays, and that the
// music ended.

@objc(KiriMIDIPlayer) public final class KiriMIDIPlayer: NSObject {
    private var player: AVMIDIPlayer?
    /// Goes up when another file opens, so a late answer isn't taken for it.
    private var generation = 0

    /// Gets the music at `url` ready. The instruments take a moment to
    /// load, so it does that off the main thread.
    @objc(openURL:) public func open(_ url: NSURL) {
        stop()
        generation += 1
        let generation = generation, url = url as URL
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?
            nonisolated(unsafe) var made: AVMIDIPlayer?
            do {
                let player = try AVMIDIPlayer(contentsOf: url, soundBankURL: nil)
                player.prepareToPlay()
                made = player
            } catch {
                failure = error.localizedDescription
            }
            let why = failure
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.generation == generation else { return }
                    self.player = made
                    self.post(why.map { ["error": $0] } ?? [:])
                }
            }
        }
    }

    @objc public var isPlaying: Bool { player?.isPlaying ?? false }
    /// In seconds.
    @objc public var duration: Double { player?.duration ?? 0 }
    @objc public var position: Double {
        get { player?.currentPosition ?? 0 }
        set { player?.currentPosition = min(max(0, newValue), duration) }
    }

    @objc public func play() {
        guard let player, !player.isPlaying else { return }
        if player.currentPosition >= player.duration - 0.05 { player.currentPosition = 0 }
        let generation = generation
        player.play { @Sendable [weak self] in
            // Called when it is paused, too.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation, let player = self.player, player.currentPosition >= player.duration - 0.05 else { return }
                    self.post(["ended": true])
                }
            }
        }
    }

    @objc public func pause() { player?.stop() }

    @objc public func stop() {
        generation += 1
        player?.stop()
        player = nil
    }

    private func post(_ info: [String: Any]) {
        NotificationCenter.default.post(name: Notification.Name("KiriMIDIInfo"), object: self, userInfo: info)
    }
}
