import AppKit
import FinderAICore

/// 横目の窓。yokome（Claude Code の mod）が書くセッションの要約を、端末の外に出す。
///
/// yokome の中身は端末の中のペインにも出せるが、ドロワーのような狭い所では会話の
/// 幅を食う。そこで yokome は同じ中身を `~/.claude/yokome/sessions` に書き、
/// FinderAI はこの小窓に出す。小窓は手前の FinderAI の窓の右の外側に貼り付き
/// （子ウインドウ）、窓を動かせば一緒に動き、手前の窓が替われば付け替わる。
/// 画面に入らなければ、FinderAI の窓を左に寄せ、それでも足りなければ狭めて場所を
/// 作る。借りた場所は、小窓を閉じるか付け替えるときに返す。
///
/// 出すのは、手前の窓のドロワーで選んでいる Claude のタブの写し。上の一覧で
/// ほかのセッション（Terminal.app で動いている Claude など）を選ぶこともできる。
@MainActor
final class YokomeWindowController: NSWindowController, NSWindowDelegate {
    /// 手前の FinderAI の窓で選んでいる Claude のタブ。無ければ nil。
    var focusProvider: (() -> YokomeFocus?)?
    /// 小窓を貼り付ける窓（手前の FinderAI の窓）。
    var anchorWindowProvider: (() -> NSWindow?)?
    /// 窓が載っている画面の使える範囲。テストで差し替える。
    var screenFrameProvider: (NSWindow) -> NSRect? = { window in
        (window.screen ?? NSScreen.main)?.visibleFrame
    }

    static let widthKey = "YokomeWindowWidth"
    static let autoShowKey = "YokomeWindowAutoShow"
    /// 自動で開くのは、この時間内に動いたセッションだけ。
    static let autoShowFreshness: TimeInterval = 10 * 60
    static let defaultWidth: CGFloat = 340
    static let minimumWidth: CGFloat = 240
    /// 場所を作るために FinderAI の窓を狭めるのは、この幅まで。
    static let parentFloorWidth: CGFloat = 600
    /// 要約の切り替えを頼んでから、yokome が写しに反映するまで待つ長さ。
    /// yokome は 0.5 秒ごとに頼みを見るので、ふつうは 1 秒もかからない。
    static let requestTimeout: TimeInterval = 4
    /// 写しを見て回る間隔。その場で上書きする古い yokome の更新はフォルダの見張りに
    /// かからないので、これで拾う。変わっていなければファイルの属性を見るだけ。
    static let pollInterval: TimeInterval = 2

    private let directory: URL
    private let requestsDirectory: URL
    private let defaults: UserDefaults
    private let watcher = DirectoryWatcher(debounce: .milliseconds(120))
    private(set) var snapshots: [YokomeSnapshot] = []
    private var cache = YokomeSnapshotCache()
    /// 上の一覧で選んだセッション。nil なら「選んでいる Claude のタブ」に付いていく。
    private var pinnedSessionID: String?
    /// タブの右クリックで頼まれたタブ。ドロワーで選び直すまで、こちらを出す。
    private var requestedFocus: YokomeFocus?
    /// 使う人が閉じた。自動ではもう開かない（メニューか右クリックで開き直す）。
    private var closedByUser = false
    private var renderedSituation: YokomeWindowRenderer.Situation?
    private var renderedNote: String?
    /// 要約の切り替えを頼んで、まだ写しに出ていないもの。チェックは先にこちらを見せる。
    private var pendingSummary: (sessionID: String, isOn: Bool)?
    private var pendingTimer: Timer?
    /// 切り替えが届かなかったときの一言。そのセッションを出しているあいだだけ出す。
    private var summaryNote: (sessionID: String, text: String)?
    /// 時間切れで引っ込めた頼み。そのあとで写しに出たら（引っ込める前に yokome が
    /// 読んでいた）、「届きませんでした」を消す。
    private var expiredSummary: (sessionID: String, isOn: Bool)?
    private var renderedMinute: Int?
    private var popupSignature: [String] = []
    private var retryTimer: Timer?
    private var clockTimer: Timer?
    private var pollTimer: Timer?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    /// 貼り付いている窓。
    private weak var parentWindow: NSWindow?
    nonisolated(unsafe) private var parentObservers: [NSObjectProtocol] = []
    /// 場所を作るために動かした FinderAI の窓の、元と動かした後。返すときに使う。
    /// 使う人がその後で窓を動かしたら、もう返さない（その人の置き方が勝つ）。
    private var parentAdjustment: (original: NSRect, adjusted: NSRect)?
    private var isLayingOut = false
    /// 貼り付いている窓の明暗に合わせる（FinderAI は窓ごとに明暗を持ち、システムと違うことがある）。
    private var parentAppearanceObservation: NSKeyValueObservation?

    private let sessionPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let summaryCheckbox = NSButton(checkboxWithTitle: "要約", target: nil, action: nil)
    private let scrollView = NSScrollView()
    /// 決めることの枠（NSTextBlock）は TextKit 1 で描くので、初めから TextKit 1 で作る。
    private let textView = NSTextView(usingTextLayoutManager: false)

