import Foundation

/// Commit admission is linearized against session revocation. This lock only
/// guards a few scalar values; it is never held during save, I/O or an await.
nonisolated final class LibraryCommitTicket: @unchecked Sendable {
    private enum State { case active, admitted, revoked }
    private let lock = NSLock()
    private var state: State = .active
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func admitCommit() throws {
        lock.lock()
        defer { lock.unlock() }
        guard state == .active, !finished else { throw CancellationError() }
        state = .admitted
    }

    func revoke() {
        lock.lock()
        if state == .active { state = .revoked }
        lock.unlock()
    }

    func checkActive() throws {
        lock.lock()
        defer { lock.unlock() }
        guard state == .active, !finished else { throw CancellationError() }
    }

    /// The operation calls this after abort/rollback OR a successful commit's
    /// handoff (including a retained receipt that blocks ALL later writes until
    /// recovery). Logout waits for that consistency boundary, not a UI waiter.
    func finish() {
        lock.lock()
        finished = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }

    func waitUntilFinished() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if finished { lock.unlock(); continuation.resume() }
            else { waiters.append(continuation); lock.unlock() }
        }
    }
}

@MainActor
final class LibraryCommitAuthority {
    private struct Registration {
        let source: String
        weak var ticket: LibraryCommitTicket?
    }
    private var registrations: [Registration] = []

    func ticket(for source: String) -> LibraryCommitTicket {
        registrations.removeAll { $0.ticket == nil }
        let ticket = LibraryCommitTicket()
        registrations.append(Registration(source: source, ticket: ticket))
        return ticket
    }

    func revoke(for source: String) {
        registrations.removeAll { $0.ticket == nil }
        for registration in registrations where registration.source == source { registration.ticket?.revoke() }
    }

    func waitForWrites(for source: String) async {
        let tickets = registrations.filter { $0.source == source }.compactMap(\.ticket)
        for ticket in tickets { await ticket.waitUntilFinished() }
    }
}
