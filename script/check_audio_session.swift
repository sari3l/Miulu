import Foundation

@MainActor final class ActivationFixture {
    var calls = 0
    var completions = 0
    private var pending: [CheckedContinuation<Void, Error>] = []

    func activate() async throws {
        calls += 1
        defer { completions += 1 }
        try await withCheckedThrowingContinuation { pending.append($0) }
    }

    func finish(_ result: Result<Void, Error> = .success(())) {
        precondition(!pending.isEmpty)
        pending.removeFirst().resume(with: result)
    }
}

@main struct AudioSessionProbe {
    @MainActor static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            precondition(ContinuousClock.now < deadline, "Timed out waiting for activation")
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    @MainActor static func main() async throws {
        let fixture = ActivationFixture()
        let session = PlaybackAudioSession { try await fixture.activate() }
        let gate = PlaybackStartGate()
        var playing: [String] = []
        var failures = 0
        var current = "A"
        var wantsPlayback = true

        func start(_ id: String) {
            gate.start {
                try await session.activate()
            } isCurrent: {
                wantsPlayback && current == id
            } play: {
                playing.append(id)
            } failed: { _ in
                failures += 1
            }
        }

        precondition(fixture.calls == 0 && !gate.isPreparing, "Initialization must not activate the session")
        start("A")
        try await waitUntil { fixture.calls == 1 }
        precondition(playing.isEmpty && gate.isPreparing, "The engine must wait for activation")
        var mainActorResponsive = false
        Task { @MainActor in mainActorResponsive = true }
        try await waitUntil { mainActorResponsive }
        fixture.finish()
        try await waitUntil { !gate.isPreparing }
        precondition(playing == ["A"] && failures == 0)

        // Resume/skip overlaps join the existing system request. Only the latest
        // item may start, regardless of which caller receives completion first.
        start("A")
        try await waitUntil { fixture.calls == 2 }
        current = "B"
        start("B")
        fixture.finish()
        try await waitUntil { !gate.isPreparing }
        precondition(playing == ["A", "B"] && failures == 0 && fixture.calls == 2,
                     "Late activation must never start the previous song")

        // A pause followed by a quick resume reuses in-flight activation without
        // allowing the cancelled start to execute a second time.
        start("B")
        try await waitUntil { fixture.calls == 3 }
        wantsPlayback = false
        gate.cancel()
        precondition(!gate.isPreparing)
        wantsPlayback = true
        start("B")
        fixture.finish()
        try await waitUntil { !gate.isPreparing }
        precondition(playing == ["A", "B", "B"] && fixture.calls == 3)

        start("B")
        try await waitUntil { fixture.calls == 4 }
        wantsPlayback = false
        gate.cancel()
        fixture.finish()
        try await waitUntil { fixture.completions == 4 }
        try await Task.sleep(for: .milliseconds(10))
        precondition(playing.count == 3 && failures == 0 && !gate.isPreparing,
                     "Finishing activation after pause must not resume audio")

        // A changed engine item invalidates a start even without explicit cancel.
        wantsPlayback = true
        start("B")
        try await waitUntil { fixture.calls == 5 }
        current = "C"
        fixture.finish(.failure(URLError(.cannotConnectToHost)))
        try await waitUntil { !gate.isPreparing }
        precondition(playing.count == 3 && failures == 0, "Stale failures must not affect the current song")

        start("C")
        try await waitUntil { fixture.calls == 6 }
        fixture.finish(.failure(URLError(.cannotConnectToHost)))
        try await waitUntil { !gate.isPreparing }
        precondition(failures == 1 && playing.count == 3, "A failed activation must not play or remain loading")
        start("C")
        try await waitUntil { fixture.calls == 7 }
        fixture.finish()
        try await waitUntil { !gate.isPreparing }
        precondition(playing.last == "C" && playing.count == 4 && failures == 1,
                     "A failed activation must be retryable")

        print("PASS: lazy activation, main-actor responsiveness, activation-before-play, coalescing, pause, skip, stale failure and retry")
    }
}
