import Foundation

/// A speed test's limit: as written on a developer's Mac, three times that on
/// CI (GitHub sets `CI`), whose shared runners are slower, vary from run to
/// run and run the other suites at the same time. The limits there catch a
/// change that makes something several times slower, not a busy runner.
func timeLimit(_ limit: Duration) -> Duration {
    let environment = ProcessInfo.processInfo.environment
    return environment["CI"] == nil && environment["GITHUB_ACTIONS"] == nil ? limit : limit * 3
}

/// The result of `work`, and the processor time that its thread used for it.
/// For work of a second or more: while the other tests use all processors,
/// a clock on the wall also counts the time that the work waits for one.
func processorTime<T>(of work: () throws -> T) rethrows -> (result: T, time: Duration) {
    func now() -> Duration {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return .seconds(time.tv_sec) + .nanoseconds(time.tv_nsec)
    }
    let start = now()
    let result = try work()
    return (result, now() - start)
}
