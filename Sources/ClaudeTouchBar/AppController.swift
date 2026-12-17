import AppKit
import TouchBarCore

/// Local diagnostics: one line per notable event. Records tool names, never commands or file contents.
enum Log {
    static var url: URL?
    private static let queue = DispatchQueue(label: "ctb.log")
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func write(_ message: String) {
        guard let url else { return }
        let line = "\(stamp.string(from: Date())) \(message)\n"
        queue.async {
            if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 1_000_000 {
                try? FileManager.default.removeItem(at: url)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

/// Ties everything together. All state lives on the main thread.
final class AppController: NSObject, BarActions {
    private let environment = ProcessInfo.processInfo.environment
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private let socketPath: String
    private let supportDirectory: URL
    private let claudeHome: URL
    private let defaults: UserDefaults
    /// True when a test pointed the app at its own socket: nothing real is typed or read from the user's setup.
    private let testMode: Bool

    private var store = ActivityStore()
    private var broker = PermissionBroker()
    private var ledger = UsageLedger()
    private let scanner: TranscriptScanner
    private let chatScanner: DesktopChatScanner
    /// The Claude desktop app's chats, re-read every second.
    private var chats: [DesktopChat] = []
    private var scanningChats = false
    private var plan: PlanUsage?
    private var todayTotals = TokenTotals()
    private var commands: [SlashCommand] = CommandRanking.ordered(BuiltinCommands.all, recent: [])
    private var commandsProject: String?
    private var recent: [String]
    /// Helper connections waiting for an answer, by question id.
    private var waiting: [Int: Connection] = [:]

    private(set) var visibilityMode: BarVisibility.Mode
    private var dismissed = false
    private var manuallyShown = false
    private var lastFinishedAt: Date?
    private var frontmostOverride: String?
    private var lastHostWasFront = false
    private var banner: (text: String, until: Date)?
    private var lastTyped: String?

    private let presenter = TouchBarPresenter()
    private var server: SocketServer?
    private var menu: StatusMenu?
    private var timer: Timer?
    private let workQueue = DispatchQueue(label: "ctb.work", qos: .utility)
    private var scanning = false
    private var lastScanAt = Date.distantPast
    private var lastCommandScanAt = Date.distantPast
    private var activityToken: NSObjectProtocol?

    override init() {
        socketPath = IPC.socketPath(environment: environment, home: home)
        testMode = !(environment[IPC.socketEnvironmentKey] ?? "").isEmpty
        supportDirectory = testMode
            ? URL(fileURLWithPath: socketPath).deletingLastPathComponent()
            : IPC.supportDirectory(home: home)
        claudeHome = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".claude")
        defaults = testMode ? (UserDefaults(suiteName: "io.github.fazal-khan05.claudetouchbar.tests") ?? .standard) : .standard
        if testMode { defaults.removePersistentDomain(forName: "io.github.fazal-khan05.claudetouchbar.tests") }
        scanner = TranscriptScanner(projectsDirectory: claudeHome.appendingPathComponent("projects"))
        // Where the Claude app keeps one file per chat. A test run uses its own folder so it never
        // reads the user's real chats.
        let chatsOverride = environment["CTB_DESKTOP_SESSIONS"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let chatsRoot = chatsOverride ?? (testMode
            ? URL(fileURLWithPath: socketPath).deletingLastPathComponent().appendingPathComponent("desktop-sessions")
            : home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions"))
        chatScanner = DesktopChatScanner(root: chatsRoot)
        recent = defaults.stringArray(forKey: "recentCommands") ?? []
        visibilityMode = BarVisibility.Mode(rawValue: defaults.string(forKey: "visibilityMode") ?? "") ?? .auto
        super.init()
    }

    private var pausedMarker: URL { supportDirectory.appendingPathComponent("paused") }
    private var planFile: URL { supportDirectory.appendingPathComponent("plan-usage.json") }

    // MARK: Lifecycle

    func start() {
        let server = SocketServer(path: socketPath) { [weak self] message, connection in
            self?.handle(message, connection)
        }
        guard server.start() else {
            // Another copy already owns the socket.
            exit(0)
        }
        self.server = server
        Log.url = supportDirectory.appendingPathComponent("log.txt")
        Log.write("started \(AppInfo.version) testMode=\(testMode) touchBarAPI=\(SystemTouchBar.isAvailable)")

        // Being launched is the user's (or a new session's) way of saying "show me again".
        try? FileManager.default.removeItem(at: pausedMarker)
        plan = (try? Data(contentsOf: planFile)).flatMap(PlanUsage.init(saved:))

        presenter.actions = self
        presenter.removeLegacyTrayItem()
        if !testMode { menu = StatusMenu(controller: self) }

        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(frontAppChanged),
                                                          name: NSWorkspace.didActivateApplicationNotification, object: nil)
        lastHostWasFront = BarVisibility.isClaudeHost(frontmost)

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        reloadCommands()
        scanUsage()
        scanChats()
        refresh()
    }

    func shutdown() {
        for (_, connection) in waiting { connection.reply(HookDecision.none.wire()) }
        waiting = [:]
        presenter.setPresented(false)
        server?.stop()
        Log.write("stopped")
    }

    /// Quit from the menu: stay quit until the user opens the app again.
    func quitUntilReopened() {
        try? Data().write(to: pausedMarker)
        NSApp.terminate(nil)
    }

    // MARK: Messages from the helper

    private func handle(_ message: ClientMessage, _ connection: Connection) {
        let now = Date()
        switch message {
        case .hook(let payload):
            guard let event = HookEvent(payload: payload) else {
                connection.close()
                return
            }
            handle(event, connection, at: now)

        case .statusLine(let payload):
            connection.close()
            if let fresh = PlanUsage(statusLine: payload, now: now) { savePlan(fresh) }
            if let event = HookEvent(payload: payload, kind: .statusLine) { store.apply(event, at: now) }
            refresh()

        case .plan(let payload):
            guard let fresh = PlanUsage(usageReport: payload, now: now) else {
                connection.reply(JSONValue.object(["ok": .bool(false), "error": .string("no plan limits found in that JSON")]).serialized())
                return
            }
            savePlan(fresh)
            let summary = UsageSummary.chips(contextTokens: nil, contextWindow: nil, plan: fresh, today: TokenTotals(), now: now)
                .filter { $0.label != "today" }
                .map { "\($0.label) \($0.value)" }
                .joined(separator: " · ")
            connection.reply(JSONValue.object(["ok": .bool(true), "summary": .string(summary)]).serialized())
            Log.write("plan usage updated: \(summary)")
            refresh()

        case .status:
            connection.reply(stateDescription().serialized())

        case .debug(let payload):
            #if DEBUG
            connection.reply(handleDebug(payload).serialized())
            #else
            _ = payload
            connection.reply(JSONValue.object(["ok": .bool(false), "error": .string("not a debug build")]).serialized())
            #endif
        }
    }

    private func handle(_ event: HookEvent, _ connection: Connection, at now: Date) {
        // A later event can show that a question was already answered in Claude itself.
        for id in broker.observe(event, at: now) {
            Log.write("question \(id) resolved elsewhere (\(event.rawName))")
            waiting.removeValue(forKey: id)?.reply(HookDecision.none.wire())
            store.permissionAnswered(sessionID: event.sessionID, at: now)
        }
        store.apply(event, at: now)

        switch event.kind {
        case .permissionRequest:
            let question = broker.add(event, at: now)
            waiting[question.id] = connection
            connection.notifyOnHangUp { [weak self] in self?.helperWentAway(question.id) }
            Log.write("question \(question.id) asked: \(question.toolName) kind=\(question.kindName) session=\(event.sessionID.prefix(8))")
        case .userPromptSubmit:
            connection.close()
            dismissed = false
        case .stop, .stopFailure:
            connection.close()
            lastFinishedAt = now
            // The final message's token counts land in the transcript around now.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.scanUsage() }
        default:
            connection.close()
        }

        // Project commands follow the session on show. With two busy sessions the focus can flip
        // on every event, so the rescan is rate-limited; `tick` catches up afterwards.
        if currentSession?.cwd != commandsProject, now.timeIntervalSince(lastCommandScanAt) > 5 { reloadCommands() }
        refresh()
    }

    private func helperWentAway(_ id: Int) {
        // Claude Code stopped waiting: the question was answered in its own dialog, or the turn ended.
        waiting[id] = nil
        let session = broker.pending.first { $0.id == id }?.sessionID
        if broker.remove(id: id) {
            Log.write("question \(id) withdrawn (helper hung up)")
            // It was answered in Claude's own dialog, so Claude is no longer waiting on the user.
            if let session { store.permissionAnswered(sessionID: session, at: Date()) }
        }
        refresh()
    }

    private func savePlan(_ fresh: PlanUsage) {
        plan = fresh
        try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try? fresh.saved().write(to: planFile, options: .atomic)
    }

    // MARK: Taps

    func barAnswered(_ id: Int, with answer: QuestionAnswer) {
        guard let question = broker.pending.first(where: { $0.id == id }),
              let decision = broker.answer(id: id, with: answer)
        else { return }
        Log.write("question \(id) answered on the Touch Bar: \(answer.logName)")
        waiting.removeValue(forKey: id)?.reply(decision.wire())
        store.permissionAnswered(sessionID: question.sessionID, at: Date())
        refresh()
    }

    func barDismissedQuestion(_ id: Int) {
        guard broker.remove(id: id) else { return }
        Log.write("question \(id) dismissed from the Touch Bar")
        waiting.removeValue(forKey: id)?.reply(HookDecision.none.wire())
        refresh()
    }

    func barTappedCommand(_ command: SlashCommand) {
        recent = CommandRanking.remember(command.name, in: recent)
        defaults.set(recent, forKey: "recentCommands")
        type(command.tapPlan)
    }

    func barTappedSync() {
        type(KeystrokePlan(text: "/" + SyncCommand.name, submit: true))
    }

    func barClosedBySystem() {
        Log.write("bar closed with the system close box")
        if let question = broker.current {
            // Closing the bar on a question means "not here": Claude's own dialog still has it.
            barDismissedQuestion(question.id)
        } else {
            hideNow()
        }
    }

    func barTappedActivity() {
        claudeApp()?.activate(options: [.activateIgnoringOtherApps])
    }

    func showNow() {
        dismissed = false
        manuallyShown = true
        refresh()
    }

    func hideNow() {
        dismissed = true
        manuallyShown = false
        refresh()
    }

    var isBarShown: Bool { presenter.isPresented }

    func setVisibilityMode(_ mode: BarVisibility.Mode) {
        visibilityMode = mode
        defaults.set(mode.rawValue, forKey: "visibilityMode")
        dismissed = false
        refresh()
    }

    // MARK: Typing

    private func claudeApp() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first
    }

    private var frontmost: String? {
        testMode ? frontmostOverride : NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    private func type(_ plan: KeystrokePlan) {
        lastTyped = plan.text + (plan.submit ? "\n" : "")
        if !plan.submit {
            let name = plan.text.trimmingCharacters(in: .whitespaces)
            showBanner(plan.text.hasSuffix(" ") ? "Typed \(name). Add the rest, then press Return" : "Typed \(name). Press Return to run it")
        }
        guard !testMode else { return }

        guard KeyTyper.isTrusted else {
            showBanner("Allow ClaudeTouchBar under Accessibility to type commands")
            KeyTyper.promptForTrust()
            return
        }
        if BarVisibility.isClaudeHost(frontmost) {
            KeyTyper.type(plan)
        } else if let app = claudeApp() {
            // Typing goes to the front app, so bring Claude forward first.
            app.activate(options: [.activateIgnoringOtherApps])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                // Type only if Claude really is in front now; otherwise the keys would land elsewhere.
                guard let self, self.frontmost == "com.anthropic.claudefordesktop" else {
                    self?.showBanner("Claude did not come to the front, so nothing was typed")
                    return
                }
                KeyTyper.type(plan)
            }
        } else {
            showBanner("Open Claude first, then tap a command")
        }
    }

    private func showBanner(_ text: String) {
        banner = (text, Date().addingTimeInterval(4))
        refresh()
    }

    // MARK: Periodic work

    @objc private func frontAppChanged() {
        let hostIsFront = BarVisibility.isClaudeHost(frontmost)
        // Coming back to Claude counts as "something new": a closed bar may return.
        if hostIsFront, !lastHostWasFront { dismissed = false }
        lastHostWasFront = hostIsFront
        refresh()
    }

    private func tick() {
        let now = Date()
        store.expire(at: now)
        if let banner, banner.until <= now { self.banner = nil }
        let scanInterval: TimeInterval = store.anyWorking ? 4 : 30
        if now.timeIntervalSince(lastScanAt) >= scanInterval { scanUsage() }
        scanChats()
        let projectChanged = currentSession?.cwd != commandsProject
        if now.timeIntervalSince(lastCommandScanAt) >= (projectChanged ? 5 : 300) { reloadCommands() }
        refresh()
    }

    private func scanUsage() {
        guard !scanning else { return }
        scanning = true
        let now = Date()
        lastScanAt = now
        let startOfDay = Calendar.current.startOfDay(for: now)
        workQueue.async { [scanner] in
            let records = scanner.scan(modifiedSince: startOfDay)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for record in records { self.ledger.add(record) }
                self.ledger.prune(before: startOfDay.addingTimeInterval(-86_400))
                self.todayTotals = self.ledger.total(from: startOfDay, to: .distantFuture)
                self.scanning = false
                self.refresh()
            }
        }
    }

    private func reloadCommands() {
        lastCommandScanAt = Date()
        let cwd = currentSession?.cwd
        commandsProject = cwd
        let claudeHome = self.claudeHome
        let recent = self.recent
        workQueue.async {
            let found = CommandDiscovery(claudeHome: claudeHome).all(projectDirectory: cwd.map { URL(fileURLWithPath: $0) })
            let ordered = CommandRanking.ordered(found, recent: recent)
            DispatchQueue.main.async { [weak self] in
                self?.commands = ordered
                self?.refresh()
            }
        }
    }

    // MARK: Drawing

    /// Whether the Claude desktop app is running: the mascot shows, and the open chat is followed, only then.
    private var claudeRunning: Bool {
        claudeApp() != nil
    }

    /// The chat open in the Claude app, if the app is running and its chat files could be read.
    private var openChat: DesktopChat? {
        claudeRunning ? DesktopChats.open(in: chats) : nil
    }

    /// The session the bar shows: see `ActivityStore.current(openChat:)`.
    private var currentSession: SessionActivity? {
        store.current(openChat: openChat)
    }

    private func chatTitle(_ sessionID: String) -> String? {
        DesktopChats.title(forSession: sessionID, in: chats)
    }

    private func scanChats() {
        guard !scanningChats else { return }
        scanningChats = true
        workQueue.async { [chatScanner] in
            let found = chatScanner.scan()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scanningChats = false
                if found != self.chats {
                    self.chats = found
                    self.refresh()
                }
            }
        }
    }

    private func usageFigures(at now: Date) -> (chips: [UsageChip], detail: [String]) {
        let focused = currentSession
        let context = focused.flatMap { session in
            session.transcriptPath.flatMap { ledger.contextTokens(forTranscript: $0) } ?? ledger.contextTokens(forSession: session.sessionID)
        }
        let window = focused?.contextWindowSize
        return (
            UsageSummary.chips(contextTokens: context, contextWindow: window, plan: plan, today: todayTotals, now: now),
            UsageSummary.detail(contextTokens: context, contextWindow: window, plan: plan, today: todayTotals, now: now)
        )
    }

    private func refresh() {
        let now = Date()
        let figures = usageFigures(at: now)
        let open = openChat
        let current = store.current(openChat: open)
        let question = broker.current
        let following = open != nil && current.map { open?.sessionIDs.contains($0.sessionID) ?? false } == true
        var questionChat: String?
        if let question, open?.sessionIDs.contains(question.sessionID) != true {
            questionChat = chatTitle(question.sessionID) ?? (store.sessions.count > 1 ? question.project : nil)
        }
        presenter.render(BarModel(
            activity: current,
            activityName: current.flatMap { chatTitle($0.sessionID) } ?? current?.project,
            showActivityName: !following && store.sessions.count > 1,
            othersWorking: store.workingCount(excluding: current?.sessionID),
            claudeRunning: claudeRunning,
            questionChat: questionChat,
            banner: banner?.text,
            chips: figures.chips,
            detail: figures.detail,
            commands: commands,
            question: broker.current,
            questionTotal: broker.pending.count,
            now: now
        ))

        let justFinished = lastFinishedAt.map { now.timeIntervalSince($0) < 20 } ?? false
        let show = BarVisibility.shouldShow(
            mode: manuallyShown ? .always : visibilityMode,
            hasQuestion: broker.current != nil,
            working: store.anyWorking || store.anyBlockedOnUser,
            justFinished: justFinished,
            frontmostIsHost: BarVisibility.isClaudeHost(frontmost),
            dismissed: dismissed
        )
        presenter.setPresented(show)
        keepAwake(store.anyWorking || broker.current != nil)
    }

    /// Stops macOS from napping the app while there is something live to show.
    private func keepAwake(_ needed: Bool) {
        if needed, activityToken == nil {
            activityToken = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Showing live Claude Code activity")
        } else if !needed, let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    var menuSummary: String {
        guard let focused = currentSession else { return "No active Claude Code session" }
        let detail = focused.detail.isEmpty ? "" : " — " + Format.truncateEnd(focused.detail, max: 40)
        return "\(chatTitle(focused.sessionID) ?? focused.project): \(focused.headline)\(detail)"
    }

    var hooksInstalled: Bool {
        guard let data = try? Data(contentsOf: claudeHome.appendingPathComponent("settings.json")),
              let settings = JSONValue.parse(data)
        else { return false }
        return SettingsInstaller.isInstalled(in: settings)
    }

    // MARK: Status report

    private func stateDescription() -> JSONValue {
        let now = Date()
        let figures = usageFigures(at: now)
        var state: [String: JSONValue] = [
            "version": .string(AppInfo.version),
            "presented": .bool(presenter.isPresented),
            "mode": .string(presenter.mode.name),
            "visibility": .string(visibilityMode.rawValue),
            "dismissed": .bool(dismissed),
            "frontmost": frontmost.map(JSONValue.string) ?? .null,
            "typingAllowed": .bool(testMode ? true : KeyTyper.isTrusted),
            "touchBarAPI": .bool(SystemTouchBar.isAvailable),
            "sessions": .number(Double(store.sessions.count)),
            "working": .number(Double(store.workingCount)),
            "questions": .array(broker.pending.map { question in
                var options: [JSONValue] = []
                if case .choice(_, let labels) = question.kind { options = labels.map(JSONValue.string) }
                return .object([
                    "id": .number(Double(question.id)),
                    "title": .string(question.title),
                    "detail": .string(question.detail),
                    "kind": .string(question.kindName),
                    "chat": chatTitle(question.sessionID).map(JSONValue.string) ?? .null,
                    "options": .array(options),
                ])
            }),
            "usage": .array(figures.chips.map { .object(["label": .string($0.label), "value": .string($0.value), "level": .string("\($0.level)")]) }),
            "usageDetail": .array(figures.detail.map(JSONValue.string)),
            "commands": .number(Double(commands.count)),
            "firstCommands": .array(commands.prefix(8).map { .string($0.display) }),
        ]
        state["claudeRunning"] = .bool(claudeRunning)
        state["openChat"] = openChat.map { .string($0.title) } ?? .null
        if let focused = currentSession {
            state["focused"] = .object([
                "session": .string(focused.sessionID),
                "project": .string(focused.project),
                "chat": chatTitle(focused.sessionID).map(JSONValue.string) ?? .null,
                "phase": .string("\(focused.phase)"),
                "headline": .string(focused.headline),
                "detail": .string(focused.detail),
                "tools": .number(Double(focused.toolCount)),
            ])
        }
        if let banner { state["banner"] = .string(banner.text) }
        if testMode, let lastTyped { state["lastTyped"] = .string(lastTyped) }
        #if DEBUG
        state["layout"] = .object(presenter.layout.mapValues { .object(["visible": .bool($0.visible), "width": .number($0.width)]) })
        #endif
        return .object(state)
    }

    // MARK: Test controls

    #if DEBUG
    /// Lets automated tests press buttons and pretend another app is in front. Refused unless the
    /// app runs against a test socket, so it can never answer a question from a real session.
    private func handleDebug(_ payload: JSONValue) -> JSONValue {
        guard testMode else { return .object(["ok": .bool(false), "error": .string("debug controls need CTB_SOCKET")]) }
        var ok = true
        switch payload["action"]?.string {
        case "tap":
            ok = presenter.simulateTap(payload["target"]?.string ?? "")
        case "frontmost":
            frontmostOverride = payload["bundle"]?.string
            frontAppChanged()
        case "mode":
            if let mode = BarVisibility.Mode(rawValue: payload["value"]?.string ?? "") { setVisibilityMode(mode) } else { ok = false }
        default:
            ok = false
        }
        refresh()
        return .object(["ok": .bool(ok)])
    }
    #endif
}

private extension PendingQuestion {
    var kindName: String {
        switch kind {
        case .permission: return "permission"
        case .choice: return "choice"
        case .info: return "info"
        }
    }
}

private extension QuestionAnswer {
    var logName: String {
        switch self {
        case .yes: return "yes"
        case .no: return "no"
        case .choose: return "option"
        }
    }
}
