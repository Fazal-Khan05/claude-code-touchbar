import AppKit
import TouchBarCore

/// Everything the bar draws, computed by the controller.
struct BarModel {
    var activity: SessionActivity?
    var sessionCount = 0
    var banner: String?
    var chips: [UsageChip] = []
    var detail: [String] = []
    var commands: [SlashCommand] = []
    var question: PendingQuestion?
    var questionTotal = 0
    var now = Date()
}

protocol BarActions: AnyObject {
    func barAnswered(_ id: Int, with answer: QuestionAnswer)
    func barDismissedQuestion(_ id: Int)
    func barTappedCommand(_ command: SlashCommand)
    /// The bar was closed with the system's own close box (the round x at its left edge).
    func barClosedBySystem()
    func barTappedActivity()
    func barTappedSync()
    func barTappedTray()
}

private extension NSTouchBarItem.Identifier {
    static let activity = NSTouchBarItem.Identifier("ctb.activity")
    static let usage = NSTouchBarItem.Identifier("ctb.usage")
    static let commands = NSTouchBarItem.Identifier("ctb.commands")
    static let back = NSTouchBarItem.Identifier("ctb.back")
    static let detail = NSTouchBarItem.Identifier("ctb.detail")
    static let sync = NSTouchBarItem.Identifier("ctb.sync")
    static let question = NSTouchBarItem.Identifier("ctb.question")
    static let answers = NSTouchBarItem.Identifier("ctb.answers")
}

/// Owns the NSTouchBar: three layouts (main, usage detail, question) and the taps on them.
final class TouchBarPresenter: NSObject, NSTouchBarDelegate, NSScrubberDataSource, NSScrubberDelegate, NSScrubberFlowLayoutDelegate {
    enum Mode: Equatable {
        case main
        case usage
        case question(Int)

        var name: String {
            switch self {
            case .main: return "main"
            case .usage: return "usage"
            case .question: return "question"
            }
        }
    }

    static let trayIdentifier = "io.github.fazal-khan05.claudetouchbar.tray"
    private static let chipIdentifier = NSUserInterfaceItemIdentifier("ctb.chip")
    private static let usageTimeout: TimeInterval = 20

    weak var actions: BarActions?
    private(set) var isPresented = false
    private(set) var mode: Mode = .main

    private let bar = NSTouchBar()
    private var model = BarModel()
    private var wantsUsage = false
    private var usageOpenedAt: Date?
    private var questionShownAt: Date?

    private let activityView = ActivityView()
    private let usageView = UsageView()
    private let commandScrubber = NSScrubber()
    private let detailScrubber = NSScrubber()
    private let questionView = QuestionInfoView()
    private let answerStack = NSStackView()
    private var answerButtons: [(key: String, button: ActionButton)] = []
    private var trayItem: NSCustomTouchBarItem?
    private var visibility: NSKeyValueObservation?
    private var visibilityCheck: DispatchWorkItem?

    override init() {
        super.init()
        bar.delegate = self
        bar.defaultItemIdentifiers = Self.identifiers(for: .main)

        activityView.widthAnchor.constraint(equalToConstant: 206).isActive = true
        // macOS draws its own close box on a bar shown this way and offers no way to hide it,
        // so that is the close button; watching `isVisible` is how the app learns it was used.
        visibility = bar.observe(\.isVisible) { [weak self] _, _ in
            DispatchQueue.main.async { self?.scheduleVisibilityCheck() }
        }
        activityView.onTap = { [weak self] in self?.actions?.barTappedActivity() }
        usageView.onTap = { [weak self] in self?.openUsage() }

        for scrubber in [commandScrubber, detailScrubber] {
            let layout = NSScrubberFlowLayout()
            layout.itemSpacing = 6
            scrubber.scrubberLayout = layout
            scrubber.register(ChipItemView.self, forItemIdentifier: Self.chipIdentifier)
            scrubber.mode = .free
            scrubber.isContinuous = false
            scrubber.showsArrowButtons = false
            scrubber.selectionBackgroundStyle = nil
            scrubber.selectionOverlayStyle = nil
            scrubber.dataSource = self
            scrubber.delegate = self
            // No width constraints: a scrubber stretches to fill whatever the other items leave,
            // and the Touch Bar hides an item outright if its preferred width does not fit.
        }

        answerStack.orientation = .horizontal
        answerStack.spacing = 8
        answerStack.translatesAutoresizingMaskIntoConstraints = false
        answerStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        answerStack.setContentHuggingPriority(.required, for: .horizontal)

    }

    private static func identifiers(for mode: Mode) -> [NSTouchBarItem.Identifier] {
        switch mode {
        case .main: return [.activity, .usage, .commands]
        case .usage: return [.back, .detail, .sync]
        // The question comes first: if the two ever do not fit, the Touch Bar drops trailing
        // items, so the buttons go before the question does and never appear without it.
        case .question: return [.question, .answers]
        }
    }

    // MARK: Showing and hiding

