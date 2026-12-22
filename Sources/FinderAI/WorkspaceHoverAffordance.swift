import AppKit

/// ホバー時にボタンやコントロールの役割を即座に伝える短いヒント。
///
/// macOS 標準の `toolTip` は 1 秒以上静止しないと出ないため、ボタンの意味を
/// 探りながらカーソルを動かしているあいだに何も反応が返らない。タイトル・
/// ショートカット・1 行説明の構造で、0.16 秒ほど乗せるだけで役割が伝わるようにする。
struct WorkspaceHoverHint: Equatable {
    let title: String
    let shortcut: String?
    let detail: String?
    let demo: WorkspaceHoverDemo?

    init(
        _ title: String,
        shortcut: String? = nil,
        detail: String? = nil,
        demo: WorkspaceHoverDemo? = nil
    ) {
        self.title = title
        self.shortcut = shortcut
        self.detail = detail
        self.demo = demo
    }
}

/// ホバーした要素のそばへふわっと現れる軽量ヒントパネル。
///
/// フォーカスを奪わず、クリックも透過し、メニュー開始・クリック・ウインドウ切替で
/// 即座に消える。別のボタンへ続けてカーソルを滑らせたときは遅延ゼロで追従する。
@MainActor
final class WorkspaceHoverHintPopover {
    static let shared = WorkspaceHoverHintPopover()

    private final class HintPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let panel: HintPanel
    private let effectView = NSVisualEffectView()
    private let motionView = WorkspaceHoverMotionView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let shortcutBadge = NSView()
    private let shortcutLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let topRow = NSStackView()
    private let rootStack = NSStackView()

    private weak var anchorView: NSView?
    private var showTask: Task<Void, Never>?
    private var lastHiddenAt: ContinuousClock.Instant?
    private(set) var activeHint: WorkspaceHoverHint?

    private nonisolated(unsafe) var resignObserver: (any NSObjectProtocol)?
    private nonisolated(unsafe) var windowResignObserver: (any NSObjectProtocol)?
    private nonisolated(unsafe) var menuObserver: (any NSObjectProtocol)?

