import Foundation
import Testing
@testable import KiriKit

@Suite struct RecentListTests {
    private func file(_ name: String) -> URL { URL(fileURLWithPath: "/Users/erik/\(name)", isDirectory: false) }

    @Test func aNewFileComesFirst() {
        #expect(RecentList.noting(file("a"), in: [], limit: 10) == [file("a")])
        #expect(RecentList.noting(file("b"), in: [file("a")], limit: 10) == [file("b"), file("a")])
    }

    @Test func aFileThatIsInTheListMovesUp() {
        let list = [file("a"), file("b"), file("c")]
        #expect(RecentList.noting(file("c"), in: list, limit: 10) == [file("c"), file("a"), file("b")])
        #expect(RecentList.noting(file("a"), in: list, limit: 10) == list)
    }

    @Test func aFolderIsTheSameWithASlashAtItsEnd() {
        let folder = URL(fileURLWithPath: "/Users/erik/project", isDirectory: true)
        let bare = URL(fileURLWithPath: "/Users/erik/project", isDirectory: false)
        #expect(RecentList.noting(folder, in: [file("a"), bare], limit: 10) == [folder, file("a")])
    }

    @Test func theOldestGoesAtTheLimit() {
        let list = [file("a"), file("b"), file("c")]
        #expect(RecentList.noting(file("d"), in: list, limit: 3) == [file("d"), file("a"), file("b")])
        // System Settings can turn recent items off.
        #expect(RecentList.noting(file("d"), in: list, limit: 0).isEmpty)
    }
}