    func installTrayItem() {
        let item = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier(Self.trayIdentifier))
        let button = NSButton(title: "", target: self, action: #selector(trayTapped))
        button.image = symbolImage("sparkle")
        button.imagePosition = .imageOnly
        item.view = button
        trayItem = item
        SystemTouchBar.addTrayItem(item)
        SystemTouchBar.setControlStripPresence(Self.trayIdentifier, true)
    }

    /// Takes the icon out of the Control Strip again, so nothing is left behind after quitting.
    func removeTrayItem() {
        guard let trayItem else { return }
        SystemTouchBar.setControlStripPresence(Self.trayIdentifier, false)
        SystemTouchBar.removeTrayItem(trayItem)
        self.trayItem = nil
    }

    @objc private func trayTapped() {
        actions?.barTappedTray()
    }

    func setPresented(_ presented: Bool) {
        guard presented != isPresented else { return }
        if presented {
            isPresented = SystemTouchBar.present(bar, trayIdentifier: Self.trayIdentifier)
        } else {
            isPresented = false // set first, so the visibility change below is known to be ours
            SystemTouchBar.dismiss(bar)
        }
    }

    /// A visibility notice can be about a hide that has since been undone (the app hid the bar
    /// and showed it again for a new question). So wait for things to settle, then act on what is
    /// true at that moment, never on the notice itself.
    private func scheduleVisibilityCheck() {
        visibilityCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let visible = self.bar.isVisible
            if !visible, self.isPresented {
                self.isPresented = false
                self.actions?.barClosedBySystem()
            } else if visible, !self.isPresented {
                self.isPresented = true
            }
        }
        visibilityCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: check)
    }

    // MARK: Rendering

    func render(_ newModel: BarModel) {
        let previous = model
        model = newModel

        if let opened = usageOpenedAt, newModel.now.timeIntervalSince(opened) > Self.usageTimeout {
            closeUsage(rerender: false)
        }
        let wanted: Mode
        if let question = newModel.question {
            wanted = .question(question.id)
        } else {
            wanted = wantsUsage ? .usage : .main
        }
        if wanted != mode { apply(wanted) }

        activityView.update(newModel.activity, sessionCount: newModel.sessionCount, banner: newModel.banner, now: newModel.now)
        usageView.update(newModel.chips)
        if previous.commands != newModel.commands { commandScrubber.reloadData() }
        if previous.detail != newModel.detail { detailScrubber.reloadData() }
        if let question = newModel.question {
            questionView.update(question, position: 1, total: newModel.questionTotal, showProject: newModel.sessionCount > 1)
        }
        updateAnswerButtons()
    }

    private func apply(_ newMode: Mode) {
        mode = newMode
        if case .question = newMode, let question = model.question {
            buildAnswers(for: question)
            questionShownAt = Date()
            // Answer buttons stay dimmed and inert until the bar has had a moment to settle.
            DispatchQueue.main.asyncAfter(deadline: .now() + TapGuard.settleTime + 0.02) { [weak self] in
                self?.updateAnswerButtons()
            }
        } else {
            questionShownAt = nil
        }
        bar.defaultItemIdentifiers = Self.identifiers(for: newMode)
    }

    private func buildAnswers(for question: PendingQuestion) {
        for view in answerStack.arrangedSubviews {
            answerStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        answerButtons = []
        let id = question.id
        func add(_ key: String, _ button: ActionButton) {
            answerButtons.append((key, button))
            answerStack.addArrangedSubview(button)
        }

        switch question.kind {
        case .permission:
            add("yes", ActionButton(title: "Yes", color: NSColor(srgbRed: 0.13, green: 0.55, blue: 0.27, alpha: 1), minWidth: 84) { [weak self] in
                self?.answer(id, .yes)
            })
            add("no", ActionButton(title: "No", color: NSColor(srgbRed: 0.72, green: 0.2, blue: 0.18, alpha: 1), minWidth: 84) { [weak self] in
                self?.answer(id, .no)
            })
        case .choice(_, let options):
            for option in options {
                // Labels are shown whole: a question whose options do not fit is never offered here.
                add("option:" + option, ActionButton(title: option, color: Palette.accent.shadow(withLevel: 0.25), minWidth: 70) { [weak self] in
                    self?.answer(id, .choose(option))
                })
            }
        case .info:
            add("open", ActionButton(title: "Open Claude", color: nil, minWidth: 110) { [weak self] in
                self?.actions?.barTappedActivity()
            })
        }
        // Closing a question without answering it is the system close box at the left edge.
    }

    private var answersSettled: Bool {
        TapGuard.accepts(tapAt: Date(), shownAt: questionShownAt)
    }

    private func updateAnswerButtons() {
        let alpha: CGFloat = answersSettled ? 1 : 0.35
        for (key, button) in answerButtons where key != "open" {
            button.alphaValue = alpha
        }
    }

    private func answer(_ id: Int, _ answer: QuestionAnswer) {
        // Only the question currently on screen can be answered, and not in the instant it appears.
        guard case .question(let shown) = mode, shown == id, answersSettled else { return }
        actions?.barAnswered(id, with: answer)
    }

    private func openUsage() {
        wantsUsage = true
        usageOpenedAt = Date()
        render(model)
    }

    private func closeUsage(rerender: Bool = true) {
        wantsUsage = false
        usageOpenedAt = nil
        if rerender { render(model) }
    }

    // MARK: NSTouchBarDelegate

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: identifier)
        switch identifier {
        case .activity:
            item.view = activityView
        case .usage:
            item.view = usageView
        case .commands:
            item.view = commandScrubber
        case .back:
            item.view = ActionButton(symbol: "chevron.left") { [weak self] in self?.closeUsage() }
        case .detail:
            item.view = detailScrubber
        case .sync:
            item.view = ActionButton(title: "Sync", color: nil, minWidth: 64) { [weak self] in
                self?.closeUsage()
                self?.actions?.barTappedSync()
            }
        case .question:
            item.view = questionView
        case .answers:
            item.view = answerStack
        default:
            return nil
        }
        return item
    }

    // MARK: Scrubbers

    func numberOfItems(for scrubber: NSScrubber) -> Int {
        scrubber === commandScrubber ? model.commands.count : model.detail.count
    }

    private func title(in scrubber: NSScrubber, at index: Int) -> String {
        if scrubber === commandScrubber {
            return model.commands.indices.contains(index) ? model.commands[index].display : ""
        }
        return model.detail.indices.contains(index) ? model.detail[index] : ""
    }

    func scrubber(_ scrubber: NSScrubber, viewForItemAt index: Int) -> NSScrubberItemView {
        let view = scrubber.makeItem(withIdentifier: Self.chipIdentifier, owner: nil) as? ChipItemView ?? ChipItemView()
        view.title = title(in: scrubber, at: index)
        if scrubber === commandScrubber, model.commands.indices.contains(index), model.commands[index].source != .builtin {
            // The user's own commands, skills and plugins are tinted so they stand out from built-ins.
            view.textColor = NSColor(srgbRed: 1.0, green: 0.84, blue: 0.74, alpha: 1)
        } else {
            view.textColor = .white
        }
        return view
    }

    func scrubber(_ scrubber: NSScrubber, layout: NSScrubberFlowLayout, sizeForItemAt itemIndex: Int) -> NSSize {
        NSSize(width: ChipItemView.width(for: title(in: scrubber, at: itemIndex)), height: 30)
    }

    func scrubber(_ scrubber: NSScrubber, didSelectItemAt selectedIndex: Int) {
        guard selectedIndex >= 0 else { return }
        defer { scrubber.selectedIndex = -1 } // so the same chip can be tapped again
        guard scrubber === commandScrubber, model.commands.indices.contains(selectedIndex) else { return }
        (scrubber.itemViewForItem(at: selectedIndex) as? ChipItemView)?.flash()
        actions?.barTappedCommand(model.commands[selectedIndex])
    }

    // MARK: Test support

    #if DEBUG
    /// Whether each section is really on the bar, and how wide. The Touch Bar silently hides
    /// an item that does not fit, so "it was added" does not mean "it is shown".
    var layout: [String: (visible: Bool, width: Double)] {
        func measure(_ view: NSView) -> (visible: Bool, width: Double) {
            // "Visible" means all of it lies inside the Touch Bar's window: anything past the right
            // edge is clipped, and a clipped button is as useless as a hidden one.
            guard let window = view.window, !view.isHiddenOrHasHiddenAncestor, view.frame.width > 1 else {
                return (false, Double(view.frame.width))
            }
            let frame = view.convert(view.bounds, to: nil)
            let whole = frame.minX >= -1 && frame.maxX <= window.frame.width + 1
            return (whole, Double(view.frame.width))
        }
        return [
            "activity": measure(activityView),
            "usage": measure(usageView),
            "commands": measure(commandScrubber),
            "detail": measure(detailScrubber),
            "question": measure(questionView),
            "answers": measure(answerStack),
        ]
    }

    /// Presses a control exactly as a finger would, through the same code path including the tap guard.
    func simulateTap(_ target: String) -> Bool {
        if let entry = answerButtons.first(where: { $0.key == target }), case .question = mode {
            entry.button.simulateTap()
            return true
        }
        switch target {
        case "close":
            // What the system close box does: the bar goes away without the app asking.
            guard isPresented else { return false }
            SystemTouchBar.dismiss(bar)
        case "activity": actions?.barTappedActivity()
        case "usage": openUsage()
        case "back": closeUsage()
        case "sync": closeUsage(); actions?.barTappedSync()
        case "tray": actions?.barTappedTray()
        default:
            guard target.hasPrefix("command:"), mode == .main,
                  let command = model.commands.first(where: { $0.name == target.dropFirst(8) })
            else { return false }
            actions?.barTappedCommand(command)
        }
        return true
    }
    #endif
}