    init() {
        panel = HintPanel(
            contentRect: NSRect(x: 0, y: 0, width: 160, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]

        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 8
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1

        titleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        shortcutBadge.wantsLayer = true
        shortcutBadge.layer?.cornerRadius = 4
        shortcutLabel.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        shortcutLabel.textColor = .secondaryLabelColor
        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutBadge.addSubview(shortcutLabel)
        NSLayoutConstraint.activate([
            shortcutLabel.leadingAnchor.constraint(equalTo: shortcutBadge.leadingAnchor, constant: 5),
            shortcutLabel.trailingAnchor.constraint(equalTo: shortcutBadge.trailingAnchor, constant: -5),
            shortcutLabel.topAnchor.constraint(equalTo: shortcutBadge.topAnchor, constant: 1),
            shortcutLabel.bottomAnchor.constraint(equalTo: shortcutBadge.bottomAnchor, constant: -1)
        ])

        detailLabel.font = .systemFont(ofSize: 10.5)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.preferredMaxLayoutWidth = 240
        detailLabel.maximumNumberOfLines = 2

        motionView.isHidden = true
        motionView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            motionView.widthAnchor.constraint(equalToConstant: WorkspaceHoverMotionView.stageSize.width),
            motionView.heightAnchor.constraint(equalToConstant: WorkspaceHoverMotionView.stageSize.height)
        ])

        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6
        topRow.setViews([titleLabel, shortcutBadge], in: .leading)

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 3
        rootStack.detachesHiddenViews = true
        rootStack.setViews([motionView, topRow, detailLabel], in: .leading)
        rootStack.setCustomSpacing(6, after: motionView)
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 10),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -10),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 7),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -7)
        ])

        panel.contentView = effectView

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        windowResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    deinit {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        if let windowResignObserver { NotificationCenter.default.removeObserver(windowResignObserver) }
        if let menuObserver { NotificationCenter.default.removeObserver(menuObserver) }
    }

    /// 指定ビューのそばにヒントを表示予約する。
    ///
    /// 別のヒントが表示中または消えた直後（0.3 秒以内）なら待ち時間なしで追従させ、
    /// ツールバーを横に流して機能を探る操作を気持ちよくする。
    func scheduleShow(
        _ hint: WorkspaceHoverHint,
        for anchor: NSView,
        rectInAnchor: NSRect? = nil,
        delay: Duration = .milliseconds(160)
    ) {
        showTask?.cancel()
        anchorView = anchor
        activeHint = hint

        let isWarm: Bool = {
            if panel.isVisible { return true }
            guard let lastHiddenAt else { return false }
            return lastHiddenAt.duration(to: .now) < .milliseconds(300)
        }()

        if isWarm {
            present(hint, for: anchor, rectInAnchor: rectInAnchor, animated: !panel.isVisible)
            return
        }

        showTask = Task { [weak self, weak anchor] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let anchor, self.anchorView === anchor else { return }
            self.present(hint, for: anchor, rectInAnchor: rectInAnchor, animated: true)
        }
    }

    func hide(for anchor: NSView? = nil) {
        if let anchor, anchorView !== anchor { return }
        showTask?.cancel()
        showTask = nil
        anchorView = nil
        activeHint = nil
        motionView.stop()
        if panel.isVisible {
            lastHiddenAt = .now
            panel.orderOut(nil)
        }
    }

    private func present(
        _ hint: WorkspaceHoverHint,
        for anchor: NSView,
        rectInAnchor: NSRect?,
        animated: Bool
    ) {
        guard let hostWindow = anchor.window,
              hostWindow.isVisible,
              !anchor.isHiddenOrHasHiddenAncestor else { return }

        panel.hidesOnDeactivate = !(hostWindow.level.rawValue >= NSWindow.Level.floating.rawValue)
        panel.appearance = anchor.effectiveAppearance
        let isDark = anchor.effectiveAppearance.isDark
        effectView.layer?.borderColor = (isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.12)
        ).cgColor
        shortcutBadge.layer?.backgroundColor = (isDark
            ? NSColor.white.withAlphaComponent(0.11)
            : NSColor.black.withAlphaComponent(0.07)
        ).cgColor

        if let demo = hint.demo {
            motionView.isHidden = false
            motionView.start(demo: demo)
            detailLabel.preferredMaxLayoutWidth = WorkspaceHoverMotionView.stageSize.width
        } else {
            motionView.stop()
            motionView.isHidden = true
            detailLabel.preferredMaxLayoutWidth = 240
        }

        titleLabel.stringValue = hint.title
        if let shortcut = hint.shortcut, !shortcut.isEmpty {
            shortcutLabel.stringValue = shortcut
            shortcutBadge.isHidden = false
        } else {
            shortcutLabel.stringValue = ""
            shortcutBadge.isHidden = true
        }
        if let detail = hint.detail, !detail.isEmpty {
            detailLabel.stringValue = detail
            detailLabel.isHidden = false
        } else {
            detailLabel.stringValue = ""
            detailLabel.isHidden = true
        }

        effectView.layoutSubtreeIfNeeded()
        let contentSize = effectView.fittingSize
        let minWidth: CGFloat = hint.demo != nil ? WorkspaceHoverMotionView.stageSize.width + 20 : 64
        let width = min(max(contentSize.width, minWidth), 272)
        let height = max(contentSize.height, 28)

        let localRect = rectInAnchor ?? anchor.bounds
        let windowRect = anchor.convert(localRect, to: nil)
        let screenRect = hostWindow.convertToScreen(windowRect)
        let visibleFrame = (hostWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 6
        var originX = screenRect.midX - width * 0.5
        originX = min(max(originX, visibleFrame.minX + 8), visibleFrame.maxX - width - 8)

        let belowY = screenRect.minY - gap - height
        let aboveY = screenRect.maxY + gap
        let placeAbove = belowY < visibleFrame.minY + 8 && aboveY + height <= visibleFrame.maxY - 8
        let targetY = placeAbove ? aboveY : max(belowY, visibleFrame.minY + 8)

        let targetFrame = NSRect(x: originX.rounded(), y: targetY.rounded(), width: width.rounded(), height: height.rounded())
        if animated {
            let startFrame = NSRect(
                x: targetFrame.origin.x,
                y: targetFrame.origin.y + (placeAbove ? -3 : 3),
                width: targetFrame.width,
                height: targetFrame.height
            )
            panel.alphaValue = 0
            panel.setFrame(startFrame, display: true)
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.11
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: true)
            panel.orderFront(nil)
        }
    }
}

