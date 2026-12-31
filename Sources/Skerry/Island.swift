import AppKit
import SwiftUI
import SkerryCore

/// The top of the target screen, read from the system. No hard-coded notch sizes.
struct IslandMetrics: Equatable {
    /// Width of the hardware notch; zero on a display without one.
    var notchWidth: CGFloat = 0
    /// Height of the notch, or of the menu bar on a display without one.
    var topInset: CGFloat = 24
    var hasNotch = false

    init() {}

    init(screen: NSScreen) {
        let inset = screen.safeAreaInsets.top
        if inset > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notchWidth = screen.frame.width - left.width - right.width
            topInset = inset
            hasNotch = true
        } else {
            topInset = max(24, screen.frame.maxY - screen.visibleFrame.maxY)
        }
    }
}

/// Floats above the menu bar on every Space and can never take keyboard focus.
final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        setHidesOverFullScreen(true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
    }

    /// `fullScreenAuxiliary` is what puts a window into a full-screen app's Space. Leaving it out hides the island
    /// there with nothing to detect or poll.
    func setHidesOverFullScreen(_ hides: Bool) {
        let everywhere: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        collectionBehavior = hides ? everywhere : everywhere.union(.fullScreenAuxiliary)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets a click act on the island without first activating Skerry, and reports the pointer entering and leaving.
/// The panel hugs the island, so "inside the view" means "over the island".
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    var onHover: ((Bool) -> Void)?
    private var hoverArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        // activeAlways: Skerry is never the active app.
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
    }
}

@MainActor
final class IslandController {
    private let panel = NotchPanel()
    private let model: AppModel
    private var contentSize = CGSize.zero
    private var shrinkWork: DispatchWorkItem?
    private var observers: [Any] = []

    init(model: AppModel) {
        self.model = model
        let host = IslandHostingView(rootView: IslandRoot(model: model) { [weak self] size in
            self?.contentSize = size
            self?.layout()
        })
        host.onHover = { [weak model] inside in model?.hoverChanged(inside) }
        host.sizingOptions = []   // the controller alone decides the panel's frame
        panel.contentView = host
        panel.setHidesOverFullScreen(model.hideOverFullScreen)
        model.onHideOverFullScreenChange = { [weak panel] hides in panel?.setHidesOverFullScreen(hides) }
        // A keyboard shortcut may answer a card only while the user can see it.
        // Two independent signs, and both must hold: a wrong "no" only disables the shortcut.
        model.islandIsVisible = { [weak panel] in
            guard let panel else { return false }
            return panel.isOnActiveSpace && panel.occlusionState.contains(.visible)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.layout() }
            })
        // A click anywhere else collapses the island, unless something still needs the user.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.model.collapseIfIdle() }
        }) {
            observers.append(monitor)
        }
        layout()
        panel.orderFrontRegardless()
    }

    /// The display with a notch when there is one, else the main display.
    private static func targetScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Fits the panel to its content, centred on the top edge. With nothing to show it shrinks to a point and ignores the mouse.
    private func layout() {
        guard let screen = Self.targetScreen() else { return }
        let metrics = IslandMetrics(screen: screen)
        if model.metrics != metrics { model.metrics = metrics }
        let visible = contentSize.width >= 1 && contentSize.height >= 1
        panel.ignoresMouseEvents = !visible
        // A little room around the island, so the spring's overshoot is not cut off at the panel's edge.
        let target = visible ? CGSize(width: contentSize.width + 16, height: contentSize.height + 8)
                             : CGSize(width: 1, height: 1)
        let current = panel.frame.size

        shrinkWork?.cancel()
        if target.width >= current.width, target.height >= current.height {
            apply(target, on: screen)
            return
        }
        // Growing happens at once; shrinking waits for the closing animation, which still draws at the old size.
        apply(CGSize(width: max(target.width, current.width), height: max(target.height, current.height)), on: screen)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.apply(target, on: screen) }
        }
        shrinkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func apply(_ size: CGSize, on screen: NSScreen) {
        panel.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                              width: size.width, height: size.height), display: true)
    }
}

// MARK: Design tokens

