import AppKit
import WebKit

@MainActor
final class LibraryWindow: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var web: WKWebView!
    private var child: Process?
    private let root = Bundle.main.resourceURL!.appendingPathComponent("Library/desk")
    private var page: URL { root.appendingPathComponent("index.html") }

    enum Tool: String, CaseIterable {
        case plan, storage, history

        var title: String {
            switch self {
            case .plan: "План переноса"
            case .storage: "Накопители и сохранения"
            case .history: "История переносов"
            }
        }
    }

    private let libraryRoot: URL?

    private init(libraryRoot: URL?) {
        self.libraryRoot = libraryRoot
        super.init()
    }

    static func show(_ tool: Tool, libraryRoot: URL?) {
        let controller = LibraryWindow(libraryRoot: libraryRoot)
        controller.present(tool)
    }

    private func present(_ tool: Tool) {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "library")
        config.userContentController.addUserScript(WKUserScript(
            source: "window.libraryTool = '\(tool.rawValue)';",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 700, height: 500)
        window.delegate = self
        window.title = tool.title
        window.contentView = web
        window.center()
        web.loadFileURL(page, allowingReadAccessTo: root)
        window.makeKeyAndOrderFront(nil)
        NSApp.runModal(for: window)
        config.userContentController.removeScriptMessageHandler(forName: "library", contentWorld: .page)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let child, child.isRunning { child.terminate(); return false }
        return true
    }

    func windowWillClose(_ notification: Notification) { NSApp.stopModal() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.standardizedFileURL == page.standardizedFileURL && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.standardizedFileURL == page.standardizedFileURL,
              let body = message.body as? [String: Any], var cmd = body["cmd"] as? String else {
            replyHandler(nil, "Недопустимое окно."); return
        }
        var arg = body["arg"] as? [String: Any] ?? [:]
        if cmd == "cancel" { if child?.isRunning == true { child?.terminate() }; replyHandler(NSNull(), nil); return }
        guard child == nil else { replyHandler(nil, "Дождись окончания операции."); return }
        if cmd == "copy" {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String((arg["text"] as? String ?? "").prefix(16000)), forType: .string)
            replyHandler(NSNull(), nil); return
        }
        if cmd == "mainLibrary" {
            var isDirectory: ObjCBool = false
            guard let libraryRoot, FileManager.default.fileExists(atPath: libraryRoot.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { replyHandler(NSNull(), nil); return }
            cmd = "attach"
            arg = ["root": libraryRoot.path, "role": "library"]
        } else if cmd == "attach" || cmd == "key" {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = cmd == "attach"
            panel.canChooseFiles = cmd == "key"
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { replyHandler(NSNull(), nil); return }
            arg = cmd == "key" ? ["file": url.path] : ["root": url.path, "role": arg["role"] as? String ?? ""]
        }
        let process = Process(), input = Pipe(), output = Pipe(), events = Pipe()
        let bin = Bundle.main.executableURL!.deletingLastPathComponent()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        process.executableURL = bin.appendingPathComponent("library-node")
        process.arguments = ["--disable-warning=ExperimentalWarning", root.appendingPathComponent("cli.cjs").path, support.appendingPathComponent("Wii WBFS/Library").path,
                             bin.appendingPathComponent("wit").path, Bundle.main.resourceURL!.appendingPathComponent("Wii Tiles").path,
                             Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = events
        var environment = ProcessInfo.processInfo.environment
        for key in ["NODE_OPTIONS","NODE_PATH","NODE_EXTRA_CA_CERTS"] { environment.removeValue(forKey: key) }
        process.environment = environment
        do {
            let data = try JSONSerialization.data(withJSONObject: ["cmd": cmd, "arg": arg])
            events.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let bytes = handle.availableData
                guard !bytes.isEmpty else { handle.readabilityHandler = nil; return }
                let line = String(decoding: bytes, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
                Task { @MainActor in
                    _ = try? await self?.web.callAsyncJavaScript("window.libraryProgress(s)", arguments: ["s": line], in: nil, contentWorld: .page)
                }
            }
            try process.run()
            child = process
            Task {
                do {
                    let result = try await Task.detached {
                        try input.fileHandleForWriting.write(contentsOf: data)
                        try input.fileHandleForWriting.close()
                        return try output.fileHandleForReading.readToEnd() ?? Data()
                    }.value
                    child = nil
                    replyHandler(try JSONSerialization.jsonObject(with: result), nil)
                } catch { child = nil; replyHandler(nil, error.localizedDescription) }
                events.fileHandleForReading.readabilityHandler = nil
            }
        } catch { events.fileHandleForReading.readabilityHandler = nil; replyHandler(nil, error.localizedDescription) }
    }
}
