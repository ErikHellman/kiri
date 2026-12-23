import KiriKit
import SwiftUI

/// The git branch in the top bar, with a dot while the repository has
/// uncommitted changes. It lies on the canvas with no glass of its own,
/// because it isn't a button; in a narrow window only the symbol and the
/// dot stay.
struct BranchLabel: View {
    let state: GitState
    let compact: Bool
    @Environment(\.honeyAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A row narrower than this has room for the symbol only.
    static let fullWidth = 760.0

    var body: some View {
        let motion = HoneyMotion(appearance, systemReduced: reduceMotion)
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 12, weight: .semibold))
            if !compact {
                Text(state.label)
                    .font(.honey(.subheadline, weight: .semibold))
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            if state.isDirty {
                Circle().fill(Color.honeyAccentInk).frame(width: 7, height: 7)
                    .transition(motion.reduced ? .opacity : .scale.combined(with: .opacity))
            }
        }
        .foregroundStyle(Color.honeyMuted)
        .fixedSize()
        .padding(.horizontal, 4)
        .frame(height: 30)
        .animation(motion.shape, value: state)
        // The window moves by it, as by the empty canvas around it.
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
        .help(state.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Git branch")
        .accessibilityValue(state.spoken)
        .accessibilityAddTraits(.isStaticText)
    }
}
