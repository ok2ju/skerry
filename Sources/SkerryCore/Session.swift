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
    /// Set when the agent asks the user something (Claude Code's AskUserQuestion). Such a request is a question,
    /// never an approval: a plain allow would let the tool run without an answer. Empty when no part could be read.
    public var questions: [Question]?
    /// The tool input as it arrived. An answer sends it back with the chosen option added. Nil when no answer may
    /// be sent through this request.
    public var input: JSONValue?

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

    /// The question the island can answer with one click: the only question, with one choice out of its options.
    // ponytail: several questions, multiSelect, and typed answers go to the terminal. Add per-question selection and a Send button if they are common.
    public var answerableQuestion: Question? {
        guard input != nil, let questions, questions.count == 1,
              let question = questions.first, !question.multiSelect, !question.options.isEmpty else { return nil }
        return question
    }

    /// The reply that chooses `label`: allow, with the input as it arrived plus the documented `answers` map
    /// (question text to option label). Nil when this request cannot be answered here.
    public func answer(_ label: String) -> Decision? {
        guard let question = answerableQuestion, case .object(var fields)? = input else { return nil }
        fields["answers"] = .object([question.text: .string(label)])
        return Decision(.allow, updatedInput: .object(fields))
    }

    /// What a key combination means for this request. Nil when it means nothing: allow and deny on a question,
    /// a number on an approval, or a number past the last option.
    public func decision(for key: ShortcutKey) -> Decision? {
        switch key {
        case .allow: return questions == nil ? Decision(.allow) : nil
        case .deny: return questions == nil ? .denied : nil
        case .option(let index):
            guard let options = answerableQuestion?.options, options.indices.contains(index) else { return nil }
            return answer(options[index].label)
        }
    }
}

/// One question of an AskUserQuestion call.
public struct Question: Sendable, Equatable {
    public struct Option: Sendable, Equatable {
        public var label: String
        public var description: String?
    }

    public var text: String
    public var options: [Option]
    public var multiSelect: Bool

    /// Reads the documented input: `questions[]`, each with `question`, `options[]` (`label`, `description`) and
    /// `multiSelect`. All or nothing: a question that cannot be read must not make two questions look like one.
    static func list(from input: JSONValue) -> [Question] {
        guard case .array(let items)? = input["questions"] else { return [] }
        var result: [Question] = []
        for item in items {
            guard let text = item["question"]?.string, case .array(let raw)? = item["options"] else { return [] }
            var options: [Option] = []
            for option in raw {
                guard let label = option["label"]?.string else { return [] }
                options.append(Option(label: label, description: option["description"]?.string))
            }
            // Missing means one choice; anything that is not a boolean cannot be read.
            switch item["multiSelect"] {
            case nil, .null?, .bool?: break
            default: return []
            }
            result.append(Question(text: text, options: options, multiSelect: item["multiSelect"] == .bool(true)))
        }
        return result
    }
}

/// The key combinations of the island, by meaning.
public enum ShortcutKey: Sendable, Equatable {
    case allow, deny
    /// Chooses an option of a question, counted from zero.
    case option(Int)
}

/// The first line a person wrote: blank lines and injected markup such as `<agent-message …>` are skipped.
public func firstLine(of text: String) -> String? {
    text.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .first { !$0.isEmpty && !$0.hasPrefix("<") }
}

/// The words for the tool a session is using, from a PreToolUse payload. Display text only.
enum ToolActivity {
    static func label(tool: String, input: JSONValue) -> String {
        // The first line that is not blank. Unlike a prompt, a tool's input may well start with "<".
        func field(_ key: String) -> String? {
            input[key]?.string?.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        }
        let file = (field("file_path") ?? field("notebook_path")).map { URL(fileURLWithPath: $0).lastPathComponent }
        let words: String?
        switch tool {
        case "Bash": words = field("description") ?? field("command").map { "Running \($0)" }
        case "Edit", "MultiEdit", "NotebookEdit": words = file.map { "Editing \($0)" }
        case "Write": words = file.map { "Writing \($0)" }
        case "Read": words = file.map { "Reading \($0)" }
        case "Grep": words = field("pattern").map { "Searching for \($0)" }
        case "Glob": words = field("pattern").map { "Finding \($0)" }
        case "WebFetch": words = field("url").map { "Fetching \($0)" }
        case "WebSearch": words = field("query").map { "Searching the web for \($0)" }
        case "Task", "Agent": words = "Starting a subagent"
        case "AskUserQuestion": words = "Asking a question"
        case "apply_patch": words = "Editing files"   // Codex; the patch format is not documented, so no file is named
        default: words = nil
        }
        return String((words ?? tool).prefix(80))
    }
}

/// One line of a file change as the card shows it.
public struct DiffLine: Sendable, Equatable {
    public enum Kind: Sendable, Hashable { case same, removed, added }
    public var kind: Kind
    public var text: String
}

