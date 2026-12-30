import Foundation

public struct ToolRequest: Sendable, Equatable {
    public var toolName: String
    /// What the tool is about to do, in the user's words: "Run command", "Edit file".
    public var title: String
    /// The agent's own one-line reason, when it gave one.
    public var note: String?
    /// The command, the file path, the address, or the tool input as JSON.
    public var detail: String
    /// For file changes: the text taken out and the text put in.
    public var removed: String?
    public var added: String?
    /// Every input field that has no place of its own above, as JSON. Nil when there is none.
    public var otherInput: String?
    /// Set when a subagent asked.
    public var agentType: String?

    public init(toolName: String, title: String? = nil, note: String? = nil, detail: String,
                removed: String? = nil, added: String? = nil, otherInput: String? = nil, agentType: String? = nil) {
        self.toolName = toolName
        self.title = title ?? toolName
        self.note = note
        self.detail = detail
        self.removed = removed
        self.added = added
        self.otherInput = otherInput
        self.agentType = agentType
    }
}

/// The fields of a tool input that the card shows nowhere else, as JSON, so that Allow never approves a field the user did not see.
/// `shown` names the fields that already have a place on the card. Null values are left out: they ask for nothing.
func unshownFields(of input: JSONValue, shown: Set<String>) -> String? {
    guard case .object(let fields) = input else { return nil }
    let rest = fields.filter { !shown.contains($0.key) && $0.value != .null }
    return rest.isEmpty ? nil : clipForDisplay(JSONValue.object(rest).prettyPrinted)
}

/// Text kept for display only. A written file or a patch can be megabytes; the card shows its start.
func clipForDisplay(_ text: String) -> String {
    text.count > 4000 ? String(text.prefix(4000)) + "\n…" : text
}

public enum SessionEvent: Sendable, Equatable {
    case sessionStart
    /// Carries the prompt text.
    case promptSubmitted(String?)
    case permissionRequested(id: UUID, ToolRequest)
    case inputNeeded(String?)
    /// Carries the agent's last message.
    case turnEnded(String?)
    case turnFailed
    case interrupted
    case subagentStarted
    case subagentStopped
    case sessionEnded
}

/// An agent payload reduced to what the session state needs.
public struct DecodedEvent: Sendable, Equatable {
    public var sessionID: String
    public var cwd: String?
    public var title: String?
    /// True when the event came from a subagent. It shares the parent's `sessionID`.
    public var isSubagent: Bool
    public var event: SessionEvent

    public init(sessionID: String, cwd: String? = nil, title: String? = nil, isSubagent: Bool = false, event: SessionEvent) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.title = title
        self.isSubagent = isSubagent
        self.event = event
    }
}

public struct Session: Sendable, Equatable, Identifiable {
    public enum Base: Sendable, Equatable { case idle, running, needsInput, done, failed }
    public enum State: Sendable, Equatable { case idle, running, needsApproval, needsInput, done, failed }