    init(
        directory: URL = YokomeSnapshotStore.directory(),
        defaults: UserDefaults = .standard
    ) {
        self.directory = directory
        self.requestsDirectory = YokomeRequestStore.directory(forSessions: directory)
        self.defaults = defaults
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.defaultWidth, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: true
        )
        window.title = "横目"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: Self.minimumWidth, height: 200)
        // 場所は貼り付いている窓が決める。つまんで動かすのではなく、FinderAI の窓を動かす。
        window.isMovable = false
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        super.init(window: window)
        window.delegate = self
        // 独立した窓だった版の置き場所の記録は、もう使わない。
        defaults.removeObject(forKey: "NSWindow Frame FinderAIYokomeWindow")
        defaults.removeObject(forKey: "YokomeWindowFloats")
        buildContent(in: window)
        observe()
        startWatching()
        startPolling()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        // アプリと同じだけ生きるので、ここに来るのはテストのときくらい。
        for observer in observers + parentObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - 開く・閉じる

    var isShown: Bool { window?.isVisible == true }

    /// メニューの項目。出ていれば閉じ、無ければ出す。
    func toggle() {
        if isShown {
            window?.performClose(nil)
        } else {
            present()
        }
    }

    /// 出す。入力先は奪わない（ターミナルで打っている手を止めない）。
    func present() {
        guard let window else { return }
        closedByUser = false
        attach(to: anchorWindowProvider?())
        window.orderFront(nil)
        startClock()
        refresh(force: true)
    }

    func windowWillClose(_ notification: Notification) {
        closedByUser = true
        clockTimer?.invalidate()
        clockTimer = nil
        renderedSituation = nil
        detachFromParent()
    }

    private var autoShowEnabled: Bool {
        defaults.object(forKey: Self.autoShowKey) as? Bool ?? true
    }

    // MARK: - 貼り付く

    private var preferredWidth: CGFloat {
        let saved = defaults.double(forKey: Self.widthKey)
        return saved >= Double(Self.minimumWidth) ? CGFloat(saved) : Self.defaultWidth
    }

    /// 手前の FinderAI の窓の右に貼り付く。同じ窓なら並べ直すだけ。
    func attach(to anchor: NSWindow?) {
        guard let window, anchor !== window else { return }
        if let anchor, anchor === parentWindow, window.parent === anchor {
            layOut(makeRoom: false)
            return
        }
        detachFromParent()
        guard let anchor else { return }
        parentWindow = anchor
        layOut(makeRoom: true)
        anchor.addChildWindow(window, ordered: .above)
        observeParent(anchor)
        parentAppearanceObservation = anchor.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let parent = self.parentWindow else { return }
                self.window?.appearance = parent.effectiveAppearance
            }
        }
    }

    /// 貼り付きを外し、場所を作るために動かした窓を元に戻す。
    func detachFromParent() {
        for observer in parentObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        parentObservers = []
        parentAppearanceObservation?.invalidate()
        parentAppearanceObservation = nil
        if let parent = parentWindow {
            if let window, window.parent === parent {
                parent.removeChildWindow(window)
            }
            if let adjustment = parentAdjustment, parent.frame == adjustment.adjusted {
                parent.setFrame(adjustment.original, display: true)
            }
        }
        parentWindow = nil
        parentAdjustment = nil
    }

    /// 貼り付いている窓の右に並べる。`makeRoom` のときは、入らなければ場所を作る。
    private func layOut(makeRoom: Bool) {
        guard let window, let parent = parentWindow else { return }
        let isFullScreen = parent.styleMask.contains(.fullScreen)
        let layout = Self.attachedLayout(
            parent: parent.frame,
            screen: screenFrameProvider(parent),
            width: preferredWidth,
            parentFloorWidth: max(Self.parentFloorWidth, parent.minSize.width),
            makeRoom: makeRoom && !isFullScreen
        )
        if layout.parent != parent.frame {
            // 通知より先に覚える（動かした直後の didResize を、使う人の操作と取り違えない）。
            parentAdjustment = (parentAdjustment?.original ?? parent.frame, layout.parent)
            parent.setFrame(layout.parent, display: true)
        }
        isLayingOut = true
        window.setFrame(layout.side, display: true)
        isLayingOut = false
    }

    /// 貼り付いている窓と小窓の枠。
    ///
    /// 小窓は窓の右の外側に、同じ高さで隙間なく並べる。画面の右端からはみ出すときは、
    /// `makeRoom` なら窓を左へ寄せ、それでも足りなければ `parentFloorWidth` まで狭める。
    /// それでも入らない（または `makeRoom` でない）ときは、小窓を画面の右端に収める
    /// （窓の右端に少し重なる）。
    static func attachedLayout(
        parent: NSRect,
        screen: NSRect?,
        width: CGFloat,
        parentFloorWidth: CGFloat,
        makeRoom: Bool
    ) -> (parent: NSRect, side: NSRect) {
        var adjusted = parent
        if makeRoom, let screen {
            var needed = adjusted.maxX + width - screen.maxX
            if needed > 0 {
                let shift = min(needed, max(0, adjusted.minX - screen.minX))
                adjusted.origin.x -= shift
                needed -= shift
            }
            if needed > 0 {
                let shrink = min(needed, max(0, adjusted.width - parentFloorWidth))
                adjusted.size.width -= shrink
            }
        }
        var x = adjusted.maxX
        if let screen, x + width > screen.maxX {
            x = max(screen.minX, screen.maxX - width)
        }
        return (adjusted, NSRect(x: x, y: adjusted.minY, width: width, height: adjusted.height))
    }

    private func observeParent(_ parent: NSWindow) {
        let center = NotificationCenter.default
        // 窓の大きさが変われば並べ直す（動かしたときは子ウインドウとして一緒に動く）。
        parentObservers.append(center.addObserver(
            forName: NSWindow.didResizeNotification,
            object: parent,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let parent = self.parentWindow else { return }
                if let adjustment = self.parentAdjustment, parent.frame != adjustment.adjusted {
                    self.parentAdjustment = nil
                }
                self.layOut(makeRoom: false)
            }
        })
        parentObservers.append(center.addObserver(
            forName: NSWindow.willCloseNotification,
            object: parent,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.parentAdjustment = nil
                self.detachFromParent()
                // 閉じきってから、次に手前に来る窓へ付け替える。無ければ隠す。
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.reattachAfterParentClosed() }
                }
            }
        })
    }

    private func reattachAfterParentClosed() {
        guard isShown, let window else { return }
        if let next = anchorWindowProvider?(), next.isVisible {
            attach(to: next)
        } else {
            window.orderOut(nil)
        }
    }

    func windowDidResize(_ notification: Notification) {
        // 使う人が小窓の幅を変えた。幅を覚えて、窓の右に並べ直す。
        guard !isLayingOut, let window, parentWindow != nil else { return }
        defaults.set(Double(window.frame.width), forKey: Self.widthKey)
        layOut(makeRoom: true)
    }

    // MARK: - 見張り

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .terminalActiveSessionDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.requestedFocus = nil
                self?.refresh()
            }
        })
        observers.append(center.addObserver(
            forName: .yokomeWindowRequested,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let focus = note.userInfo?["focus"] as? YokomeFocus
            MainActor.assumeIsolated {
                guard let self else { return }
                self.requestedFocus = focus
                self.pinnedSessionID = nil
                self.present()
            }
        })
        // 手前の FinderAI の窓が替われば、選んでいるタブも替わる。
        observers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let keyWindow = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, keyWindow != self.window.map(ObjectIdentifier.init) else { return }
                if self.isShown {
                    self.attach(to: self.anchorWindowProvider?())
                }
                self.refresh()
            }
        })
        // 終わるときは借りた場所を返す（狭めたままの大きさが次の起動に残らないように）。
        observers.append(center.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.detachFromParent() }
        })
        observers.append(center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
    }

    private func startWatching() {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: directory.path) {
            // ~/.claude がある（Claude Code を使っている）ときだけ置き場を作る。
            // 無い人の家に .claude を作らない。
            let claudeDirectory = directory.deletingLastPathComponent().deletingLastPathComponent()
            guard fileManager.fileExists(atPath: claudeDirectory.path),
                  (try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
            else {
                scheduleRetry()
                return
            }
        }
        watcher.start(url: directory) { [weak self] event in
            guard let self else { return }
            switch event {
            case .contentsChanged:
                self.reload()
            case .relocated, .disappeared:
                self.watcher.stop()
                self.scheduleRetry()
            }
        }
        reload()
    }

    private func scheduleRetry() {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startWatching() }
        }
    }

    /// 相対時刻（「3分前」）を進める。出ているあいだだけ。
    private func startClock() {
        guard clockTimer == nil else { return }
        clockTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// 見張りが拾えない、その場での上書きを拾う。窓が隠れていても回す
    /// （選んでいるタブに新しい写しが来たら自分で出るため）。
    private func startPolling() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func reload() {
        // 変わったファイルだけを読む。小さな JSON が数個なので、メインで足りる。
        guard cache.refresh(from: directory) else { return }
        apply(cache.snapshots)
    }

    func apply(_ loaded: [YokomeSnapshot], now: Date = Date()) {
        snapshots = loaded
        refresh(now: now)
    }

    // MARK: - 描く

    func currentSituation(now: Date = Date()) -> (YokomeWindowRenderer.Situation, YokomeFocus?) {
        let focus = requestedFocus ?? focusProvider?()
        if let id = pinnedSessionID {
            if let pinned = snapshots.first(where: { $0.sessionID == id }) {
                return (.snapshot(pinned, isPinned: true), focus)
            }
            pinnedSessionID = nil
        }
        if let picked = YokomeSnapshotPicker.pick(from: snapshots, focus: focus, now: now) {
            return (.snapshot(picked, isPinned: false), focus)
        }
        if let focus {
            let name = URL(fileURLWithPath: focus.directoryPath).lastPathComponent
            return (.noFileForTab(folderName: name), focus)
        }
        return (snapshots.isEmpty ? .nothingYet : .noClaudeTab, focus)
    }

    func refresh(now: Date = Date(), force: Bool = false) {
        let (situation, focus) = currentSituation(now: now)
        if Self.shouldAutoShow(
            situation,
            focus: focus,
            now: now,
            isAppActive: NSApplication.shared.isActive,
            isShown: isShown,
            closedByUser: closedByUser,
            isEnabled: autoShowEnabled
        ) {
            present()
            return
        }
        guard isShown else { return }
        render(situation, now: now, force: force)
    }

    private func render(_ situation: YokomeWindowRenderer.Situation, now: Date, force: Bool) {
        rebuildPopup(now: now)
        updateSummaryCheckbox(situation)
        var note: String?
        if case .snapshot(let snapshot, _) = situation, summaryNote?.sessionID == snapshot.sessionID {
            note = summaryNote?.text
        }
        let minute = Int(now.timeIntervalSince1970 / 60)
        guard force || situation != renderedSituation || minute != renderedMinute || note != renderedNote else { return }
        renderedSituation = situation
        renderedMinute = minute
        renderedNote = note
        textView.textStorage?.setAttributedString(YokomeWindowRenderer.render(situation, now: now, note: note))
        if case .snapshot(let snapshot, _) = situation {
            window?.subtitle = snapshot.folderName
        } else {
            window?.subtitle = ""
        }
    }

    /// 選んでいる Claude のタブに写しが来たら、頼まれなくても出す。
    /// 使う人が閉じたあとは出さない。FinderAI が手前にないときも出さない（よそで
    /// 作業している画面に割り込まない）。上の一覧で選んだものや、Claude のタブを
    /// 選んでいないときに拾ったよそのセッションでは出さない。
    static func shouldAutoShow(
        _ situation: YokomeWindowRenderer.Situation,
        focus: YokomeFocus?,
        now: Date,
        isAppActive: Bool,
        isShown: Bool,
        closedByUser: Bool,
        isEnabled: Bool
    ) -> Bool {
        guard isEnabled, !closedByUser, !isShown, isAppActive, focus != nil,
              case .snapshot(let snapshot, false) = situation,
              !snapshot.isEnded else { return false }
        return now.timeIntervalSince(snapshot.changedAt) < autoShowFreshness
    }

    private func buildContent(in window: NSWindow) {
        let root = NSView()

        sessionPopup.translatesAutoresizingMaskIntoConstraints = false
        sessionPopup.controlSize = .small
        sessionPopup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        sessionPopup.target = self
        sessionPopup.action = #selector(sessionChosen(_:))
        sessionPopup.toolTip = "どのセッションの横目を出すか"

        summaryCheckbox.translatesAutoresizingMaskIntoConstraints = false
        summaryCheckbox.controlSize = .small
        summaryCheckbox.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryCheckbox.target = self
        summaryCheckbox.action = #selector(summaryToggled(_:))
        summaryCheckbox.setContentHuggingPriority(.required, for: .horizontal)
        summaryCheckbox.setContentCompressionResistancePriority(.required, for: .horizontal)


        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        // 文の面は書類と同じ地（ライトは白、ダークは黒）。窓の地のままだと
        // 見出しの帯と区別が付かない。
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        let text = textView
        text.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = text
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = true
        text.backgroundColor = .textBackgroundColor
        text.textContainerInset = NSSize(width: 10, height: 8)
        text.isAutomaticLinkDetectionEnabled = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(sessionPopup)
        root.addSubview(summaryCheckbox)
        root.addSubview(separator)
        root.addSubview(scrollView)
        NSLayoutConstraint.activate([
            sessionPopup.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            sessionPopup.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            sessionPopup.trailingAnchor.constraint(equalTo: summaryCheckbox.leadingAnchor, constant: -8),
            summaryCheckbox.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            summaryCheckbox.centerYAnchor.constraint(equalTo: sessionPopup.centerYAnchor),
            separator.topAnchor.constraint(equalTo: sessionPopup.bottomAnchor, constant: 6),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        window.contentView = root
    }

    // MARK: - 上の一覧

    private static let autoTitle = "自動：選んでいる Claude のタブ"

    private func rebuildPopup(now: Date) {
        let listed = Array(YokomeSnapshotPicker.newestFirst(snapshots).prefix(20))
        let titles = listed.map { snapshot in
            let ended = snapshot.isEnded ? "（終了）" : ""
            return "\(snapshot.folderName) — \(YokomeTimeText.relative(snapshot.changedAt, now: now))\(ended)"
        }
        let signature = [pinnedSessionID ?? ""] + zip(listed, titles).map { "\($0.sessionID)\t\($1)" }
        guard signature != popupSignature else { return }
        popupSignature = signature

        let menu = NSMenu()
        let auto = NSMenuItem(title: Self.autoTitle, action: nil, keyEquivalent: "")
        menu.addItem(auto)
        if !listed.isEmpty {
            menu.addItem(.separator())
        }
        var selected: NSMenuItem = auto
        for (snapshot, title) in zip(listed, titles) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = snapshot.sessionID
            item.toolTip = snapshot.cwd
            menu.addItem(item)
            if snapshot.sessionID == pinnedSessionID {
                selected = item
            }
        }
        sessionPopup.menu = menu
        sessionPopup.select(selected)
    }

    @objc private func sessionChosen(_ sender: NSPopUpButton) {
        pinnedSessionID = sender.selectedItem?.representedObject as? String
        popupSignature = []
        refresh(force: true)
    }

    // MARK: - モデルの要約のオン・オフ（端末のペインの m と同じ）

    /// いま出している写し。切り替えの宛先。
    private var shownSnapshot: YokomeSnapshot? {
        if case .snapshot(let snapshot, _) = renderedSituation { return snapshot }
        return nil
    }

    private func updateSummaryCheckbox(_ situation: YokomeWindowRenderer.Situation) {
        guard case .snapshot(let snapshot, _) = situation else {
            summaryCheckbox.isEnabled = false
            summaryCheckbox.state = .off
            summaryCheckbox.toolTip = "セッションの横目を出しているときに、モデルの要約を止めたり戻したりできる"
            return
        }
        if let pending = pendingSummary, pending.sessionID == snapshot.sessionID,
           pending.isOn == snapshot.isModelSummaryOn {
            // 届いた。
            pendingSummary = nil
            pendingTimer?.invalidate()
            pendingTimer = nil
        }
        if let expired = expiredSummary, expired.sessionID == snapshot.sessionID,
           expired.isOn == snapshot.isModelSummaryOn {
            // 時間切れのあとで届いていた。「届きませんでした」は外れなので消す。
            expiredSummary = nil
            if summaryNote?.sessionID == snapshot.sessionID { summaryNote = nil }
        }
        let shown = pendingSummary.flatMap { $0.sessionID == snapshot.sessionID ? $0.isOn : nil }
            ?? snapshot.isModelSummaryOn
        summaryCheckbox.state = shown ? .on : .off
        summaryCheckbox.isEnabled = snapshot.canSwitchModelSummary
        if snapshot.isEnded {
            summaryCheckbox.toolTip = "終わったセッションなので切り替えられない"
        } else if !snapshot.canSwitchModelSummary {
            summaryCheckbox.toolTip = "この yokome は窓からの切り替えを読まない（端末のペインの m で切り替える）"
        } else if shown {
            summaryCheckbox.toolTip = "モデルの要約をしている（トークンを使う）。外すと止まる。端末のペインの m と同じ"
        } else {
            summaryCheckbox.toolTip = "モデルの要約は止めてある（トークンを使わない）。入れると次の返答から戻る"
        }
    }

    @objc private func summaryToggled(_ sender: NSButton) {
        guard let snapshot = shownSnapshot, snapshot.canSwitchModelSummary else {
            refresh(force: true)
            return
        }
        let isOn = sender.state == .on
        summaryNote = nil
        expiredSummary = nil
        if let previous = pendingSummary, previous.sessionID != snapshot.sessionID {
            // 別のセッションの頼みがまだ届いていない。置いたままにすると、あとで不意に効く。
            YokomeRequestStore.withdraw(sessionID: previous.sessionID, in: requestsDirectory)
        }
        do {
            try YokomeRequestStore.writeModelSummary(
                isOn: isOn,
                sessionID: snapshot.sessionID,
                in: requestsDirectory
            )
        } catch {
            pendingSummary = nil
            summaryNote = (snapshot.sessionID, "要約の切り替えを書けませんでした（\(error.localizedDescription)）。")
            refresh(force: true)
            return
        }
        pendingSummary = (snapshot.sessionID, isOn)
        pendingTimer?.invalidate()
        pendingTimer = Timer.scheduledTimer(withTimeInterval: Self.requestTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.expirePendingSummary() }
        }
        refresh(force: true)
    }

    /// 待っても写しに出なかった。頼みを引っ込めて、チェックを実際の状態に戻す。
    private func expirePendingSummary() {
        pendingTimer?.invalidate()
        pendingTimer = nil
        guard let pending = pendingSummary else { return }
        pendingSummary = nil
        YokomeRequestStore.withdraw(sessionID: pending.sessionID, in: requestsDirectory)
        expiredSummary = pending
        summaryNote = (
            pending.sessionID,
            "要約の切り替えが届きませんでした。セッションが止まっているかもしれません。端末のペインの m でも切り替えられます。"
        )
        refresh(force: true)
    }

    // MARK: - テスト用

    /// 画面に出さずに、出したときと同じ中身を描く。
    func renderForTesting(now: Date = Date()) {
        let (situation, _) = currentSituation(now: now)
        render(situation, now: now, force: true)
    }

    var renderedTextForTesting: String {
        textView.string
    }

    var popupTitlesForTesting: [String] {
        sessionPopup.itemTitles
    }

    func choosePopupItemForTesting(at index: Int) {
        sessionPopup.selectItem(at: index)
        sessionChosen(sessionPopup)
    }

    var contentViewForTesting: NSView? {
        window?.contentView
    }

    var summaryCheckboxForTesting: (isEnabled: Bool, isOn: Bool) {
        (summaryCheckbox.isEnabled, summaryCheckbox.state == .on)
    }

    func clickSummaryForTesting() {
        summaryCheckbox.state = summaryCheckbox.state == .on ? .off : .on
        summaryToggled(summaryCheckbox)
    }

    func expirePendingSummaryForTesting() {
        expirePendingSummary()
    }

    var parentWindowForTesting: NSWindow? {
        window?.parent
    }
}

