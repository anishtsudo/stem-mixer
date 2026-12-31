// Stem Mixer: a window around the local server in server.py.
import Cocoa
import UniformTypeIdentifiers
import WebKit

final class App: NSObject, NSApplicationDelegate, WKUIDelegate, WKNavigationDelegate {
    private var window: NSWindow!
    private var web: WKWebView!
    private let status = NSTextField(wrappingLabelWithString: "Starting…")
    private let spinner = NSProgressIndicator()
    private lazy var cover = NSStackView(views: [spinner, status])

    private let server = Process()
    private let keepAlive = Pipe()  // the server quits when this closes, even if the app crashes
    private var output = Data()
    private var address: URL?
    private var failed = false
    private var quitting = false

    // MARK: Starting and stopping

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()
        buildWindow()
        do { try startServer() } catch { fail("Stem Mixer couldn't start: \(error.localizedDescription)") }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ note: Notification) {
        quitting = true
        try? keepAlive.fileHandleForWriting.close()
        if server.isRunning { server.terminate() }
    }

    private func startServer() throws {
        let files = FileManager.default
        let data = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Stem Mixer")
        let code = data.appendingPathComponent("app")

        // Run from the data folder: macOS restricts what helper programs can read on the Desktop.
        try files.createDirectory(at: data, withIntermediateDirectories: true)
        if files.fileExists(atPath: code.path) { try files.removeItem(at: code) }
        try files.copyItem(at: Bundle.main.resourceURL!.appendingPathComponent("app"), to: code)

        server.executableURL = URL(fileURLWithPath: "/bin/bash")
        server.arguments = [code.appendingPathComponent("launch.sh").path, code.path, data.path]
        server.standardInput = keepAlive
        let pipe = Pipe()
        server.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.read(chunk) }
        }
        server.terminationHandler = { [weak self] _ in
            // A short wait lets a FAILED line arrive first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let self, !self.quitting, !self.failed else { return }
                self.fail("Stem Mixer stopped unexpectedly. Quit it and open it again.")
            }
        }
        try server.run()
    }

    private func read(_ chunk: Data) {
        output.append(chunk)
        while let end = output.firstIndex(of: UInt8(ascii: "\n")) {
            let line = String(decoding: output[output.startIndex..<end], as: UTF8.self)
            output.removeSubrange(output.startIndex...end)
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "STATUS": status.stringValue = parts[1]
            case "FAILED": fail(parts[1])
            case "READY":
                address = URL(string: "http://127.0.0.1:\(parts[1])/")
                if let address { web.load(URLRequest(url: address)) }
            default: break
            }
        }
    }

    private func fail(_ message: String) {
        failed = true
        spinner.isHidden = true
        status.stringValue = message
        web.isHidden = true
        cover.isHidden = false
    }

    // MARK: Window and menu

    private func buildWindow() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        web = WKWebView(frame: .zero, configuration: config)
        web.uiDelegate = self
        web.navigationDelegate = self
        web.isHidden = true

        spinner.style = .spinning
        spinner.startAnimation(nil)
        status.alignment = .center
        status.font = .systemFont(ofSize: 15)
        status.textColor = .secondaryLabelColor
        cover.orientation = .vertical
        cover.spacing = 16

        let content = NSView()
        for view in [web!, cover] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: content.topAnchor),
            web.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            cover.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            cover.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            status.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Stem Mixer"
        window.titleVisibility = .hidden  // the page already shows the name
        window.contentMinSize = NSSize(width: 400, height: 520)
        window.contentView = content
        window.center()
        window.setFrameAutosaveName("Main")
        window.makeKeyAndOrderFront(nil)
    }

    private func buildMenu() {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)?]) {
            let menu = NSMenu(title: title)
            for item in items {
                if let item { menu.addItem(withTitle: item.0, action: item.1, keyEquivalent: item.2) } else { menu.addItem(.separator()) }
            }
            let holder = NSMenuItem()
            holder.submenu = menu
            bar.addItem(holder)
        }
        add("Stem Mixer", [
            ("About Stem Mixer", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), nil,
            ("Hide Stem Mixer", #selector(NSApplication.hide(_:)), "h"),
            ("Quit Stem Mixer", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("Window", [
            ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            ("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        NSApp.mainMenu = bar
    }

    // MARK: Things a browser would normally do for the page

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        guard !failed else { return }
        cover.isHidden = true
        web.isHidden = false
        window.makeFirstResponder(web)
    }

    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        decisionHandler(url?.host == address?.host && url?.port == address?.port ? .allow : .cancel)
    }

    func webView(_ web: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.allowedContentTypes = [.audio]
        panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
    }

    func webView(_ web: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "Remove")  // the page only asks before removing a song
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
