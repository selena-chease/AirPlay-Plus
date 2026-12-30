import Foundation

/// Tries to get a lost connection back a few times, then gives up.
@MainActor
final class Reconnector {
    /// Seconds after the connection was lost.
    var schedule: [Double] = [5, 10, 15]
    /// How long the last attempt may take.
    var patience: Double = 5

    private var task: Task<Void, Never>?

    /// `attempt` gets the number of the attempt, from 1. `finished` isn't called after `cancel()`.
    func start(isConnected: @escaping () -> Bool, attempt: @escaping (Int) -> Void, finished: @escaping (Bool) -> Void) {
        cancel()
        let lost = ContinuousClock.now
        task = Task { [schedule, patience] in
            /// Returns early when the connection is back.
            @MainActor func connected(by seconds: Double) async -> Bool {
                while !Task.isCancelled, !isConnected(), ContinuousClock.now - lost < .seconds(seconds) {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                return isConnected()
            }
            var isBack = false
            for (index, seconds) in schedule.enumerated() {
                isBack = await connected(by: seconds)
                if isBack || Task.isCancelled { break }
                attempt(index + 1)
            }
            if !isBack, !Task.isCancelled { isBack = await connected(by: (schedule.last ?? 0) + patience) }
            guard !Task.isCancelled else { return }
            task = nil
            finished(isBack)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
