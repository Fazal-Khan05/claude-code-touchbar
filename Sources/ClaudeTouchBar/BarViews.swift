import AppKit
import TouchBarCore

enum Palette {
    /// Warm orange used for "Claude is working".
    static let accent = NSColor(srgbRed: 0.87, green: 0.49, blue: 0.36, alpha: 1)
    static let panel = NSColor(white: 0.17, alpha: 1)
    static let chip = NSColor(white: 0.24, alpha: 1)
    static let chipPressed = NSColor(white: 0.42, alpha: 1)

    static func dot(for phase: SessionActivity.Phase?) -> NSColor {
        switch phase {
        case .thinking, .tool, .compacting: return accent
        case .waitingPermission, .waitingInput: return .systemYellow
        case .done: return .systemGreen
        case .error: return .systemRed
        case .idle, .none: return NSColor(white: 0.5, alpha: 1)
        }
    }

    static func color(for level: UsageChip.Level) -> NSColor {
        switch level {
        case .normal: return .white
        case .warning: return .systemYellow
        case .critical: return .systemRed
        case .stale: return NSColor(white: 0.6, alpha: 1)
        }
    }
}

/// Attributed text in a label only truncates with an ellipsis if the text itself says how.
func singleLine(_ text: NSMutableAttributedString, _ mode: NSLineBreakMode) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = mode
    text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
    return text
}

func symbolImage(_ name: String, fallback: String = "sparkle") -> NSImage? {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil)
    image?.isTemplate = true
    return image
}

/// A rounded panel that reports taps. Touch Bar views get direct touches, not mouse clicks.
class TappablePanel: NSView {
    var onTap: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = Palette.panel.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        let click = NSClickGestureRecognizer(target: self, action: #selector(tapped))
        click.allowedTouchTypes = .direct
        addGestureRecognizer(click)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func tapped() {
        flash()
        onTap?()
    }

    func flash() {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = Palette.chipPressed.cgColor
        animation.toValue = layer.backgroundColor
        animation.duration = 0.35
        layer.add(animation, forKey: "flash")
    }
}

/// Left section: what Claude is doing right now, on two rows, behind Claude Code's pixel mascot.
///
///     [mascot]  RUNNING · 0:42 · +1 MORE
///               Run the test suite
///
/// The mascot appears only while the Claude app is running (otherwise a status dot takes its place)
/// and walks while Claude works. The text is drawn directly rather than with labels: two stacked
/// labels carry more padding than a 30-point strip has room for.
final class ActivityView: TappablePanel {
    /// Claude's orange, as the Claude app uses it.
    static let claudeOrange = NSColor(srgbRed: 0xD9 / 255.0, green: 0x77 / 255.0, blue: 0x57 / 255.0, alpha: 1)
    private static let pixel: CGFloat = 2
    private static let mascotLeft: CGFloat = 8

    private let dot = NSView()
    private var statusText = NSAttributedString()
    private var detailText = NSAttributedString()
    private var pulsing = false
    private(set) var showsMascot = false
    private var walking = false
    private var frame_ = 0
    private var walkTimer: Timer?

