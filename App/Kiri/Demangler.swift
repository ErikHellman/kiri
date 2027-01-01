import Foundation
import KiriKit
#if KIRI_APPSTORE && canImport(Runtime) && compiler(>=6.4)
import Runtime
#endif

/// Names of symbols as a person wrote them: `_$s4Kiri11DocumentTabC` is
/// "Kiri.DocumentTab", `__ZN3app4openEv` is "app::open()".
///
/// The work is done by the runtimes of C++ and Swift, which are part of
/// macOS. Both functions are looked up when the first program opens; Swift's
/// isn't documented, so a macOS without it shows the names as they are. The
/// App Store edition uses Swift's public function instead, which macOS has
/// since version 27.
nonisolated enum Demangler {
    private typealias CXXDemangle = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?,
                                                    UnsafeMutablePointer<Int32>?) -> UnsafeMutablePointer<CChar>?
    #if !KIRI_APPSTORE
    private typealias SwiftDemangle = @convention(c) (UnsafePointer<CChar>, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?,
                                                      UInt32) -> UnsafeMutablePointer<CChar>?
    private static let swift: SwiftDemangle? = function("swift_demangle")
    #endif

    private static let cxx: CXXDemangle? = function("__cxa_demangle")

    private static func function<F>(_ name: String) -> F? {
        // (RTLD_DEFAULT: in whatever library of the process has it.)
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: F.self) }
    }

    /// Longer names stay as they are.
    private static let longest = 4096

    static func readable(_ name: String, format: MediaKind.ProgramFormat, architecture: String) -> String {
        let plain = SymbolName.plain(name, format: format, architecture: architecture)
        guard plain.utf8.count > 3, plain.utf8.count <= longest else { return plain }
        if plain.hasPrefix("_Z") || plain.hasPrefix("___Z") {
            guard let cxx else { return plain }
            var status: Int32 = 0
            return text(cxx(plain, nil, nil, &status)).map(SymbolName.rust) ?? plain
        }
        if plain.hasPrefix("$s") || plain.hasPrefix("$S") || plain.hasPrefix("$e") || plain.hasPrefix("_T0") {
            return swiftName(plain) ?? plain
        }
        return plain
    }

    /// A Swift name, or nil where nothing can read it.
    private static func swiftName(_ name: String) -> String? {
        #if KIRI_APPSTORE
        #if canImport(Runtime) && compiler(>=6.4)
        if #available(macOS 27, *) { return try? demangle(name) }
        #endif
        return nil
        #else
        guard let swift else { return nil }
        return text(swift(name, name.utf8.count, nil, nil, 0))
        #endif
    }

    private static func text(_ result: UnsafeMutablePointer<CChar>?) -> String? {
        guard let result else { return nil }
        defer { free(result) }
        return String(cString: result)
    }

    /// The names of `symbols`, made on several threads. Each has a large
    /// stack: both functions call themselves for every part of a name.
    static func readable(_ symbols: [ProgramSymbol], format: MediaKind.ProgramFormat, architecture: String,
                         isCancelled: @escaping @Sendable () -> Bool) -> [String] {
        let workers = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 1, symbols.count / 2000 + 1))
        let size = (symbols.count + workers - 1) / workers
        let parts = Parts(count: workers), group = DispatchGroup()
        for worker in 0..<workers {
            let range = min(symbols.count, worker * size)..<min(symbols.count, (worker + 1) * size)
            group.enter()
            let thread = Thread {
                parts.set(worker, range.map { i in
                    i & 0xFF == 0 && isCancelled() ? "" : readable(symbols[i].name, format: format, architecture: architecture)
                })
                group.leave()
            }
            thread.stackSize = 16 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        group.wait()
        return parts.all
    }

    private final class Parts: @unchecked Sendable {
        private let lock = NSLock()
        private var parts: [[String]]
        init(count: Int) { parts = Array(repeating: [], count: count) }
        func set(_ i: Int, _ names: [String]) { lock.withLock { parts[i] = names } }
        var all: [String] { lock.withLock { parts.flatMap { $0 } } }
    }
}
