import AppKit
import FinderAICore

/// 帯の1本。
///
/// 種類の記号・実行中の点・名前を別々に描くので、幅が足りないときは
/// 名前だけ畳んで記号は残せる。文字列を1本に固めると、この削り方ができない。
/// 選んでいる1本は、地の色と細い縁の両方で示す——色だけだと、暗い配色では
/// 隣と見分けが付かない。
@MainActor
private final class SessionTabButton: HoverActionButton {
    var isActiveTab = false {
        didSet { needsDisplay = true }
    }
    override var wantsUpdateLayer: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hoverStyle = .custom
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        hoverStyle = .custom
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: 5,
            yRadius: 5
        )
        if isActiveTab {
            IntegratedPanelTheme.activeTab.setFill()
            path.fill()
            IntegratedPanelTheme.accent.setStroke()
            path.lineWidth = isHoveredForTesting ? 1.5 : 1
            path.stroke()
        } else if isHoveredForTesting {
            let hoverFill = effectiveAppearance.isDark
                ? NSColor.white.withAlphaComponent(0.09)
                : NSColor.black.withAlphaComponent(0.06)
            hoverFill.setFill()
            path.fill()
        }
        super.draw(dirtyRect)
    }
}

/// ヘッダーの空き地は、パネルを畳んだり広げたりするための的でもある。
///
/// シングルクリックは畳んでいるときだけ開く側に倒す。開いている状態でうっかり
/// 触っただけで作業中のターミナルが消えるのは事故で、閉じるのはchevronか⌘Jという
/// 明示的な操作に任せたほうがいい。ダブルクリックはいつでも段階を巡る。
@MainActor
private final class PanelHeaderView: NSView {
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        switch event.clickCount {
        case 1: onSingleClick?()
        case 2: onDoubleClick?()
        default: break
        }
    }
}

@MainActor
final class DrawerContentViewController: NSViewController {
    var onToggle: (() -> Void)?
    var onResizeDelta: ((CGFloat) -> Void)?
    var onManageSessions: (() -> Void)?
    var onOpenDirectory: ((URL) -> Void)?
    /// 下辺と右辺を入れ替える。
    var onTogglePlacement: (() -> Void)?
    /// ヘッダーのダブルクリック。畳む→半分→最大の巡回はウインドウ側が持つ。
    var onCycleSnap: (() -> Void)?

    private let sessionManager: any TerminalSessionManaging
    private let preferences: WorkspacePreferences
    private let themePainter = ThemedLayerPainter()
    /// The folder the browser is showing. There is no drawer-level "fixed"
    /// mode any more: whether a session moves with this is each session's own
    /// story — a shell the user put on screen follows (and actually `cd`s),
    /// AI sessions stay put, and a pinned (📌) shell stays put too. The tab
    /// strip shows all of it.
    private var directoryURL: URL?
    private var visibleSessions: [any ManagedTerminalSession] = []
    private var activeSession: (any ManagedTerminalSession)? {
        didSet {
            guard oldValue?.id != activeSession?.id else { return }
            NotificationCenter.default.post(name: .terminalActiveSessionDidChange, object: self)
        }
    }
    var shownSession: (any ManagedTerminalSession)? { activeSession }
    /// 出ている中身を、使う人が自分で選んだか（開始ボタン・＋・タブ・巡回）。
    /// フォルダに着いて前へ出ただけのもの、復元で出ただけのものはfalse。
    /// フォルダ移動でShellが付いてくる（cdする）のはtrueのときだけ——たまたま
    /// 前に出たShellまで付いてくると、そのShellが元の場所から連れ出され、
    /// どのフォルダへ行っても同じShellが居座って開始の画面が出なくなる。
    private var activeChosenByUser = false
    private var expanded = false
    private var edge: TerminalPanelEdge = .bottom
    private var bodyLayoutConstraints: [NSLayoutConstraint] = []
    /// 辺と開閉で総取り替えになる骨格。張り替えの単位で持っておかないと、
    /// 古い制約が残ったまま新しいものを足して衝突する。
    private var edgeLayoutConstraints: [NSLayoutConstraint] = []
    /// 右辺でタブの2段目を出しているか。セッションの増減で必要／不要が変わる。
    private var showsTabRow = false
    private var mountedSessionID: UUID?

    /// The tab strip is rebuilt from scratch on every reload; this is what the
    /// strip currently shows, so an unchanged session set can skip the teardown.
    private var renderedTabs: [DrawerSessionTab] = []
    /// 「＋N」チップが示した、隠れて実行中のセッション数。タブと一緒に描き
    /// 直すので、変わったかどうかをここで見分ける。
    private var renderedHiddenCount = 0
    /// 前回どこまで詰めたか。幅が変われば詰め方も変わるので、組み直しの
    /// 要否はこれも見て決める。
    private var renderedPlan: DrawerTabStripPlanner.Plan?

    private let resizeHandle = ResizeHandleView()
    /// パネルとブラウザの境目。下辺なら上に、右辺なら左に出る。
    private let edgeBorder = NSView()
    private let header = PanelHeaderView()
    private let primaryRow = NSStackView()
    /// 右辺では横幅が足りないので、タブだけを2段目に降ろす。タブは常時可視が
    /// この画面の約束で、幅の都合で最初に潰れてよいものではない。
    private let tabRow = NSStackView()
    private let toggleButton = HoverActionButton()
    private let divider = NSView()
    private let directoryImage = NSImageView()
    private let pathLabel = NSTextField(labelWithString: "Finder")
    private let sessionTabs = NSStackView()
    private let placementButton = HoverActionButton()
    private let manageSessionsButton = HoverActionButton()
    private let newSessionButton = HoverActionButton()
    /// いま見ているセッションをTerminal.appの窓にも出す（⌃⌘J）。
    private let handOffButton = HoverActionButton()
    private let closeButton = HoverActionButton()

    /// 右辺で畳んだときの34pt幅の縦ストリップ。横並びのヘッダーは入らないので、
    /// アイコンだけの別の並びに差し替える。
    /// 辺で緩める2本。右辺ではラベルを畳んでボタンを詰め、パスに幅を譲る。
    private var toggleWidthConstraint: NSLayoutConstraint!
    private var pathWidthConstraint: NSLayoutConstraint!

    private let stripStack = NSStackView()
    private let stripToggleButton = HoverActionButton()
    private let stripStatusIcon = NSImageView()
    private let stripBadge = NSTextField(labelWithString: "")
    private let stripPlacementButton = HoverActionButton()

    private let bodyView = NSView()
    private let terminalContainer = NSView()
    private let emptyState = NSStackView()
    private let shellButton = NSButton()
    private let codexButton = NSButton()
    private let claudeButton = NSButton()
    private let agyButton = NSButton()
    /// このフォルダで過去にAIと何を話したか。溜めているのはclaude・codex・agy自身で、
    /// ここに出るのはその読み取り。
    private let historyStack = NSStackView()
    /// 押された行から会話を引くための控え。セッションIDで引く。
    private var historyDigests: [String: ConversationDigest] = [:]
    /// 履歴の取り出し口。差し替えられるのは試験のためで、既定は実物のログを読む。
    var conversationHistoryReader: @Sendable (URL) -> [ConversationDigest] = {
        ConversationHistory.recentDigests(forDirectory: $0)
    }
    private var historyDirectory: URL?
    private var historyTask: Task<Void, Never>?

    // deinitでしか触らないため、managerのactivationObserverと同じ扱い。
    private nonisolated(unsafe) var sessionsObserver: (any NSObjectProtocol)?
    private nonisolated(unsafe) var mountObserver: (any NSObjectProtocol)?