    private var textInset: CGFloat {
        showsMascot ? Self.mascotLeft + CGFloat(Mascot.columns) * Self.pixel + 7 : 26
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dot)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
        ])
    }

    /// - Parameters:
    ///   - name: the chat's title, or its folder when the title is unknown.
    ///   - showName: put the name in the status row too (when the bar is not following a chat).
    ///   - othersWorking: how many other sessions are busy, shown as "+N MORE".
    ///   - mascot: whether the Claude app is running, so the mascot is shown.
    ///   - banner: a short message that temporarily replaces the activity text.
    func update(_ activity: SessionActivity?, name: String?, showName: Bool, othersWorking: Int,
                mascot: Bool, banner: String?, now: Date) {
        let color = Palette.dot(for: activity?.phase)
        dot.layer?.backgroundColor = color.cgColor
        setMascot(mascot, walking: mascot && (activity?.isWorking ?? false))
        dot.isHidden = mascot
        setPulsing(!mascot && (activity?.isWorking ?? false))

        let label = name ?? activity?.project ?? "Claude"
        var top: [String] = []
        var bottom = ""
        if let banner {
            top = ["NOTE"]
            bottom = banner
        } else if let activity {
            // Kept short so the status and timer after it still fit on the row.
            if showName { top.append(Format.truncateEnd(label.uppercased(), max: 12)) }
            top.append(activity.headline.uppercased())
            if let started = activity.turnStartedAt, activity.turnEndedAt == nil, activity.phase != .idle {
                top.append(Format.clock(now.timeIntervalSince(started)))
            }
            if othersWorking > 0 { top.append("+\(othersWorking) MORE") }
            // With nothing more specific to say, name the chat.
            bottom = activity.detail.isEmpty ? label : activity.detail
        } else {
            top = ["CLAUDE"]
            bottom = "No active session"
        }

        let highlighted = banner == nil && activity != nil && activity?.phase != .idle
        statusText = singleLine(NSMutableAttributedString(string: top.joined(separator: "  ·  "), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold),
            .foregroundColor: highlighted ? color : NSColor(white: 0.6, alpha: 1),
            .kern: 0.5,
        ]), .byTruncatingTail)
        detailText = singleLine(NSMutableAttributedString(string: bottom, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: NSColor.white,
        ]), .byTruncatingTail)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsMascot { drawMascot() }
        let inset = textInset
        let width = bounds.width - inset - 8
        guard width > 0 else { return }
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        statusText.draw(with: NSRect(x: inset, y: 17, width: width, height: 11), options: options)
        detailText.draw(with: NSRect(x: inset, y: 1.5, width: width, height: 16), options: options)
    }

    private func drawMascot() {
        let size = Self.pixel
        let height = CGFloat(Mascot.rows) * size
        let originY = ((bounds.height - height) / 2).rounded()
        for cell in Mascot.cells(frame: frame_) {
            // Rows count down from the top; the view's y axis counts up.
            let rect = NSRect(x: Self.mascotLeft + CGFloat(cell.column) * size,
                              y: originY + CGFloat(Mascot.rows - 1 - cell.row) * size,
                              width: size, height: size)
            (cell.isEye ? NSColor.black : Self.claudeOrange).setFill()
            rect.fill()
        }
    }

    private func setMascot(_ show: Bool, walking: Bool) {
        if show != showsMascot {
            showsMascot = show
            needsDisplay = true
        }
        guard walking != self.walking else { return }
        self.walking = walking
        walkTimer?.invalidate()
        walkTimer = nil
        frame_ = 0
        needsDisplay = true
        guard walking else { return }
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.frame_ += 1
            self.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        walkTimer = timer
    }

    private func setPulsing(_ on: Bool) {
        guard on != pulsing, let layer = dot.layer else { return }
        pulsing = on
        layer.removeAnimation(forKey: "pulse")
        guard on else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.3
        pulse.duration = 0.8
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        layer.add(pulse, forKey: "pulse")
    }
}

/// Middle section: context, plan limits and today's tokens as small labelled columns.
///
///     CTX   5H    WK    TODAY
///     14%   12%   18%   2.4M
final class UsageView: TappablePanel {
    private static let labelFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    private static let inset: CGFloat = 9
    private static let gap: CGFloat = 11

    private var chips: [UsageChip] = []
    private lazy var width = widthAnchor.constraint(equalToConstant: 60)

    private func texts(_ chip: UsageChip) -> (label: NSAttributedString, value: NSAttributedString) {
        (
            NSAttributedString(string: chip.label.uppercased(), attributes: [
                .font: Self.labelFont, .foregroundColor: NSColor(white: 0.6, alpha: 1), .kern: 0.5,
            ]),
            NSAttributedString(string: chip.value, attributes: [
                .font: Self.valueFont, .foregroundColor: Palette.color(for: chip.level),
            ])
        )
    }

    private func columnWidth(_ chip: UsageChip) -> CGFloat {
        let (label, value) = texts(chip)
        return ceil(max(label.size().width, value.size().width))
    }

