import AppKit
import FinderAICore

@MainActor
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate {
    /// The pane commands act on. Menu items reach the window controller through
    /// the responder chain and are forwarded here, so "the browser" has to mean
    /// the one the user last touched, not always the left one.
    var browser: WorkspaceBrowserViewController { activePane }

    private let leftPane: WorkspaceBrowserViewController
    private var rightPane: WorkspaceBrowserViewController?
    private var activePane: WorkspaceBrowserViewController
    private let paneSplit = NSSplitView()
    private var splitEnabled = false
    private let terminal: DrawerContentViewController
    /// 下辺なら高さ、右辺なら幅。辺が変わるたびに別のアンカーで作り直す。
    private var terminalSizeConstraint: NSLayoutConstraint!
    private var edgeConstraints: [NSLayoutConstraint] = []
    private var terminalEdge: TerminalPanelEdge = .bottom
    private var terminalExpanded = false
    private var requestedTerminalThickness: CGFloat = 300
    private var positioned = false
    private let preferences: WorkspacePreferences
    private let sessionManager: any TerminalSessionManaging
    private let themePainter = ThemedLayerPainter()
    /// ウインドウ上端と左端の色の帯。面の色だけでは弱いときの、もう一段の手掛かり。
    /// カスケード配置で重なった窓でも上縁・左縁が覗くので、L字に置くと一目で識別できる。
    /// 色なしのときは高さ・幅とも0にして、いまの見た目を一切崩さない。
    private let tintBar = NSView()
    private var tintBarHeight: NSLayoutConstraint!
    private let tintLeftBar = NSView()
    private var tintLeftBarWidth: NSLayoutConstraint!
    /// タイトルバー右端に出すカラーピル。背景を濁さずウインドウの色と継承元を一目で示し、クリックで色変更もできる。
    private let tintBadgeAccessory = NSTitlebarAccessoryViewController()
    private let tintBadgePill = HoverActionButton()
    private let tintBadgeLabel = NSTextField(labelWithString: "")
    private var rootController: NSViewController!
    private nonisolated(unsafe) var folderColorObserver: (any NSObjectProtocol)?

    /// このウインドウの通し番号。閉じても詰め直さないので、セッション中ずっと
    /// 同じ番号を指す——並び替えで動く番号は覚えられない。
    let serial: Int

    var onClose: (() -> Void)?
    var onManageTerminalSessions: (() -> Void)? {
        didSet { terminal.onManageSessions = onManageTerminalSessions }
    }
    /// どのペインであれフォルダが変わったら呼ばれる。コーディネータが復元用
    /// スナップショットを撮り直すためのフックで、UIの追従とは独立。
    var onDirectoryChanged: (() -> Void)?
    /// どちらかのペインで選んでいる項目が変わったかもしれないとき。
    var onSelectionChanged: (() -> Void)?
    private let restoresFrame: Bool

    init(
        sessionManager: any TerminalSessionManaging,
        initialDirectory: URL,
        preferences: WorkspacePreferences = WorkspacePreferences(),
        restoresFrame: Bool = true,
        serial: Int = 0
    ) {
        self.serial = serial
        self.preferences = preferences
        self.restoresFrame = restoresFrame
        self.sessionManager = sessionManager
        leftPane = WorkspaceBrowserViewController(
            initialDirectory: initialDirectory,
            preferences: preferences
        )
        activePane = leftPane
        terminal = DrawerContentViewController(
            sessionManager: sessionManager,
            preferences: preferences
        )
        let rootController = NSViewController()
        let root = ThemedRootView()
        // ウインドウ全体はファイル一覧に合わせる。ここは一覧とターミナルの
        // すき間で、どちらつかずの明るさだと境目だけ浮く。
        root.appearance = preferences.browserAppearance.nsAppearance
        themePainter.appearance = root.appearance
        rootController.view = root

        let window = TerminalWheelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = initialDirectory.lastPathComponent.isEmpty
            ? "FinderAI"
            : initialDirectory.lastPathComponent
        window.subtitle = "FinderAI"
        window.titlebarSeparatorStyle = .shadow
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 820, height: 520)
        window.collectionBehavior = [.fullScreenPrimary]
        // `.preferred` forces every new window to merge into the existing one as a
        // tab: ⌘N produced a second tab at the identical frame, not a window.
        // `.automatic` follows the user's "Prefer tabs" setting, whose default is
        // full screen only — so ⌘N gives a real window, and anyone who wants tabs
        // still gets them.
        window.tabbingMode = .automatic
        window.tabbingIdentifier = "FinderAIWorkspace"
        window.contentViewController = rootController
        super.init(window: window)
        // 塗りの控えはsuper.initの後で。それより前は自分を触れない。
        root.onAppearanceChanged = { [weak self] in
            self?.themePainter.repaint()
            self?.applyTitlebarTint()
        }
        themePainter.register(root, role: .frame) { IntegratedPanelTheme.background }
        // タイトルバーの素材と文字色を中身に合わせる。掛けないと、暗い中身の上に
        // 明るいタイトルバーが乗ったままになる。
        window.appearance = preferences.browserAppearance.nsAppearance
        window.delegate = self
        installTitlebarTintBadge(in: window)

        rootController.addChild(leftPane)
        rootController.addChild(terminal)
        self.rootController = rootController

        // The panes live in a split view even when there is only one, so turning
        // the second on is adding a subview rather than rebuilding the window.
        paneSplit.isVertical = true
        paneSplit.dividerStyle = .thin
        paneSplit.addArrangedSubview(leftPane.view)
        paneSplit.delegate = self

        [paneSplit, terminal.view, tintBar, tintLeftBar].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview($0)
        }
        tintBar.wantsLayer = true
        tintBarHeight = tintBar.heightAnchor.constraint(equalToConstant: 0)
        tintLeftBar.wantsLayer = true
        tintLeftBarWidth = tintLeftBar.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            tintBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tintBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tintBar.topAnchor.constraint(equalTo: root.topAnchor),
            tintBarHeight,
            tintLeftBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tintLeftBar.topAnchor.constraint(equalTo: tintBar.bottomAnchor),
            tintLeftBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            tintLeftBarWidth
        ])
        terminalEdge = preferences.terminalEdge
        requestedTerminalThickness = preferences.terminalThickness(for: terminalEdge)
        terminalExpanded = preferences.terminalExpanded
        // 辺はドロワーの内部レイアウトも決めるので、開閉より先に伝える。
        terminal.setEdge(terminalEdge)
        terminal.setDirectory(initialDirectory)
        terminal.setExpanded(terminalExpanded)
        installEdgeLayout()

        wire(leftPane)
        terminal.onToggle = { [weak self] in self?.toggleTerminal() }
        terminal.onResizeDelta = { [weak self] delta in self?.resizeTerminal(by: delta) }
        terminal.onTogglePlacement = { [weak self] in self?.toggleTerminalEdge() }
        terminal.onCycleSnap = { [weak self] in self?.cycleTerminalSize() }
        terminal.onOpenDirectory = { [weak self] url in
            self?.activePane.navigate(to: url)
        }
        window.setContentSize(NSSize(width: 1180, height: 760))
        updateWindowMinimumSize()

        if preferences.splitEnabled { setSplitEnabled(true) }
        folderColorObserver = NotificationCenter.default.addObserver(
            forName: .workspaceFolderColorDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshInheritedTint() }
        }
        refreshInheritedTint(notifyCoordinator: false)
    }

    deinit {
        if let folderColorObserver {
            NotificationCenter.default.removeObserver(folderColorObserver)
        }
    }

    /// A pane reports its folder and its focus; the terminal and the title follow
    /// whichever pane the user is actually in.
    private func wire(_ pane: WorkspaceBrowserViewController) {
        pane.onDirectoryChange = { [weak self, weak pane] url in
            guard let self, let pane else { return }
            self.onDirectoryChanged?()
            guard pane === self.activePane else { return }
            self.terminal.setDirectory(url)
            self.window?.representedURL = url
            self.refreshInheritedTint()
        }
        pane.onSelectionChange = { [weak self] in self?.onSelectionChanged?() }
        pane.onToggleTerminal = { [weak self] in self?.toggleTerminal() }
        // サイドバーのサーバーは、この窓のTerminalでsshを開く。
        pane.onOpenServer = { [weak self] place in self?.terminal.startServerSession(place) }
        pane.hasOpenServerSession = { [weak self] target in
            self?.terminal.hasRunningServerSession(target: target) ?? false
        }
        // 色はペインではなく窓の持ちもの。どちらのペインのボタンから選んでも
        // 窓ぜんぶに掛かる。
        pane.onSelectTint = { [weak self] tint in self?.setTint(tint) }
        pane.onSuppressInheritedTint = { [weak self] in self?.setTintSuppressed() }
        pane.onBecameActive = { [weak self, weak pane] in
            guard let self, let pane, pane !== self.activePane else { return }
            self.activePane = pane
            self.terminal.setDirectory(pane.currentDirectory)
            self.window?.representedURL = pane.currentDirectory
            self.updatePaneHighlight()
            self.refreshInheritedTint()
            // 名前はコーディネータが決める（同名フォルダが重なったときだけ
            // 親を添える）。ここで直に書くと、その気配りを飛ばした名前が
            // 一瞬出てから上書きされる。
            self.onDirectoryChanged?()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 明るさを選び直したときに、この1枚ぶんを掛け替える。
    func applyAppearance() {
        let wanted = preferences.browserAppearance.nsAppearance
        window?.appearance = wanted
        window?.contentViewController?.view.appearance = wanted
        themePainter.appearance = wanted
        themePainter.repaint()
        leftPane.applyAppearance()
        rightPane?.applyAppearance()
        terminal.applyAppearance()
        // 明るさが変われば混ぜる先の地も変わる。タイトルバーだけは
        // 塗る控えの外に居るので、ここで一緒に塗り直す。
        applyTitlebarTint()
    }

    /// ウインドウのグループ（名前付きまたは色グループ）に関するメニュー項目を
    /// ツールバー／タイトルバーの色メニューへ差し込むプロバイダ。
    var windowGroupMenuItemsProvider: (() -> [NSMenuItem])? {
        didSet {
            leftPane.windowGroupMenuItemsProvider = windowGroupMenuItemsProvider
            rightPane?.windowGroupMenuItemsProvider = windowGroupMenuItemsProvider
        }
    }

    /// このウインドウに付けたグループ名（例：「査読」「研究」）。未設定は `nil`。
    private(set) var windowGroupName: String?

    /// 名前付きグループ・自動色グループ・未分類を統合したこのウインドウのグループ識別子。
    var windowGroupKey: WorkspaceWindowGroupKey {
        WorkspaceWindowGroupKey.resolve(groupName: windowGroupName, tint: tint)
    }

    /// ウインドウのグループ名が変わったときにコーディネータへ知らせる。
    var onWindowGroupChanged: (() -> Void)?

    /// ウインドウのグループ名を設定／解除する。タイトルバーバッジと一覧へ即時反映する。
    func setWindowGroupName(_ name: String?, notifyCoordinator: Bool = true) {
        let normalized = WorkspaceWindowGroupKey.normalizedName(name)
        guard windowGroupName != normalized else { return }
        windowGroupName = normalized
        applyTitlebarTint()
        if notifyCoordinator {
            onWindowGroupChanged?()
        }
    }

    /// ユーザーが明示的に選んだウインドウの色。スナップショットへ保存する対象。
    private(set) var manualTint: WorkspaceWindowTint?
    /// 親フォルダからの自動継承をこの窓だけ無効化しているか。
    private var suppressesInheritedTint = false
    /// 現在フォルダまたは祖先フォルダ／グループから自動継承された色。
    private(set) var inheritedFolderColor: WorkspaceInheritedFolderColor?

    /// このウインドウに実際に適用されている目印の色。手動指定があればそちらを優先し、
    /// 無ければ親フォルダ（またはグループ）の色を自動継承する。
    var tint: WorkspaceWindowTint? {
        if let manualTint { return manualTint }
        if suppressesInheritedTint { return nil }
        return inheritedFolderColor?.windowTint
    }

    /// 色が変わったら呼ばれる。コーディネータが構成を撮り直し、
    /// メニューの印と一覧を引き直すためのフック。ボタンから選んでも
    /// メニューから選んでも、後始末はここ一本に通す。
    var onTintChanged: (() -> Void)?

    /// 目印の色を掛け替える。`nil` で手動指定を外してフォルダ色からの自動継承へ戻す。
    func setTint(_ tint: WorkspaceWindowTint?) {
        manualTint = tint
        suppressesInheritedTint = false
        applyEffectiveTint(notifyCoordinator: true)
    }

    /// 親フォルダに色が付いていても、このウインドウだけは色なしで固定する。
    func setTintSuppressed() {
        manualTint = nil
        suppressesInheritedTint = true
        applyEffectiveTint(notifyCoordinator: true)
    }

    /// 現在表示中フォルダ（および祖先フォルダ／親グループ）から継承色を再計算する。
    func refreshInheritedTint(notifyCoordinator: Bool = true) {
        let resolved = WorkspaceInheritedFolderColor.resolve(for: activePane.currentDirectory)
        let previousTint = tint
        let previousSource = inheritedFolderColor?.sourceName
        inheritedFolderColor = resolved
        if previousTint != tint || previousSource != resolved?.sourceName {
            applyEffectiveTint(notifyCoordinator: notifyCoordinator)
        }
    }

    private func applyEffectiveTint(notifyCoordinator: Bool) {
        let effective = tint
        let inheritedSource = (manualTint == nil && !suppressesInheritedTint)
            ? inheritedFolderColor?.sourceName
            : nil
        themePainter.tint = effective
        themePainter.tintStrength = preferences.windowTintStrength
        themePainter.repaint()
        leftPane.applyTint(
            effective,
            inheritedSourceName: inheritedSource,
            hasInheritedOption: inheritedFolderColor != nil,
            isSuppressed: suppressesInheritedTint
        )
        rightPane?.applyTint(
            effective,
            inheritedSourceName: inheritedSource,
            hasInheritedOption: inheritedFolderColor != nil,
            isSuppressed: suppressesInheritedTint
        )
        terminal.applyTint(effective)
        applyTitlebarTint()
        applyTintBar()
        if notifyCoordinator {
            onTintChanged?()
        }
    }

    /// 上端の帯を出す／消す。
    ///
    /// 面に混ぜた色は地に寄せてあるので、遠目や小さい窓では弱い。帯は
    /// **混ぜない一色**なので、面の色が読めない場面でも残る手掛かりになる。
    /// 色なしのときは高さ0にして、帯そのものを無かったことにする。
    private func applyTintBar() {
        tintBarHeight.constant = tint == nil ? 0 : WorkspaceWindowTint.barThickness
        tintBar.isHidden = tint == nil
        tintLeftBarWidth.constant = tint == nil ? 0 : WorkspaceWindowTint.sideBarThickness
        tintLeftBar.isHidden = tint == nil
        if let tint {
            let cgColor = WorkspaceWindowTintPalette.color(for: tint).cgColor
            tintBar.layer?.backgroundColor = cgColor
            tintLeftBar.layer?.backgroundColor = cgColor
        }
    }

    /// 濃さを選び直したときに、色はそのままで塗りだけやり直す。
    func refreshTintStrength() {
        applyEffectiveTint(notifyCoordinator: true)
    }

    /// タイトルバー右端のカラーピルを組み込む。色なしのときは完全に隠す。
    private func installTitlebarTintBadge(in window: NSWindow) {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 140, height: 28))
        tintBadgePill.title = ""
        tintBadgePill.isBordered = false
        tintBadgePill.hoverStyle = .accentPill
        tintBadgePill.hoverCornerRadius = 9
        tintBadgePill.target = self
        tintBadgePill.action = #selector(openTintMenuFromTitlebar)
        tintBadgePill.setAccessibilityLabel("このウインドウの色")
        tintBadgePill.hoverHintProvider = { [weak self] in
            guard let self else { return nil }
            let groupName = self.windowGroupName
            let tint = self.tint
            guard groupName != nil || tint != nil else { return nil }
            let inheritedSource = (self.manualTint == nil && !self.suppressesInheritedTint)
                ? self.inheritedFolderColor?.sourceName
                : nil
            if let groupName {
                let colorNote = tint.map { "・色：\($0.title)" } ?? ""
                return WorkspaceHoverHint(
                    "ウインドウグループ：\(groupName)",
                    detail: "クリックでグループ変更・一括整列・タブ結合\(colorNote)",
                    demo: .windowGroupFront
                )
            }
            guard let tint else { return nil }
            let detail = inheritedSource.map { "フォルダ「\($0)」から自動継承 — クリックで色・グループを変更" }
                ?? "クリックしてウインドウの色やグループを変更"
            return WorkspaceHoverHint("ウインドウの色：\(tint.title)", detail: detail, demo: .windowTint)
        }
        tintBadgePill.isHidden = true
        tintBadgePill.translatesAutoresizingMaskIntoConstraints = false

        tintBadgeLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        tintBadgeLabel.textColor = .white
        tintBadgeLabel.lineBreakMode = .byTruncatingTail
        tintBadgeLabel.translatesAutoresizingMaskIntoConstraints = false

        tintBadgePill.addSubview(tintBadgeLabel)
        container.addSubview(tintBadgePill)
        NSLayoutConstraint.activate([
            tintBadgeLabel.leadingAnchor.constraint(equalTo: tintBadgePill.leadingAnchor, constant: 9),
            tintBadgeLabel.trailingAnchor.constraint(equalTo: tintBadgePill.trailingAnchor, constant: -9),
            tintBadgeLabel.topAnchor.constraint(equalTo: tintBadgePill.topAnchor, constant: 2),
            tintBadgeLabel.bottomAnchor.constraint(equalTo: tintBadgePill.bottomAnchor, constant: -2),
            tintBadgePill.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            tintBadgePill.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            tintBadgePill.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 4),
            tintBadgePill.widthAnchor.constraint(lessThanOrEqualToConstant: 180)
        ])

        tintBadgeAccessory.view = container
        tintBadgeAccessory.layoutAttribute = .trailing
        tintBadgeAccessory.isHidden = true
        window.addTitlebarAccessoryViewController(tintBadgeAccessory)
    }

    @objc private func openTintMenuFromTitlebar() {
        activePane.presentTintMenu(anchoredTo: tintBadgePill)
    }

    var titlebarTintBadgeTextForTesting: String? {
        tintBadgeAccessory.isHidden ? nil : tintBadgeLabel.stringValue
    }

    var titlebarTintBadgeButtonForTesting: HoverActionButton {
        tintBadgePill
    }

    var activePaneForTesting: WorkspaceBrowserViewController {
        activePane
    }

    /// タイトルバーの外観を中身に揃え、右端のカラーピルを更新する。
    ///
    /// ネイティブ macOS のタイトルバー素材（Liquid Glass）を濁さずそのまま生かし、
    /// ウインドウの識別は鮮やかなカラーピルと L 字カラー帯へ集約する。
    private func applyTitlebarTint() {
        guard let window else { return }
        window.appearance = preferences.browserAppearance.nsAppearance
        window.titlebarAppearsTransparent = false
        window.backgroundColor = .windowBackgroundColor

        let effectiveTint = tint
        let groupName = windowGroupName
        guard effectiveTint != nil || groupName != nil else {
            tintBadgePill.isHidden = true
            tintBadgeAccessory.isHidden = true
            tintBadgeLabel.stringValue = ""
            return
        }
        let inheritedSource = (manualTint == nil && !suppressesInheritedTint)
            ? inheritedFolderColor?.sourceName
            : nil
        if let groupName {
            tintBadgeLabel.stringValue = groupName
        } else if let effectiveTint {
            tintBadgeLabel.stringValue = inheritedSource.map { "\($0)（自動）" } ?? effectiveTint.title
        }
        tintBadgeLabel.textColor = effectiveTint == .amber
            ? NSColor(srgbRed: 0.14, green: 0.09, blue: 0.0, alpha: 1)
            : .white
        let pillColor = effectiveTint.map { WorkspaceWindowTintPalette.color(for: $0) }
            ?? IntegratedPanelTheme.accent
        tintBadgePill.layer?.backgroundColor = pillColor.cgColor
        tintBadgePill.isHidden = false
        tintBadgeAccessory.isHidden = false
        tintBadgeAccessory.view.layoutSubtreeIfNeeded()
        let width = min(max(tintBadgePill.fittingSize.width + 18, 48), 200)
        tintBadgeAccessory.view.frame.size = NSSize(width: width, height: 28)
    }

    func show() {
        // Only the first window claims the autosaved frame. Giving every window
        // the same autosave name would have them overwrite each other's position
        // and reopen stacked.
        if !positioned, restoresFrame {
            if window?.setFrameUsingName(Self.frameAutosaveName) != true {
                window?.center()
            }
            window?.setFrameAutosaveName(Self.frameAutosaveName)
            positioned = true
        }
        pullOntoScreen()
        showWindow(nil)
        guard let window else { return }
        // 畳んだままでは、前に出す先がDockの中になる。
        if window.isMiniaturized { window.deminiaturize(nil) }
        // 呼び元は袖の一覧——**FinderAIが非アクティブなときに使う場所**で、その
        // 状態では`makeKeyAndOrderFront`はウインドウを画面の前に出さない。袖の
        // パネル側は`orderFrontRegardless`で手当て済みだったが、肝心の窓を前へ
        // 出す道だけが漏れていた。覗いているあいだは浮いて見えていた1枚が、
        // 押した瞬間に引っ込む——実機に出ていたのはその形。
        window.orderFrontRegardless()
        window.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Places this window one step along the cascade and returns where the next
    /// one goes.
    ///
    /// The running point has to be owned by the caller, not derived from "the
    /// window in front": opening several in a row leaves the key window unchanged
    /// between calls, so every new window cascaded off window 1 and landed on the
    /// same spot. `cascadeTopLeft(from:)` is AppKit's own walk and wraps back to
    /// the top when it reaches the screen edge.
    @discardableResult
    func cascade(from point: NSPoint) -> NSPoint {
        positioned = true
        guard let window else { return point }
        let seed = point == .zero
            ? NSPoint(x: window.frame.minX, y: window.frame.maxY)
            : point
        return window.cascadeTopLeft(from: seed)
    }

    /// Where the *next* window should go if the cascade starts from this one.
    ///
    /// `cascadeTopLeft(from:)` places the window at the point it is given and
    /// returns the following slot, so handing it this window's own top-left leaves
    /// the window exactly where it is and yields the next position. Seeding a
    /// cascade with the raw origin instead drops the new window straight onto this
    /// one.
    var cascadeOrigin: NSPoint {
        guard let window else { return .zero }
        return window.cascadeTopLeft(from: NSPoint(x: window.frame.minX, y: window.frame.maxY))
    }

    /// 保存された位置が、いまのモニタ構成のどこにも無いことがある。
    ///
    /// 外部モニタを外す・並びを変えると、前回の座標は誰の画面でもない場所を指す。
    /// ウインドウは開いているのに画面のどこにも見えず、Dockから開き直すまで
    /// 戻ってこない——「表示できていない」という形で現れる（実際に起きた）。
    private func pullOntoScreen() {
        guard let window else { return }
        let frame = window.frame
        // 端がわずかに掛かっているだけでは「見えている」とは言えない。掴める
        // だけの面積が画面に載っているかで判断する。
        let visible = NSScreen.screens.contains { screen in
            let overlap = screen.visibleFrame.intersection(frame)
            guard !overlap.isNull else { return false }
            return overlap.width >= 120 && overlap.height >= 80
        }
        guard !visible else { return }
        window.center()
    }

    private static let frameAutosaveName = NSWindow.FrameAutosaveName("FinderAIWorkspaceWindow")

    func windowWillClose(_ notification: Notification) {
        if let rightPane { preferences.secondDirectory = rightPane.currentDirectory }
        onClose?()
    }
}

