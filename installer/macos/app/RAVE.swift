// RAVE.app: the RAVE launcher in a window of its own. Stage app of
// installer/macos/build.sh compiles this file and Launcher.swift with swiftc
// (installer/macos/README.md, "The app").
//
// - At start it runs `/Applications/rave/current/bin/rave launcher
//   --no-browser` (RAVE_APP_RAVE names another rave, for tests), its output
//   appended to the launcher's log, ~/Library/Logs/RAVE/Launcher/launcher.log
//   (which the launcher and the commands it runs write too), and shows
//   "Starting RAVE" until the launcher's page answers. A live launcher is
//   reused: adopted when it is this account's with this build's launcher
//   marker (stopped and watched as the app's own), otherwise attached
//   (shown, never stopped by this app). See LauncherController.
// - The window (a WKWebView) opens at the size the launcher keeps in
//   user-settings.dcf (WindowWidth, WindowHeight; at least 900 x 600). Links
//   outside the launcher's origin open in the default browser. The page asks
//   for folders and files through the script message handler `rave`
//   ({type: "chooseFolder" or "chooseFile", inputId}); the answer goes back
//   with Shiny.setInputValue() in the frame that asked.
// - Closing the window or quitting while sessions run (recorded ones of
//   every build, or this installation's without a record, such as `rave
//   start` in Terminal) asks: "Shut down RAVE" (the default), "Keep RAVE
//   running in the background", or Cancel. With nothing running it quits.
//   In the background, the Dock menu lists the recorded sessions and opens
//   the window again; Quit there shuts down without asking.
// - Shutting down (LauncherController.shutDown()) waits while an install or
//   update of the build runs (pgrep -u <uid> -f rave-pkg-change:<BuildId>),
//   runs `rave session stop --all` (the sessions recorded in the account,
//   of every build, and this installation's unrecorded ones, each with the
//   processes it started), then stops this app's launcher (SIGINT, KILL
//   after 10 s).
// - A launcher that ends with 75 (after an install or update), or an adopted
//   one that ends, is started again and the window loads it. Another end
//   while the window is open shows the end of launcher.log and offers to
//   start RAVE without the launcher: Contents/Resources/rave-app.sh, as the
//   app before this one did.
// - Everything the app waits for comes through the main run loop in its
//   common modes (onMain(), mainTimer() in Launcher.swift), never through
//   DispatchQueue.main, so it also comes while an alert is up or while
//   .terminateLater waits for the shut down.

import AppKit
import WebKit

@main
@MainActor
enum RAVEApp {
    static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.run()
    }
}

// The script message handler holds its handler strongly; this keeps the
// window's web view from holding the app delegate
final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

