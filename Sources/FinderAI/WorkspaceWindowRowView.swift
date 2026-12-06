import AppKit
import FinderAICore

/// ウインドウ一覧・袖の一覧で共有する、グループ単位の一括操作コールバック。
@MainActor
struct WorkspaceWindowGroupActions {
    var onBringGroupToFront: ((WorkspaceWindowGroupKey) -> Void)?
    var onFocusOnlyGroup: ((WorkspaceWindowGroupKey) -> Void)?
    var onMoveGroupToActiveSpace: ((WorkspaceWindowGroupKey) -> Void)?
    var onMoveAndTileGroupToActiveSpace: ((WorkspaceWindowGroupKey) -> Void)?
    var onToggleGroupAllSpaces: ((WorkspaceWindowGroupKey) -> Void)?
    var isGroupOnAllSpaces: ((WorkspaceWindowGroupKey) -> Bool)?
    var onTileGroup: ((WorkspaceWindowGroupKey) -> Void)?
    var onMergeGroupTabs: ((WorkspaceWindowGroupKey) -> Void)?
    var onSplitGroupTabs: ((WorkspaceWindowGroupKey) -> Void)?
    var onMiniaturizeGroup: ((WorkspaceWindowGroupKey) -> Void)?
    var windowMenuProvider: ((ObjectIdentifier) -> NSMenu?)?
}

/// ウインドウ一覧で 1 グループ分の見出しと一括操作ボタンを並べるヘッダー。
///
/// クリックでそのグループのウインドウをまとめて前面に出し、右端のアイコンから
/// タイル整列・タブ結合・まとめて退避を 1 クリックで行える。
@MainActor
final class WorkspaceWindowGroupHeaderView: NSView {
    static let height: CGFloat = 28

    private let key: WorkspaceWindowGroupKey
    private let actions: WorkspaceWindowGroupActions
    private let canMultiWindowAct: Bool
    private let accentTint: WorkspaceWindowTint?
    private let onDark: Bool

