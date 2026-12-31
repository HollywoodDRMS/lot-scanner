import Foundation

/// How long each step of reading a card takes. Only counts on the test iPhone.
enum Stopwatch {
    static let on = UserDefaults.standard.bool(forKey: "testLot") || UserDefaults.standard.string(forKey: "fakeCamera") != nil
    private static let lock = NSLock()
    private static var total: [String: (seconds: Double, times: Int)] = [:]

    @discardableResult
    static func time<T>(_ step: String, _ work: () throws -> T) rethrows -> T {
        guard on else { return try work() }
        let started = Date()
        defer {
            lock.lock()
            total[step, default: (0, 0)].seconds += Date().timeIntervalSince(started)
            total[step, default: (0, 0)].times += 1
            lock.unlock()
        }
        return try work()
    }

    static var report: String {
        lock.lock()
        defer { lock.unlock() }
        return total.sorted { $0.value.seconds > $1.value.seconds }
            .map { "\($0.key): \($0.value.times) x \(String(format: "%.3f", $0.value.seconds / Double($0.value.times))) s = \(String(format: "%.1f", $0.value.seconds)) s" }
            .joined(separator: "\n") + "\n"
    }
}
