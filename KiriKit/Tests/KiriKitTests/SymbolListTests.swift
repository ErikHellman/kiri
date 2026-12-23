import Foundation
import Testing
@testable import KiriKit

@Suite struct SymbolListTests {
    private let list = SymbolList(symbols: [
        ProgramSymbol(name: "_zebra", kind: .function, scope: .exported, address: 0x20),
        ProgramSymbol(name: "__ZN3app4openEv", kind: .function, scope: .internal, address: 0x10),
        ProgramSymbol(name: "_puts", kind: .function, scope: .imported, library: "libSystem"),
        ProgramSymbol(name: "_Apple", kind: .data, scope: .exported, address: 0x30),
    ], names: ["zebra", "app::open()", "puts", "Apple"])

    private func names(_ filter: SymbolList.Filter = .init(), _ sort: SymbolList.Sort = .init()) -> [String] {
        list.rows(filter, sort).map { list.names[Int($0)] }
    }

    @Test func sorts() {
        #expect(names() == ["app::open()", "Apple", "puts", "zebra"])
        #expect(names(.init(), .init(column: .name, ascending: false)) == ["zebra", "puts", "Apple", "app::open()"])
        // What has no address comes last.
        #expect(names(.init(), .init(column: .address)) == ["app::open()", "zebra", "Apple", "puts"])
        #expect(names(.init(), .init(column: .kind)) == ["app::open()", "puts", "zebra", "Apple"])
        #expect(names(.init(), .init(column: .scope)) == ["Apple", "zebra", "puts", "app::open()"])
    }

    @Test func filters() {
        #expect(names(.init(text: " APP ")) == ["app::open()", "Apple"])
        // By the name in the file too.
        #expect(names(.init(text: "ZN3")) == ["app::open()"])
        #expect(names(.init(text: "p", scope: .imported)) == ["puts"])
        #expect(names(.init(text: "nothing")).isEmpty)
        #expect(list.exported == 2 && list.imported == 1 && list.internal == 1)
    }

    @Test func readsNames() {
        #expect(SymbolName.plain("_main", format: .machO, architecture: "arm64") == "main")
        #expect(SymbolName.plain("_main", format: .elf, architecture: "arm64") == "_main")
        #expect(SymbolName.plain("_main", format: .pe, architecture: "x86") == "main")
        #expect(SymbolName.rust("core::fmt::Formatter::pad::h0123456789abcdef") == "core::fmt::Formatter::pad")
        #expect(SymbolName.rust("_$LT$alloc..string..String$u20$as$u20$core..fmt..Debug$GT$::fmt::h0123456789abcdef")
            == "<alloc::string::String as core::fmt::Debug>::fmt")
        #expect(SymbolName.rust("app::open()") == "app::open()")
    }
}