/// ホバー時のピル背景・カーソル変化・即時ヒントを備えたアイコン／ラベルボタン。
///
/// `NSButton` のサブクラスなので、既存の配置・アクセシビリティ・テストからそのまま扱える。
@MainActor
class HoverActionButton: NSButton {
    enum HoverStyle {
        /// 通常のツールバーボタン。ホバー時に淡い角丸ピルを敷く。
        case subtle
        /// すでに自前の色を持つピル（タイトルバーの色バッジ等）。枠線と明るさで反応する。
        case accentPill
        /// `draw(_:)` 側で独自にホバー描画するサブクラス向け。
        case custom
    }

    var hoverStyle: HoverStyle = .subtle {
        didSet { updateHoverAppearance(animated: false) }
    }
    var hoverCornerRadius: CGFloat = 6 {
        didSet { layer?.cornerRadius = hoverCornerRadius }
    }
    var hoverHint: WorkspaceHoverHint? {
        didSet { syncNativeToolTipSuppression() }
    }
    var hoverHintProvider: (() -> WorkspaceHoverHint?)? {
        didSet { syncNativeToolTipSuppression() }
    }
    /// `EdgeWindowsListController` のような非アクティブなフローティングパネル上でも
    /// ホバー演出とヒントを効かせたい場合に `true` にする。
    var tracksOutsideKeyWindow = false {
        didSet {
            if oldValue != tracksOutsideKeyWindow {
                updateTrackingAreas()
            }
        }
    }
    /// ボタン上のホバー状態を外部から読みたいテスト用。
    private(set) var isHoveredForTesting = false

    private var isPressed = false
    private var trackingArea: NSTrackingArea?
    private var storedToolTip: String?

    private var hasCustomHoverHint: Bool {
        hoverHint != nil || hoverHintProvider != nil
    }

    override var toolTip: String? {
        get { storedToolTip ?? super.toolTip }
        set {
            storedToolTip = newValue
            super.toolTip = hasCustomHoverHint ? nil : newValue
            setAccessibilityHelp(newValue)
        }
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled, isHoveredForTesting {
                setHovered(false, animated: false)
            }
            window?.invalidateCursorRects(for: self)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureHoverLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureHoverLayer()
    }

    private func configureHoverLayer() {
        wantsLayer = true
        layer?.cornerRadius = hoverCornerRadius
        layer?.masksToBounds = true
    }

    private func syncNativeToolTipSuppression() {
        super.toolTip = hasCustomHoverHint ? nil : storedToolTip
    }

