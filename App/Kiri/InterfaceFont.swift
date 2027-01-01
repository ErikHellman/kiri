import KiriKit
import SwiftUI

/// The font of the interface and of the previews (Settings ▸ Appearance ▸ Interface
/// font): Nunito, or the font of macOS. `Honey.typeface` holds it in memory,
/// so every window follows a choice at once; here it is read and saved.
/// The font of the text that the person edits is `EditorFont`'s.
enum InterfaceFont {
    /// Call once at launch, before the first window.
    static func start() {
        Honey.typeface = Honey.Typeface(saved: UserDefaults.standard.string(forKey: Prefs.interfaceFontKey))
    }

    static func choose(_ typeface: Honey.Typeface) {
        guard typeface != Honey.typeface else { return }
        // At once, whatever animation the control's own change has: text in
        // another font takes another width, and every line would slide.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { Honey.typeface = typeface }
        // (Nunito is the default, and saves nothing.)
        let value: String? = typeface == .nunito ? nil : typeface.rawValue
        #if DEBUG || KIRI_SELFTEST
        // A test launch leaves the person's preferences as they are.
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.interfaceFontKey, value); return }
        #endif
        if let value { UserDefaults.standard.set(value, forKey: Prefs.interfaceFontKey) } else {
            UserDefaults.standard.removeObject(forKey: Prefs.interfaceFontKey)
        }
    }
}
