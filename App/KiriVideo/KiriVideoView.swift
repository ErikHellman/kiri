import AppKit
import AVFoundation
import AVKit

// Kiri's video player: AVKit's player view, in a framework of its own that
// the app embeds but doesn't link, so AVKit is never loaded at launch. The
// app loads this the first time a video opens and talks to it by name only
// (App/Kiri/VideoViewer.swift): `openURL:` and `stopPlayback`, `keyView`,
// `kiriZoomBy:atPoint:` and `kiriZoomStep:`, and the `KiriVideoInfo`
// notification it posts once it knows the file.
// Nothing here knows the app's own code.

@objc(KiriVideoView) public final class KiriVideoView: NSView {
    private let playerView = AVPlayerView()
    private var loading: Task<Void, Never>?

    public override init(frame: NSRect) {
        super.init(frame: frame)
        playerView.frame = bounds
        playerView.autoresizingMask = [.width, .height]
        playerView.controlsStyle = .floating
        playerView.showsFullScreenToggleButton = true
        playerView.allowsPictureInPicturePlayback = true
        // The app zooms the picture (a pinch or a ⌘-scroll, `kiriZoomBy:atPoint:`).
        playerView.allowsMagnification = true
        addSubview(playerView)
        // A double-click on a zoomed picture fits it again (otherwise
        // it is the player's own).
        let fit = NSClickGestureRecognizer(target: self, action: #selector(fitAgain))
        fit.numberOfClicksRequired = 2
        fit.delegate = self
        playerView.addGestureRecognizer(fit)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    /// What takes the keyboard: Space plays and pauses, the arrows step.
    @objc public var keyView: NSView { playerView }

    /// Shows the movie or sound at `url`, paused at its start, and posts
    /// `KiriVideoInfo` once it knows whether it plays, its size and length.
    @objc(openURL:) public func open(_ url: NSURL) {
        loading?.cancel()
        let asset = AVURLAsset(url: url as URL)
        playerView.player?.pause()
        playerView.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        loading = Task { @MainActor [weak self] in
            var info: [String: Any] = [:]
            do {
                let (playable, duration) = try await asset.load(.isPlayable, .duration)
                info["playable"] = playable
                if duration.isNumeric { info["duration"] = duration.seconds }
                let tracks = try await asset.loadTracks(withMediaType: .video)
                info["hasVideo"] = !tracks.isEmpty
                if let track = tracks.first {
                    let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
                    let shown = CGRect(origin: .zero, size: size).applying(transform)
                    info["width"] = Double(abs(shown.width))
                    info["height"] = Double(abs(shown.height))
                }
            } catch {
                info["playable"] = false
                info["error"] = error.localizedDescription
            }
            guard let self, !Task.isCancelled else { return }
            NotificationCenter.default.post(name: Notification.Name("KiriVideoInfo"), object: self, userInfo: info)
        }
    }

    // MARK: Zoom

    /// The steps of View ▸ Bigger Text and Smaller Text (⌘+ and ⌘−) for a video.
    private static let steps: [CGFloat] = [1, 1.25, 1.5, 2, 3, 4, 6, 8, 12, 16]
    private static let largest: CGFloat = 16

    /// Zooms by `amount` (0.1 is 10% larger) around `point`, in this
    /// view's coordinates (a ⌘-scroll).
    @objc(kiriZoomBy:atPoint:) public func zoom(by amount: NSNumber, at point: NSValue) {
        let now = playerView.magnification
        let to = min(Self.largest, max(1, now * (1 + CGFloat(amount.doubleValue))))
        guard abs(to - now) > 0.0001 else { return }
        playerView.setMagnification(to, centeredAt: playerView.convert(point.pointValue, from: self))
    }

    /// A step bigger (1), smaller (-1), or back to fitting (0); returns
    /// the magnification it is at now.
    @objc(kiriZoomStep:) public func zoomStep(_ step: NSNumber) -> NSNumber {
        let now = playerView.magnification
        let to: CGFloat
        switch step.intValue {
        case 1: to = Self.steps.first { $0 > now * 1.01 } ?? Self.largest
        case -1: to = Self.steps.last { $0 < now / 1.01 } ?? 1
        default: to = 1
        }
        playerView.setMagnification(to, centeredAt: NSPoint(x: playerView.bounds.midX, y: playerView.bounds.midY))
        return NSNumber(value: Double(playerView.magnification))
    }

    @objc public var kiriMagnification: NSNumber { NSNumber(value: Double(playerView.magnification)) }

    @objc private func fitAgain() {
        playerView.magnification = 1
    }

    /// The tab is going: it stops, and lets the file go.
    @objc public func stopPlayback() {
        loading?.cancel()
        loading = nil
        playerView.player?.pause()
        playerView.player = nil
        playerView.magnification = 1
    }

    /// Put away (another tab shows): it pauses.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { playerView.player?.pause() }
    }
}

extension KiriVideoView: NSGestureRecognizerDelegate {
    /// Only a zoomed picture's double-click is Kiri's.
    public func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
        playerView.magnification > 1.001
    }
}
