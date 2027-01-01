import AppKit
import KiriKit
import SwiftUI

extension View {
    /// Makes this view work as the title bar of `window`: a drag moves the
    /// window, and a double-click does what System Settings says.
    func titleBar(of window: @escaping () -> NSWindow?) -> some View {
        contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .simultaneousGesture(TapGesture(count: 2).onEnded { window()?.performTitleBarDoubleClick() })
            // Also the first click on a window that is not in front, as a title bar does.
            .allowsWindowActivationEvents(true)
    }
}

extension NSWindow {
    /// What a double-click on the title bar does in other apps. AppKit does
    /// this only for its own title bar, and Kiri's top bar covers that.
    func performTitleBarDoubleClick() {
        // A title bar in full screen has nowhere to go.
        guard !styleMask.contains(.fullScreen) else { return }
        // Read each time: the person can change it while Kiri runs.
        switch TitleBarAction(setting: UserDefaults.standard.string(forKey: TitleBarAction.key)) {
        case .fill:
            // Window ▸ Fill has no public method. Without it, a zoom is
            // the nearest: a document window zooms to the whole screen.
            #if KIRI_APPSTORE
            performZoom(nil)
            #else
            let fill = Selector(("_zoomFill:"))
            if responds(to: fill) { perform(fill, with: nil) } else { performZoom(nil) }
            #endif
        case .zoom: performZoom(nil)
        case .minimize: performMiniaturize(nil)
        case .nothing: break
        }
    }
}