/// Skerry's look: a rock that carries a light.
/// Black is the hardware notch. Colour is used for one thing only, the state of a session, and takes the
/// colours of navigation lights. Controls stay monochrome so a coloured mark always means "state".
enum Theme {
    static let deck = Color(red: 0.086, green: 0.129, blue: 0.169)    // #16212B, the raised surface: only what needs you is raised
    static let chalk = Color(red: 0.929, green: 0.949, blue: 0.957)   // #EDF2F4, text and the fixed white light
    static let fog = Color(red: 0.545, green: 0.608, blue: 0.647)     // #8B9BA5, secondary text
    static let amber = Color(red: 1.0, green: 0.698, blue: 0.141)     // #FFB224, needs you
    static let green = Color(red: 0.184, green: 0.816, blue: 0.541)   // #2FD08A, finished
    static let red = Color(red: 1.0, green: 0.365, blue: 0.322)       // #FF5D52, failed

    /// Avenir Next for words, the system monospace for anything that is code.
    static func text(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "AvenirNext-DemiBold" : "AvenirNext-Medium", fixedSize: size)
    }

    static func code(_ size: CGFloat) -> Font {
        .system(size: size, design: .monospaced)
    }

    /// How far the island's shoulders flare where it meets the screen edge.
    static let shoulder: CGFloat = 7
}

extension Session.State {
    var label: String {
        switch self {
        case .needsApproval: "Needs approval"
        case .needsInput: "Needs an answer"
        case .running: "Running"
        case .done: "Finished"
        case .failed: "Failed"
        case .idle: "Idle"
        }
    }
}

/// The session's light. Each state has its own shape as well as its own colour.
struct Beacon: View {
    let state: Session.State
    /// Subagents at work. Above zero the light carries a small dot at its upper right, whatever the state.
    let subagents: Int

    var body: some View {
        Group {
            switch state {
            case .needsApproval, .needsInput:
                Rectangle().fill(Theme.amber).frame(width: 7, height: 7).rotationEffect(.degrees(45))
            case .running:
                Circle().strokeBorder(Theme.chalk, lineWidth: 1.5).frame(width: 9, height: 9)
            case .done:
                Circle().fill(Theme.green).frame(width: 8, height: 8)
            case .failed:
                Image(systemName: "xmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(Theme.red)
            case .idle:
                Circle().fill(Theme.fog).frame(width: 5, height: 5)
            }
        }
        .frame(width: 12, height: 12)
        .overlay(alignment: .topTrailing) {
            if subagents > 0 { Circle().fill(Theme.chalk).frame(width: 3, height: 3).offset(x: 1, y: -1) }
        }
        .accessibilityHidden(true)
    }
}

/// The island's outline: flared shoulders against the screen edge, rounded at the bottom.
struct NotchShape: Shape {
    var bottomRadius: CGFloat

    /// Lets the corners ease between the collapsed and open radius.
    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let shoulder = Theme.shoulder
        let radius = min(bottomRadius, rect.height / 2, (rect.width - 2 * shoulder) / 2)
        let left = rect.minX + shoulder, right = rect.maxX - shoulder
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + shoulder), control: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: left + radius, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: right - radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - radius), control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: right, y: rect.minY + shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

struct IslandButton: ButtonStyle {
    enum Kind { case primary, secondary, quiet }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.text(12, bold: kind != .quiet))
            .foregroundStyle(kind == .primary ? Color.black : kind == .secondary ? Theme.chalk : Theme.fog)
            .padding(.horizontal, kind == .quiet ? 2 : 16)
            .padding(.vertical, 6)
            .background {
                switch kind {
                case .primary: Capsule().fill(Theme.chalk)
                case .secondary: Capsule().strokeBorder(Theme.fog.opacity(0.7), lineWidth: 1)
                case .quiet: EmptyView()
                }
            }
            .opacity(configuration.isPressed ? 0.55 : 1)
            .contentShape(Capsule())
    }
}

// MARK: Island

/// One black container. The header is always in it; opening inserts the session list below. The container's
/// background and outline animate from the old bounds to the new ones, so the island grows as a single shape and
/// the list is uncovered as it grows. Every size here comes from one layout pass; nothing is measured and fed back.
struct IslandRoot: View {
    let model: AppModel
    /// Reports the laid-out size, which is already the final one when an animation starts.
    let onSize: (CGSize) -> Void

