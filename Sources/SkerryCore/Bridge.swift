import Foundation

public enum BridgeError: Error, Equatable {
    case pathTooLong
    case alreadyRunning
    case socket(Int32)
}

/// Largest hook payload forwarded, and the largest line the server accepts (the envelope adds a little).
public let hookMaxInputBytes = 4 * 1024 * 1024
let bridgeMaxLineBytes = 2 * hookMaxInputBytes

func unixAddress(_ path: String) -> sockaddr_un? {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return address
}

func withSockaddr<T>(_ address: sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var address = address
    return withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
}

/// Every Skerry socket is non-blocking and never raises SIGPIPE.
func configure(_ fd: Int32) {
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
}

func makeSocket() -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if fd >= 0 { configure(fd) }
    return fd
}

/// Hook side. Bounded in time except for the wait on a permission reply, which ends when the app answers or goes away.
public enum BridgeClient {
    /// Sends one line. Returns the reply line when `waitForReply` is set and the app sent one; nil in every other case, including every failure.
    public static func send(_ line: Data, socketPath: String, waitForReply: Bool, timeoutMs: Int = 300) -> Data? {
        guard let address = unixAddress(socketPath) else { return nil }
        let fd = makeSocket()
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        if withSockaddr(address, { connect(fd, $0, $1) }) != 0 {
            guard errno == EINPROGRESS, wait(fd, for: POLLOUT, timeout: remainingMs(deadline)) else { return nil }
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else { return nil }
        }
        return exchange(fd: fd, line: line, waitForReply: waitForReply, deadline: deadline)
    }

    /// Writes the line on a connected non-blocking socket before `deadline`, then optionally waits for the reply line.
    /// The caller owns `fd`.
    static func exchange(fd: Int32, line: Data, waitForReply: Bool, deadline: UInt64) -> Data? {
        let sent = line.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written > 0 { offset += written; continue }
                if written < 0, errno == EINTR { continue }
                guard written < 0, errno == EAGAIN, wait(fd, for: POLLOUT, timeout: remainingMs(deadline)) else { return false }
            }
            return true
        }
        guard sent, waitForReply else { return nil }

        var reply = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while reply.count < 65_536 {
            guard wait(fd, for: POLLIN, timeout: -1) else { return nil }
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                if let newline = chunk[0..<count].firstIndex(of: 0x0A) {
                    reply.append(contentsOf: chunk[0..<newline])
                    return reply
                }
                reply.append(contentsOf: chunk[0..<count])
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                return nil
            }
        }
        return nil
    }

    private static func remainingMs(_ deadline: UInt64) -> Int32 {
        let now = DispatchTime.now().uptimeNanoseconds
        return now >= deadline ? 0 : Int32((deadline - now) / 1_000_000)
    }

    private static func wait(_ fd: Int32, for events: Int32, timeout: Int32) -> Bool {
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let result = poll(&descriptor, 1, timeout)
            if result > 0 { return true }
            if result == 0 || errno != EINTR { return false }
        }
    }
}

/// App side. All I/O is non-blocking on one serial queue, so a client that stalls cannot delay another.
public final class BridgeServer: @unchecked Sendable {
    /// Called on the server queue with the connection's id and its envelope. Set before `start()`.
    public var onEnvelope: (@Sendable (UUID, Envelope) -> Void)?
    /// Called on the server queue exactly once per connection, when it closes for any reason.
    public var onClose: (@Sendable (UUID) -> Void)?

    private final class Connection {
        let fd: Int32
        let source: DispatchSourceRead
        var buffer = Data()
        var delivered = false
        init(fd: Int32, source: DispatchSourceRead) {
            self.fd = fd
            self.source = source
        }
    }

