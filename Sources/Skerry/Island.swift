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
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets a click act on the island without first activating Skerry.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class IslandController {
    private let panel = NotchPanel()
    private let model: AppModel
    private var contentSize = CGSize.zero
    private var observers: [Any] = []

    init(model: AppModel) {
        self.model = model
        panel.contentView = FirstMouseHostingView(rootView: IslandRoot(model: model) { [weak self] size in
            self?.contentSize = size
            self?.layout()
        })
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
        let size = visible ? contentSize : CGSize(width: 1, height: 1)
        panel.ignoresMouseEvents = !visible
        panel.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                              width: size.width, height: size.height), display: true)
    }
}

// MARK: Views

extension Session.State {
    var color: Color {
        switch self {
        case .needsApproval, .needsInput: .orange
        case .running: .blue
        case .done: .green
        case .failed: .red
        case .idle: .gray
        }
    }

    var label: String {
        switch self {
        case .needsApproval: "Needs approval"
        case .needsInput: "Needs input"
        case .running: "Running"
        case .done: "Done"
        case .failed: "Failed"
        case .idle: "Idle"
        }
    }
}

struct IslandRoot: View {
    let model: AppModel
    let onSize: (CGSize) -> Void

    var body: some View {
        Group {
            if model.sessions.isEmpty {
                Color.clear.frame(width: 0, height: 0)
            } else if model.expanded {
                ExpandedIsland(model: model)
            } else {
                CollapsedIsland(model: model)
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
        // The minimums matter. With only a maximum, the frame grows to a child larger than the panel, and the
        // hosting view then centres it. The island opens one layout pass before the panel grows, so without
        // them it would open from the middle of its final bounds instead of from the top edge.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

/// The notch, widened by a state dot on the left and a count of sessions that need the user on the right.
struct CollapsedIsland: View {
    let model: AppModel
    private let wing: CGFloat = 34

    var body: some View {
        let needing = model.sessions.filter(\.needsUser).count
        HStack(spacing: 0) {
            Circle()
                .fill(model.sessions.first?.state.color ?? .gray)   // sessions are sorted most urgent first
                .frame(width: 8, height: 8)
                .frame(width: wing)
            Color.clear.frame(width: model.metrics.notchWidth)
            Text(needing > 0 ? "\(needing)" : "")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.orange)
                .frame(width: wing)
        }
        .frame(height: model.metrics.topInset)
        .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { model.expanded = true }
        .accessibilityElement()
        .accessibilityLabel("Skerry. \(model.sessions.count) sessions, \(needing) need you.")
        .accessibilityAddTraits(.isButton)
    }
}

struct ExpandedIsland: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            // Keeps content below the hardware notch; a click here collapses.
            Color.clear
                .frame(height: model.metrics.hasNotch ? model.metrics.topInset : 6)
                .contentShape(Rectangle())
                .onTapGesture { model.collapseIfIdle() }
            CappedScroll(maxHeight: 460) {
                VStack(spacing: 8) {
                    ForEach(model.sessions) { SessionRow(session: $0, model: model) }
                }
                .padding(12)
            }
        }
        .frame(width: 440)
        .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 18, bottomTrailingRadius: 18))
    }
}

struct SessionRow: View {
    let session: Session
    let model: AppModel

    private var status: String {
        var parts = [session.state.label]
        if session.subagents > 0 { parts.append("\(session.subagents) subagent\(session.subagents == 1 ? "" : "s")") }
        if session.terminal.bundleID == nil { parts.append("terminal unknown") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.jump(to: session) } label: {
                HStack(spacing: 8) {
                    Circle().fill(session.state.color).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(((session.cwd ?? "") as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 8)
                    Text(status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.terminal.bundleID == nil ? "Terminal unknown" : "Bring this session's app to the front")

            if session.state == .needsInput, let message = session.inputMessage {
                Text(message).font(.system(size: 12)).foregroundStyle(.orange)
            }
            ForEach(session.pending) { ApprovalCard(session: session, pending: $0, model: model) }
        }
        .padding(10)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ApprovalCard: View {
    let session: Session
    let pending: Session.Pending
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(pending.request.agentType.map { "\(pending.request.toolName) · \($0) subagent" } ?? pending.request.toolName)
                .font(.system(size: 12, weight: .semibold))
            CappedScroll(maxHeight: 140) {
                Text(pending.request.detail)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("Allow") { model.answer(pending.id, Decision(.allow)) }
                    .buttonStyle(.borderedProminent)
                Button("Deny") { model.answer(pending.id, Decision(.deny, message: "Denied from Skerry")) }
                Spacer()
                Button("Answer in terminal") {
                    model.answer(pending.id, Decision(.passthrough))
                    model.jump(to: session)
                }
            }
            .controlSize(.small)
        }
    }
}

/// A scroll view exactly as tall as its content, up to `maxHeight`. The height is measured, never estimated.
struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    // Written as State storage, not `@State`: in the macOS 27 SDK `@State` is a macro whose plugin ships only with Xcode,
    // and this package must build with the Command Line Tools alone.
    let contentHeight = State<CGFloat>(initialValue: 0)

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight.wrappedValue = $0 }
        }
        .frame(height: min(contentHeight.wrappedValue, maxHeight))
        .scrollBounceBehavior(.basedOnSize)
    }
}