    var body: some View {
        let open = model.expanded && !model.sessions.isEmpty
        let peeking = model.peekID != nil && !open
        let motion: Animation = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 0.82)
        // Everything that changes the island's size.
        let shape = [open ? 1 : 0, peeking ? 1 : 0, model.sessions.count, model.sessions.reduce(0) { $0 + $1.pending.count },
                     model.shortcutTarget == nil ? 0 : 1, model.sessions.filter { $0.state != .idle }.count]

        VStack(spacing: 0) {
            if !model.sessions.isEmpty {
                IslandHeader(model: model)
                if open {
                    SessionList(model: model).transition(.opacity)
                }
            }
        }
        .background(Color.black)
        .clipShape(NotchShape(bottomRadius: open ? 24 : peeking ? 14 : 10))
        .animation(motion, value: shape)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
        // The minimums matter. With only a maximum, the frame grows to a child larger than the panel, and the
        // hosting view then centres it. The island opens one layout pass before the panel grows, so without
        // them it would open from the middle of its final bounds instead of from the top edge.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

/// The notch, widened by one light on the left and the count that needs you on the right. It stays where it is
/// when the island opens. While collapsed, a session that just finished shows as a note for a few seconds, in the
/// same row: the light becomes that session's, so there is one light and never two, and its title follows.
/// Beside a notch the note goes around it, light and title on the left and "finished" on the right, because the
/// notch covers the middle of the row. Without a notch the words sit next to the light.
struct IslandHeader: View {
    let model: AppModel
    private let wing: CGFloat = 32

    var body: some View {
        let needing = model.sessions.filter(\.needsUser).count
        let peek = model.expanded ? nil : model.sessions.first { $0.id == model.peekID }
        let notch = model.metrics.hasNotch
        let count = Text(needing > 0 ? "\(needing)" : "").font(Theme.text(12.5, bold: true)).foregroundStyle(Theme.amber)
        HStack(spacing: 0) {
            if let peek, notch {
                let lead = HStack(spacing: 7) { Beacon(state: peek.state, subagents: peek.subagents); title(peek) }
                let trail = HStack(spacing: 8) { verdict(peek); if needing > 0 { count } }
                // Each wing also holds an unseen copy of the other's content, so both are as wide as the wider
                // one and the gap stays over the notch. One layout pass, nothing measured.
                ZStack(alignment: .trailing) { trail.hidden(); lead }.padding(.leading, 10).padding(.trailing, 8)
                Color.clear.frame(width: model.metrics.notchWidth)
                ZStack(alignment: .leading) { lead.hidden(); trail }.padding(.leading, 8).padding(.trailing, 10)
            } else {
                // Sessions are sorted most urgent first.
                let lit = peek ?? model.sessions.first
                Beacon(state: lit?.state ?? .idle, subagents: lit?.subagents ?? 0)
                    .frame(width: wing)
                if let peek {
                    HStack(spacing: 6) { title(peek); verdict(peek) }
                        .padding(.trailing, needing > 0 ? 0 : 12)
                        .transition(.opacity)
                }
                // Beside a notch the wings stay symmetrical; without one, an empty wing would push the light off centre.
                if notch || needing > 0 {
                    Color.clear.frame(width: model.metrics.notchWidth)
                    count.frame(width: wing)
                }
            }
        }
        .opacity(model.expanded ? 0 : 1)   // once open, each row carries its own light
        .frame(height: model.expanded && !notch ? 10 : model.metrics.topInset)
        .padding(.horizontal, Theme.shoulder)
        .contentShape(Rectangle())
        .onTapGesture { if model.expanded { model.closeByClick() } else { model.open() } }
        .accessibilityElement()
        .accessibilityLabel("Skerry. \(model.sessions.count) sessions, \(needing) need you.")
        .accessibilityAddTraits(.isButton)
    }

    private func title(_ session: Session) -> some View {
        Text(session.displayTitle).font(Theme.text(12, bold: true)).foregroundStyle(Theme.chalk).lineLimit(1)
            .frame(maxWidth: 160, alignment: .leading)
    }

    private func verdict(_ session: Session) -> some View {
        Text(session.state == .failed ? "failed" : "finished").font(Theme.text(12)).foregroundStyle(Theme.fog)
            .fixedSize()
    }
}

struct SessionList: View {
    let model: AppModel