    private let dotView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let bringFrontButton = HoverActionButton()
    private let moveSpaceButton = HoverActionButton()
    private let tileButton = HoverActionButton()
    private let mergeTabsButton = HoverActionButton()
    private let miniaturizeButton = HoverActionButton()
    private var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
        }
    }

    init(
        key: WorkspaceWindowGroupKey,
        count: Int,
        accentTint: WorkspaceWindowTint?,
        onDark: Bool,
        actions: WorkspaceWindowGroupActions
    ) {
        self.key = key
        self.accentTint = accentTint
        self.onDark = onDark
        self.actions = actions
        self.canMultiWindowAct = count >= 2
        super.init(frame: .zero)
        wantsLayer = true

        let textColor = onDark ? IntegratedPanelTheme.text : NSColor.labelColor
        let subColor = onDark ? IntegratedPanelTheme.secondaryText : NSColor.secondaryLabelColor

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4
        if let accentTint {
            dotView.layer?.backgroundColor = WorkspaceWindowTintPalette.color(for: accentTint).cgColor
        } else if key.explicitName != nil {
            dotView.layer?.backgroundColor = IntegratedPanelTheme.accent.cgColor
        } else {
            dotView.layer?.backgroundColor = subColor.withAlphaComponent(0.45).cgColor
        }

        titleLabel.stringValue = key.title
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = textColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.stringValue = "\(count)枚"
        countLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        countLabel.textColor = subColor

        configureButton(
            bringFrontButton,
            symbol: "macwindow.on.rectangle",
            label: "すべて前面に出す",
            detail: "「\(key.shortTitle)」の全ウインドウを手前に集める",
            demo: .windowGroupFront,
            action: #selector(bringFrontPressed),
            tint: subColor
        )
        configureButton(
            moveSpaceButton,
            symbol: "square.and.arrow.down",
            label: "今のデスクトップへ移動",
            detail: "「\(key.shortTitle)」の全ウインドウを今開いている仮想デスクトップへまとめて移動",
            demo: .windowGroupSpace,
            action: #selector(moveSpacePressed),
            tint: subColor
        )
        configureButton(
            tileButton,
            symbol: "rectangle.split.2x2",
            label: "並べて整列",
            detail: "「\(key.shortTitle)」の\(count)枚を画面に重ならずタイル配置",
            demo: .windowGroupTile,
            action: #selector(tilePressed),
            tint: subColor
        )
        configureButton(
            mergeTabsButton,
            symbol: "macwindow.badge.plus",
            label: "タブで 1 枚に結合",
            detail: "「\(key.shortTitle)」の\(count)枚を 1 枚のタブ付きウインドウにまとめる",
            demo: .windowGroupMergeTabs,
            action: #selector(mergeTabsPressed),
            tint: subColor
        )
        configureButton(
            miniaturizeButton,
            symbol: "minus.rectangle",
            label: "まとめてしまう",
            detail: "「\(key.shortTitle)」のウインドウを一括で Dock へ退避",
            demo: .windowGroupMiniaturize,
            action: #selector(miniaturizePressed),
            tint: subColor
        )
        tileButton.isHidden = !canMultiWindowAct
        mergeTabsButton.isHidden = !canMultiWindowAct

        let buttonStack = NSStackView(views: [
            bringFrontButton, moveSpaceButton, tileButton, mergeTabsButton, miniaturizeButton
        ])
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = 2

        [dotView, titleLabel, countLabel, buttonStack].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            dotView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 8),
            dotView.heightAnchor.constraint(equalToConstant: 8),

            titleLabel.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 5),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: buttonStack.leadingAnchor, constant: -6),

            buttonStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            buttonStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureButton(
        _ button: HoverActionButton,
        symbol: String,
        label: String,
        detail: String,
        demo: WorkspaceHoverDemo,
        action: Selector,
        tint: NSColor
    ) {
        button.title = ""
        button.isBordered = false
        button.hoverCornerRadius = 5
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        button.contentTintColor = tint
        button.target = self
        button.action = action
        button.setAccessibilityLabel(label)
        button.tracksOutsideKeyWindow = true
        button.hoverHint = WorkspaceHoverHint(label, detail: detail, demo: demo)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 20),
            button.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    @objc private func bringFrontPressed() { actions.onBringGroupToFront?(key) }
    @objc private func focusOnlyPressed() { actions.onFocusOnlyGroup?(key) }
    @objc private func moveSpacePressed() { actions.onMoveGroupToActiveSpace?(key) }
    @objc private func moveAndTileSpacePressed() { actions.onMoveAndTileGroupToActiveSpace?(key) }
    @objc private func toggleAllSpacesPressed() { actions.onToggleGroupAllSpaces?(key) }
    @objc private func tilePressed() { actions.onTileGroup?(key) }
    @objc private func mergeTabsPressed() { actions.onMergeGroupTabs?(key) }
    @objc private func splitTabsPressed() { actions.onSplitGroupTabs?(key) }
    @objc private func miniaturizePressed() { actions.onMiniaturizeGroup?(key) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        actions.onBringGroupToFront?(key)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: key.title)
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add("すべて前面に出す", #selector(bringFrontPressed))
        add("このグループだけ残して他をしまう", #selector(focusOnlyPressed))
        menu.addItem(.separator())
        add("今の仮想デスクトップへまとめて移動", #selector(moveSpacePressed))
        add("今の仮想デスクトップへ移動して並べて整列", #selector(moveAndTileSpacePressed), enabled: canMultiWindowAct)
        let allSpaces = NSMenuItem(
            title: "すべての仮想デスクトップに表示",
            action: #selector(toggleAllSpacesPressed),
            keyEquivalent: ""
        )
        allSpaces.target = self
        allSpaces.state = actions.isGroupOnAllSpaces?(key) == true ? .on : .off
        menu.addItem(allSpaces)
        menu.addItem(.separator())
        add("並べて整列（タイル配置）", #selector(tilePressed), enabled: canMultiWindowAct)
        add("タブで 1 枚に結合", #selector(mergeTabsPressed), enabled: canMultiWindowAct)
        add("タブを別ウインドウに分離", #selector(splitTabsPressed))
        menu.addItem(.separator())
        add("このグループをまとめてしまう", #selector(miniaturizePressed))
        return menu
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 4, dy: 2)
        let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        if let accentTint {
            let alpha: CGFloat = isHovered ? (onDark ? 0.24 : 0.16) : (onDark ? 0.14 : 0.09)
            WorkspaceWindowTintPalette.color(for: accentTint).withAlphaComponent(alpha).setFill()
            path.fill()
        } else if isHovered {
            (onDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)).setFill()
            path.fill()
        } else {
            (onDark ? NSColor.white.withAlphaComponent(0.04) : NSColor.black.withAlphaComponent(0.03)).setFill()
            path.fill()
        }
    }
}

/// ウインドウ1枚を表す1行。袖から広がる一覧と、独立した一覧の両方で使う。
///
/// 添えるのは置き場所ではなく、ひとつ上のフォルダ名。同じ画面に重ねて使って
/// いると「主画面・中央 1180×792」が全枚数ぶん並ぶだけで、区別に使えない。
/// どこにあるかは、触れれば実際に前へ出るので目で分かる。
@MainActor
final class WorkspaceWindowRowView: NSView {
    let rowID: ObjectIdentifier?
    var onHoverChanged: ((Bool) -> Void)?
    var onPress: (() -> Void)?
    var onClose: (() -> Void)?
    var contextMenuProvider: (() -> NSMenu?)?

    /// 1行の高さ。名前と親フォルダを2段に積んでいたのを1行へ詰めた。袖から
    /// 広がる一覧は縦に伸ばせる幅が限られていて、段数がそのまま入る枚数になる。
    static let height: CGFloat = 32

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let parentLabel = NSTextField(labelWithString: "")
    private let serialLabel = NSTextField(labelWithString: "")
    private let sessionDot = NSView()
    private let closeButton = NSButton()
    /// 窓の目印の色。左端に立てる細い柱で、一覧のグループのレールと同じ読み方。
    private let tintRail = NSView()
    private let isFrontmost: Bool

    private var isHighlighted = false {
        didSet {
            guard isHighlighted != oldValue else { return }
            closeButton.isHidden = !isHighlighted
            needsDisplay = true
        }
    }

    init(
        rowID: ObjectIdentifier? = nil,
        icon: NSImage,
        name: String,
        parent: String,
        serial: Int,
        runningSessions: Int,
        isFrontmost: Bool,
        tint: WorkspaceWindowTint?,
        onDark: Bool,
        isMiniaturized: Bool = false,
        isTabbed: Bool = false,
        isOnActiveSpace: Bool = true
    ) {
        self.rowID = rowID
        self.isFrontmost = isFrontmost
        super.init(frame: .zero)
        wantsLayer = true
        if isMiniaturized {
            alphaValue = 0.62
        }

        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown

        let text = onDark ? IntegratedPanelTheme.text : NSColor.labelColor
        let subText = onDark ? IntegratedPanelTheme.secondaryText : NSColor.secondaryLabelColor

        var suffix = ""
        if isMiniaturized {
            suffix = "（Dock）"
        } else if !isOnActiveSpace {
            suffix = "（別デスクトップ）"
        }
        if isTabbed {
            suffix += " [タブ]"
        }
        nameLabel.stringValue = name + suffix
        nameLabel.font = .systemFont(ofSize: 12, weight: isFrontmost ? .semibold : .regular)
        nameLabel.textColor = text
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 1
        // 名前は縮まない。削るのは親フォルダ名のほうから。
        nameLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        parentLabel.stringValue = parent
        parentLabel.font = .systemFont(ofSize: 10)
        parentLabel.textColor = subText
        parentLabel.lineBreakMode = .byTruncatingHead
        parentLabel.maximumNumberOfLines = 1
        parentLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // 通し番号は、同じフォルダを何枚も開いたときの最後の頼り。閉じても
        // 詰め直さないので、セッション中ずっと同じ1枚を指す。
        serialLabel.stringValue = "#\(serial)"
        serialLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        serialLabel.textColor = subText

        sessionDot.wantsLayer = true
        sessionDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        sessionDot.layer?.cornerRadius = 3
        sessionDot.isHidden = runningSessions <= 0
        sessionDot.toolTip = runningSessions > 0 ? "実行中：\(runningSessions)" : nil

        closeButton.image = NSImage(
            systemSymbolName: "xmark.circle.fill",
            accessibilityDescription: "このウインドウを閉じる"
        )
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.contentTintColor = subText
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.isHidden = true
        closeButton.toolTip = "このウインドウを閉じる"

        // 色は左端の柱に出す。名前と親フォルダの幅を一切奪わないよう、
        // すでに空いている左の余白（9pt）の中に立てる。名前が読めなく
        // なるくらいなら、目印は無いほうがまし。
        tintRail.wantsLayer = true
        tintRail.layer?.cornerRadius = 1.5
        tintRail.isHidden = tint == nil
        if let tint {
            tintRail.layer?.backgroundColor = WorkspaceWindowTintPalette
                .color(for: tint)
                .cgColor
            tintRail.toolTip = "このウインドウの色：\(tint.title)"
        }

        [iconView, nameLabel, parentLabel, serialLabel, sessionDot, closeButton, tintRail].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),

            tintRail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            tintRail.centerYAnchor.constraint(equalTo: centerYAnchor),
            tintRail.widthAnchor.constraint(equalToConstant: 3),
            tintRail.heightAnchor.constraint(equalToConstant: Self.height - 10),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 19),
            iconView.heightAnchor.constraint(equalToConstant: 19),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            // 親フォルダ名は名前のすぐ後ろへ。縮むのはこちらが先——どちらを
            // 削ってでも、フォルダ名そのものは読めていないと選べない。
            parentLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 7),
            parentLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            parentLabel.trailingAnchor.constraint(lessThanOrEqualTo: sessionDot.leadingAnchor, constant: -6),

            sessionDot.trailingAnchor.constraint(equalTo: serialLabel.leadingAnchor, constant: -5),
            sessionDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            sessionDot.widthAnchor.constraint(equalToConstant: 6),
            sessionDot.heightAnchor.constraint(equalToConstant: 6),

            serialLabel.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -5),
            serialLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 14),
            closeButton.heightAnchor.constraint(equalToConstant: 14)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func closePressed() {
        onClose?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHighlighted = true
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHighlighted = false
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?() ?? super.menu(for: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHighlighted || isFrontmost else { return }
        let box = bounds.insetBy(dx: 4, dy: 1)
        let path = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
        if isHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.30).setFill()
            path.fill()
        } else {
            // いま手元にある1枚は、探し始める前から分かっているほうがいい。
            NSColor.controlAccentColor.withAlphaComponent(0.6).setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }
}
