import Foundation
import Network

/// Minimal Telnet line client for the Nexia text protocol. Used ONLY after the user approves a specific push.
/// UNVERIFIED on his unit: Telnet reachability, the command syntax and the response format.
final class NexiaTelnet {
    private let connection: NWConnection
    private var buffer = Data()

    init(host: String, port: UInt16 = 23) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }

    func connect(timeout: TimeInterval = 4) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var resumed = false
            let lock = NSLock()
            func finish(_ r: Result<Void, Error>) {
                lock.lock(); defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                cont.resume(with: r)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.success(()))
                case .failed(let e): finish(.failure(e))
                case .waiting(let e): finish(.failure(e))
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                finish(.failure(NSError(domain: "Nexia", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not reach the DSP within \(Int(timeout)) s. Is the Mac on the same network?"])))
            }
        }
        // Turn echo off as Biamp documents: send FF FE 01.
        try await send(Data([0xFF, 0xFE, 0x01]))
        _ = try? await readAvailable(timeout: 0.5)
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { e in
                if let e { cont.resume(throwing: e) } else { cont.resume() }
            })
        }
    }

    /// Sends one command line and returns whatever comes back (e.g. "+OK" or "-ERR ...").
    func command(_ line: String) async throws -> String {
        try await send(Data((line + "\n").utf8))
        let d = try await readAvailable(timeout: 1.5)
        return String(decoding: d.filter { $0 < 0x80 && $0 != 0xFF }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func readAvailable(timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            var done = false
            let lock = NSLock()
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, error in
                lock.lock(); defer { lock.unlock() }
                guard !done else { return }
                done = true
                if let e = error { cont.resume(throwing: e) } else { cont.resume(returning: data ?? Data()) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                lock.lock(); defer { lock.unlock() }
                guard !done else { return }
                done = true
                cont.resume(returning: Data())
            }
        }
    }

    func close() { connection.cancel() }
}