extension WorkspaceWindowController: NSSplitViewDelegate {
    func splitView(
        _ splitView: NSSplitView,
        constrainMinCoordinate proposedMinimumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        splitView === paneSplit ? Self.minimumPaneWidth : proposedMinimumPosition
    }

    func splitView(
        _ splitView: NSSplitView,
        constrainMaxCoordinate proposedMaximumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        guard splitView === paneSplit else { return proposedMaximumPosition }
        // Each pane carries its own sidebar and columns; letting one shrink past
        // this leaves a strip too narrow to read. The divider sits between them,
        // so its thickness comes out of the width too — without it the right pane
        // lands one point short of the minimum.
        return max(
            Self.minimumPaneWidth,
            splitView.bounds.width - Self.minimumPaneWidth - splitView.dividerThickness
        )
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard notification.object as? NSSplitView === paneSplit,
              rightPane != nil,
              paneSplit.bounds.width > 0,
              let left = paneSplit.arrangedSubviews.first else { return }
        preferences.splitRatio = left.frame.width / paneSplit.bounds.width
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        // Collapsing would leave an invisible pane still taking commands; ⌃⌘S is
        // the way out.
        false
    }

    /// NSBrowser keeps its own responder chain while column view has focus. The
    /// window controller exposes the same selector as the browser so the
    /// target-less View menu and ⌘2 remain enabled in every view mode.
    @objc func toggleColumnView() {
        browser.toggleColumnView()
    }