/// A line diff of the text taken out against the text put in. Lines both have stay plain, so the eye finds the change.
/// The standard library computes the difference; this only walks the two texts in step with it.
public func lineDiff(removed: String?, added: String?) -> [DiffLine] {
    func lines(_ text: String?) -> [Substring] {
        guard let text, !text.isEmpty else { return [] }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    }
    let old = lines(removed), new = lines(added)
    var gone: Set<Int> = [], arrived: Set<Int> = []
    // Compared byte for byte: Swift's own string equality calls two spellings of one character equal,
    // and a change of spelling is still a change to the file.
    for change in new.difference(from: old, by: { $0.utf8.elementsEqual($1.utf8) }) {
        switch change {
        case .remove(let offset, _, _): gone.insert(offset)
        case .insert(let offset, _, _): arrived.insert(offset)
        }
    }
    var result: [DiffLine] = []
    var o = 0, n = 0
    while o < old.count || n < new.count {
        if o < old.count, gone.contains(o) {
            result.append(DiffLine(kind: .removed, text: String(old[o])))
            o += 1
        } else if n < new.count, arrived.contains(n) {
            result.append(DiffLine(kind: .added, text: String(new[n])))
            n += 1
        } else {
            // Neither taken out nor put in: the same line on both sides.
            result.append(DiffLine(kind: .same, text: String(old[o])))
            o += 1
            n += 1
        }
    }
    return result
}

/// The lines of a diff that a card shows: at most `limit` of each kind, so that many lines taken out can never
/// push the lines put in off the card. `cut` says whether any line was left out.
public func cappedDiff(_ diff: [DiffLine], limit: Int = 80) -> (lines: [DiffLine], cut: Bool) {
    var seen: [DiffLine.Kind: Int] = [:]
    let lines = diff.filter { line in
        seen[line.kind, default: 0] += 1
        return seen[line.kind, default: 0] <= limit
    }
    return (lines, lines.count < diff.count)
}

/// A length of time for a row: "now" under a minute, then whole minutes, hours, or days.
public func elapsedLabel(_ seconds: TimeInterval) -> String {
    let minutes = Int(max(0, seconds)) / 60
    if minutes < 1 { return "now" }
    if minutes < 60 { return "\(minutes)m" }
    if minutes < 24 * 60 { return "\(minutes / 60)h" }
    return "\(minutes / (24 * 60))d"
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
    text.count > 4000 ? String(text.prefix(4000)) + clipMark : text
}

private let clipMark = "\n…"

/// Whether `clipForDisplay` cut this text. A file that itself ends in a line holding only "…" also counts,
/// which errs on the side of saying that something may be missing.
public func wasClipped(_ text: String?) -> Bool {
    text?.hasSuffix(clipMark) ?? false
}

public enum SessionEvent: Sendable, Equatable {
    case sessionStart
    /// Carries the prompt text.
    case promptSubmitted(String?)
    /// Carries the words for the tool the agent is about to use.
    case toolStarted(String)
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
    /// What the user last asked (the row's second line) and what the agent last said (on the state line of a finished row).
    public var lastPrompt: String?
    public var lastReply: String?
    /// The words for the tool the main turn is using. Shown while the session runs.
    public var activity: String?
    /// When the last prompt was submitted; nil when none was seen.
    public var turnStartedAt: Date?
    /// When the last turn ended or failed; nil while a turn runs.
    public var finishedAt: Date?
    public let createdAt: Date
    public var lastEventAt: Date

    public static func key(agent: Agent, sessionID: String) -> String { "\(agent.rawValue):\(sessionID)" }

    /// A pending permission request outranks whatever the turn itself is doing. Questions alone need an answer, not an approval.
    public var state: State {
        if !pending.isEmpty {
            return pending.contains { $0.request.questions == nil } ? .needsApproval : .needsInput
        }
        switch base {
        case .idle: return .idle
        case .running: return .running
        case .needsInput: return .needsInput
        // A turn that ended while its subagents still work is not finished for the user (docs/spec.md, 4.6).
        case .done: return subagents > 0 ? .running : .done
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

    /// Since when the session has been in its present state, for the row's age: the last prompt while a turn runs
    /// or waits for the user, the end of the turn once it is over, else the moment the session was first seen.
    public var stateSince: Date {
        switch state {
        case .running, .needsApproval, .needsInput: return turnStartedAt ?? createdAt
        case .done, .failed: return finishedAt ?? createdAt
        case .idle: return createdAt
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
            // The last subagent of a turn that already ended: the session finishes now, not when the turn ended.
            if session.subagents == 1, session.base == .done { session.finishedAt = now }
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
            session.activity = nil
            session.turnStartedAt = now
            if let prompt, !prompt.isEmpty { session.lastPrompt = prompt }
        case .toolStarted(let activity):
            session.activity = activity
            // A tool call proves the agent works. Background hooks are not ordered, so a late one must not bring
            // back a turn that ended, failed, or was interrupted: an idle session runs only when no prompt was
            // seen, which is a session first seen in the middle of a turn.
            if (session.base == .idle && session.turnStartedAt == nil) || session.base == .needsInput {
                session.base = .running
                session.inputMessage = nil
            }
        case .inputNeeded(let message):
            session.base = .needsInput
            session.inputMessage = message
        case .turnEnded(let reply):
            session.base = .done
            session.finishedAt = now
            session.activity = nil
            if let reply, !reply.isEmpty { session.lastReply = reply }
        case .turnFailed:
            session.base = .failed
            session.finishedAt = now
            session.activity = nil
        case .interrupted:
            session.base = .idle
            session.activity = nil
        case .permissionRequested, .subagentStarted, .subagentStopped, .sessionEnded:
            break
        }
        return session
    }

    /// A permission request was answered or withdrawn.
    public mutating func resolvePermission(id: UUID) {
        pending.removeAll { $0.id == id }
    }

    /// A question was answered from the island. If a notification had said that the session waits for input,
    /// the question was what it waited for. A question handed back to the terminal is still open, so this is
    /// not part of `resolvePermission`.
    public mutating func questionAnswered() {
        if base == .needsInput {
            base = .running
            inputMessage = nil
        }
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
