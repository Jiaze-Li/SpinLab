import Foundation

/// Says on stderr how far a long agent command is, so that whoever waits can tell work from a hang. Stdout stays the answer
/// alone. A line when a step starts, then one every `interval` seconds with the count inside the step.
final class AgentProgress: @unchecked Sendable {
    struct Step: Sendable {
        /// The name of the step in the answer of the command.
        var key: String
        /// What the researcher reads.
        var text: String
    }

    private let steps: [Step]
    private let write: @Sendable (String) -> Void
    private let lock = NSLock()
    private let timer: any DispatchSourceTimer
    private var current: Int?
    private var counted: (done: Int, total: Int)?
    private var began = Date()
    private var taken: [String: Double] = [:]

    init(_ steps: [Step], interval: TimeInterval = 20, write: @escaping @Sendable (String) -> Void) {
        self.steps = steps
        self.write = write
        timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.beat() }
        timer.resume()
    }

    deinit { timer.cancel() }

    /// Starts a step and closes the one before it.
    func begin(_ key: String) {
        guard let index = steps.firstIndex(where: { $0.key == key }) else { return }
        let line = lock.withLock { () -> String in
            close()
            (current, counted, began) = (index, nil, Date())
            return text(index)
        }
        write(line)
    }

    /// How many items of the step that runs are done. Printed with the next line, not at once.
    func count(_ done: Int, _ total: Int) { lock.withLock { counted = (done, total) } }

    /// Seconds of every step so far; closes the one that runs.
    func finish() -> [String: Double] {
        lock.withLock { () -> [String: Double] in
            close()
            current = nil
            return taken
        }
    }

    /// What the timer does every `interval` seconds.
    func beat() {
        let line = lock.withLock { () -> String? in
            guard let current else { return nil }
            let count = counted.map { "，\($0.done)/\($0.total)" } ?? ""
            return "\(text(current))\(count)，已 \(Int(Date().timeIntervalSince(began).rounded())) 秒"
        }
        if let line { write(line) }
    }

    private func text(_ index: Int) -> String { "SpinLab [\(index + 1)/\(steps.count)] \(steps[index].text)" }

    private func close() {
        guard let current else { return }
        taken[steps[current].key, default: 0] += (Date().timeIntervalSince(began) * 10).rounded() / 10
    }

    /// The writer of the real command.
    static func toStandardError(_ line: String) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }
}