    @objc func toggleTerminal() {
        setTerminalExpanded(!terminalExpanded)
    }

    /// ⌃Tab／⌃⇧Tab。帯が詰まって数へ送られたセッションにも、ここからなら
    /// 辿り着ける——押せる的が無くても回れば必ず来る。
    @objc func selectNextSession() {
        terminal.selectAdjacentSession(offset: 1)
    }

    /// ⌃⌘J。いま見ているTerminalセッションをTerminal.appの窓にも出す。
    /// メニューはレスポンダチェーンでここへ届き、ドロワーへ渡す。
    @objc func handOffTerminalSession() {
        terminal.handOffActiveSession()
    }

    /// 横目の窓が出す写しの手がかり。ドロワーで選んでいるのが Claude のタブのときだけ。
    var yokomeFocus: YokomeFocus? {
        terminal.yokomeFocus
    }

    /// ⌃⌘B。いま見ているClaudeのセッションが開いたページの、Webブラウザのウインドウを
    /// 前に出す（振り分けはweb-shitei）。
    @objc func bringBrowserWindow() {
        terminal.bringBrowserWindowOfActiveSession()
    }

    @objc func selectPreviousSession() {
        terminal.selectAdjacentSession(offset: -1)
    }

    /// ⌘⌥J、ヘッダーの配置ボタン、設定ウインドウの共通の出口。
    @objc func toggleTerminalEdge() {
        setTerminalEdge(terminalEdge.opposite)
    }