/// 横目の窓の中身を、色付きの文に組む。窓から切り離して、テストで中身を確かめる。
@MainActor
enum YokomeWindowRenderer {
    enum Situation: Equatable {
        /// 写しがある。`isPinned` は上の一覧で選んだもの。
        case snapshot(YokomeSnapshot, isPinned: Bool)
        /// Claude のタブを選んでいるが、そのタブの写しがまだ無い。
        case noFileForTab(folderName: String)
        /// Claude のタブを選んでいない。
        case noClaudeTab
        /// 写しが一つも無い（yokome が入っていない・まだ返答していない）。
        case nothingYet
    }

    private static let bodyFont = NSFont.systemFont(ofSize: 12.5)
    private static let boldFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    private static let smallFont = NSFont.systemFont(ofSize: 10.5)
    private static let statusFont = NSFont.systemFont(ofSize: 13, weight: .semibold)

    static func render(_ situation: Situation, now: Date, note: String? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString()
        switch situation {
        case .snapshot(let snapshot, let isPinned):
            renderSnapshot(snapshot, isPinned: isPinned, now: now, note: note, into: out)
        case .noFileForTab(let folderName):
            message(
                "このタブ（\(folderName)）の横目はまだありません。",
                "yokome を入れる前に始めた Claude なら、そのタブで /reload-plugins と打つと出ます（会話はそのまま続きます）。上の一覧で、ほかのセッションを選ぶこともできます。",
                into: out
            )
        case .noClaudeTab:
            message(
                "Claude のタブを選ぶと、そのセッションの横目が出ます。",
                "上の一覧で、Terminal.app など FinderAI の外で動いているセッションを選ぶこともできます。",
                into: out
            )
        case .nothingYet:
            message(
                "まだ横目の写しがありません。",
                "yokome（Claude Code の mod）を入れた Claude で返答が 1 回終わると、ここに出ます。FinderAI の中では、端末のペインの代わりにこの窓に出ます。",
                into: out
            )
        }
        return out
    }