    var body: some View {
        let sessions = model.sessions
        // The ages are relative times, so the open list is drawn again once a minute. The list does not exist
        // while the island is collapsed, so nothing ticks then.
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            CappedScroll(maxHeight: 560) {
                VStack(spacing: 6) {
                    ForEach(sessions) { SessionRow(session: $0, model: model, now: timeline.date) }
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 10)
            }
        }
        .frame(width: 430)
        .padding(.horizontal, Theme.shoulder)
    }
}

/// What a session is, not how it is doing: its agent, its app. Monochrome, because colour means state.
struct Tag: View {
    let text: String

    var body: some View {
        Text(text).font(Theme.text(11.5)).foregroundStyle(Theme.fog).lineLimit(1).fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Theme.chalk.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// One session. Quiet sessions are flat lines on the black; a session that needs you is raised onto the deck.
/// First line: light, title, the agent's and the app's tags, the age. Second: what the user last asked.
/// Third: the state, in the state's colour. An idle session has the first line only.
struct SessionRow: View {
    let session: Session
    let model: AppModel
    /// The time the age is counted to.
    let now: Date
    /// State<T> storage instead of @State: see the README's note for contributors.
    let hovered = State(initialValue: false)

    private var canJump: Bool { session.terminal.bundleID != nil }

    /// What the user last asked, else the folder.
    private var asked: String {
        if let prompt = session.lastPrompt.flatMap(firstLine) { return "You: \(prompt)" }
        return ((session.cwd ?? "") as NSString).abbreviatingWithTildeInPath
    }

    /// The state in words. A running session names the tool it is using, a finished one the agent's last words.
    /// Under the pointer the line says what a click does.
    private var status: String {
        let count = "\(session.subagents) subagent\(session.subagents == 1 ? "" : "s")"
        var first = session.state.label
        var parts = session.subagents > 0 ? [count] : []
        if hovered.wrappedValue, canJump {
            first += " — click to jump"
        } else if session.state == .running, session.base == .done {
            // The main turn ended and its subagents work on. A late tool call's activity is not shown here.
            first = "Waiting for \(count)"
            parts = []
        } else if session.state == .running, let activity = session.activity {
            first = activity
        } else if session.state == .done, let reply = session.lastReply.flatMap(firstLine) {
            first += " — \(reply)"
        }
        parts.insert(first, at: 0)
        if !canJump { parts.append("terminal unknown") }
        return parts.joined(separator: ", ")
    }

    private var statusColor: Color {
        switch session.state {
        case .needsApproval, .needsInput: Theme.amber
        case .running: Theme.chalk
        case .done: Theme.green
        case .failed: Theme.red
        case .idle: Theme.fog
        }
    }

    /// Where a click will go, for the tooltip. Also the quickest way to see what the hook captured.
    private var destination: String {
        let terminal = session.terminal
        let agent = session.agent.displayName
        guard canJump else { return "\(agent). Skerry does not know which terminal runs this session" }
        let place = [terminal.tmuxPane.map { "tmux pane \($0)" }, terminal.tty].compactMap { $0 }.joined(separator: ", ")
        return place.isEmpty ? "\(agent). Go to this session's app" : "\(agent). Go to this session (\(place))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 6) {
                Button { model.jump(to: session) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Beacon(state: session.state, subagents: session.subagents).padding(.top, 3)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(session.displayTitle)
                                    .font(Theme.text(13.5, bold: true)).foregroundStyle(Theme.chalk).lineLimit(1)
                                Spacer(minLength: 6)
                                Tag(text: session.agent.tag)
                                if let app = model.appName(session.terminal.bundleID) { Tag(text: app) }
                                Text(elapsedLabel(now.timeIntervalSince(session.stateSince)))
                                    .font(Theme.text(11.5)).foregroundStyle(Theme.fog).fixedSize()
                            }
                            if session.state != .idle {
                                if !asked.isEmpty {
                                    Text(asked)
                                        .font(Theme.text(11.5)).foregroundStyle(Theme.fog).lineLimit(1).truncationMode(.tail)
                                }
                                Text(status)
                                    .font(Theme.text(11.5)).foregroundStyle(statusColor).lineLimit(1).truncationMode(.tail)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(destination)

                if session.canDismiss {
                    Button { model.dismiss(session.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.fog)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Remove from the list")
                    .accessibilityLabel("Remove \(session.displayTitle) from the list")
                }
            }

            // A question card says what is asked; the notification's own words would only repeat it.
            if session.pending.isEmpty, session.state == .needsInput, let message = session.inputMessage {
                Text(message).font(Theme.text(12)).foregroundStyle(Theme.chalk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(session.pending) { pending in
                if pending.request.questions == nil {
                    ApprovalCard(session: session, pending: pending, model: model)
                } else {
                    QuestionCard(session: session, pending: pending, model: model)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(session.needsUser ? Theme.deck : hovered.wrappedValue ? Theme.chalk.opacity(0.07) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { hovered.wrappedValue = $0 }
    }
}

/// The line over a card: what kind of card it is, and which subagent asked.
struct CardHeading: View {
    let text: String
    let agentType: String?

    var body: some View {
        Text(agentType.map { "\(text), asked by the \($0) subagent" } ?? text)
            .font(Theme.text(11.5)).foregroundStyle(Theme.fog)
    }
}

/// A button's word, with its key combination when a shortcut would press it.
struct KeyedLabel: View {
    let text: String
    let key: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
            if let key { Text(key).font(Theme.code(10.5)).opacity(0.6) }
        }
    }
}

/// Hands the request back to the agent's own prompt and goes there.
struct AnswerInTerminal: View {
    let session: Session
    let pending: Session.Pending
    let model: AppModel

    var body: some View {
        Button("Answer in terminal") {
            model.answer(pending.id, Decision(.passthrough))
            model.jump(to: session)
        }
        .buttonStyle(IslandButton(kind: .quiet))
    }
}

struct ApprovalCard: View {
    let session: Session
    let pending: Session.Pending
    let model: AppModel

    /// Lines put in and taken out. No numbers for a text that was cut: the diff of two cut texts shows lines
    /// near its end as taken out or put in that are not.
    private func counts(_ diff: [DiffLine], _ request: ToolRequest) -> String {
        if wasClipped(request.removed) || wasClipped(request.added) {
            return "The text was cut at 4000 characters, so the end of this diff is not reliable."
        }
        let added = diff.filter { $0.kind == .added }.count, removed = diff.filter { $0.kind == .removed }.count
        return "+\(added) −\(removed)"
    }

    var body: some View {
        let request = pending.request
        let diff = lineDiff(removed: request.removed, added: request.added)
        // Only the card a shortcut would answer shows the combinations.
        let isTarget = model.shortcutTarget?.id == pending.id
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                CardHeading(text: "Permission request", agentType: request.agentType)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    let named = !diff.isEmpty && !request.detail.contains("\n")
                    // Beside a file name the title keeps its width and the name gives way.
                    Text(request.title).font(Theme.text(12.5, bold: true)).foregroundStyle(Theme.chalk)
                        .fixedSize(horizontal: named, vertical: false)
                    // The file's name only. The whole path is in the well, so a cut here hides nothing.
                    if named {
                        Text(URL(fileURLWithPath: request.detail).lastPathComponent)
                            .font(Theme.code(12)).foregroundStyle(Theme.chalk).lineLimit(1).truncationMode(.middle)
                    }
                }
                if let note = request.note, !note.isEmpty {
                    Text(note).font(Theme.text(11.5)).foregroundStyle(Theme.fog)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // The exact text being approved sits in a well cut back to the notch's black.
            CappedScroll(maxHeight: 170) {
                VStack(alignment: .leading, spacing: 6) {
                    Group {
                        Text(request.detail).font(Theme.code(11.5)).foregroundStyle(Theme.chalk)
                        // Above the change lines, so a long change cannot push it out of sight.
                        if let other = request.otherInput {
                            Text(other).font(Theme.code(11.5)).foregroundStyle(Theme.fog)
                        }
                    }
                    .padding(.horizontal, 10)
                    if !diff.isEmpty { DiffLines(diff: diff) }
                    // An empty text has no lines to show, and the card must still say what Allow does.
                    if request.added == "", request.removed == nil {
                        Text("The file will be empty.").font(Theme.code(11.5)).foregroundStyle(Theme.fog)
                            .padding(.horizontal, 10)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            }
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            if !diff.isEmpty {
                Text(counts(diff, request)).font(Theme.code(11.5)).foregroundStyle(Theme.fog)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Deny and Allow at the left, each as wide as its word; "Answer in terminal" at the right of the same line.
            HStack(spacing: 8) {
                Button { model.answer(pending.id, .denied) } label: {
                    KeyedLabel(text: "Deny", key: isTarget ? Hotkeys.denyLabel : nil)
                }
                .buttonStyle(IslandButton(kind: .secondary))
                Button { model.answer(pending.id, Decision(.allow)) } label: {
                    KeyedLabel(text: "Allow", key: isTarget ? Hotkeys.allowLabel : nil)
                }
                .buttonStyle(IslandButton(kind: .primary))
                Spacer()
                AnswerInTerminal(session: session, pending: pending, model: model)
            }
        }
    }
}

/// A question the agent asks. One question with one choice is answered by a click on an option; anything else
/// is listed and answered in the terminal. There is no Allow here: it would let the tool run without an answer.
struct QuestionCard: View {
    let session: Session
    let pending: Session.Pending
    let model: AppModel

    var body: some View {
        let request = pending.request
        let isTarget = model.shortcutTarget?.id == pending.id
        VStack(alignment: .leading, spacing: 8) {
            CardHeading(text: "\(session.agent.tag) asks", agentType: request.agentType)
            if let question = request.answerableQuestion {
                Text(question.text).font(Theme.text(12.5, bold: true)).foregroundStyle(Theme.chalk)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                    Button {
                        if let decision = request.answer(option.label) { model.answer(pending.id, decision) }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if isTarget, let key = Hotkeys.optionLabel(index) {
                                Text(key).font(Theme.code(10.5)).foregroundStyle(Theme.fog)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(option.label).font(Theme.text(12.5, bold: true)).foregroundStyle(Theme.chalk)
                                if let description = option.description, !description.isEmpty {
                                    Text(description).font(Theme.text(11.5)).foregroundStyle(Theme.fog)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Cut back to black like the well: this is the exact text that will be sent.
                        .background(.black, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Answer \(option.label)")
                }
            } else {
                // Several questions, several choices, or an older hook: shown in full, answered in the terminal.
                CappedScroll(maxHeight: 170) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array((request.questions ?? []).enumerated()), id: \.offset) { _, question in
                            Text(question.text).font(Theme.text(12, bold: true)).foregroundStyle(Theme.chalk)
                            ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                                Text([option.label, option.description].compactMap { $0 }.joined(separator: ": "))
                                    .font(Theme.text(11.5)).foregroundStyle(Theme.fog)
                            }
                        }
                        // Nothing could be read as a question: the input as it arrived.
                        if request.questions?.isEmpty != false {
                            Text(request.detail).font(Theme.code(11.5)).foregroundStyle(Theme.chalk)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                }
                .background(.black, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            AnswerInTerminal(session: session, pending: pending, model: model)
                .frame(maxWidth: .infinity)
        }
    }
}

/// A file change, one marked line each: taken out on red, put in on green, shared lines plain.
struct DiffLines: View {
    let diff: [DiffLine]

    var body: some View {
        let shown = cappedDiff(diff)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.lines.enumerated()), id: \.offset) { _, line in
                let color: Color = line.kind == .removed ? Theme.red : line.kind == .added ? Theme.green : Theme.fog
                Text("\(line.kind == .removed ? "−" : line.kind == .added ? "+" : " ") \(line.text)")
                    .font(Theme.code(11.5)).foregroundStyle(color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 1)
                    .background(line.kind == .same ? Color.clear : color.opacity(0.14))
            }
            // No count: the text may already be cut at 4000 characters, so the number of lines left is not known.
            if shown.cut {
                Text("… more lines, not shown").font(Theme.code(11.5)).foregroundStyle(Theme.fog)
                    .padding(.horizontal, 10)
            }
        }
    }
}

/// Content at its own height, up to `maxHeight`; taller content scrolls. Decided in one layout pass:
/// the layout offers the capped height, and ViewThatFits takes the plain content when it fits, else the scroll view.
struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        CappedHeight(maxHeight: maxHeight) {
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
        }
    }
}

/// Sizes its one subview to its ideal height, limited to `maxHeight`.
struct CappedHeight: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