    /// 設定ウインドウから、開いている全ウインドウへ同じ辺を配る。
    func applyTerminalEdge(_ edge: TerminalPanelEdge) {
        setTerminalEdge(edge)
    }

    /// このウインドウが見せているフォルダ。ウインドウ同士の見分けと、同じ場所を
    /// 二重に開かないための照合に使う。
    var displayedDirectory: URL { activePane.currentDirectory }

    /// 2ペインのときの、手を付けていないほうのフォルダ。
    var otherPaneDirectory: URL? {
        guard splitEnabled, let rightPane else { return nil }
        return (activePane === leftPane ? rightPane : leftPane).currentDirectory
    }

    /// ドロワーに出ているセッション。
    var shownSession: (any ManagedTerminalSession)? { terminal.shownSession }

    /// タイトルの出しかたはコーディネータが決める。同名フォルダを何枚も開いたとき、
    /// どれがどれか分からなくなるのを避けるため、重なったときだけ親フォルダを添える。
    func applyDisplayTitle(_ title: String, subtitle: String) {
        window?.title = title
        window?.subtitle = subtitle
    }

    /// ヘッダーのダブルクリック。畳む→半分→最大→畳む、と一段ずつ進む。
    @objc func cycleTerminalSize() {
        let next = TerminalPanelLayout.nextSnap(
            currentThickness: terminalSizeConstraint.constant,
            isExpanded: terminalExpanded,
            edge: terminalEdge,
            available: availableThickness,
            browserMinimum: browserMinimumThickness
        )
        guard let thickness = TerminalPanelLayout.thickness(
            for: next,
            edge: terminalEdge,
            available: availableThickness,
            browserMinimum: browserMinimumThickness
        ) else {
            setTerminalExpanded(false)
            return
        }
        setTerminalExpanded(true, thickness: thickness)
    }