    private static func renderSnapshot(
        _ snapshot: YokomeSnapshot,
        isPinned: Bool,
        now: Date,
        note: String?,
        into out: NSMutableAttributedString
    ) {
        // 1 行目: 動いているか・どこか・いつ。
        let (mark, state, color): (String, String, NSColor) = {
            if snapshot.isEnded { return ("■", "終わったセッション", .secondaryLabelColor) }
            switch snapshot.live.phase {
            case .idle: return ("○", "待っている", .secondaryLabelColor)
            case .thinking: return ("●", "考えている", .controlAccentColor)
            case .working: return ("●", "動いている", .controlAccentColor)
            }
        }()
        out.append(run("\(mark) \(state)", font: statusFont, color: color))
        var where_ = " · \(snapshot.folderName) · \(YokomeTimeText.relative(snapshot.changedAt, now: now))"
        if isPinned { where_ += " · 一覧で選択中" }
        out.append(run(where_, font: smallFont, color: .secondaryLabelColor))
        out.append(run("\n", font: bodyFont, color: .labelColor, paragraph: paragraph(after: 4)))

        // 節ごとに色の違う帯を見出しにする（端末のペインと同じ色の並び）。帯で分かれる
        // ので空行は置かない。一覧は上限までにして、残りは件数だけ（縦に伸ばさない）。
        let isBehind = !snapshot.isEnded && !snapshot.isWaitingForPerson

        // いま動いていること（モデルを使わない分）。人の番では、済んだ道具は畳む。
        let narration = (!snapshot.isEnded && snapshot.live.phase != .idle) ? snapshot.live.narration : nil
        let running = Array(snapshot.live.running.suffix(3))
        let recent = isBehind ? Array(snapshot.live.recent.prefix(3)) : []
        if narration != nil || !running.isEmpty || !recent.isEmpty {
            band("いま動いていること", color: Band.live, into: out)
            if let narration {
                line([("▸ ", boldFont, Band.live), (narration, bodyFont, .labelColor)], into: out)
            }
            for activity in running {
                let who = activity.isAgent ? "サブ " : ""
                line([
                    ("● \(who)\(activity.label)  ", boldFont, Band.live),
                    (activity.target, bodyFont, .labelColor)
                ], into: out)
            }
            for activity in recent {
                let mark = activity.isFailed ? "✗" : "✓"
                let who = activity.isAgent ? "サブ " : ""
                line([
                    ("\(mark) \(who)\(activity.label)  ", bodyFont, activity.isFailed ? .systemRed : .secondaryLabelColor),
                    (activity.target, bodyFont, .secondaryLabelColor)
                ], into: out)
            }
        }

        // 決めること。人の番のときだけ。人の手が要るので、帯の下も薄く色を敷く。
        let asks = snapshot.openAsks
        if !asks.isEmpty {
            band("決めること", color: Band.asks, into: out)
            let block = askBlock()
            for (index, ask) in asks.enumerated() {
                let isLast = index == asks.count - 1
                let style = paragraph(after: isLast ? 2 : 1, indent: 14, block: block)
                let mark = ask.isRecommended ? "★ " : "・"
                out.append(run(mark, font: boldFont, color: Band.asks, paragraph: style))
                out.append(run(
                    ask.text + "\n",
                    font: ask.isRecommended ? boldFont : bodyFont,
                    color: .labelColor,
                    paragraph: style
                ))
            }
        }

        // タスク。まだのものを先に、済んだものは残りの枠で。
        let tasks = snapshot.live.tasks
        if !tasks.isEmpty {
            let done = tasks.filter { $0.status == .completed }
            let open = tasks.filter { $0.status != .completed }
            let shownOpen = Array(open.prefix(maxShown))
            let shownDone = Array(done.prefix(max(0, maxShown - shownOpen.count)))
            band("タスク", note: "\(done.count)/\(tasks.count)", color: Band.tasks, into: out)
            for task in shownOpen {
                if task.status == .inProgress {
                    let text = task.activeForm.isEmpty ? task.subject : task.activeForm
                    line([("▶ ", boldFont, Band.tasks), (text, boldFont, .labelColor)], into: out)
                } else {
                    line([("・", bodyFont, .secondaryLabelColor), (task.subject, bodyFont, .labelColor)], into: out)
                }
            }
            if open.count > shownOpen.count {
                more(open.count - shownOpen.count, into: out)
            }
            for task in shownDone {
                line([("✓ ", bodyFont, .secondaryLabelColor), (task.subject, bodyFont, .secondaryLabelColor)], into: out)
            }
            if done.count > shownDone.count {
                line([("✓ ", bodyFont, .secondaryLabelColor), ("ほかに済み \(done.count - shownDone.count) 件", bodyFont, .secondaryLabelColor)], into: out)
            }
        }

        // モデルの要約。返答が終わるごとに書くので、動いている間は前の返答までの話。
        // いつの要約かは、最初の帯に添える。
        if snapshot.isModelSummaryOn, let summary = snapshot.summary {
            var age: String? = snapshot.summaryUpdatedAt.map { updated in
                let relative = YokomeTimeText.relative(updated, now: now)
                return isBehind ? "前の返答までの要約 · \(relative)" : "要約 \(relative)"
            }
            func takeAge() -> String? {
                defer { age = nil }
                return age
            }
            if !summary.goal.isEmpty || !summary.plan.isEmpty {
                band("目的・方針", note: takeAge(), color: Band.goal, into: out)
                for goal in summary.goal {
                    line([("目的  ", boldFont, .secondaryLabelColor), (goal, bodyFont, .labelColor)], into: out)
                }
                for plan in summary.plan {
                    line([("方針  ", boldFont, .secondaryLabelColor), (plan, bodyFont, .labelColor)], into: out)
                }
            }
            if !summary.decisions.isEmpty {
                band("判断", note: takeAge(), color: Band.decisions, into: out)
                for decision in summary.decisions.prefix(maxShown) {
                    // ⚑ は頼まれていないのに AI が決めたもの。確かめどころ。
                    line([
                        (decision.isAi ? "⚑ " : "・", boldFont, decision.isAi ? .systemOrange : .secondaryLabelColor),
                        (decision.text, bodyFont, .labelColor)
                    ], into: out)
                }
                if summary.decisions.count > maxShown {
                    more(summary.decisions.count - maxShown, into: out)
                }
            }
            if !summary.now.isEmpty {
                // 端末のペインと同じ見せ方: 返答の途中は灰色の帯と薄い字で、時点を添える。
                let note = [isBehind ? "（前の返答の時点）" : nil, takeAge()].compactMap { $0 }.joined(separator: " · ")
                band("いまの段階", note: note.isEmpty ? nil : note, color: isBehind ? Band.subtle : Band.now, into: out)
                for now in summary.now {
                    line([
                        ("・", bodyFont, .secondaryLabelColor),
                        (now, bodyFont, isBehind ? .secondaryLabelColor : .labelColor)
                    ], into: out)
                }
            }
        }

        let changedNow = Set(snapshot.files.filter(\.isThisTurn).flatMap { [$0.display, $0.path] })
        if snapshot.isModelSummaryOn, let flows = snapshot.summary?.flows, !flows.isEmpty {
            band("流れ", color: Band.flow, into: out)
            for flow in flows where !flow.isEmpty {
                var parts: [(String, NSFont, NSColor, NSColor?)] = []
                for (index, node) in flow.enumerated() {
                    if index > 0 { parts.append(("  →  ", bodyFont, .secondaryLabelColor, nil)) }
                    let isChanged = changedNow.contains(node)
                        || changedNow.contains { $0.hasSuffix("/" + node) }
                    parts.append((node, isChanged ? boldFont : bodyFont, .labelColor, isChanged ? highlight : nil))
                }
                highlightedLine(parts, into: out)
            }
        }

        if !snapshot.files.isEmpty {
            // 直近の返答で変えたものを先に、その中で変えた行の多い順。
            let shownFiles = snapshot.files.enumerated().sorted { lhs, rhs in
                if lhs.element.isThisTurn != rhs.element.isThisTurn { return lhs.element.isThisTurn }
                let left = lhs.element.added + lhs.element.deleted
                let right = rhs.element.added + rhs.element.deleted
                if left != right { return left > right }
                return lhs.offset < rhs.offset
            }.prefix(maxShown).map(\.element)
            band("変えたファイル", note: "\(snapshot.files.count)", color: Band.subtle, into: out)
            for file in shownFiles {
                // 数を先に置く。長いパスの後ろに付けると、折り返して数だけが次の行に落ちる。
                // 直近の返答で変えたものは黄色の地。色だけに頼らず太字にもする。
                highlightedLine([
                    ("+\(file.added)", smallFont, .systemGreen, nil),
                    (" -\(file.deleted)  ", smallFont, .systemRed, nil),
                    (file.display, file.isThisTurn ? boldFont : bodyFont, .labelColor, file.isThisTurn ? highlight : nil)
                ], into: out)
            }
            if snapshot.files.count > shownFiles.count {
                more(snapshot.files.count - shownFiles.count, into: out)
            }
            // 差分の説明は窓からは走らせない（会話に割り込むので）。打ち方だけ添える。
            if !snapshot.isEnded {
                out.append(run(
                    "差分の説明は、会話で /\(snapshot.diffSkill)\n",
                    font: smallFont,
                    color: .secondaryLabelColor,
                    paragraph: paragraph(before: 3)
                ))
            }
        }

        // 下の薄い行: 要約の時刻・失敗・トークン。
        var footer: [String] = []
        if !snapshot.isModelSummaryOn {
            footer.append(snapshot.canSwitchModelSummary
                ? "モデルの要約は止めてある（上の「要約」で戻せる）。トークンは使っていない"
                : "モデルの要約は止めてある。トークンは使っていない")
        } else if snapshot.isSummarizing, !snapshot.isEnded {
            footer.append("要約中…")
        }
        if let usage = snapshot.lastUsage {
            footer.append("直近 \(usageText(usage))")
        }
        if let usage = snapshot.totalUsage, usage != YokomeSnapshot.Usage() {
            footer.append("累計 \(usageText(usage))")
        }
        if snapshot.error != nil || snapshot.notice != nil || note != nil || !footer.isEmpty {
            out.append(run("\n", font: smallFont, color: .labelColor, paragraph: paragraph(before: 6)))
        }
        if let note {
            out.append(run("\(note)\n", font: smallFont, color: .systemOrange, paragraph: paragraph()))
        }
        if let error = snapshot.error {
            out.append(run("\(error)\n", font: smallFont, color: .systemOrange, paragraph: paragraph()))
        }
        if let notice = snapshot.notice {
            out.append(run("\(notice)\n", font: smallFont, color: .secondaryLabelColor, paragraph: paragraph()))
        }
        for text in footer {
            out.append(run("\(text)\n", font: smallFont, color: .tertiaryLabelColor, paragraph: paragraph()))
        }
    }

