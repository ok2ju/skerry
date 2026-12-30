import AppKit
import SwiftUI
import SkerryCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var island: IslandController?
    private var statusItem: NSStatusItem?
    private var setupWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        model.start()
        island = IslandController(model: model)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "mountain.2.fill", accessibilityDescription: "Skerry")
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings and Doctor…", action: #selector(showSetup), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Skerry", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item

        // First run: nothing is installed until the user has seen what installing does and clicked Install.
        Task {
            await model.refreshDoctor()
            if !model.doctor.anyPluginInstalled { showSetup() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }

    @objc private func showSetup() {
        if setupWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SetupView(model: model)))
            window.title = "Skerry"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            setupWindow = window
        }
        Task { await model.refreshDoctor() }
        NSApp.activate()
        setupWindow?.makeKeyAndOrderFront(nil)
    }
}

// The release script reads the version from the built binary, so Info.plist and the cask cannot disagree with it.
if CommandLine.arguments.contains("--version") {
    print(AppVersion.current)
    exit(0)
}

if let flag = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > flag + 1 {
    Snapshot.run(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
    exit(0)
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)   // no Dock icon
NSApplication.shared.run()