    func update(_ newChips: [UsageChip]) {
        guard newChips != chips || !width.isActive else { return }
        chips = newChips
        let columns = chips.map(columnWidth).reduce(0, +)
        width.constant = Self.inset * 2 + columns + Self.gap * CGFloat(max(0, chips.count - 1))
        width.isActive = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        var x = Self.inset
        for chip in chips {
            let (label, value) = texts(chip)
            label.draw(at: NSPoint(x: x, y: 17.5))
            value.draw(at: NSPoint(x: x, y: 2))
            x += columnWidth(chip) + Self.gap
        }
    }
}

/// One entry in a scrollable strip: a slash command, or a usage figure.
final class ChipItemView: NSScrubberItemView {
    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = Palette.chip.cgColor
        label.font = Self.font
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var title: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    var textColor: NSColor {
        get { label.textColor ?? .white }
        set { label.textColor = newValue }
    }

    static func width(for title: String) -> CGFloat {
        min(260, ceil((title as NSString).size(withAttributes: [.font: font]).width) + 18)
    }

    func flash() {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = Palette.accent.cgColor
        animation.toValue = Palette.chip.cgColor
        animation.duration = 0.45
        layer.add(animation, forKey: "flash")
    }
}

/// The question Claude is asking: icon, what wants permission, and the exact command or path.
final class QuestionInfoView: NSView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor(srgbRed: 0.30, green: 0.24, blue: 0.08, alpha: 1).cgColor
        translatesAutoresizingMaskIntoConstraints = false
        icon.contentTintColor = .systemYellow
        icon.imageScaling = .scaleProportionallyDown
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        label.cell?.wraps = false
        // The text gives way before anything else does. If a long command were allowed to claim
        // its full width, the Touch Bar would drop the answer buttons to make room for it.
        label.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        label.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        for view in [icon, label] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // The Touch Bar reserves each item's fitting size and drops trailing items that do not
        // fit, so this view's fitting size has to stay small: the wish to be wide is weaker than
        // the fitting-size pass (priority 50) and only takes effect when there is room to spare.
        let wide = widthAnchor.constraint(equalToConstant: 900)
        wide.priority = NSLayoutConstraint.Priority(40)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            wide,
            widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17),
            icon.heightAnchor.constraint(equalToConstant: 17),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `chat` names the chat that is asking, when it is not the one open in Claude.
    func update(_ question: PendingQuestion, position: Int, total: Int, chat: String?) {
        icon.image = symbolImage(question.symbol, fallback: "questionmark.circle")
        let text = NSMutableAttributedString()
        var title = question.title
        if let chat { title = Format.truncateEnd(chat, max: 24) + " · " + title }
        if total > 1 { title += " (\(position)/\(total))" }
        text.append(NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .bold),
            .foregroundColor: NSColor.white,
        ]))
        if !question.detail.isEmpty {
            let monospaced = question.kind == .permission
            text.append(NSAttributedString(string: "  " + question.detail, attributes: [
                .font: monospaced ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: 12.5),
                .foregroundColor: NSColor(white: 0.9, alpha: 1),
            ]))
        }
        // Shortened in the middle, so the real start and the real end are both on the bar:
        // the dangerous part of a command is often at the end.
        label.attributedStringValue = singleLine(text, .byTruncatingMiddle)
    }
}

/// A Touch Bar button that runs a closure.
final class ActionButton: NSButton {
    private var handler: (() -> Void)?

    convenience init(title: String, color: NSColor? = nil, minWidth: CGFloat = 64, handler: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.handler = handler
        target = self
        action = #selector(fire)
        bezelColor = color
        font = .systemFont(ofSize: 14, weight: .semibold)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth).isActive = true
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    convenience init(symbol: String, handler: @escaping () -> Void) {
        self.init(title: "", target: nil, action: nil)
        self.handler = handler
        image = symbolImage(symbol, fallback: "xmark")
        imagePosition = .imageOnly
        target = self
        action = #selector(fire)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 44).isActive = true
    }

    @objc private func fire() { handler?() }

    /// Lets tests press the button exactly as a finger would.
    func simulateTap() { fire() }
}