    private func setTerminalExpanded(_ expanded: Bool, thickness: CGFloat? = nil) {
        terminalExpanded = expanded
        preferences.terminalExpanded = expanded
        terminal.setExpanded(expanded)
        if expanded, let thickness {
            requestedTerminalThickness = clampedTerminalThickness(thickness)
            preferences.setTerminalThickness(requestedTerminalThickness, for: terminalEdge)
        }
        terminalSizeConstraint.constant = expanded
            ? clampedTerminalThickness(requestedTerminalThickness)
            : TerminalPanelLayout.collapsedThickness
        animateLayout()
    }

    private func setTerminalEdge(_ edge: TerminalPanelEdge) {
        guard edge != terminalEdge else { return }
        terminalEdge = edge
        preferences.terminalEdge = edge
        // 高さと幅は別に覚えてあるので、戻ってきたときは前回の大きさが復活する。
        requestedTerminalThickness = preferences.terminalThickness(for: edge)
        terminal.setEdge(edge)
        updateWindowMinimumSize()
        installEdgeLayout()
        animateLayout()
    }

    private func animateLayout() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window?.contentView?.animator().layoutSubtreeIfNeeded()
        }
    }

    /// 制約を辺ごとに丸ごと差し替える。高さと幅ではアンカーが違うので、
    /// 定数の付け替えでは足りない。
    private func installEdgeLayout() {
        guard let root = rootController?.view else { return }
        NSLayoutConstraint.deactivate(edgeConstraints)
        let browserView: NSView = paneSplit
        let terminalView = terminal.view
        let size = terminalExpanded
            ? clampedTerminalThickness(requestedTerminalThickness)
            : TerminalPanelLayout.collapsedThickness

        var constraints: [NSLayoutConstraint]
        let browserMinimum: NSLayoutConstraint
        switch terminalEdge {
        case .bottom:
            terminalSizeConstraint = terminalView.heightAnchor.constraint(equalToConstant: size)
            browserMinimum = browserView.heightAnchor.constraint(
                greaterThanOrEqualToConstant: Self.minimumBrowserHeight
            )
            constraints = [
                browserView.leadingAnchor.constraint(equalTo: tintLeftBar.trailingAnchor),
                browserView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                browserView.topAnchor.constraint(equalTo: tintBar.bottomAnchor),
                browserView.bottomAnchor.constraint(equalTo: terminalView.topAnchor),
                terminalView.leadingAnchor.constraint(equalTo: tintLeftBar.trailingAnchor),
                terminalView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                terminalView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
            ]
        case .right:
            terminalSizeConstraint = terminalView.widthAnchor.constraint(equalToConstant: size)
            browserMinimum = browserView.widthAnchor.constraint(
                greaterThanOrEqualToConstant: minimumBrowserWidth
            )
            constraints = [
                browserView.leadingAnchor.constraint(equalTo: tintLeftBar.trailingAnchor),
                browserView.topAnchor.constraint(equalTo: tintBar.bottomAnchor),
                browserView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                browserView.trailingAnchor.constraint(equalTo: terminalView.leadingAnchor),
                terminalView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                terminalView.topAnchor.constraint(equalTo: tintBar.bottomAnchor),
                terminalView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
            ]
        }
        // The terminal must yield to the browser's minimum, otherwise a large
        // terminal in a small window silently eats the file list: rows and the
        // status bar get clipped out of view with nothing to stop it. Ranking the
        // size below the minimum makes the terminal shrink instead.
        terminalSizeConstraint.priority = .defaultHigh
        browserMinimum.priority = .required
        constraints.append(contentsOf: [browserMinimum, terminalSizeConstraint])
        NSLayoutConstraint.activate(constraints)
        edgeConstraints = constraints
    }

    var terminalPanelThickness: CGFloat { terminalSizeConstraint.constant }
    var isTerminalExpanded: Bool { terminalExpanded }
    var terminalPanelEdge: TerminalPanelEdge { terminalEdge }

    func showTerminal() {
        guard !terminalExpanded else { return }
        toggleTerminal()
    }

    /// ⌃⌘S. The second pane opens on the same folder, which is what "split this"
    /// almost always means — you then navigate one side away.
    @objc func toggleSplit() {
        setSplitEnabled(!splitEnabled)
        preferences.splitEnabled = splitEnabled
    }

    var isSplit: Bool { splitEnabled }

    /// The pane splitter. Exposed because it is indistinguishable from a pane's
    /// own sidebar splitter by inspection — both are vertical with two subviews.
    var paneSplitViewForTesting: NSSplitView { paneSplit }

    private func setSplitEnabled(_ enabled: Bool) {
        guard enabled != splitEnabled else { return }
        splitEnabled = enabled

        if enabled {
            let directory = preferences.secondDirectory ?? leftPane.currentDirectory
            let pane = WorkspaceBrowserViewController(
                initialDirectory: directory,
                preferences: preferences,
                showsSidebar: false
            )
            rootController.addChild(pane)
            paneSplit.addArrangedSubview(pane.view)
            wire(pane)
            rightPane = pane
            pane.windowGroupMenuItemsProvider = windowGroupMenuItemsProvider
            pane.applyTint(
                tint,
                inheritedSourceName: (manualTint == nil && !suppressesInheritedTint)
                    ? inheritedFolderColor?.sourceName
                    : nil,
                hasInheritedOption: inheritedFolderColor != nil,
                isSuppressed: suppressesInheritedTint
            )
            // Half a window is not enough for a sidebar and a readable list.
            leftPane.setSidebarVisible(false)
            paneSplit.layoutSubtreeIfNeeded()
            applySplitRatio()
        } else {
            // Closing the split hands focus back rather than leaving commands
            // pointed at a pane that no longer exists.
            if let rightPane {
                preferences.secondDirectory = rightPane.currentDirectory
                rightPane.view.removeFromSuperview()
                rightPane.removeFromParent()
            }
            rightPane = nil
            activePane = leftPane
            leftPane.setSidebarVisible(true)
            terminal.setDirectory(leftPane.currentDirectory)
        }
        updatePaneHighlight()
        // 2枚目のペインは右辺のターミナルと横幅を取り合う。下限が変わるので
        // ウインドウの最小サイズと制約を引き直す。
        if terminalEdge == .right {
            updateWindowMinimumSize()
            installEdgeLayout()
        }
        window?.makeFirstResponder(activePane.view)
        // 見ている場所が変わったのと同じこと。ウインドウ名も俯瞰も台帳も、
        // どれもactivePaneの現在地から作るので、ここで知らせないと
        // 「閉じた2枚目の場所」を名乗り続ける——中身はわさびなのに
        // タイトルはCloudStorage、という状態を実機で踏んだ。
        onDirectoryChanged?()
    }

    private func applySplitRatio() {
        guard rightPane != nil, paneSplit.bounds.width > 0 else { return }
        paneSplit.setPosition(paneSplit.bounds.width * preferences.splitRatio, ofDividerAt: 0)
    }

    /// With two identical panes there is nothing to say which one a command will
    /// hit, so the inactive one is dimmed.
    private func updatePaneHighlight() {
        guard rightPane != nil else {
            leftPane.setPaneActive(true)
            return
        }
        leftPane.setPaneActive(activePane === leftPane)
        rightPane?.setPaneActive(activePane === rightPane)
    }

    static let minimumBrowserHeight: CGFloat = 220
    static let minimumPaneWidth: CGFloat = 380
    private static let baseWindowMinimumSize = NSSize(width: 820, height: 520)

    /// 分割中は2枚ぶんの読める幅が要る。右辺のターミナルはその残りを分け合う。
    private var minimumBrowserWidth: CGFloat {
        splitEnabled
            ? Self.minimumPaneWidth * 2 + paneSplit.dividerThickness
            : Self.minimumPaneWidth
    }

    private var browserMinimumThickness: CGFloat {
        terminalEdge == .bottom ? Self.minimumBrowserHeight : minimumBrowserWidth
    }

    private var availableThickness: CGFloat {
        let bounds = window?.contentView?.bounds ?? .zero
        return terminalEdge == .bottom ? bounds.height : bounds.width
    }

    /// The largest terminal this window can show while the file list still keeps
    /// its minimum. A size saved from a bigger window, or a window shrunk after
    /// the fact, would otherwise push the list out of sight.
    func clampedTerminalThickness(_ proposed: CGFloat) -> CGFloat {
        TerminalPanelLayout.clamped(
            proposed,
            edge: terminalEdge,
            available: availableThickness,
            browserMinimum: browserMinimumThickness
        )
    }

    /// 右辺に置くと、ブラウザとターミナルの下限が横方向で足し算になる。既定の
    /// 最小幅のままだと両方の最小を同時に満たせず、どちらかが潰れる。
    private func updateWindowMinimumSize() {
        guard let window else { return }
        let minimum: NSSize
        switch terminalEdge {
        case .bottom:
            minimum = Self.baseWindowMinimumSize
        case .right:
            let needed = minimumBrowserWidth + TerminalPanelLayout.minimumThickness(for: .right)
            minimum = NSSize(
                width: max(Self.baseWindowMinimumSize.width, needed),
                height: Self.baseWindowMinimumSize.height
            )
        }
        window.minSize = minimum
        // minSizeはこれから起きるリサイズにしか効かない。今が狭いなら広げる。
        guard window.frame.width < minimum.width else { return }
        var frame = window.frame
        frame.size.width = minimum.width
        window.setFrame(frame, display: true, animate: false)
    }

    private func resizeTerminal(by delta: CGFloat) {
        guard terminalExpanded else { return }
        requestedTerminalThickness = clampedTerminalThickness(requestedTerminalThickness + delta)
        terminalSizeConstraint.constant = requestedTerminalThickness
        preferences.setTerminalThickness(requestedTerminalThickness, for: terminalEdge)
    }

    /// モニタの並びが変わったときに、コーディネータから呼ばれる。
    func rescueOffscreenWindow() {
        pullOntoScreen()
    }

    /// Shrinking the window must not let a previously fine terminal size start
    /// eating the list.
    func windowDidResize(_ notification: Notification) {
        guard terminalExpanded else { return }
        terminalSizeConstraint.constant = clampedTerminalThickness(requestedTerminalThickness)
    }
}

extension WorkspaceWindowController: NSMenuItemValidation {
    /// 「Terminal.appでも開く」は、tmuxで動いているセッションを見ているときだけ。
    /// 押せない理由はドロワーのボタンと右クリックのツールチップが言う。
    /// 「Webブラウザのウインドウを前に出す」は、Claudeのセッションを見ているときだけ。
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(handOffTerminalSession):
            return terminal.canHandOffActiveSession
        case #selector(bringBrowserWindow):
            return terminal.canBringBrowserWindowOfActiveSession
        default:
            return true
        }
    }
}