    private static func usageText(_ usage: YokomeSnapshot.Usage) -> String {
        var text = "入力 \(YokomeTimeText.tokens(usage.inputTokens)) · 出力 \(YokomeTimeText.tokens(usage.outputTokens))"
            + " · 読み \(YokomeTimeText.tokens(usage.cacheReadTokens))"
        // キャッシュの書き直しは effort を変えたときなどにだけ出る。0 なら書かない。
        if usage.cacheCreationTokens > 0 {
            text += " · 書き \(YokomeTimeText.tokens(usage.cacheCreationTokens))"
        }
        return text
    }

    private static var highlight: NSColor {
        NSColor.systemYellow.withAlphaComponent(0.35)
    }

    private static func message(_ title: String, _ detail: String, into out: NSMutableAttributedString) {
        out.append(run("\(title)\n", font: boldFont, color: .labelColor, paragraph: paragraph(before: 6, after: 6)))
        out.append(run("\(detail)\n", font: bodyFont, color: .secondaryLabelColor, paragraph: paragraph()))
    }

    /// 一覧に出す数の上限（端末のペインと同じ）。残りは「ほか N 件」。
    private static let maxShown = 6

    /// 節の帯の色。端末のペインが使う Claude Code の色（claude・warning・planMode・
    /// suggestion・permission・success・ide・subtle）に近い色合いで、明るい窓でも
    /// 暗い窓でも白い字が読める濃さに固定する（システムの色は暗い窓で明るくなり、
    /// 白い字が沈む）。
    enum Band {
        static let live = NSColor(srgbRed: 0.76, green: 0.37, blue: 0.24, alpha: 1)
        static let asks = NSColor(srgbRed: 0.66, green: 0.42, blue: 0.0, alpha: 1)
        static let tasks = NSColor(srgbRed: 0.18, green: 0.49, blue: 0.48, alpha: 1)
        static let goal = NSColor(srgbRed: 0.31, green: 0.36, blue: 0.84, alpha: 1)
        static let decisions = NSColor(srgbRed: 0.48, green: 0.31, blue: 0.77, alpha: 1)
        static let now = NSColor(srgbRed: 0.18, green: 0.49, blue: 0.20, alpha: 1)
        static let flow = NSColor(srgbRed: 0.18, green: 0.44, blue: 0.69, alpha: 1)
        static let subtle = NSColor(srgbRed: 0.42, green: 0.42, blue: 0.42, alpha: 1)
    }