    private let socketPath: String
    private let queue = DispatchQueue(label: "skerry.bridge")
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var connections: [UUID: Connection] = [:]

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    public func start() throws {
        guard let address = unixAddress(socketPath) else { throw BridgeError.pathTooLong }
        try queue.sync {
            if FileManager.default.fileExists(atPath: socketPath) {
                let probe = makeSocket()
                defer { if probe >= 0 { close(probe) } }
                if withSockaddr(address, { connect(probe, $0, $1) }) == 0 || errno == EINPROGRESS {
                    throw BridgeError.alreadyRunning
                }
                unlink(socketPath)   // left behind by a crash
            }
            let fd = makeSocket()
            guard fd >= 0 else { throw BridgeError.socket(errno) }
            guard withSockaddr(address, { bind(fd, $0, $1) }) == 0,
                  chmod(socketPath, 0o600) == 0,
                  listen(fd, 64) == 0 else {
                let code = errno
                close(fd)
                throw BridgeError.socket(code)
            }
            listenFD = fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptPending() }
            source.setCancelHandler { close(fd) }
            acceptSource = source
            source.resume()
        }
    }

    /// Answers a permission request and closes its connection. Safe from any thread. Unknown ids are ignored.
    public func reply(_ id: UUID, _ decision: Decision) {
        queue.async { [self] in
            guard let connection = connections[id] else { return }
            if var data = try? JSONEncoder().encode(decision) {
                data.append(0x0A)
                // ponytail: one non-blocking write. A reply is under 1 KB, or at most about 5 KB with a question's input (maxAnswerableInputBytes), and macOS takes 8 KB in one write, so a short write means the peer is gone; the hook reads a cut line as passthrough. Loop on EAGAIN before raising that limit.
                _ = data.withUnsafeBytes { write(connection.fd, $0.baseAddress, $0.count) }
            }
            closeConnection(id)
        }
    }

    /// Closes everything and removes the socket file. Do not call from `onEnvelope` or `onClose`.
    public func stop() {
        queue.sync {
            for id in Array(connections.keys) { closeConnection(id) }
            guard let source = acceptSource else { return }
            source.cancel()
            acceptSource = nil
            unlink(socketPath)
        }
    }

    /// Takes ownership of a connected socket, as if it had been accepted.
    func adopt(_ fd: Int32) {
        queue.sync { register(fd) }
    }

    private func acceptPending() {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            register(fd)
        }
    }

    private func register(_ fd: Int32) {
        configure(fd)
        let id = UUID()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable(id) }
        source.setCancelHandler { close(fd) }
        connections[id] = Connection(fd: fd, source: source)
        source.resume()
    }

    private func readAvailable(_ id: UUID) {
        guard let connection = connections[id] else { return }
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(connection.fd, &chunk, chunk.count)
            if count > 0 {
                if connection.delivered { continue }   // one line per connection; the rest is ignored
                if let newline = chunk[0..<count].firstIndex(of: 0x0A) {
                    connection.buffer.append(contentsOf: chunk[0..<newline])
                    connection.delivered = true
                    guard let envelope = try? JSONDecoder().decode(Envelope.self, from: connection.buffer) else {
                        return closeConnection(id)
                    }
                    connection.buffer = Data()
                    onEnvelope?(id, envelope)
                } else {
                    connection.buffer.append(contentsOf: chunk[0..<count])
                    if connection.buffer.count > bridgeMaxLineBytes { return closeConnection(id) }
                }
            } else if count < 0, errno == EINTR {
                continue
            } else if count < 0, errno == EAGAIN {
                return
            } else {
                return closeConnection(id)   // end of file or a real error
            }
        }
    }

    private func closeConnection(_ id: UUID) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        connection.source.cancel()
        onClose?(id)
    }
}

/// The whole behaviour of the hook executable, kept here so it can be tested.
public enum Hook {
    /// Returns the bytes to print on stdout, or nil to print nothing. Never throws: any failure is "print nothing".
    public static func run(input: Data, agent: Agent, pid: Int32?, terminal: TerminalInfo, socketPath: String) -> Data? {
        guard let line = envelopeLine(input: input, agent: agent, pid: pid, terminal: terminal) else { return nil }
        let reply = BridgeClient.send(line.data, socketPath: socketPath, waitForReply: line.wantsReply)
        let decision = reply.flatMap { try? JSONDecoder().decode(Decision.self, from: $0) }
        // Without a decision the agent's plain output is printed, whether or not the app could be reached.
        return decision.flatMap(agent.permissionOutput) ?? line.plainOutput
    }

    /// The line to send, whether the event waits for a decision, and what to print when there is none.
    /// Nil for input that is not JSON or is too large.
    static func envelopeLine(input: Data, agent: Agent, pid: Int32?,
                             terminal: TerminalInfo) -> (data: Data, wantsReply: Bool, plainOutput: Data?)? {
        guard input.count <= hookMaxInputBytes,
              let payload = try? JSONDecoder().decode(JSONValue.self, from: input) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard var line = try? encoder.encode(Envelope(agent: agent.rawValue, pid: pid, terminal: terminal, payload: payload)) else {
            return nil
        }
        line.append(0x0A)
        return (line, agent.wantsDecision(payload), agent.plainOutput(payload))
    }
}
