import Testing
@testable import KiriKit

@Suite struct TitleBarActionTests {
    @Test func eachChoiceOfSystemSettingsHasItsAction() {
        #expect(TitleBarAction(setting: "Fill") == .fill)
        #expect(TitleBarAction(setting: "Maximize") == .zoom)
        #expect(TitleBarAction(setting: "Minimize") == .minimize)
        #expect(TitleBarAction(setting: "None") == .nothing)
    }

    @Test func withoutAKnownChoiceItZooms() {
        #expect(TitleBarAction(setting: nil) == .zoom)
        #expect(TitleBarAction(setting: "") == .zoom)
        #expect(TitleBarAction(setting: "Something new") == .zoom)
    }
}