    /// 節の見出しの帯。本文と同じ大きさの白い太字を、節の色の地に置く。
    private static func band(_ label: String, note: String? = nil, color: NSColor, into out: NSMutableAttributedString) {
        let block = NSTextBlock()
        // 幅を決めないと、枠は中身の幅まで縮む。
        block.setValue(100, type: .percentageValueType, for: .width)
        block.backgroundColor = color
        block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .maxX)
        block.setWidth(2, type: .absoluteValueType, for: .padding, edge: .minY)
        block.setWidth(2, type: .absoluteValueType, for: .padding, edge: .maxY)
        let style = paragraph(before: 6, after: 3, block: block)
        out.append(run(label, font: boldFont, color: .white, paragraph: style))
        if let note {
            out.append(run("  \(note)", font: smallFont, color: NSColor.white.withAlphaComponent(0.85), paragraph: style))
        }
        out.append(run("\n", font: boldFont, color: .white, paragraph: style))
    }

    /// 上限で切った残りの数。
    private static func more(_ count: Int, into out: NSMutableAttributedString) {
        line([("　ほか \(count) 件", smallFont, .secondaryLabelColor)], into: out)
    }

    private static func line(_ parts: [(String, NSFont, NSColor)], into out: NSMutableAttributedString) {
        highlightedLine(parts.map { ($0.0, $0.1, $0.2, nil) }, into: out)
    }

    private static func highlightedLine(
        _ parts: [(String, NSFont, NSColor, NSColor?)],
        into out: NSMutableAttributedString
    ) {
        // 折り返した 2 行目は印の後ろに揃える。
        let style = paragraph(after: 1, indent: 14)
        for (text, font, color, background) in parts {
            out.append(run(text, font: font, color: color, paragraph: style, background: background))
        }
        out.append(run("\n", font: bodyFont, color: .labelColor, paragraph: style))
    }

    private static func run(
        _ text: String,
        font: NSFont,
        color: NSColor,
        paragraph: NSParagraphStyle? = nil,
        background: NSColor? = nil
    ) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let paragraph { attributes[.paragraphStyle] = paragraph }
        if let background { attributes[.backgroundColor] = background }
        return NSAttributedString(string: text, attributes: attributes)
    }

    private static func paragraph(
        before: CGFloat = 0,
        after: CGFloat = 0,
        indent: CGFloat = 0,
        block: NSTextBlock? = nil
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.headIndent = indent
        style.lineBreakMode = .byWordWrapping
        if let block { style.textBlocks = [block] }
        return style
    }

    /// 決めることの地。帯の下の行を一つの地にまとめる。
    private static func askBlock() -> NSTextBlock {
        let block = NSTextBlock()
        // 幅を決めないと、地は中身の最小幅（1 文字）まで縮んで縦書きのようになる。
        block.setValue(100, type: .percentageValueType, for: .width)
        block.backgroundColor = Band.asks.withAlphaComponent(0.14)
        block.setWidth(6, type: .absoluteValueType, for: .padding)
        return block
    }
}