// "Starting RAVE" and the like: a spinner, a title and a line under it
final class StatusView: NSView {
    private let spinner = NSProgressIndicator()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        spinner.style = .spinning
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        title.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        title.alignment = .center
        detail.font = NSFont.systemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        let stack = NSStackView(views: [spinner, title, detail])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func show(_ text: String, _ more: String) {
        title.stringValue = text
        detail.stringValue = more
        detail.isHidden = more.isEmpty
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate,
    WKScriptMessageHandler
{
    private enum Choice {
        case shutDown, background, cancel
    }

    private let paths = RavePaths.current()
    private let rave: String
    private let buildId: String
    private let console: ConsoleLog
    private let launcher: LauncherController
    private var window: NSWindow?
    private var webView: WKWebView?
    private var statusView: StatusView?
    // Set once "Start RAVE without the launcher" was chosen: RAVE then runs
    // through rave-app.sh and opens in the web browser
    private var fallback = false
    private var fallbackURL: URL?
    private var shuttingDown = false
    private var shutdownFinished = false
    // applicationShouldTerminate() answered .terminateLater
    private var terminatePending = false
    // applicationShouldTerminate() runs: a shut down that ends before it
    // answers is answered with .terminateNow, not with a reply
    private var deciding = false
    // A failure alert is up: another one waits until it is answered
    private var alerting = false

    override init() {
        let env = ProcessInfo.processInfo.environment["RAVE_APP_RAVE"] ?? ""
        rave = env.isEmpty ? "/Applications/rave/current/bin/rave" : env
        buildId = raveBuildId(rave)
        console = ConsoleLog(path: paths.launcherLog)
        launcher = LauncherController(rave: rave, paths: paths, console: console)
        super.init()
    }

    // The sessions the Dock menu lists: the recorded ones of every build of
    // the pkg. The window's close and Quit count these and this
    // installation's sessions that no record names
    // (LauncherController.runningSessionCount()); Shut down stops them all.
    private var sessionMarker: String { sessionMarkerPrefix }

    private var helperPath: String? {
        Bundle.main.path(forResource: "rave-app", ofType: "sh")
    }

    // ---- The application --------------------------------------------------------

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        launcher.onEvent = { [weak self] event in
            self?.launcherEvent(event)
        }
        openWindow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if shuttingDown {
            return false
        }
        if fallback {
            if let url = fallbackURL {
                NSWorkspace.shared.open(url)
            }
            return false
        }
        if window == nil {
            openWindow()
            return false
        }
        return true
    }

    // Quit: from the window while sessions run, ask; from the background,
    // or with nothing running, shut down. The reply comes when the shut down
    // is done; one with nothing to wait for is over before this answers, and
    // the answer is then .terminateNow.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if shutdownFinished {
            return .terminateNow
        }
        if terminatePending {
            return .terminateCancel
        }
        if shuttingDown {
            terminatePending = true
            return .terminateLater
        }
        var stopSessions = true
        if window != nil && !systemIsQuitting() {
            let count = launcher.runningSessionCount()
            if count == 0 {
                stopSessions = false
            } else {
                switch askShutdown(count) {
                case .shutDown:
                    break
                case .background:
                    closeToBackground()
                    return .terminateCancel
                case .cancel:
                    return .terminateCancel
                }
            }
        }
        deciding = true
        beginShutdown(stopSessions: stopSessions)
        deciding = false
        if shutdownFinished {
            return .terminateNow
        }
        terminatePending = true
        return .terminateLater
    }

    // The Dock menu: the running sessions (opened in the web browser), and
    // the window. macOS adds Quit, which shuts down without asking when the
    // window is closed.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let sessions = runningSessions(paths: paths, marker: sessionMarker)
        if sessions.isEmpty {
            let none = NSMenuItem(title: "No RAVE sessions running", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            let header = NSMenuItem(title: "RAVE sessions running", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for session in sessions {
                let item = NSMenuItem(title: session.id, action: #selector(openSession(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = session.url
                item.isEnabled = session.url != nil && !shuttingDown
                menu.addItem(item)
            }
        }
        menu.addItem(NSMenuItem.separator())
        let open = NSMenuItem(title: fallback ? "Open RAVE" : "Open RAVE Window",
                              action: #selector(openRaveWindow(_:)), keyEquivalent: "")
        open.target = self
        open.isEnabled = !shuttingDown
        menu.addItem(open)
        return menu
    }

    @objc func openSession(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func openRaveWindow(_ sender: Any?) {
        if shuttingDown {
            return
        }
        if fallback {
            if let url = fallbackURL {
                NSWorkspace.shared.open(url)
            }
            return
        }
        openWindow()
    }

    @objc func reloadPage(_ sender: Any?) {
        webView?.reload()
    }

    // Whether macOS asks to quit because the user logs out, restarts or
    // shuts down: then nothing is asked
    private func systemIsQuitting() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEQuitApplication),
              let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue
        else {
            return false
        }
        let system: [OSType] = [OSType(kAELogOut), OSType(kAEReallyLogOut), OSType(kAEShowRestartDialog),
                                OSType(kAEShowShutdownDialog), OSType(kAERestart), OSType(kAEShutDown)]
        return system.contains(reason)
    }

    private func activate() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // ---- The window ---------------------------------------------------------------

    // The window's content size: the launcher's WindowWidth and WindowHeight,
    // at least 900 x 600, and no larger than the screen
    private func contentSize() -> NSSize {
        let settings = readDCF(paths.settings)
        var width = Double(settings["WindowWidth"] ?? "") ?? 1100
        var height = Double(settings["WindowHeight"] ?? "") ?? 720
        if !width.isFinite || width <= 0 {
            width = 1100
        }
        if !height.isFinite || height <= 0 {
            height = 720
        }
        width = max(width, 900)
        height = max(height, 600)
        if let visible = NSScreen.main?.visibleFrame.size {
            width = min(width, Double(visible.width))
            height = min(height, Double(visible.height))
        }
        return NSSize(width: width.rounded(), height: height.rounded())
    }

    private func makeWindow(size: NSSize, minimum: NSSize?) -> NSWindow {
        let made = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable],
                            backing: .buffered, defer: false)
        made.title = "RAVE"
        made.isReleasedWhenClosed = false
        made.isRestorable = false
        made.tabbingMode = .disallowed
        if let minimum = minimum {
            made.contentMinSize = minimum
        }
        made.delegate = self
        made.center()
        return made
    }

    // Opens the window: the launcher's page when this app's launcher runs,
    // otherwise "Starting RAVE" while `rave launcher` starts (it reuses a
    // live launcher)
    private func openWindow() {
        if let shown = window {
            shown.makeKeyAndOrderFront(nil)
            activate()
            return
        }
        let made = makeWindow(size: contentSize(), minimum: NSSize(width: 900, height: 600))
        window = made
        if launcher.serving, let url = launcher.url {
            showPage(url)
        } else {
            showStatus("Starting RAVE", "The RAVE launcher is starting. The first start after an install can take a minute.")
            launcher.start()
        }
        made.makeKeyAndOrderFront(nil)
        activate()
    }

    private func showStatus(_ text: String, _ more: String) {
        guard let shown = window else {
            return
        }
        let view = statusView ?? StatusView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        statusView = view
        view.show(text, more)
        if shown.contentView !== view {
            shown.contentView = view
        }
    }

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(ScriptMessageProxy(self), name: "rave")
        let made = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: config)
        made.navigationDelegate = self
        made.uiDelegate = self
        made.allowsBackForwardNavigationGestures = false
        if #available(macOS 13.3, *) {
            made.isInspectable = true
        }
        return made
    }

    private func showPage(_ url: URL) {
        guard let shown = window else {
            return
        }
        let web = webView ?? makeWebView()
        webView = web
        if shown.contentView !== web {
            shown.contentView = web
        }
        web.load(URLRequest(url: url))
    }

    // Closes the window and keeps the launcher running: the app stays in the
    // Dock
    private func closeToBackground() {
        window?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if shuttingDown {
            return false
        }
        if fallback {
            return true
        }
        let count = launcher.runningSessionCount()
        if count == 0 {
            beginShutdown(stopSessions: false)
            return false
        }
        switch askShutdown(count) {
        case .shutDown:
            beginShutdown(stopSessions: true)
            return false
        case .background:
            return true
        case .cancel:
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else {
            return
        }
        if let web = webView {
            web.stopLoading()
            web.configuration.userContentController.removeScriptMessageHandler(forName: "rave")
        }
        webView = nil
        statusView = nil
        window = nil
    }

    // ---- Dialogs ----------------------------------------------------------------

    private func askShutdown(_ count: Int) -> Choice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1 ? "A RAVE session is running." : "\(count) RAVE sessions are running."
        alert.informativeText = "Shut down RAVE stops the sessions and the launcher. "
            + "Keep RAVE running in the background to go on using the sessions in your web browser; "
            + "RAVE stays in the Dock, and its Dock menu lists the sessions."
        alert.addButton(withTitle: "Shut down RAVE")
        alert.addButton(withTitle: "Keep RAVE running in the background")
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .shutDown
        case .alertSecondButtonReturn:
            return .background
        default:
            return .cancel
        }
    }

    // A scrolling text for an alert: the end of a log
    private func logView(_ text: String) -> NSView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 220))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .bezelBorder
        let size = scroll.contentSize
        let textView = NSTextView(frame: NSRect(origin: .zero, size: size))
        textView.isEditable = false
        textView.isSelectable = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: size.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.string = text.isEmpty ? "(nothing was written)" : text
        scroll.documentView = textView
        textView.scrollToEndOfDocument(nil)
        return scroll
    }

    // The launcher failed or ended while the window is open: the end of
    // launcher.log, and what to do. Not while another failure alert is up
    // (its answer starts again, falls back or quits anyway).
    private func launcherFailed(_ title: String, _ why: String) {
        if alerting {
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = why + "\n\nThe end of the launcher's log (" + paths.launcherLog + "):"
        alert.accessoryView = logView(console.tail(since: launcher.startOffset))
        alert.addButton(withTitle: "Try Again")
        let canFallBack = helperPath != nil && FileManager.default.isExecutableFile(atPath: rave)
        if canFallBack {
            alert.addButton(withTitle: "Start RAVE without the launcher")
        }
        alert.addButton(withTitle: "Quit")
        activate()
        alerting = true
        let answer = alert.runModal()
        alerting = false
        if answer == .alertFirstButtonReturn {
            showStatus("Starting RAVE", "The RAVE launcher is starting.")
            launcher.start()
        } else if canFallBack && answer == .alertSecondButtonReturn {
            startFallback()
        } else {
            NSApp.terminate(nil)
        }
    }

    // ---- The launcher -------------------------------------------------------------

    private func launcherEvent(_ event: LauncherController.Event) {
        if shuttingDown || fallback {
            return
        }
        switch event {
        case .ready(let url):
            if window != nil {
                showPage(url)
            }
        case .restarting(let afterUpdate):
            if window != nil {
                showStatus("Starting RAVE again", afterUpdate
                    ? "RAVE was updated: the launcher starts again with the new packages."
                    : "The RAVE launcher has stopped: RAVE starts it again.")
            }
        case .failed(let why):
            if window != nil {
                launcherFailed("RAVE could not start", why)
            }
        case .ended(let status):
            if window != nil {
                let how = status < 0 ? "signal \(-status)" : "exit status \(status)"
                launcherFailed("The RAVE launcher stopped", "The RAVE launcher ended (\(how)).")
            }
        }
    }

    // ---- Shutting down --------------------------------------------------------------

    // LauncherController.shutDown() (waits while an install or update runs,
    // stops the sessions when asked, then this app's launcher), then RAVE
    // started without the launcher, and quits
    private func beginShutdown(stopSessions: Bool) {
        if shuttingDown {
            return
        }
        shuttingDown = true
        if window != nil {
            showStatus("Shutting down RAVE", "")
        } else {
            // From the background: a small window, unless it is quick. It
            // shows the step under way (launcher.shutdownStep), which began
            // while there was no window to show it.
            mainTimer(after: 1.5) { [weak self] in
                guard let self = self, !self.shutdownFinished, self.window == nil else {
                    return
                }
                self.window = self.makeWindow(size: NSSize(width: 480, height: 220), minimum: nil)
                self.showStatus("Shutting down RAVE", self.shutdownText(self.launcher.shutdownStep))
                self.window?.makeKeyAndOrderFront(nil)
            }
        }
        launcher.shutDown(stopSessions: stopSessions, status: { [weak self] step in
            guard let self = self else {
                return
            }
            self.showStatus("Shutting down RAVE", self.shutdownText(step))
        }, done: { [weak self] in
            guard let self = self else {
                return
            }
            self.stopFallback {
                self.finishShutdown()
            }
        })
    }

    private func stopFallback(_ done: @escaping () -> Void) {
        guard fallback, let helper = helperPath else {
            done()
            return
        }
        runCommand("/bin/bash", [helper, "stop"]) { _, _, _ in
            done()
        }
    }

    // What the shut down window says of a step ("" before the first)
    private func shutdownText(_ step: ShutdownStep?) -> String {
        guard let step = step else {
            return ""
        }
        switch step {
        case .waitingForChanges:
            return "Waiting for an install or update of RAVE to finish."
        case .stoppingSessions:
            return "Stopping the RAVE sessions."
        case .stoppingLauncher:
            return "Stopping the launcher."
        }
    }

    private func finishShutdown() {
        shutdownFinished = true
        console.note("shut down")
        // Over before applicationShouldTerminate() answered: it answers
        // .terminateNow
        if deciding {
            return
        }
        if terminatePending {
            NSApp.reply(toApplicationShouldTerminate: true)
        } else {
            NSApp.terminate(nil)
        }
    }

    // ---- RAVE without the launcher (rave-app.sh) ---------------------------------------

    // The app before this one: rave-app.sh starts `rave start` on a free port
    // from 8788 (or finds it running), RAVE opens in the web browser, and the
    // app quits once RAVE has stopped
    private func startFallback() {
        guard let helper = helperPath else {
            return
        }
        fallback = true
        console.note("starting RAVE without the launcher: \(helper) open")
        showStatus("Starting RAVE without the launcher", "RAVE opens in your web browser when it is ready.")
        launcher.stop { [weak self] in
            runCommand("/bin/bash", [helper, "open"]) { status, out, err in
                guard let self = self else {
                    return
                }
                let line = out.trimmingCharacters(in: .whitespacesAndNewlines)
                if status != 0 {
                    self.fallbackFailed(err.isEmpty ? out : err)
                } else if line.hasPrefix("running "), let url = URL(string: String(line.dropFirst("running ".count))) {
                    self.fallbackReady(url)
                } else {
                    self.fallbackWait(helper, until: Date().addingTimeInterval(180))
                }
            }
        }
    }

    private func fallbackWait(_ helper: String, until deadline: Date) {
        runCommand("/bin/bash", [helper, "wait"]) { [weak self] status, out, err in
            guard let self = self else {
                return
            }
            let line = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if status == 0, line.hasPrefix("ready "), let url = URL(string: String(line.dropFirst("ready ".count))) {
                self.fallbackReady(url)
            } else if status == 2 && Date() < deadline {
                mainTimer(after: 1) {
                    self.fallbackWait(helper, until: deadline)
                }
            } else if status == 2 {
                self.fallbackFailed("RAVE did not start within 3 minutes.")
            } else {
                self.fallbackFailed(err.isEmpty ? out : err)
            }
        }
    }

    private func fallbackReady(_ url: URL) {
        fallbackURL = url
        guard let helper = helperPath else {
            return
        }
        runCommand("/bin/bash", [helper, "warnings"]) { [weak self] _, out, _ in
            guard let self = self else {
                return
            }
            let warnings = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if !warnings.isEmpty {
                let alert = NSAlert()
                alert.messageText = "RAVE started with warnings"
                alert.informativeText = warnings
                alert.addButton(withTitle: "OK")
                self.activate()
                alert.runModal()
            }
            NSWorkspace.shared.open(url)
            self.window?.close()
            self.watchFallback(helper)
        }
    }

    // Every 10 s: once RAVE has stopped, the app quits
    private func watchFallback(_ helper: String) {
        mainTimer(after: 10) { [weak self] in
            guard let self = self, !self.shuttingDown else {
                return
            }
            runCommand("/bin/bash", [helper, "url"]) { status, _, _ in
                if status == 0 {
                    self.watchFallback(helper)
                } else if !self.shuttingDown {
                    self.console.note("RAVE (started without the launcher) has stopped: quitting")
                    self.beginShutdown(stopSessions: false)
                }
            }
        }
    }

    private func fallbackFailed(_ why: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "RAVE could not start"
        alert.informativeText = why.trimmingCharacters(in: .whitespacesAndNewlines)
        alert.addButton(withTitle: "Quit")
        activate()
        alert.runModal()
        fallbackURL = nil
        NSApp.terminate(nil)
    }

    // ---- The page ------------------------------------------------------------------

    // Opens a link in the default browser (web and mail links only)
    private func openOutside(_ url: URL) {
        let scheme = (url.scheme ?? "").lowercased()
        if scheme == "http" || scheme == "https" || scheme == "mailto" {
            NSWorkspace.shared.open(url)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = (url.scheme ?? "").lowercased()
        if scheme == "about" || scheme == "data" || scheme == "blob" {
            decisionHandler(.allow)
            return
        }
        // A new window, or a download: the default browser
        var download = false
        if #available(macOS 11.3, *) {
            download = navigationAction.shouldPerformDownload
        }
        if navigationAction.targetFrame == nil || download {
            openOutside(url)
            decisionHandler(.cancel)
            return
        }
        if launcher.isLauncherOrigin(url) {
            decisionHandler(.allow)
            return
        }
        // Outside the launcher's origin: never in this window
        if navigationAction.targetFrame?.isMainFrame ?? true || navigationAction.navigationType == .linkActivated {
            openOutside(url)
            decisionHandler(.cancel)
            return
        }
        // A frame of the page that shows something from elsewhere
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !navigationResponse.canShowMIMEType, let url = navigationResponse.response.url {
            openOutside(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled {
            return
        }
        if failure.domain == "WebKitErrorDomain" && failure.code == 102 {
            // The load became a download or was handed to the browser
            return
        }
        if shuttingDown || fallback || window == nil || webView !== self.webView {
            return
        }
        console.note("the window could not load the launcher's page: \(failure.localizedDescription)")
        launcherFailed("RAVE could not load the launcher's page", failure.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            openOutside(url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        guard let shown = window else {
            completionHandler()
            return
        }
        alert.beginSheetModal(for: shown) { _ in
            completionHandler()
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard let shown = window else {
            completionHandler(false)
            return
        }
        alert.beginSheetModal(for: shown) { response in
            completionHandler(response == .alertFirstButtonReturn)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard let shown = window else {
            completionHandler(nil)
            return
        }
        alert.beginSheetModal(for: shown) { response in
            completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }

    // <input type="file"> (shiny's file inputs)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        guard let shown = window else {
            completionHandler(nil)
            return
        }
        panel.beginSheetModal(for: shown) { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }

    // The bridge: {type: "chooseFolder" or "chooseFile", inputId}. A chosen
    // path goes back to the frame that asked, as
    // Shiny.setInputValue(inputId, path, {priority: "event"}); a cancelled
    // panel sends nothing.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "rave", let body = message.body as? [String: Any],
              let type = body["type"] as? String, type == "chooseFolder" || type == "chooseFile",
              let inputId = body["inputId"] as? String, !inputId.isEmpty,
              let shown = window, let web = webView, message.webView === web, shown.attachedSheet == nil
        else {
            return
        }
        let frame = message.frameInfo
        let folder = type == "chooseFolder"
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folder
        panel.canChooseDirectories = folder
        panel.canCreateDirectories = folder
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.prompt = "Choose"
        panel.message = folder ? "Choose a folder for RAVE" : "Choose a file for RAVE"
        panel.beginSheetModal(for: shown) { [weak web] response in
            guard response == .OK, let chosen = panel.url, let web = web else {
                return
            }
            let script = "if (window.Shiny && typeof window.Shiny.setInputValue === 'function') { "
                + "window.Shiny.setInputValue(\(jsonString(inputId)), \(jsonString(chosen.path)), "
                + "{priority: 'event'}); } true;"
            web.evaluateJavaScript(script, in: frame, in: .page) { _ in }
        }
    }

    // ---- The menus ------------------------------------------------------------------

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About RAVE", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu()
        services.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(services)
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Hide RAVE", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = appMenu.addItem(withTitle: "Hide Others",
                                     action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)),
                        keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit RAVE", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        addSubmenu(appMenu, to: main)

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(NSMenuItem.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        addSubmenu(edit, to: main)

        let view = NSMenu(title: "View")
        let reload = view.addItem(withTitle: "Reload", action: #selector(reloadPage(_:)), keyEquivalent: "r")
        reload.target = self
        addSubmenu(view, to: main)

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)),
                           keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(NSMenuItem.separator())
        let open = windowMenu.addItem(withTitle: "Open RAVE Window", action: #selector(openRaveWindow(_:)),
                                      keyEquivalent: "0")
        open.target = self
        addSubmenu(windowMenu, to: main)
        NSApp.windowsMenu = windowMenu
        return main
    }

    private func addSubmenu(_ menu: NSMenu, to main: NSMenu) {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
    }
}
