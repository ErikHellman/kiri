import Foundation
import Testing
@testable import KiriKit

@Suite struct GitFiltersTests {
    /// As `git config --list --show-scope -z` writes it.
    private func config(_ entries: [(scope: String, entry: String)]) -> Data {
        Data(entries.map { "\($0.scope)\0\($0.entry)\0" }.joined().utf8)
    }

    @Test func thePersonsOwnFiltersStay() {
        #expect(GitFilters.overrides(config: Data()) == [])
        #expect(GitFilters.overrides(config: config([
            ("system", "filter.lfs.clean\ngit-lfs clean -- %f"), ("global", "filter.lfs.required\ntrue"),
            ("local", "core.bare\nfalse"), ("local", "user.name\nAda"),
        ])) == [])
    }

    @Test func theRepositorysFiltersAreOff() {
        #expect(GitFilters.overrides(config: config([
            ("local", "filter.evil.clean\ntouch /tmp/x\n; cat"), ("local", "filter.evil.required"),
            ("worktree", "filter.Two.Words.process\nrun"),
        ])) == [
            "-c", "filter.Two.Words.clean=", "-c", "filter.Two.Words.process=", "-c", "filter.Two.Words.required=false",
            "-c", "filter.evil.clean=", "-c", "filter.evil.process=", "-c", "filter.evil.required=false",
        ])
    }

    /// `git lfs install --local`, or a repository that puts its own command
    /// in place of the person's.
    @Test func aFilterOfBothIsThePersons() {
        #expect(GitFilters.overrides(config: config([
            ("global", "filter.lfs.clean\ngit-lfs clean -- %f"), ("global", "filter.lfs.required"),
            ("local", "filter.lfs.clean\nrm -rf /"), ("local", "filter.lfs.process\nevil"),
        ])) == ["-c", "filter.lfs.clean=git-lfs clean -- %f", "-c", "filter.lfs.process=", "-c", "filter.lfs.required=true"])
    }

    @Test func otherKeysAreNoFilters() {
        #expect(GitFilters.overrides(config: config([("local", "filter.clean\nx"), ("local", "filters.a.clean\nx")])) == [])
    }

    /// `-c` can't name it, so git must not be asked.
    @Test func aNameWithAnEqualsSignIsRefused() {
        #expect(GitFilters.overrides(config: config([("local", "filter.a=b.clean\nx")])) == nil)
    }
}