    init(sessionManager: any TerminalSessionManaging, preferences: WorkspacePreferences) {
        self.preferences = preferences
        self.sessionManager = sessionManager
        super.init(nibName: nil, bundle: nil)
        // `onChange`はconsumerが1つしか持てず、複数ウインドウでは最後のドロワーが
        // 奪って他が更新されなくなる。全ドロワーが等しく受けられる通知で観測する。
        sessionsObserver = NotificationCenter.default.addObserver(
            forName: .terminalSessionsDidChange,
            object: sessionManager,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadSessions() }
        }
        mountObserver = NotificationCenter.default.addObserver(
            forName: .terminalSessionMountDidMove,
            object: sessionManager,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadSessions() }
        }
    }

    deinit {
        if let sessionsObserver {
            NotificationCenter.default.removeObserver(sessionsObserver)
        }
        if let mountObserver {
            NotificationCenter.default.removeObserver(mountObserver)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 明るさを選び直したときに掛け替える。
    func applyAppearance() {
        let resolved = preferences.terminalAppearance.resolvedForChildPane(
            parentWindowAppearance: preferences.browserAppearance
        )
        view.appearance = resolved
        themePainter.appearance = resolved
        themePainter.repaint()
        if let activeView = activeSession?.contentView as? LoggingTerminalView {
            activeView.appearance = nil
            activeView.resolveThemeColors()
        }
        if isViewLoaded, let renderedPlan {
            rebuildTabStrip(
                rows: renderedTabs,
                plan: renderedPlan,
                hiddenRunningCount: renderedHiddenCount
            )
        }
    }

    /// ターミナルの見出しに、ウインドウの目印の色を掛ける。本文の地は変えない。
    func applyTint(_ tint: WorkspaceWindowTint?) {
        themePainter.tint = tint
        themePainter.tintStrength = preferences.windowTintStrength
        themePainter.repaint()
    }

    override func loadView() {
        let root = ThemedRootView()
        // ファイル一覧とは別に明るさを選べる。一覧は明るく、ターミナルは暗く、
        // という組み合わせが要る。
        let resolved = preferences.terminalAppearance.resolvedForChildPane(
            parentWindowAppearance: preferences.browserAppearance
        )
        root.appearance = resolved
        themePainter.appearance = resolved
        root.onAppearanceChanged = { [weak self] in self?.themePainter.repaint() }
        // ターミナルへ渡る前に、セッションを回す鍵と文字サイズショートカットを横から取る。
        root.onKeyEquivalent = { [weak self] event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // US キーボードで Shift なしの ⌘= でも拡大できるように補う。
            if modifiers == [.command], event.charactersIgnoringModifiers == "=" {
                guard let self else { return false }
                self.preferences.terminalFontSize = self.preferences.terminalFontSize + 1
                NotificationCenter.default.post(
                    name: .terminalFontSizeDidChange,
                    object: nil,
                    userInfo: ["fontSize": self.preferences.terminalFontSize]
                )
                return true
            }
            guard let shortcut = SessionCycleShortcut.match(
                characters: event.charactersIgnoringModifiers,
                hasCommand: modifiers.contains(.command),
                hasOption: modifiers.contains(.option),
                hasOtherModifiers: !modifiers.subtracting([.command, .option]).isEmpty
            ) else { return false }
            // 1本も無いときは握り潰さない。取ったのに何も起きない鍵は、
            // 押した人からは「効かないアプリ」に見える。
            return self?.selectAdjacentSession(offset: shortcut.offset) ?? false
        }
        themePainter.register(root) { IntegratedPanelTheme.background }
        view = root

        configureHeader()
        configureBody()

        [bodyView, header, edgeBorder, resizeHandle].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview($0)
        }
        setExpanded(false)
    }

    /// パネルがどちらの辺に付いているかを伝える。並べ替えと制約の張り替えだけで、
    /// 走っているセッションには一切触らない。
    func setEdge(_ edge: TerminalPanelEdge) {
        guard self.edge != edge else { return }
        self.edge = edge
        guard isViewLoaded else { return }
        applyEdgeLayout()
    }

    private func applyEdgeLayout() {
        guard isViewLoaded else { return }
        let root = view
        let isStrip = edge == .right && !expanded

        moveSessionTabs(toTabRow: edge == .right)
        resizeHandle.axis = edge == .bottom ? .vertical : .horizontal
        // セッションが1つも無いのに2段目だけ残ると、ヘッダーに空の帯ができる。
        showsTabRow = edge == .right && !isStrip && !visibleSessions.isEmpty

        NSLayoutConstraint.deactivate(edgeLayoutConstraints)
        // 使わない並びは隠すのではなく階層から外す。隠しただけでは位置が決まらず、
        // 中身の固有サイズと潰しの制約がぶつかる。
        mount(primaryRow, !isStrip)
        mount(tabRow, showsTabRow)
        mount(stripStack, isStrip)

        var constraints: [NSLayoutConstraint] = []
        let rowHeight = TerminalPanelLayout.collapsedThickness - 1
        let rowInset: (leading: CGFloat, trailing: CGFloat) = (8, -6)

        switch edge {
        case .bottom:
            constraints += [
                edgeBorder.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                edgeBorder.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                edgeBorder.topAnchor.constraint(equalTo: root.topAnchor),
                edgeBorder.heightAnchor.constraint(equalToConstant: 1),

                resizeHandle.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                resizeHandle.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                resizeHandle.topAnchor.constraint(equalTo: root.topAnchor),
                resizeHandle.heightAnchor.constraint(equalToConstant: 5),

                header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                header.topAnchor.constraint(equalTo: edgeBorder.bottomAnchor),
                header.heightAnchor.constraint(equalToConstant: rowHeight),

                bodyView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                bodyView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                bodyView.topAnchor.constraint(equalTo: header.bottomAnchor),
                bodyView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

                primaryRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: rowInset.leading),
                primaryRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: rowInset.trailing),
                primaryRow.topAnchor.constraint(equalTo: header.topAnchor),
                primaryRow.bottomAnchor.constraint(equalTo: header.bottomAnchor)
            ]
        case .right:
            constraints += [
                edgeBorder.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                edgeBorder.topAnchor.constraint(equalTo: root.topAnchor),
                edgeBorder.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                edgeBorder.widthAnchor.constraint(equalToConstant: 1),

                resizeHandle.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                resizeHandle.topAnchor.constraint(equalTo: root.topAnchor),
                resizeHandle.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                resizeHandle.widthAnchor.constraint(equalToConstant: 5),

                header.leadingAnchor.constraint(equalTo: edgeBorder.trailingAnchor),
                header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                header.topAnchor.constraint(equalTo: root.topAnchor),

                bodyView.leadingAnchor.constraint(equalTo: edgeBorder.trailingAnchor),
                bodyView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                bodyView.topAnchor.constraint(equalTo: header.bottomAnchor),
                bodyView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
            ]
            if isStrip {
                // 畳んだ縦ストリップは中身の高さでよい。バッジが出たり消えたりする
                // ので固定値にはしない。
                constraints += [
                    stripStack.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
                    stripStack.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8),
                    stripStack.centerXAnchor.constraint(equalTo: header.centerXAnchor)
                ]
            } else {
                constraints += [
                    header.heightAnchor.constraint(
                        equalToConstant: showsTabRow ? rowHeight * 2 - 4 : rowHeight
                    ),
                    primaryRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: rowInset.leading),
                    primaryRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: rowInset.trailing),
                    primaryRow.topAnchor.constraint(equalTo: header.topAnchor),
                    primaryRow.heightAnchor.constraint(equalToConstant: rowHeight)
                ]
                if showsTabRow {
                    constraints += [
                        tabRow.topAnchor.constraint(equalTo: primaryRow.bottomAnchor),
                        tabRow.bottomAnchor.constraint(equalTo: header.bottomAnchor),
                        tabRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: rowInset.leading),
                        tabRow.trailingAnchor.constraint(
                            lessThanOrEqualTo: header.trailingAnchor,
                            constant: rowInset.trailing
                        )
                    ]
                }
            }
        }

        NSLayoutConstraint.activate(constraints)
        edgeLayoutConstraints = constraints
        updateToggleButton()
        updatePlacementButtons()
    }

    private func mount(_ row: NSView, _ shouldMount: Bool) {
        if shouldMount {
            guard row.superview !== header else { return }
            header.addSubview(row)
        } else {
            row.removeFromSuperview()
        }
    }

    /// タブの並びは1つしかないので、段を変えるときは親ごと引っ越す。
    private func moveSessionTabs(toTabRow: Bool) {
        let destination = toTabRow ? tabRow : primaryRow
        guard sessionTabs.superview !== destination else { return }
        sessionTabs.removeFromSuperview()
        if toTabRow {
            tabRow.addArrangedSubview(sessionTabs)
        } else {
            // 右端のアイコン群より内側、スペーサーの直後に戻す。
            primaryRow.insertArrangedSubview(sessionTabs, at: primaryRow.arrangedSubviews.count - 4)
        }
    }

    func setDirectory(_ url: URL) {
        let standardized = url.standardizedFileURL
        guard directoryURL != standardized else { return }
        directoryURL = standardized
        updateDirectoryPresentation()
        if let active = activeSession, staysOnScreen(active, movingTo: standardized) {
            reloadSessions(prefer: active)
            return
        }
        // 行き先のものでなければ前の中身は下ろす。行き先にセッションがあれば
        // それが前へ出て、無ければ開始の画面（Shell・Codex・Claudeと会話の履歴）
        // になる。下ろした中身はタブ帯に残っているので、黙って消えはしない。
        // 1.42.0まではここで前の中身を残していたため、一度でも何かを出すと
        // 新しいフォルダで開始の画面が二度と出ず、＋から始めるしかなかった。
        activeSession = nil
        reloadSessions(prefer: sessionManager.sessions(for: standardized).last)
    }

    /// フォルダを移っても、いま出ている中身をそのまま出しておくか。
    private func staysOnScreen(
        _ active: any ManagedTerminalSession,
        movingTo destination: URL
    ) -> Bool {
        // sshはどのフォルダにも属さない（宛先ごとに1本）。手元のフォルダを
        // 見て回っても、繋いでいるサーバーの画面は下ろさない。
        if active.kind == .ssh { return true }
        let belongsToDestination = sessionManager.sessions(for: destination)
            .contains { $0.id == active.id }
        // 自分で出したShellは付いてくる——実際に`cd`する（プロンプトで待機中の
        // ときだけ。それ以外はセッションが断る）。行き先がそのShellの所属でも
        // 呼ぶのは、手でcdしてずれた実cwdをそろえ直すため。
        if active.kind == .shell,
           !active.isAnchored,
           activeChosenByUser || belongsToDestination,
           sessionManager.followSession(active, to: destination) {
            return true
        }
        // タブのダブルクリックでそのセッションの場所へ行ったときなど。
        return belongsToDestination
    }

    func setExpanded(_ expanded: Bool) {
        self.expanded = expanded
        if expanded {
            bodyView.isHidden = false
            NSLayoutConstraint.activate(bodyLayoutConstraints)
        } else {
            NSLayoutConstraint.deactivate(bodyLayoutConstraints)
            bodyView.isHidden = true
        }
        resizeHandle.isHidden = !expanded
        applyEdgeLayout()
    }

    private func configureHeader() {
        // ターミナル見出しも地を濁さずニュートラルに保つ。
        themePainter.register(header) { IntegratedPanelTheme.header }
        // 畳んでいるときだけ開く。開いているときのシングルクリックは何もしない。
        header.onSingleClick = { [weak self] in
            guard let self, !self.expanded else { return }
            self.onToggle?()
        }
        header.onDoubleClick = { [weak self] in self?.onCycleSnap?() }
        themePainter.register(edgeBorder) { IntegratedPanelTheme.border }

        toggleButton.isBordered = false
        toggleButton.font = .systemFont(ofSize: 11, weight: .semibold)
        toggleButton.imagePosition = .imageLeading
        toggleButton.imageHugsTitle = true
        toggleButton.contentTintColor = IntegratedPanelTheme.text
        toggleButton.target = self
        toggleButton.action = #selector(toggle)
        toggleButton.toolTip = "Terminalパネルを開く／隠す（⌘J）— ダブルクリックで大きさを切り替え"
        toggleButton.hoverHint = WorkspaceHoverHint(
            "Terminal パネルを開閉",
            shortcut: "⌘J",
            detail: "クリックで開閉・ヘッダーのダブルクリックで高さを切替",
            demo: .drawerToggle
        )

        themePainter.register(divider) { IntegratedPanelTheme.border }

        directoryImage.image = NSImage(
            systemSymbolName: "folder.fill",
            accessibilityDescription: "現在のフォルダ"
        )
        directoryImage.contentTintColor = IntegratedPanelTheme.secondaryText
        directoryImage.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)

        pathLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        pathLabel.textColor = IntegratedPanelTheme.secondaryText
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.maximumNumberOfLines = 1
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sessionTabs.orientation = .horizontal
        sessionTabs.alignment = .centerY
        sessionTabs.spacing = DrawerTabStripPlanner.spacing
        sessionTabs.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        // 帯はウインドウを押し広げない。入らないぶんは`tabStripPlan`が削るので、
        // ここが踏ん張ると最小幅だけが育って、パネルを細くできなくなる。
        sessionTabs.setContentCompressionResistancePriority(
            .defaultLow,
            for: .horizontal
        )
        sessionTabs.clipsToBounds = true

        configureIconButton(
            placementButton,
            symbol: "rectangle.rightthird.inset.filled",
            accessibilityLabel: "Terminalを右／下に切り替え"
        )
        placementButton.target = self
        placementButton.action = #selector(togglePlacement)
        placementButton.hoverHintProvider = { [weak self] in
            guard let self else { return nil }
            let title = self.edge == .bottom ? "Terminal を右辺へ移動" : "Terminal を下辺へ移動"
            let detail = self.edge == .bottom
                ? "縦長のログや AI 会話を読むのに向いた右辺配置へ切替"
                : "横幅を広く使える下辺配置へ切替"
            return WorkspaceHoverHint(title, shortcut: "⌘⌥J", detail: detail, demo: .drawerEdge)
        }

        configureIconButton(
            manageSessionsButton,
            symbol: "rectangle.stack",
            accessibilityLabel: "すべてのTerminalセッションを管理"
        )
        manageSessionsButton.target = self
        manageSessionsButton.action = #selector(manageSessions)
        manageSessionsButton.hoverHintProvider = { [weak self] in
            let detail = self?.manageSessionsButton.toolTip ?? "実行中・バックグラウンドのセッション一覧を表示"
            return WorkspaceHoverHint("セッション管理", shortcut: "⌘⇧T", detail: detail, demo: .sessions)
        }

        configureIconButton(
            newSessionButton,
            symbol: "plus",
            accessibilityLabel: "新しいTerminalセッション"
        )
        newSessionButton.target = self
        newSessionButton.action = #selector(showNewSessionMenu)
        newSessionButton.hoverHint = WorkspaceHoverHint(
            "新しいセッションを開始",
            detail: "現在のフォルダで Shell / Claude / Codex / AGY を開く",
            demo: .newSession
        )

        configureIconButton(
            handOffButton,
            symbol: "arrow.up.forward.app",
            accessibilityLabel: "このセッションをTerminal.appでも開く"
        )
        handOffButton.target = self
        handOffButton.action = #selector(handOffActiveSessionFromButton)
        handOffButton.hoverHintProvider = { [weak self] in
            guard let self else { return nil }
            let detail = self.canHandOffActiveSession
                ? "同じ tmux セッションを macOS の Terminal.app 窓でも開く"
                : Self.handOffUnavailableHint
            return WorkspaceHoverHint("Terminal.app で開く", shortcut: "⌃⌘J", detail: detail, demo: .handOff)
        }

        configureIconButton(
            closeButton,
            symbol: "xmark.circle",
            accessibilityLabel: "選択中のセッションを閉じる／終了"
        )
        closeButton.target = self
        closeButton.action = #selector(closeSession)
        closeButton.hoverHint = WorkspaceHoverHint(
            "セッションを閉じる",
            detail: "表示中のターミナルセッションを終了／デタッチ"
        )

        configureStrip()
        // 外観切替ボタンは設定（⌘,）へ集約し、ヘッダーの 3 段階ボタンを外す。

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        primaryRow.setViews(
            [
                toggleButton,
                divider,
                directoryImage,
                pathLabel,
                spacer,
                sessionTabs,
                placementButton,
                manageSessionsButton,
                newSessionButton,
                handOffButton,
                closeButton
            ],
            in: .leading
        )
        primaryRow.orientation = .horizontal
        primaryRow.alignment = .centerY
        primaryRow.spacing = 8

        tabRow.orientation = .horizontal
        tabRow.alignment = .centerY
        tabRow.spacing = 8

        // 行そのものは`applyEdgeLayout`が辺ごとに載せ替える。ここで置くのは、
        // どの辺でも変わらない中身のサイズだけ。
        [primaryRow, tabRow, stripStack].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
        }
        toggleWidthConstraint = toggleButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 92)
        pathWidthConstraint = pathLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 260)
        NSLayoutConstraint.activate([
            toggleWidthConstraint,
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 16),
            directoryImage.widthAnchor.constraint(equalToConstant: 14),
            directoryImage.heightAnchor.constraint(equalToConstant: 14),
            pathWidthConstraint
        ])
        for button in [placementButton, manageSessionsButton, newSessionButton, handOffButton, closeButton] {
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 26),
                button.heightAnchor.constraint(equalToConstant: 26)
            ])
        }

        resizeHandle.onDragDelta = { [weak self] delta in self?.onResizeDelta?(delta) }
        updateDirectoryPresentation()
    }

    private func configureStrip() {
        configureIconButton(
            stripToggleButton,
            symbol: "chevron.left",
            accessibilityLabel: "Terminalパネルを開く"
        )
        stripToggleButton.contentTintColor = IntegratedPanelTheme.text
        stripToggleButton.target = self
        stripToggleButton.action = #selector(toggle)
        stripToggleButton.toolTip = "Terminalパネルを開く（⌘J）"
        stripToggleButton.hoverHint = WorkspaceHoverHint(
            "Terminal パネルを開く",
            shortcut: "⌘J",
            detail: "畳んでいるターミナルパネルを展開",
            demo: .drawerToggle
        )

        stripStatusIcon.image = NSImage(
            systemSymbolName: "terminal",
            accessibilityDescription: "Terminal"
        )
        stripStatusIcon.contentTintColor = IntegratedPanelTheme.secondaryText
        stripStatusIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)

        // 畳んだ縦ストリップからは、走っているセッションの存在だけは見えていないと
        // 「隠れているあいだに何が動いているか」がまるごと消える。
        stripBadge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        stripBadge.textColor = IntegratedPanelTheme.accent
        stripBadge.alignment = .center

        configureIconButton(
            stripPlacementButton,
            symbol: "rectangle.bottomthird.inset.filled",
            accessibilityLabel: "Terminalを下に戻す"
        )
        stripPlacementButton.target = self
        stripPlacementButton.action = #selector(togglePlacement)

        stripStack.orientation = .vertical
        stripStack.alignment = .centerX
        stripStack.spacing = 6
        [stripToggleButton, stripStatusIcon, stripBadge, stripPlacementButton]
            .forEach(stripStack.addArrangedSubview)
        NSLayoutConstraint.activate([
            stripToggleButton.widthAnchor.constraint(equalToConstant: 22),
            stripToggleButton.heightAnchor.constraint(equalToConstant: 22),
            stripStatusIcon.widthAnchor.constraint(equalToConstant: 16),
            stripStatusIcon.heightAnchor.constraint(equalToConstant: 16),
            stripPlacementButton.widthAnchor.constraint(equalToConstant: 22),
            stripPlacementButton.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    private func updateDirectoryPresentation() {
        guard isViewLoaded else { return }
        let path = directoryURL?.path(percentEncoded: false) ?? "Finder"
        pathLabel.stringValue = directoryURL?.lastPathComponent.isEmpty == false
            ? directoryURL?.lastPathComponent ?? path
            : path
        pathLabel.toolTip = path
    }

    private func configureBody() {
        themePainter.register(bodyView) { IntegratedPanelTheme.terminalBackground }
        themePainter.register(terminalContainer) { IntegratedPanelTheme.terminalBackground }

        let emptyIcon = NSImageView(image: NSImage(
            systemSymbolName: "terminal",
            accessibilityDescription: "Terminal"
        ) ?? NSImage())
        emptyIcon.contentTintColor = IntegratedPanelTheme.secondaryText
        emptyIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 25, weight: .regular)

        let emptyTitle = NSTextField(labelWithString: "このフォルダでTerminalを開始")
        emptyTitle.font = .systemFont(ofSize: 14, weight: .medium)
        emptyTitle.textColor = IntegratedPanelTheme.text
        let emptyDetail = NSTextField(labelWithString: "閲覧しただけではプロセスを起動しません")
        emptyDetail.font = .systemFont(ofSize: 11, weight: .regular)
        emptyDetail.textColor = IntegratedPanelTheme.secondaryText

        configureStartButton(shellButton, title: "Shell", kind: .shell)
        configureStartButton(codexButton, title: "Codex", kind: .codex)
        configureStartButton(claudeButton, title: "Claude", kind: .claude)
        configureStartButton(agyButton, title: "AGY", kind: .agy)
        // 右辺の狭いパネル（最小280pt）で「〇〇で前回の続き」が複数並んでも
        // 潰れないよう、開始ボタンは2行に分けて積む。
        let topActions = NSStackView(views: [shellButton, codexButton])
        topActions.orientation = .horizontal
        topActions.alignment = .centerY
        topActions.spacing = 8
        let bottomActions = NSStackView(views: [claudeButton, agyButton])
        bottomActions.orientation = .horizontal
        bottomActions.alignment = .centerY
        bottomActions.spacing = 8
        let actions = NSStackView(views: [topActions, bottomActions])
        actions.orientation = .vertical
        actions.alignment = .centerX
        actions.spacing = 6

        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 8
        historyStack.orientation = .vertical
        historyStack.alignment = .leading
        historyStack.spacing = 3
        historyStack.isHidden = true

        [emptyIcon, emptyTitle, emptyDetail, actions, historyStack]
            .forEach(emptyState.addArrangedSubview)

        terminalContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        bodyView.addSubview(terminalContainer)
        terminalContainer.addSubview(emptyState)
        bodyLayoutConstraints = [
            terminalContainer.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            terminalContainer.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            terminalContainer.topAnchor.constraint(equalTo: bodyView.topAnchor),
            terminalContainer.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),
            emptyState.centerXAnchor.constraint(equalTo: terminalContainer.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: terminalContainer.centerYAnchor),
            emptyState.leadingAnchor.constraint(greaterThanOrEqualTo: terminalContainer.leadingAnchor, constant: 20),
            emptyState.trailingAnchor.constraint(lessThanOrEqualTo: terminalContainer.trailingAnchor, constant: -20),
            // 見出しが長くてもここで頭打ち。溢れる前に行の側が後ろを落とす。
            historyStack.widthAnchor.constraint(lessThanOrEqualToConstant: 320)
        ]
    }

    private func configureIconButton(
        _ button: NSButton,
        symbol: String,
        accessibilityLabel: String
    ) {
        button.title = ""
        button.isBordered = false
        button.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: accessibilityLabel
        )
        button.imagePosition = .imageOnly
        button.contentTintColor = IntegratedPanelTheme.secondaryText
        button.toolTip = accessibilityLabel
    }

    private func configureStartButton(
        _ button: NSButton,
        title: String,
        kind: TerminalSessionKind
    ) {
        button.title = title
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.tag = TerminalSessionKind.startable.firstIndex(of: kind) ?? 0
        button.target = self
        button.action = #selector(startSessionFromButton(_:))
    }

    private func updateToggleButton() {
        // 右辺は幅がそのままパネルの厚みなので、ラベルの92ptはパスとタブから
        // 奪うには大きすぎる。矢印は「閉じる向き」を指す。
        let compact = edge == .right
        toggleButton.title = compact ? "" : "TERMINAL"
        toggleWidthConstraint?.constant = compact ? 22 : 92
        pathWidthConstraint?.constant = compact ? 200 : 260
        let symbol: String
        switch (edge, expanded) {
        case (.bottom, true): symbol = "chevron.down"
        case (.bottom, false): symbol = "chevron.up"
        case (.right, true): symbol = "chevron.right"
        case (.right, false): symbol = "chevron.left"
        }
        toggleButton.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: expanded ? "隠す" : "開く"
        )
    }

    private func updatePlacementButtons() {
        let symbol = edge == .bottom
            ? "rectangle.rightthird.inset.filled"
            : "rectangle.bottomthird.inset.filled"
        let label = edge == .bottom ? "Terminalを右に移動（⌘⌥J）" : "Terminalを下に移動（⌘⌥J）"
        placementButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        placementButton.toolTip = label
        stripPlacementButton.toolTip = label
        stripPlacementButton.hoverHint = WorkspaceHoverHint(
            edge == .bottom ? "Terminal を右辺へ移動" : "Terminal を下辺へ移動",
            shortcut: "⌘⌥J",
            detail: "パネルの配置を下辺／右辺で切り替え",
            demo: .drawerEdge
        )
    }

    /// `takesOverMountedElsewhere`は、他のウインドウに出ている中身を取り寄せて
    /// よいときだけtrue（タブや開始ボタンを押した＝意思のあるときだけ）。
    /// フォルダ移動や新しいウインドウの初期表示のような自動の選択がここをtrueに
    /// すると、開いただけで元のウインドウからAIの画面が消える。
    private func reloadSessions(
        prefer preferred: (any ManagedTerminalSession)? = nil,
        takesOverMountedElsewhere: Bool = false
    ) {
        guard isViewLoaded else { return }
        // Every presented session, not just the current folder's — see
        // DrawerSessionTab for why the strip never hides running work.
        visibleSessions = sessionManager.allSessions.filter { sessionManager.isPresented($0) }

        let previousID = activeSession?.id
        var tookOverFromAnotherDrawer = false
        if let preferred, visibleSessions.contains(where: { $0.id == preferred.id }),
           takesOverMountedElsewhere || !isMountedInAnotherDrawer(preferred) {
            tookOverFromAnotherDrawer = isMountedInAnotherDrawer(preferred)
            activeSession = preferred
        } else if let activeSession, visibleSessions.contains(where: { $0.id == activeSession.id }),
                  !isMountedInAnotherDrawer(activeSession) {
            self.activeSession = activeSession
        } else {
            activeSession = automaticSession()
        }
        if takesOverMountedElsewhere, let preferred, activeSession?.id == preferred.id {
            activeChosenByUser = true
        } else if activeSession?.id != previousID {
            activeChosenByUser = false
        }

        let rows = DrawerSessionTabs.rows(
            sources: visibleSessions.map {
                DrawerSessionTabs.Source(
                    id: $0.id,
                    kind: $0.kind,
                    customName: displayName(for: $0),
                    role: sessionManager.role(for: $0),
                    directoryURL: $0.directoryURL,
                    isRunning: $0.isRunning,
                    isAnchored: $0.isAnchored,
                    target: $0.key.target
                )
            },
            currentDirectory: directoryURL,
            activeID: activeSession?.id
        )
        // 「タブを隠す」で隠したまま忘れると、動いているのにどこにも見えない。
        // 隠れて実行中の数をチップで示し、押せば管理パネルから戻せる。
        let hiddenRunningCount = sessionManager.allSessions
            .filter { $0.isRunning && !sessionManager.isPresented($0) }
            .count
        let plan = tabStripPlan(for: rows.count)
        if rows != renderedTabs
            || hiddenRunningCount != renderedHiddenCount
            || plan != renderedPlan {
            rebuildTabStrip(rows: rows, plan: plan, hiddenRunningCount: hiddenRunningCount)
            renderedTabs = rows
            renderedHiddenCount = hiddenRunningCount
            renderedPlan = plan
        }
        sessionTabs.isHidden = visibleSessions.isEmpty && renderedHiddenCount == 0
        // 右辺ではタブが2段目そのもの。増減で段の要否が変わったときだけ組み直す。
        if showsTabRow != (edge == .right && expanded && !visibleSessions.isEmpty) {
            applyEdgeLayout()
        }
        // The folder icon echoes the same cue for the place itself.
        let currentFolderHasLiveSession = directoryURL.map {
            sessionManager.sessions(for: $0).contains(where: \.isRunning)
        } ?? false
        directoryImage.contentTintColor = currentFolderHasLiveSession
            ? IntegratedPanelTheme.accent
            : IntegratedPanelTheme.secondaryText
        closeButton.isEnabled = activeSession != nil
        handOffButton.isEnabled = canHandOffActiveSession
        handOffButton.toolTip = canHandOffActiveSession
            ? "このセッションをTerminal.appでも開く（⌃⌘J）"
            : Self.handOffUnavailableHint
        // tmuxで生きているぶんも数える。アプリを開き直した直後はこちらしか
        // 無く、繋いだ数だけを見せると「実行中0件」になる——動いているAIが
        // 1つも無いように読めてしまう。
        let summary = SessionCountSummary(
            attached: sessionManager.runningCount,
            detached: sessionManager.detachedRunningCount
        )
        manageSessionsButton.toolTip = summary.manageTooltip
        stripBadge.stringValue = summary.badgeText
        stripBadge.isHidden = summary.badgeText.isEmpty
        stripStatusIcon.contentTintColor = summary.isIdle
            ? IntegratedPanelTheme.secondaryText
            : IntegratedPanelTheme.accent
        stripStatusIcon.toolTip = summary.statusTooltip
        newSessionButton.isEnabled = directoryURL != nil
        newSessionButton.toolTip = "現在のFinderフォルダで新しいTerminalセッション"
        codexButton.isEnabled = sessionManager.canStart(.codex)
        codexButton.toolTip = codexButton.isEnabled ? nil : "codexコマンドが見つかりません"
        claudeButton.isEnabled = sessionManager.canStart(.claude)
        claudeButton.toolTip = claudeButton.isEnabled ? nil : "claudeコマンドが見つかりません"
        agyButton.isEnabled = sessionManager.canStart(.agy)
        agyButton.toolTip = agyButton.isEnabled ? nil : "agyコマンドが見つかりません"
        updateStartButtonTitles()
        refreshConversationHistory()
        showActiveTerminal()
        // 取られた側に知らせる。知らせないと、向こうは「まだ自分に出ている」と
        // 信じたまま、タブだけ残った空の区画になる（次に何か変わるまで直らない）。
        if tookOverFromAnotherDrawer {
            NotificationCenter.default.post(
                name: .terminalSessionMountDidMove,
                object: sessionManager
            )
        }
    }

    /// 選んだものが無いとき、自動で出してよい中身。
    ///
    /// 今いるフォルダのものだけ。この経路はフォルダ移動のほか、どこかの端末が
    /// タイトルを書き換えるたび（Claude Codeは作業中ずっと書き換える）にも
    /// 通る。1.42.0まではよその場所のものも拾っていたので、開始の画面を
    /// 見ているあいだに別のウインドウで何かが起きると、無関係なフォルダの端末に
    /// 入れ替わり、そのまま居座っていた。
    ///
    /// セッションのcontentViewは1つしかない。他のウインドウに出ている中身を
    /// 自動で取り上げると、向こうはタブだけ残して空になる。他所に出ている中身を
    /// 取るのはタブを押した（意思のある）ときだけ。
    private func automaticSession() -> (any ManagedTerminalSession)? {
        guard let directoryURL else { return nil }
        return sessionManager.sessions(for: directoryURL).last { !isMountedInAnotherDrawer($0) }
    }

    /// tmux側に生き残りがあるフォルダでは、開始ボタンは新規起動ではなく再接続に
    /// なる（`new-session -A`が同じコマンドで両方を兼ねる）。tmuxも消えた後
    /// （Macの再起動など）でも、ここでAIを動かした記録があれば「前回の続き」
    /// として戻れる。表示だけ実態に合わせる。
    private func updateStartButtonTitles() {
        let buttons: [(NSButton, TerminalSessionKind)] = [
            (shellButton, .shell),
            (codexButton, .codex),
            (claudeButton, .claude),
            (agyButton, .agy)
        ]
        for (button, kind) in buttons {
            let reattaches = directoryURL.map {
                sessionManager.hasDetachedPersistentSession(kind: kind, directoryURL: $0)
            } ?? false
            let resumes = !reattaches && hasResumableConversation(for: kind)
            button.title = reattaches
                ? "\(kind.displayName)に再接続"
                : resumes
                    ? "\(kind.displayName)で前回の続き"
                    : kind.displayName
        }
    }

    /// 会話の実体はclaude・codex・agyのログにあって、台帳はそれを動かした控えに
    /// すぎない。控えは本数で古いものから落ちるし、FinderAIの外で動かした回は
    /// そもそも載らない——読めた履歴があるなら、台帳に無くてもそちらを信じる。
    private func hasResumableConversation(for kind: TerminalSessionKind) -> Bool {
        guard kind.resumesConversations else { return false }
        if historyDigests.values.contains(where: { $0.kind == kind }) { return true }
        return directoryURL.map {
            sessionManager.hasResumableConversation(kind: kind, directoryURL: $0)
        } ?? false
    }

    // MARK: - このフォルダで何をしたか

    /// 押す前に、何の続きなのかを読めるようにする。
    ///
    /// 出どころはclaudeとcodexが自分で書いたログで、FinderAIは何も溜めていない。
    /// 読み直すのはフォルダが変わったときだけ——同じ場所に留まっている間は
    /// ディスクを触らない。codexはフォルダ単位の索引を持たず新しい順に舐めるので、
    /// 読むのは必ず裏でやる。
    private func refreshConversationHistory() {
        guard isViewLoaded else { return }
        guard let directoryURL else {
            historyDirectory = nil
            historyTask?.cancel()
            applyConversationHistory([])
            return
        }
        guard historyDirectory != directoryURL else { return }
        historyDirectory = directoryURL
        historyTask?.cancel()
        // 前のフォルダの履歴を出したまま待たせない。空にしてから取りに行く。
        applyConversationHistory([])
        let target = directoryURL
        let read = conversationHistoryReader
        historyTask = Task { [weak self] in
            let digests = await Task.detached(priority: .utility) {
                read(target)
            }.value
            guard !Task.isCancelled, let self, self.historyDirectory == target else { return }
            self.applyConversationHistory(digests)
        }
    }

    private func applyConversationHistory(_ digests: [ConversationDigest]) {
        historyDigests = Dictionary(digests.map { ($0.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
        // 履歴が増えたときも空へ戻ったときも「前回の続き」の表示を付け直す。
        // 空のときに戻さないと、前のフォルダの「前回の続き」が残る。
        updateStartButtonTitles()
        for view in historyStack.arrangedSubviews {
            historyStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !digests.isEmpty else {
            historyStack.isHidden = true
            return
        }
        historyStack.isHidden = false
        let title = NSTextField(labelWithString: "このフォルダの履歴")
        title.font = .systemFont(ofSize: 10, weight: .semibold)
        title.textColor = IntegratedPanelTheme.secondaryText
        historyStack.addArrangedSubview(title)
        digests.forEach { historyStack.addArrangedSubview(makeHistoryRow($0)) }
    }

    /// 1行は、種類の印・日付・本人が最初に打った一言。押せばその回へ戻る。
    ///
    /// 印を残すのは、claudeとcodexを混ぜて並べているから。どちらで話した回かが
    /// 消えると、続きに戻る相手を間違える。
    private func makeHistoryRow(_ digest: ConversationDigest) -> NSView {
        let button = NSButton()
        button.isBordered = false
        button.alignment = .left
        button.image = NSImage(
            systemSymbolName: digest.kind.symbolName,
            accessibilityDescription: digest.kind.displayName
        )
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .regular)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.contentTintColor = digest.kind.tint

        // 日付と見出しで濃さを変える。日付は目印で、読ませたいのは言葉のほう。
        let title = NSMutableAttributedString(
            string: Self.historyDateFormatter.string(from: digest.modifiedAt) + "  ",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: IntegratedPanelTheme.secondaryText
            ]
        )
        title.append(NSAttributedString(
            string: digest.headline,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: IntegratedPanelTheme.text
            ]
        ))
        button.attributedTitle = title
        // 長い見出しは後ろを落とす。全文はカーソルを置けば読める。
        (button.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        button.identifier = NSUserInterfaceItemIdentifier(digest.sessionID)
        button.toolTip = "\(digest.kind.displayName)：\(digest.headline)"
        button.target = self
        button.action = #selector(resumeConversationFromHistory(_:))
        return button
    }

    /// 履歴の行から、その回へ戻る。
    ///
    /// claudeは`--resume <id>`、codexは`resume <id>`。指した会話がもう無ければ、
    /// 断りを1行出して新しい会話へ落ちる——ボタンの「前回の続き」と同じ作り。
    @objc private func resumeConversationFromHistory(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let digest = historyDigests[id] else { return }
        startSession(kind: digest.kind, resumingConversation: .session(id: digest.sessionID))
    }

    private static let historyDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("Md")
        return formatter
    }()

    /// 幅が変われば詰め方も変わる。パネルの大きさを引きずって変えている
    /// 最中も追いつくよう、レイアウトのたびに見直す（変化が無ければ
    /// `rebuildTabStrip`まで行かずに済む）。
    override func viewDidLayout() {
        super.viewDidLayout()
        guard !renderedTabs.isEmpty || renderedHiddenCount > 0 else { return }
        let plan = tabStripPlan(for: renderedTabs.count)
        guard plan != renderedPlan else { return }
        rebuildTabStrip(
            rows: renderedTabs,
            plan: plan,
            hiddenRunningCount: renderedHiddenCount
        )
        renderedPlan = plan
    }

    /// 帯に使える横幅から、何本をどこまで見せるかを決める。
    ///
    /// 右辺のパネルは細いので段を2つ使う——縦は余っていて、横だけが
    /// 足りない。下辺は横に長いので1段でよい。
    private func tabStripPlan(for tabCount: Int) -> DrawerTabStripPlanner.Plan {
        // 使える幅は、帯にもパネルの現寸にも聞かない。
        //
        // どちらも中身の幅で決まるので、それを基準にすると「入っているから
        // 削らなくてよい」と答え続け、代わりにパネルが横へ膨らんでファイル
        // 一覧を押し潰す。実測では、タブ10本ぶん（148pt×10≒1490pt）に
        // ちょうど一致する幅までパネルが広がっていた——「横がいっぱいに
        // なる」の正体はこれ。
        //
        // 中身に左右されない寸法だけを見る：右辺は使う人が決めた厚み、
        // 下辺はウインドウの幅。
        let panelWidth = edge == .right
            ? preferences.terminalThickness(for: .right)
            : (view.window?.frame.width ?? view.bounds.width)
        if edge == .right {
            // 2段目まるごとがタブ。左右の余白だけ引く。段は1つしか無いので、
            // 稼げるのは幅だけ——ここを2段と偽ると、入らない本数を並べて
            // タブが潰れる。
            return DrawerTabStripPlanner.plan(
                tabCount: tabCount,
                availableWidth: panelWidth - 24,
                rowCount: 1
            )
        }
        // 下辺は1段。パス表示と右端のボタン群のぶんを空けておく。
        return DrawerTabStripPlanner.plan(
            tabCount: tabCount,
            availableWidth: panelWidth - Self.bottomRowReserve,
            rowCount: 1
        )
    }

    /// 下辺のヘッダーで、タブ以外（パス・明るさ・配置・管理・＋・閉じる）が
    /// 使う幅の見積もり。
    private static let bottomRowReserve: CGFloat = 380

    private func rebuildTabStrip(
        rows: [DrawerSessionTab],
        plan: DrawerTabStripPlanner.Plan,
        hiddenRunningCount: Int
    ) {
        sessionTabs.arrangedSubviews.forEach {
            sessionTabs.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        // 並びは「今いる場所を先頭へ」で組み替えてあるので、押された1本は
        // 番号ではなくIDで引く。番号で引くと別のセッションが開く。
        for row in rows.prefix(plan.visibleCount) {
            guard let session = visibleSessions.first(where: { $0.id == row.id }) else { continue }
            sessionTabs.addArrangedSubview(
                makeTabButton(row: row, session: session, plan: plan)
            )
        }
        // 入り切らなかったぶんと、隠したまま動いているぶん。どちらも
        // 「見えていないが在る」なので、1つの数にまとめて一覧へ送る。
        let unseen = plan.overflow + hiddenRunningCount
        if unseen > 0 {
            sessionTabs.addArrangedSubview(makeOverflowChip(
                count: unseen,
                overflow: plan.overflow,
                hidden: hiddenRunningCount
            ))
        }
    }

    private func makeTabButton(
        row: DrawerSessionTab,
        session: any ManagedTerminalSession,
        plan: DrawerTabStripPlanner.Plan
    ) -> NSButton {
        let button = SessionTabButton()
        button.image = NSImage(
            systemSymbolName: row.kind.symbolName,
            accessibilityDescription: row.kind.displayName
        )
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        // 印は1つに絞る。記号の色だけで「動いているか」「今ここか」を言う——
        // 点と記号を別々に置くと、狭いタブでは点が隣との区切りに見えた。
        button.contentTintColor = row.isRunning
            ? (row.belongsToCurrentFolder ? IntegratedPanelTheme.accent : row.kind.tint)
            : IntegratedPanelTheme.secondaryText
        // 文字は「今ここか、よそか」。記号とは役割が違うので色を分ける。
        let titleColor = row.belongsToCurrentFolder || row.isActive
            ? IntegratedPanelTheme.text
            : IntegratedPanelTheme.secondaryText
        let text: String = switch plan.display {
        case .full: row.fullTitle
        case .nameOnly: row.compactTitle
        case .compact: row.shortLabel
        }
        button.attributedTitle = NSAttributedString(
            string: text,
            attributes: [
                .foregroundColor: titleColor,
                .font: NSFont.systemFont(
                    ofSize: 11,
                    weight: row.isActive ? .semibold : .medium
                )
            ]
        )
        button.isBordered = false
        // 左寄せ。点・記号・名前をひと続きに見せ、名前の頭が縦に揃うので
        // 並んだタブを目で流して探せる。
        button.alignment = .left
        if let cell = button.cell as? NSButtonCell {
            cell.imageDimsWhenDisabled = false
        }
        button.identifier = NSUserInterfaceItemIdentifier(row.id.uuidString)
        button.target = self
        button.action = #selector(selectSession(_:))
        button.menu = sessionContextMenu(for: session)
        button.isActiveTab = row.isActive
        button.toolTip = row.tooltip
        button.hoverHint = WorkspaceHoverHint(
            row.compactTitle,
            detail: "\(row.tooltip) — クリックで切替・右クリックで操作"
        )
        button.translatesAutoresizingMaskIntoConstraints = false
        // 必須にしない。必須だと「この幅でなければならない」がパネルの
        // 最小幅になり、タブが増えるほどパネルが横へ育ってファイル一覧を
        // 押し潰す。譲れる優先度にしておけば、詰め方が追いつくまでの
        // 短い間はタブが縮むだけで済む。
        let width = button.widthAnchor.constraint(equalToConstant: plan.display.width)
        width.priority = .defaultHigh
        width.isActive = true
        button.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return button
    }

    private func makeOverflowChip(count: Int, overflow: Int, hidden: Int) -> NSButton {
        let chip = SessionTabButton()
        chip.title = "＋\(count)"
        chip.font = .systemFont(ofSize: 11, weight: .semibold)
        chip.contentTintColor = IntegratedPanelTheme.secondaryText
        chip.isBordered = false
        chip.target = self
        chip.action = #selector(showHiddenSessions)
        var reasons: [String] = []
        if overflow > 0 { reasons.append("帯に入り切らないぶん\(overflow)件") }
        if hidden > 0 { reasons.append("隠して実行中\(hidden)件") }
        chip.toolTip = reasons.joined(separator: "・") + " — 押すと一覧（⌘⇧T）で選べます"
        chip.hoverHint = WorkspaceHoverHint(
            "隠れているセッション（+\(count)）",
            shortcut: "⌘⇧T",
            detail: reasons.joined(separator: "・") + " — クリックで管理一覧を開く",
            demo: .sessions
        )
        chip.translatesAutoresizingMaskIntoConstraints = false
        let width = chip.widthAnchor.constraint(
            equalToConstant: DrawerTabStripPlanner.overflowChipWidth
        )
        width.priority = .defaultHigh
        width.isActive = true
        chip.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return chip
    }

    /// このドロワー以外（別ウインドウのドロワー）にセッションの中身が
    /// 出ているか。contentViewは1つしかなく、こちらが取れば向こうから消える。
    private func isMountedInAnotherDrawer(_ session: any ManagedTerminalSession) -> Bool {
        guard let superview = session.contentView.superview else { return false }
        return superview !== terminalContainer
    }

    /// Re-adding a terminal view forces SwiftTerm to re-lay-out and reflow its
    /// buffer, so the mounted view is left alone when the active session has not
    /// actually changed — every folder change reaches this path.
    private func showActiveTerminal() {
        // IDの一致だけで早退してはいけない。別ウインドウが同じセッションを
        // マウントすると、ビューはこちらから黙って消える——「もう出ている」と
        // 信じたままだと、タブは見えるのに中身が空で、押しても何も起きない。
        // 実際にこの区画へ載っているときだけ何もしない。
        if mountedSessionID == activeSession?.id,
           let mounted = activeSession?.contentView,
           mounted.superview === terminalContainer {
            return
        }

        for subview in terminalContainer.subviews where subview !== emptyState {
            subview.removeFromSuperview()
        }
        guard let session = activeSession else {
            mountedSessionID = nil
            emptyState.isHidden = false
            return
        }
        emptyState.isHidden = true
        let terminal = session.contentView
        terminal.translatesAutoresizingMaskIntoConstraints = false
        terminal.appearance = nil
        terminalContainer.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: terminalContainer.leadingAnchor, constant: 8),
            terminal.trailingAnchor.constraint(equalTo: terminalContainer.trailingAnchor, constant: -8),
            terminal.topAnchor.constraint(equalTo: terminalContainer.topAnchor, constant: 6),
            terminal.bottomAnchor.constraint(equalTo: terminalContainer.bottomAnchor, constant: -6)
        ])
        (terminal as? LoggingTerminalView)?.resolveThemeColors()
        mountedSessionID = session.id
    }

    /// タブが名乗る名前。付けた名前が無いsshは、サイドバーの登録名を名乗る
    /// （登録名を変えればタブも変わる）。
    private func displayName(for session: any ManagedTerminalSession) -> String? {
        if let custom = sessionManager.customName(for: session) { return custom }
        guard session.kind == .ssh, let target = session.key.target else { return nil }
        return preferences.networkPlaces.servers.first { $0.address == target }?.name
    }

    /// その宛先へのsshが動いているか。サイドバーの丸の塗りになる。
    func hasRunningServerSession(target: String) -> Bool {
        sessionManager.serverSession(target: target)?.isRunning == true
    }

    /// サイドバーのサーバーの行から。フォルダとは関係なく、宛先ごとに1本。
    ///
    /// まだ開いていなければ、先に繋ぐ先を見極める（ふだんの住所に届かなければ
    /// Tailscaleへ回り込む）。開いていればそのタブへ移るだけで、当たり直さない。
    func startServerSession(_ place: NetworkPlace) {
        guard place.kind == .server else { return }
        if sessionManager.serverSession(target: place.address) != nil {
            openServerSession(place, routeHost: nil)
            return
        }
        NetworkPlaceConnector.shared.sshRoute(for: place) { [weak self] routeHost in
            self?.openServerSession(place, routeHost: routeHost)
        }
    }

    private func openServerSession(_ place: NetworkPlace, routeHost: String?) {
        do {
            let session = try sessionManager.openServerSession(target: place.address, routeHost: routeHost)
            reloadSessions(prefer: session, takesOverMountedElsewhere: true)
            if !expanded { onToggle?() }
            view.window?.makeFirstResponder(session.contentView)
        } catch {
            presentError(title: "「\(place.name)」に接続できません", message: error.localizedDescription)
        }
    }

    private func startSession(kind: TerminalSessionKind, resumingConversation: ConversationResume? = nil) {
        guard let directoryURL else { return }
        do {
            let session = try sessionManager.create(
                kind: kind,
                directoryURL: directoryURL,
                resumingConversation: resumingConversation
            )
            reloadSessions(prefer: session, takesOverMountedElsewhere: true)
            if !expanded { onToggle?() }
            view.window?.makeFirstResponder(session.contentView)
        } catch {
            presentError(title: "セッションを開始できません", message: error.localizedDescription)
        }
    }

    @objc private func toggle() {
        onToggle?()
    }

    @objc private func showHiddenSessions() {
        onManageSessions?()
    }

    /// 帯の並びで前後のセッションへ移る。
    ///
    /// 帯に入り切らず数へ送られたぶんも並びには居るので、押せる的が
    /// 無くてもここから辿り着ける。
    /// - Returns: 実際に移ったか。移れなかった鍵は握り潰さず、他へ渡す。
    @discardableResult
    func selectAdjacentSession(offset: Int) -> Bool {
        guard let next = DrawerSessionTabs.adjacentID(
            in: renderedTabs.map(\.id),
            from: activeSession?.id,
            offset: offset
        ), let session = visibleSessions.first(where: { $0.id == next }) else { return false }
        activeSession = session
        reloadSessions(prefer: session, takesOverMountedElsewhere: true)
        if !expanded { onToggle?() }
        view.window?.makeFirstResponder(session.contentView)
        return true
    }

    @objc private func togglePlacement() {
        onTogglePlacement?()
    }

    @objc private func showNewSessionMenu() {
        let menu = NSMenu(title: "新しいTerminalセッション")
        for (index, kind) in TerminalSessionKind.startable.enumerated() {
            // ボタン側が「前回の続き」になっているときだけ、こちらが新規だと
            // 明示する。同じ名前で挙動が違う2つの入り口を作らない。
            let resumes = hasResumableConversation(for: kind)
            let item = NSMenuItem(
                title: resumes ? "\(kind.displayName)（新規の会話）" : kind.displayName,
                action: #selector(startSessionFromMenu(_:)),
                keyEquivalent: ""
            )
            item.tag = index
            item.target = self
            item.isEnabled = sessionManager.canStart(kind)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: newSessionButton.bounds.maxY + 2), in: newSessionButton)
    }

    /// ＋メニューは常に新規。ボタン側が「前回の続き」を担うので、まっさらに
    /// 始め直す道はこちらに残す。
    @objc private func startSessionFromMenu(_ sender: NSMenuItem) {
        guard TerminalSessionKind.startable.indices.contains(sender.tag) else { return }
        startSession(kind: TerminalSessionKind.startable[sender.tag])
    }

    @objc private func startSessionFromButton(_ sender: NSButton) {
        guard TerminalSessionKind.startable.indices.contains(sender.tag) else { return }
        let kind = TerminalSessionKind.startable[sender.tag]
        let resumes = hasResumableConversation(for: kind)
        startSession(kind: kind, resumingConversation: resumes ? .latest : nil)
    }

    @objc private func selectSession(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let id = UUID(uuidString: raw),
              let session = visibleSessions.first(where: { $0.id == id }) else { return }
        activeSession = session
        reloadSessions(prefer: session, takesOverMountedElsewhere: true)
        // タブは畳んでいても見えている。押したのに中身が隠れたままでは
        // 「開けない」ので、startSessionと同じく本体も開く。
        if !expanded { onToggle?() }
        view.window?.makeFirstResponder(session.contentView)
        // ダブルクリックはブラウザもそのセッションの現在地へ連れて行く。
        // clickCountはマウスイベントにしか意味がない: Accessibility経由の
        // AXPressでは直前のキーイベントが残っていて偽の2を返し、押しただけで
        // ブラウザが飛ぶ（実測）。
        // sshの現在地は相手のサーバーの上で、手元のブラウザでは開けない。
        if session.kind != .ssh,
           let event = NSApp.currentEvent,
           event.type == .leftMouseUp || event.type == .leftMouseDown,
           event.clickCount == 2 {
            onOpenDirectory?(currentLocationURL(of: session))
        }
    }

    /// The place a session is *actually* at. A shell may have been `cd`-ed by
    /// hand, so the kernel's answer beats the registered folder; other kinds
    /// fall back to where they were started.
    private func currentLocationURL(of session: any ManagedTerminalSession) -> URL {
        if let live = session as? TerminalSession,
           let cwd = live.shellWorkingDirectoryPath {
            return URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        }
        return session.directoryURL
    }

    @objc private func toggleAnchorFromMenu(_ sender: NSMenuItem) {
        guard let session = session(from: sender) else { return }
        session.isAnchored.toggle()
        reloadSessions()
    }

    private func sessionContextMenu(
        for session: any ManagedTerminalSession
    ) -> NSMenu {
        let menu = NSMenu(title: session.kind.displayName)
        let id = session.id.uuidString
        func item(_ title: String, action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            return item
        }
        // AIセッションはそもそも追従しない（cdを送れない）ので、固定トグルは
        // プレーンシェルにだけ出す。
        if session.kind == .shell {
            let follow = item(
                "フォルダ移動に追従（cd）",
                action: #selector(toggleAnchorFromMenu(_:))
            )
            follow.state = session.isAnchored ? .off : .on
            menu.addItem(follow)
        }
        if session.kind != .ssh {
            menu.addItem(item(
                "このセッションの場所をブラウザで表示",
                action: #selector(openSessionDirectoryFromMenu(_:))
            ))
        }
        // yokome（Claude Code の mod）の要約を、端末の外の小窓で見る。
        if Self.yokomeFocus(of: session) != nil {
            menu.addItem(item(
                "横目の窓に出す",
                action: #selector(showYokomeFromMenu(_:))
            ))
        }
        // Claudeが開いたアーティファクトや確認画面の窓。振り分けはweb-shiteiが
        // していて、入っていなければ項目ごと出さない。
        if canBringBrowserWindow(of: session) {
            menu.addItem(item(
                "Webブラウザのウインドウを前に出す",
                action: #selector(bringBrowserWindowFromMenu(_:))
            ))
        }
        // 外の窓でも同じ画面を見たい・打ちたいとき。tmuxの上で動いている
        // セッションだけ。押せない理由はツールチップに書く（validateMenuItem）。
        let handOff = item(
            "Terminal.appでも開く",
            action: #selector(handOffSessionFromMenu(_:))
        )
        handOff.toolTip = session.persistence == nil ? Self.handOffUnavailableHint : nil
        menu.addItem(handOff)
        // 名前は⌘⇧Tの管理パネルでも付けられるが、名乗らせたくなるのは
        // タブが並んで見分けが付かないこの場所。
        menu.addItem(item(
            session.kind == .claude ? "名前と役割…" : "名前を付ける…",
            action: #selector(renameSessionFromMenu(_:))
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            "タブを隠す（実行は継続）",
            action: #selector(hideSessionFromMenu(_:))
        ))
        menu.addItem(item(
            "現在の表示を記録として保存…",
            action: #selector(saveTranscriptFromMenu(_:))
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            "すべてのセッションを管理…",
            action: #selector(manageSessionsFromMenu(_:))
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            "セッションを閉じる／終了…",
            action: #selector(terminateSessionFromMenu(_:))
        ))
        return menu
    }

    private func session(from menuItem: NSMenuItem) -> (any ManagedTerminalSession)? {
        guard let text = menuItem.representedObject as? String,
              let id = UUID(uuidString: text) else { return nil }
        return sessionManager.allSessions.first { $0.id == id }
    }

    /// 名前と役割は同じ紙で決める。「このタブは誰で、何をする人か」は
    /// ひと続きの話で、別々のダイアログに分けるほうが不自然。
    @objc private func renameSessionFromMenu(_ sender: NSMenuItem) {
        guard let session = session(from: sender), let window = view.window else { return }
        let supportsRole = session.kind == .claude

        let nameField = NSTextField(string: sessionManager.customName(for: session) ?? "")
        nameField.placeholderString = session.kind.displayName

        let roleField = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 68))
        roleField.string = sessionManager.role(for: session) ?? ""
        roleField.font = .systemFont(ofSize: 12)
        roleField.isRichText = false
        roleField.textContainerInset = NSSize(width: 4, height: 4)
        let roleScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 68))
        roleScroll.documentView = roleField
        roleScroll.hasVerticalScroller = true
        roleScroll.borderType = .bezelBorder

        let nameCaption = NSTextField(labelWithString: "名前（空欄で種類名に戻す）")
        let roleCaption = NSTextField(
            labelWithString: "役割（次に開始したときから効きます）"
        )
        for caption in [nameCaption, roleCaption] {
            caption.font = .systemFont(ofSize: 11)
            caption.textColor = .secondaryLabelColor
        }

        let stack = NSStackView(views: supportsRole
            ? [nameCaption, nameField, roleCaption, roleScroll]
            : [nameCaption, nameField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setCustomSpacing(12, after: nameField)
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: supportsRole ? 140 : 46)
        nameField.widthAnchor.constraint(equalToConstant: 320).isActive = true
        roleScroll.widthAnchor.constraint(equalToConstant: 320).isActive = true
        roleScroll.heightAnchor.constraint(equalToConstant: 68).isActive = true

        let alert = NSAlert()
        alert.messageText = "セッションの名前と役割"
        alert.informativeText = supportsRole
            ? "役割はこのフォルダのClaudeに残り、次に開始したときのシステムプロンプトへ足されます。走っている最中に変えても、そのセッションの振る舞いは変わりません。"
            : "\(session.kind.displayName)には役割を渡す口が無いので、名前だけ決められます。"
        alert.accessoryView = stack
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "キャンセル")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.sessionManager.renameSession(session, to: nameField.stringValue)
            if supportsRole {
                self.sessionManager.setRole(for: session, to: roleField.string)
            }
        }
    }

    @objc private func hideSessionFromMenu(_ sender: NSMenuItem) {
        guard let session = session(from: sender) else { return }
        sessionManager.hideFromTabs(session)
    }

    @objc private func openSessionDirectoryFromMenu(_ sender: NSMenuItem) {
        guard let session = session(from: sender) else { return }
        onOpenDirectory?(currentLocationURL(of: session))
    }

    // MARK: - Terminal.appへの受け渡し

    static let handOffUnavailableHint =
        "tmuxで動いているセッションだけTerminal.appに出せます（設定 ⌘, →「セッションを永続化（tmux）」）"

    var canHandOffActiveSession: Bool { activeSession?.persistence != nil }

    /// いま見ているセッションをTerminal.appの窓にも出す（⌃⌘J、ヘッダーのボタン）。
    ///
    /// FinderAI側は手を離さない。同じtmuxセッションにもう1本クライアントが付く
    /// だけなので、どちらから打っても同じ画面が両方に映る。
    func handOffActiveSession() {
        guard let session = activeSession else {
            presentHandOffFailure(
                title: "外に出すセッションがありません",
                detail: "先にセッションを開くか、タブを選んでください。"
            )
            return
        }
        handOff(session)
    }

    @objc private func handOffActiveSessionFromButton() {
        handOffActiveSession()
    }

    @objc private func handOffSessionFromMenu(_ sender: NSMenuItem) {
        guard let session = session(from: sender) else { return }
        handOff(session)
    }

    private func handOff(_ session: any ManagedTerminalSession) {
        let title = session.kind == .ssh
            ? "SSH — \(displayName(for: session) ?? session.key.target ?? "")"
            : [
                sessionManager.customName(for: session) ?? session.kind.displayName,
                session.directoryURL.lastPathComponent
            ].joined(separator: " — ")
        do {
            try TerminalHandoffLauncher().open(
                persistence: session.persistence,
                directoryURL: session.directoryURL,
                title: title
            )
        } catch {
            presentHandOffFailure(
                title: error.localizedDescription,
                detail: (error as? LocalizedError)?.recoverySuggestion ?? ""
            )
        }
    }

    private func presentHandOffFailure(title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .informational
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - Webブラウザのウインドウ（web-shitei）

    /// 横目の窓が、いま選んでいる Claude のタブの写しを探す手がかり。
    /// Claude 以外のタブ（Shell・Codex…）では nil。
    var yokomeFocus: YokomeFocus? {
        activeSession.flatMap(Self.yokomeFocus(of:))
    }

    static func yokomeFocus(of session: any ManagedTerminalSession) -> YokomeFocus? {
        guard session.kind == .claude else { return nil }
        return YokomeFocus(
            directoryPath: session.directoryURL.path,
            tmuxSessionName: session.persistence?.sessionName
        )
    }

    @objc private func showYokomeFromMenu(_ sender: NSMenuItem) {
        guard let session = session(from: sender),
              let focus = Self.yokomeFocus(of: session) else { return }
        NotificationCenter.default.post(
            name: .yokomeWindowRequested,
            object: self,
            userInfo: ["focus": focus]
        )
    }

    /// Claudeのセッションだけ。web-shiteiが振り分けるのはClaude Codeが開くページで、
    /// シェルやCodexから開いたページは振り分けの外にある。
    private func canBringBrowserWindow(of session: any ManagedTerminalSession) -> Bool {
        session.kind == .claude && BrowserWindowLauncher().isAvailable
    }

    var canBringBrowserWindowOfActiveSession: Bool {
        guard let session = activeSession else { return false }
        return canBringBrowserWindow(of: session)
    }

    /// ⌃⌘B。いま見ているClaudeのセッションが開いたページのウインドウを前に出す。
    func bringBrowserWindowOfActiveSession() {
        guard let session = activeSession, session.kind == .claude else {
            presentHandOffFailure(
                title: "Claudeのセッションを選んでください",
                detail: "Webブラウザのウインドウはプロジェクトごとにあり、Claudeのセッションから引きます。"
            )
            return
        }
        bringBrowserWindow(of: session)
    }

    @objc private func bringBrowserWindowFromMenu(_ sender: NSMenuItem) {
        guard let session = session(from: sender) else { return }
        bringBrowserWindow(of: session)
    }

    /// うまくいけばブラウザが前に出るだけで、FinderAIは何も言わない。
    private func bringBrowserWindow(of session: any ManagedTerminalSession) {
        let directoryURL = session.directoryURL
        Task { [weak self] in
            do {
                try await BrowserWindowLauncher().bringToFront(directoryURL: directoryURL)
            } catch {
                let error = error as? LocalizedError
                self?.presentHandOffFailure(
                    title: error?.errorDescription ?? "Webブラウザのウインドウを前に出せませんでした。",
                    detail: error?.recoverySuggestion ?? ""
                )
            }
        }
    }

    @objc private func saveTranscriptFromMenu(_ sender: NSMenuItem) {
        guard let session = session(from: sender) else { return }
        SessionTranscriptExporter.present(for: session, attachedTo: view.window)
    }

    @objc private func manageSessions() {
        onManageSessions?()
    }

    @objc private func manageSessionsFromMenu(_ sender: NSMenuItem) {
        onManageSessions?()
    }

    @objc private func terminateSessionFromMenu(_ sender: NSMenuItem) {
        guard let session = session(from: sender) else { return }
        confirmTermination(of: session)
    }

    @objc private func closeSession() {
        guard let session = activeSession else { return }
        confirmTermination(of: session)
    }

    private func confirmTermination(of session: any ManagedTerminalSession) {
        guard session.isRunning else {
            permanentlyRemoveSession(session, archiveTranscript: true)
            return
        }
        let alert = NSAlert()
        alert.messageText = "実行中の\(session.kind.displayName)をどうしますか？"
        alert.informativeText = session.persistence != nil
            ? "タブだけ隠せばtmuxを保持して後から戻せます。完全終了はtmux側も削除します。"
            : "タブだけ隠せばFinderAI内で実行を続け、セッションセンターから戻せます。"
        let archiveCheckbox = NSButton(
            checkboxWithTitle: "完全終了前に現在の表示を回復用ログへ保存",
            target: nil,
            action: nil
        )
        archiveCheckbox.state = .on
        alert.accessoryView = archiveCheckbox
        // Safe continuation is first/default. Pressing Return can never kill a
        // session; permanent termination requires clicking the second button.
        alert.addButton(withTitle: "実行を続けてタブを隠す")
        alert.addButton(withTitle: "完全に終了")
        alert.addButton(withTitle: "キャンセル")
        let handleResponse: @MainActor (NSApplication.ModalResponse) -> Void = {
            [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                self.hideSession(session)
            case .alertSecondButtonReturn:
                self.permanentlyRemoveSession(
                    session,
                    archiveTranscript: archiveCheckbox.state == .on
                )
            default:
                break
            }
        }
        guard let window = view.window else {
            handleResponse(alert.runModal())
            return
        }
        alert.beginSheetModal(for: window, completionHandler: handleResponse)
    }

    private func hideSession(_ session: any ManagedTerminalSession) {
        sessionManager.hideFromTabs(session)
        if activeSession?.id == session.id { activeSession = nil }
        reloadSessions()
    }

    private func permanentlyRemoveSession(
        _ session: any ManagedTerminalSession,
        archiveTranscript: Bool
    ) {
        if archiveTranscript {
            do {
                _ = try SessionTranscriptExporter.archiveBeforeTermination(session)
            } catch {
                presentError(
                    title: "終了を中止しました",
                    message: "回復用のTerminal記録を保存できませんでした。\n\(error.localizedDescription)"
                )
                return
            }
        }
        removeSession(session)
    }

    private func removeSession(_ session: any ManagedTerminalSession) {
        sessionManager.remove(session)
        if activeSession?.id == session.id { activeSession = nil }
        reloadSessions()
    }

    private func presentError(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

extension DrawerContentViewController: NSMenuItemValidation {
    /// 右クリックの「Terminal.appでも開く」だけ、繋げないセッションでは押せなくする。
    /// 他の項目はこれまで通り常に押せる。
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(handOffSessionFromMenu(_:)) else { return true }
        return session(from: menuItem)?.persistence != nil
    }
}