    func resolvedHoverHint() -> WorkspaceHoverHint? {
        hoverHintProvider?() ?? hoverHint
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let activeOption: NSTrackingArea.Options = tracksOutsideKeyWindow
            ? .activeAlways
            : .activeInKeyWindow
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, activeOption, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isEnabled, !bounds.isEmpty else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHoverAppearance(animated: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            setHovered(false, animated: false)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled else { return }
        setHovered(true, animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isPressed = false
        setHovered(false, animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        WorkspaceHoverHintPopover.shared.hide(for: self)
        guard isEnabled else {
            super.mouseDown(with: event)
            return
        }
        isPressed = true
        updateHoverAppearance(animated: false)
        super.mouseDown(with: event)
        isPressed = false
        if let window {
            let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            setHovered(bounds.contains(local), animated: true)
        } else {
            setHovered(false, animated: false)
        }
    }

    /// テストや外部から明示的にホバー状態を切り替える。
    func setHovered(_ hovered: Bool, animated: Bool) {
        guard isHoveredForTesting != hovered || isPressed else {
            if hovered, let hint = resolvedHoverHint() {
                WorkspaceHoverHintPopover.shared.scheduleShow(hint, for: self)
            }
            return
        }
        isHoveredForTesting = hovered
        updateHoverAppearance(animated: animated)
        if hovered, let hint = resolvedHoverHint() {
            WorkspaceHoverHintPopover.shared.scheduleShow(hint, for: self)
        } else {
            WorkspaceHoverHintPopover.shared.hide(for: self)
        }
    }

    private func updateHoverAppearance(animated: Bool) {
        guard let layer else { return }
        let isDark = effectiveAppearance.isDark
        let apply = {
            switch self.hoverStyle {
            case .subtle:
                if self.isPressed {
                    layer.backgroundColor = (isDark
                        ? NSColor.white.withAlphaComponent(0.18)
                        : NSColor.black.withAlphaComponent(0.13)
                    ).cgColor
                } else if self.isHoveredForTesting {
                    layer.backgroundColor = (isDark
                        ? NSColor.white.withAlphaComponent(0.11)
                        : NSColor.black.withAlphaComponent(0.07)
                    ).cgColor
                } else {
                    layer.backgroundColor = NSColor.clear.cgColor
                }
            case .accentPill:
                layer.borderWidth = self.isHoveredForTesting ? 1.5 : 0
                layer.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.55)
                    : NSColor.black.withAlphaComponent(0.28)
                ).cgColor
                self.alphaValue = self.isPressed ? 0.82 : 1.0
            case .custom:
                self.needsDisplay = true
            }
        }
        if animated {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.12)
            apply()
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            apply()
            CATransaction.commit()
        }
    }
}

/// セグメント単位でホバー位置を追い、各アイコンの役割を即時ヒントで出す `NSSegmentedControl`。
@MainActor
final class HoverSegmentedControl: NSSegmentedControl {
    var segmentHintProvider: ((Int) -> WorkspaceHoverHint?)?
    private(set) var hoveredSegmentForTesting: Int?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isEnabled, !bounds.isEmpty else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearHover()
    }

    override func mouseDown(with event: NSEvent) {
        WorkspaceHoverHintPopover.shared.hide(for: self)
        super.mouseDown(with: event)
    }

    func updateHover(at point: NSPoint) {
        guard let segment = segmentIndex(at: point) else {
            clearHover()
            return
        }
        guard hoveredSegmentForTesting != segment else { return }
        hoveredSegmentForTesting = segment
        if let hint = segmentHintProvider?(segment) {
            WorkspaceHoverHintPopover.shared.scheduleShow(
                hint,
                for: self,
                rectInAnchor: segmentRect(for: segment)
            )
        } else {
            WorkspaceHoverHintPopover.shared.hide(for: self)
        }
    }

    func clearHover() {
        hoveredSegmentForTesting = nil
        WorkspaceHoverHintPopover.shared.hide(for: self)
    }

    func segmentIndex(at point: NSPoint) -> Int? {
        guard segmentCount > 0, bounds.contains(point) else { return nil }
        for index in 0..<segmentCount where segmentRect(for: index).contains(point) {
            return index
        }
        return nil
    }

    func segmentRect(for index: Int) -> NSRect {
        guard segmentCount > 0, index >= 0, index < segmentCount else { return bounds }
        var explicitWidths: [CGFloat] = []
        var totalExplicit: CGFloat = 0
        var autoCount = 0
        for i in 0..<segmentCount {
            let w = width(forSegment: i)
            explicitWidths.append(w)
            if w > 0 {
                totalExplicit += w
            } else {
                autoCount += 1
            }
        }
        let fallbackWidth = autoCount > 0
            ? max((bounds.width - totalExplicit) / CGFloat(autoCount), 1)
            : 0
        let rawWidths = explicitWidths.map { $0 > 0 ? $0 : fallbackWidth }
        let sum = rawWidths.reduce(0, +)
        let scale = sum > 0 ? bounds.width / sum : 1

        var x: CGFloat = bounds.minX
        for i in 0..<index {
            x += rawWidths[i] * scale
        }
        return NSRect(x: x, y: bounds.minY, width: rawWidths[index] * scale, height: bounds.height)
    }
}
