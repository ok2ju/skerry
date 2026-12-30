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
                     model.shortcutTarget == nil ? 0 : 1]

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
                let lead = HStack(spacing: 7) { Beacon(state: peek.state); title(peek) }
                let trail = HStack(spacing: 8) { verdict(peek); if needing > 0 { count } }
                // Each wing also holds an unseen copy of the other's content, so both are as wide as the wider
                // one and the gap stays over the notch. One layout pass, nothing measured.
                ZStack(alignment: .trailing) { trail.hidden(); lead }.padding(.leading, 10).padding(.trailing, 8)
                Color.clear.frame(width: model.metrics.notchWidth)
                ZStack(alignment: .leading) { lead.hidden(); trail }.padding(.leading, 8).padding(.trailing, 10)
            } else {
                // Sessions are sorted most urgent first.
                Beacon(state: peek?.state ?? model.sessions.first?.state ?? .idle)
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
        CappedScroll(maxHeight: 560) {
            VStack(spacing: 6) {
                ForEach(model.sessions) { SessionRow(session: $0, model: model) }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
        .frame(width: 430)
        .padding(.horizontal, Theme.shoulder)
    }
}

/// One session. Quiet sessions are flat lines on the black; a session that needs you is raised onto the deck.
struct SessionRow: View {
    let session: Session
    let model: AppModel

    /// What the session is about: the last thing asked while it runs, the last thing said once it stops, else its folder.
    private var summary: String {
        let folder = ((session.cwd ?? "") as NSString).abbreviatingWithTildeInPath
        let text: String?
        switch session.state {
        case .running, .needsApproval, .needsInput: text = session.lastPrompt
        case .done, .failed: text = session.lastReply ?? session.lastPrompt
        case .idle: text = nil
        }
        // First line a person wrote: skip blank lines and injected markup such as <agent-message …>.
        let line = text?.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("<") }
        return line ?? folder
    }

    /// Where a click will go, for the tooltip. Also the quickest way to see what the hook captured.
    private var destination: String {
        let terminal = session.terminal
        let agent = session.agent.displayName
        guard terminal.bundleID != nil else { return "\(agent). Skerry does not know which terminal runs this session" }
        let place = [terminal.tmuxPane.map { "tmux pane \($0)" }, terminal.tty].compactMap { $0 }.joined(separator: ", ")
        return place.isEmpty ? "\(agent). Go to this session's app" : "\(agent). Go to this session (\(place))"
    }

    private var status: String {
        var parts = [session.state.label]
        if let finished = session.finishedAt, session.state == .done || session.state == .failed {
            parts[0] += " " + finished.formatted(date: .omitted, time: .shortened)
        }
        if session.subagents > 0 { parts.append("\(session.subagents) subagent\(session.subagents == 1 ? "" : "s")") }
        if session.terminal.bundleID == nil { parts.append("terminal unknown") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 6) {
                Button { model.jump(to: session) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Beacon(state: session.state).padding(.top, 3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.displayTitle)
                                .font(Theme.text(13.5, bold: true)).foregroundStyle(Theme.chalk).lineLimit(1)
                            Text(summary)
                                .font(Theme.text(11.5)).foregroundStyle(Theme.fog).lineLimit(1).truncationMode(.tail)
                        }
                        Spacer(minLength: 12)
                        Text(status)
                            .font(Theme.text(11.5))
                            .foregroundStyle(session.needsUser ? Theme.amber : Theme.fog)
                            .lineLimit(1)
                            .padding(.top, 2)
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

            if session.state == .needsInput, let message = session.inputMessage {
                Text(message).font(Theme.text(12)).foregroundStyle(Theme.chalk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(session.pending) { ApprovalCard(session: session, pending: $0, model: model) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(session.needsUser ? Theme.deck : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct ApprovalCard: View {
    let session: Session
    let pending: Session.Pending
    let model: AppModel

    var body: some View {
        let request = pending.request
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(request.title).font(Theme.text(12.5, bold: true)).foregroundStyle(Theme.chalk)
                    if let agent = request.agentType {
                        Text("asked by the \(agent) subagent").font(Theme.text(11.5)).foregroundStyle(Theme.fog)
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
                    Text(request.detail).font(Theme.code(11.5)).foregroundStyle(Theme.chalk)
                    // Above the change lines, so a long change cannot push it out of sight.
                    if let other = request.otherInput {
                        Text(other).font(Theme.code(11.5)).foregroundStyle(Theme.fog)
                    }
                    if request.removed != nil || request.added != nil {
                        VStack(alignment: .leading, spacing: 1) {
                            ChangeLines(text: request.removed, mark: "−", color: Theme.red)
                            ChangeLines(text: request.added, mark: "+", color: Theme.green)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .background(.black, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            HStack(spacing: 8) {
                Button("Allow") { model.answer(pending.id, Decision(.allow)) }
                    .buttonStyle(IslandButton(kind: .primary))
                Button("Deny") { model.answer(pending.id, AppModel.denied) }
                    .buttonStyle(IslandButton(kind: .secondary))
                Spacer()
                Button("Answer in terminal") {
                    model.answer(pending.id, Decision(.passthrough))
                    model.jump(to: session)
                }
                .buttonStyle(IslandButton(kind: .quiet))
            }
            // Only the card a shortcut would answer says so.
            if model.shortcutTarget?.id == pending.id {
                Text("\(Hotkeys.allowLabel) allows, \(Hotkeys.denyLabel) denies")
                    .font(Theme.text(11.5)).foregroundStyle(Theme.fog)
            }
        }
    }
}

/// Text taken out of or put into a file, one marked line each. Not a computed diff: the two sides as the agent sent them.
struct ChangeLines: View {
    let text: String?
    let mark: String
    let color: Color

    var body: some View {
        if let text, !text.isEmpty {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            ForEach(Array(lines.prefix(80).enumerated()), id: \.offset) { _, line in
                Text("\(mark) \(line)").font(Theme.code(11.5)).foregroundStyle(color)
            }
            // No count: the text may already be cut at 4000 characters, so the number of lines left is not known.
            if lines.count > 80 {
                Text("… more lines, not shown").font(Theme.code(11.5)).foregroundStyle(Theme.fog)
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