    public struct Pending: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let request: ToolRequest
    }

    public let id: String
    public let agent: Agent
    public let sessionID: String
    public var title: String?
    public var cwd: String?
    public var pid: Int32?
    public var terminal: TerminalInfo
    public var base: Base = .idle
    public var pending: [Pending] = []
    public var subagents = 0
    public var inputMessage: String?
    /// What the user last asked, and what the agent last said. Shown as the row's second line.
    public var lastPrompt: String?
    public var lastReply: String?
    /// When the last turn ended or failed; nil while a turn runs.
    public var finishedAt: Date?
    public let createdAt: Date
    public var lastEventAt: Date

    public static func key(agent: Agent, sessionID: String) -> String { "\(agent.rawValue):\(sessionID)" }

    /// A pending permission request outranks whatever the turn itself is doing.
    public var state: State {
        if !pending.isEmpty { return .needsApproval }
        switch base {
        case .idle: return .idle
        case .running: return .running
        case .needsInput: return .needsInput
        case .done: return .done
        case .failed: return .failed
        }
    }

    public var needsUser: Bool { state == .needsApproval || state == .needsInput }

    /// The user may remove a finished or failed row.
    public var canDismiss: Bool { state == .done || state == .failed }

    /// Auto-archive takes a finished row only when nothing happened since that turn ended:
    /// the same finish time and no pending request. A failed row stays until dismissed.
    public func canArchive(finishedAt stamp: Date) -> Bool { state == .done && finishedAt == stamp }

    /// Sort order for the list: needs the user, then running, then finished, then idle.
    public var attentionRank: Int {
        switch state {
        case .needsApproval, .needsInput: return 0
        case .running: return 1
        case .done, .failed: return 2
        case .idle: return 3
        }
    }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        if let cwd, !cwd.isEmpty { return URL(fileURLWithPath: cwd).lastPathComponent }
        return agent.displayName
    }

    /// The only place session state changes in response to an agent event.
    /// Returns nil when the session is over.
    public static func reduce(_ current: Session?, _ decoded: DecodedEvent, agent: Agent,
                              pid: Int32?, terminal: TerminalInfo, now: Date) -> Session? {
        if decoded.event == .sessionEnded {
            return decoded.isSubagent ? current : nil
        }
        let isNew = current == nil
        var session = current ?? Session(id: key(agent: agent, sessionID: decoded.sessionID), agent: agent,
                                         sessionID: decoded.sessionID, pid: pid, terminal: terminal,
                                         createdAt: now, lastEventAt: now)
        session.lastEventAt = now
        if session.cwd == nil { session.cwd = decoded.cwd }

        switch decoded.event {
        case .permissionRequested(let id, let request):
            session.pending.append(Pending(id: id, request: request))
            return session
        case .subagentStarted:
            session.subagents += 1
            return session
        case .subagentStopped:
            session.subagents = max(0, session.subagents - 1)
            return session
        default:
            break
        }
        // Everything below describes the main turn; a subagent must not change it.
        if decoded.isSubagent { return session }

        if let title = decoded.title, !title.isEmpty { session.title = title }
        if let cwd = decoded.cwd { session.cwd = cwd }

        switch decoded.event {
        case .sessionStart:
            // A resumed session is a new process, possibly in another terminal.
            if let pid { session.pid = pid }
            if terminal != TerminalInfo() { session.terminal = terminal }
            // SessionStart also fires after compaction in the middle of a turn, so only a new session becomes idle.
            if isNew { session.base = .idle }
        case .promptSubmitted(let prompt):
            session.base = .running
            session.inputMessage = nil
            session.finishedAt = nil
            if let prompt, !prompt.isEmpty { session.lastPrompt = prompt }
        case .inputNeeded(let message):
            session.base = .needsInput
            session.inputMessage = message
        case .turnEnded(let reply):
            session.base = .done
            session.finishedAt = now
            if let reply, !reply.isEmpty { session.lastReply = reply }
        case .turnFailed:
            session.base = .failed
            session.finishedAt = now
        case .interrupted:
            session.base = .idle
        case .permissionRequested, .subagentStarted, .subagentStopped, .sessionEnded:
            break
        }
        return session
    }

    /// A permission request was answered or withdrawn.
    public mutating func resolvePermission(id: UUID) {
        pending.removeAll { $0.id == id }
    }
}

/// The one permission request a keyboard shortcut answers, and since when.
public struct ShortcutTarget: Sendable, Equatable {
    public let id: UUID
    public let since: Date

    /// How long a request must have been the target before a shortcut may answer it. A card that disappears
    /// as the user presses the keys must not pass that press on to the next card.
    public static let armDelay: TimeInterval = 1

    public init(id: UUID, since: Date) {
        self.id = id
        self.since = since
    }

    /// The target stays while its request is pending, so a request that arrives later never takes its place.
    /// Otherwise the first of `pending` (the top card) becomes the target, from `now`.
    public static func next(after current: ShortcutTarget?, pending: [UUID], now: Date) -> ShortcutTarget? {
        if let current, pending.contains(current.id) { return current }
        return pending.first.map { ShortcutTarget(id: $0, since: now) }
    }

    public func isArmed(at now: Date) -> Bool { now.timeIntervalSince(since) >= Self.armDelay }
}
