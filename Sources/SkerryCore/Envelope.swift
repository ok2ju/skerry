import Foundation

/// A JSON value kept as received, so the hook can forward payloads it does not understand.
public enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    // ponytail: numbers are Double, so integers above 2^53 lose precision. Payloads are displayed, and one is sent back: the input of a question (Decision.updatedInput), which holds text and booleans. Switch to a decimal type if a number is ever compared or an input with large integers is sent back.
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    public var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var prettyPrinted: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// Where the agent runs, captured by the hook from its inherited environment. Every field is optional.
public struct TerminalInfo: Codable, Sendable, Equatable {
    public var bundleID: String?
    public var termProgram: String?
    public var tty: String?
    public var tmuxPane: String?
    /// The tmux server's socket, needed to address it from outside tmux.
    public var tmuxSocket: String?
    public var itermSession: String?

    public init(bundleID: String? = nil, termProgram: String? = nil, tty: String? = nil,
                tmuxPane: String? = nil, tmuxSocket: String? = nil, itermSession: String? = nil) {
        self.bundleID = bundleID
        self.termProgram = termProgram
        self.tty = tty
        self.tmuxPane = tmuxPane
        self.tmuxSocket = tmuxSocket
        self.itermSession = itermSession
    }

    public init(environment: [String: String], tty: String?) {
        self.init(bundleID: environment["__CFBundleIdentifier"],
                  termProgram: environment["TERM_PROGRAM"],
                  tty: tty,
                  tmuxPane: environment["TMUX_PANE"],
                  // TMUX is "socket-path,server-pid,session-index".
                  tmuxSocket: environment["TMUX"]?.split(separator: ",").first.map(String.init),
                  itermSession: environment["ITERM_SESSION_ID"])
    }
}

/// The one line a hook sends to the app.
public struct Envelope: Codable, Sendable, Equatable {
    /// The version the hook speaks. From 2 on, the hook passes a decision's `updatedInput` on to the agent.
    public static let currentVersion = 2
    public var v: Int
    /// An `Agent` raw value. Kept as text so that a line from a newer hook still decodes; the app answers passthrough for a name it does not know.
    public var agent: String
    public var pid: Int32?
    public var terminal: TerminalInfo
    public var payload: JSONValue

    public init(v: Int = Envelope.currentVersion, agent: String, pid: Int32?, terminal: TerminalInfo, payload: JSONValue) {
        self.v = v
        self.agent = agent
        self.pid = pid
        self.terminal = terminal
        self.payload = payload
    }
}

/// The one line the app may send back, for permission requests only.
public struct Decision: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case allow, deny, passthrough }
    public var decision: Kind
    public var message: String?
    /// With allow only: the tool input to use instead of the one the agent sent. Set for the answer to a question and for nothing else.
    public var updatedInput: JSONValue?

    public static let denied = Decision(.deny, message: "Denied from Skerry")

    public init(_ decision: Kind, message: String? = nil, updatedInput: JSONValue? = nil) {
        self.decision = decision
        self.message = message
        self.updatedInput = updatedInput
    }
}

/// Every path Skerry owns. Nothing is written outside `support`.
public enum Paths {
    public static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Skerry")
    }
    public static var socketPath: String { support.appending(path: "bridge.sock").path }
    public static func marketplace(for agent: Agent) -> URL { support.appending(path: agent.marketplaceFolder) }
}
