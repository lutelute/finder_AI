import AppKit
import FinderAICore

@MainActor
final class WorkspaceAppCoordinator {
    private let sessionManager: any TerminalSessionManaging = TerminalSessionManager(
        registry: SessionRegistryStore()
    )
    private let preferences = WorkspacePreferences()
    private let restorationStore = WorkspaceRestorationStore()
    private let updater = WorkspaceUpdater()
    private var windows: [WorkspaceWindowController] = []
    private var lastCapturedSnapshot: WorkspaceRestorationSnapshot?
    private var sessionsPanel: TerminalSessionsPanelController?
    private var windowsPanel: WorkspaceWindowsPanelController?
    /// 横目の窓（yokome の要約）。起動から見張り、選んでいる Claude のタブに
    /// 写しが来たら自分で出る。アプリ全体で1つ。
    private lazy var yokomeWindow: YokomeWindowController = {
        let controller = YokomeWindowController()
        controller.focusProvider = { [weak self] in self?.frontmostWindow?.yokomeFocus }
        controller.anchorWindowProvider = { [weak self] in self?.frontmostWindow?.window }
        return controller
    }()
    private var settingsWindow: SettingsWindowController?
    /// 開いている窓の写しをAIのために書き出す。アプリ全体で1つ。
    private lazy var liveState = LiveStatePublisher { [weak self] in
        guard let self, self.preferences.publishesLiveState else { return nil }
        return self.makeLiveState()
    }
    private var liveStateObservers: [any NSObjectProtocol] = []
    /// 画面の縁のタブ。ウインドウに属さないので、セッション同様アプリ全体で1つ。
    private lazy var edgeTabs: EdgeTabsController = {
        let controller = EdgeTabsController(
            preferences: preferences,
            sessionManager: sessionManager
        )
        controller.onOpenDirectory = { [weak self] url in
            self?.revealDirectory(url)
        }
        controller.onShowWindows = { [weak self] in
            self?.showWindowsPanel()
        }
        controller.onAddCurrentFolder = { [weak self] in
            self?.toggleEdgeTabForCurrentFolder()
        }
        controller.windowRowsProvider = { [weak self] in self?.windowRows() ?? [] }
        controller.onSelectWindow = { [weak self] id in
            // 押したら確定。浮かせていたぶんを下ろしてから、正面に持ってくる。
            self?.endWindowPreview()
            self?.windows.first { ObjectIdentifier($0) == id }?.show()
        }
        controller.onCloseWindow = { [weak self] id in
            self?.windows.first { ObjectIdentifier($0) == id }?.window?.performClose(nil)
        }
        controller.onPreviewWindow = { [weak self] id in self?.previewWindow(id) }
        controller.onEndPreviewWindows = { [weak self] in self?.endWindowPreview() }
        controller.windowGroupActions = makeWindowGroupActions()
        controller.windowsLayoutProvider = { [weak self] in
            guard let self else { return .init(screens: [], windows: [], frontmost: nil) }
            let front = self.lastKeyWorkspaceWindow
            return .init(
                screens: NSScreen.screens.map(\.frame),
                windows: self.windows.compactMap { $0.window?.frame },
                frontmost: self.windows.first { $0.window === front }?.window?.frame
            )
        }
        controller.onRevealTerminal = { [weak self] url in
            guard let self else { return }
            let target = self.frontmostWindow ?? self.windows.first ?? self.workspace
            target.browser.navigate(to: url)
            target.showTerminal()
            target.show()
        }
        return controller
    }()
    // Read back only in `deinit`, which cannot hop to the main actor.
    private nonisolated(unsafe) var sessionsObserver: (any NSObjectProtocol)?
    private nonisolated(unsafe) var activationObserver: (any NSObjectProtocol)?
    private var restartRequired = false
    /// 終了処理に入ったか。入ったら構成のスナップショットを凍結する。
    private var isTerminating = false
    /// ウインドウに振る通し番号。閉じても詰め直さない。
    private var nextWindowSerial = 1
    /// 最後にkeyだったワークスペースのウインドウ。
    ///
    /// 前面の判定に`NSApp.keyWindow`をそのまま使うと、一覧パネル自身がkeyに
    /// なった瞬間、どの行も「前面ではない」ことになる。
    private weak var lastKeyWorkspaceWindow: NSWindow?
    /// 覗いているあいだ浮かせている1枚。離れたら元の高さへ戻す。
    private weak var previewLifted: NSWindow?
    private let peekOutline = WindowPeekOutline()
    private let peekThumbnail = WindowPeekThumbnail()
    /// 縮小を撮っている最中の仕事。次の行へ移ったら取り消す。
    private var peekTask: Task<Void, Never>?
    /// 覗いているあいだの高さ。袖の一覧（`.floating`）より下、ふつうのウインドウ
    /// より上。一覧に隠れず、かといって一覧より前に出もしない。
    private static let previewLevel = NSWindow.Level(
        rawValue: NSWindow.Level.floating.rawValue - 1
    )


    /// Terminal sessions are keyed by folder and kind across the whole app, so two
    /// windows on the same folder share one shell rather than racing to spawn a
    /// second. That makes the manager app-wide, not per-window.
    /// 実際に何十枚と開いて使われる。20で止めていたが、それは足りない数だった。
    /// 上限が要るのは暴走を防ぐためだけなので、実用の範囲より十分上に置く。
    static let windowLimit = 64

    private var workspace: WorkspaceWindowController {
        windows.first ?? makeWindow(directory: Self.defaultDirectory())
    }

    func start() {
        // beginRun()がフラグをdirtyへ倒す前に、前回の終わり方と構成を読み取る。
        // この順を崩すと自分の起動をクラッシュと誤認する。
        let endedCleanly = restorationStore.previousRunEndedCleanly
        let snapshot = restorationStore.snapshot
        let crashSnapshot = endedCleanly ? nil : snapshot
        // 正常に終了したときも、開いていたウインドウはそのまま開き直す。
        //
        // 復元をクラッシュ時だけにしていたので、ふつうに終了して起動し直すたびに
        // 何枚も開いていたウインドウが1枚に戻っていた。何十枚も開いて使う道具で、
        // それは「閉じた覚えのないものが消える」に等しい。クラッシュのときだけは
        // 従来どおり、セッションを含めて復元するか訊く。
        let resumeSnapshot = endedCleanly ? snapshot : nil
        restorationStore.beginRun()

        configureMainMenu()
        _ = makeWindow(directory: Self.defaultDirectory())
        windows.first?.show()
        edgeTabs.reload()
        restoreLastDirectory()
        refreshInstallationIndicator()
        // 見張りを始めるだけ。窓は写しが来るまで出ない。
        _ = yokomeWindow

        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // ワークスペースのウインドウだけを覚える。一覧パネルや設定が
                // keyになった瞬間に「どれも前面ではない」ことにしないため。
                guard let key = NSApp.keyWindow,
                      self.windows.contains(where: { $0.window === key }) else { return }
                self.lastKeyWorkspaceWindow = key
                // 色の印は手前の1枚に付く。前面が変われば指す先も変わる。
                self.refreshWindowTintMenu()
                self.refreshWindowGroupMenu()
                // 覗いていた1枚をそのまま使い始めたなら、浮かせたままにしない。
                self.endWindowPreview()
                self.windowsPanel?.refreshIfVisible()
                self.edgeTabs.refreshWindowsOverview()
            }
        }
        // 明るさのボタンはウインドウごとにあるので、押された1枚だけでなく
        // 開いている全部へ配る。
        NotificationCenter.default.addObserver(
            forName: .workspaceAppearanceDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.windows.forEach { $0.applyAppearance() }
                self.windowsPanel?.window?.appearance = self.preferences.browserAppearance.nsAppearance
                self.refreshAppearanceMenus()
            }
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshInstallationIndicator() }
        }
        // モニタの並びが変わると、前の座標に居たウインドウは誰の画面でもない場所に
        // 取り残される。開いているのに見えない状態なので、その都度引き戻す。
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.windows.forEach { $0.rescueOffscreenWindow() } }
        }

        sessionsObserver = NotificationCenter.default.addObserver(
            forName: .terminalSessionsDidChange,
            object: sessionManager,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureSnapshot() }
        }
        captureSnapshot()
        observeForLiveState()

        Task.detached(priority: .utility) {
            SessionLogStore.pruneLogs()
        }

        if let crashSnapshot, crashSnapshot.isWorthRestoring {
            // ウインドウが画面に出てからシートを掛ける。
            Task { [weak self] in
                self?.offerRestore(of: crashSnapshot)
            }
        } else if let resumeSnapshot,
                  preferences.restoresWindows,
                  resumeSnapshot.windowDirectoryPaths.count > 1 {
            // 前回と同じ並びで開き直す。1枚だけだった回は、最後に見ていた
            // フォルダの復元（`restoreLastDirectory`）が同じ仕事をする。
            restoreWindowsOnly(from: resumeSnapshot)
        }
    }

    deinit {
        if let sessionsObserver {
            NotificationCenter.default.removeObserver(sessionsObserver)
        }
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    @discardableResult
    private func makeWindow(directory: URL) -> WorkspaceWindowController {
        let controller = WorkspaceWindowController(
            sessionManager: sessionManager,
            initialDirectory: directory,
            preferences: preferences,
            // Only the first window restores the saved frame; the rest cascade off
            // it, or they would all stack on the same rectangle.
            restoresFrame: windows.isEmpty,
            serial: nextWindowSerial
        )
        nextWindowSerial += 1
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.windows.removeAll { $0 === controller }
            self.captureSnapshot()
            self.liveState.setNeedsUpdate()
            self.windowsPanel?.refreshIfVisible()
            self.edgeTabs.refreshWindowsOverview()
        }
        controller.onSelectionChanged = { [weak self] in self?.liveState.setNeedsUpdate() }
        controller.onDirectoryChanged = { [weak self] in
            self?.liveState.setNeedsUpdate()
            self?.captureSnapshot()
            self?.refreshWindowTitles()
            self?.windowsPanel?.refreshIfVisible()
        }
        controller.onTintChanged = { [weak self] in
            self?.captureSnapshot()
            self?.refreshWindowTintMenu()
            self?.refreshWindowGroupMenu()
            self?.windowsPanel?.refreshIfVisible()
            self?.edgeTabs.refreshWindowsOverview()
        }
        controller.onWindowGroupChanged = { [weak self] in
            self?.captureSnapshot()
            self?.refreshWindowGroupMenu()
            self?.windowsPanel?.refreshIfVisible()
            self?.edgeTabs.refreshWindowsOverview()
        }
        controller.windowGroupMenuItemsProvider = { [weak self, weak controller] in
            guard let self, let controller else { return [] }
            return self.windowGroupMenuItems(for: controller)
        }
        controller.onManageTerminalSessions = { [weak self] in
            self?.showTerminalSessionsPanel()
        }
        windows.append(controller)
        applyInstallationIndicator(to: controller)
        captureSnapshot()
        refreshWindowTitles()
        windowsPanel?.refreshIfVisible()
        edgeTabs.refreshWindowsOverview()
        return controller
    }

    /// 同名フォルダのウインドウが複数あるときだけ、親フォルダ名を副題に添える。
    ///
    /// 「logs」を3枚開くとタイトルが全部同じになり、ウインドウメニューでもDockでも
    /// 選べない。常に親を出すと今度は冗長なので、重なったときだけにする。
    private func refreshWindowTitles() {
        var counts: [String: Int] = [:]
        for controller in windows {
            counts[controller.displayedDirectory.lastPathComponent, default: 0] += 1
        }
        for controller in windows {
            let directory = controller.displayedDirectory
            let name = directory.lastPathComponent
            let title = name.isEmpty ? directory.path : name
            let parent = directory.deletingLastPathComponent().lastPathComponent
            let ambiguous = (counts[name] ?? 0) > 1 && !parent.isEmpty
            controller.applyDisplayTitle(title, subtitle: ambiguous ? parent : "FinderAI")
        }
    }

    /// すでにそのフォルダを見ているウインドウ。あるなら新しく開かずそれを使う。
    private func window(showing url: URL) -> WorkspaceWindowController? {
        let target = url.standardizedFileURL
        return windows.first { $0.displayedDirectory.standardizedFileURL == target }
    }

    /// そのフォルダを前に出す。
    ///
    /// 探す順は「FinderAIのウインドウ → Finderのウインドウ → FinderAIの手前の
    /// ウインドウで移動」。すでに開いているものがあるなら、それを前に出すのが
    /// いちばん速く、窓も増えない。Finderを何枚も開いて使う人にとっては、その
    /// 中の1枚が本命の窓であることも多い。
    private func revealDirectory(_ url: URL) {
        if let existing = window(showing: url) {
            existing.show()
            return
        }
        if preferences.edgeTabsUsesFinderWindows, FinderWindowLocator.reveal(url) {
            return
        }
        let target = frontmostWindow ?? windows.first ?? workspace
        target.show()
        target.browser.navigate(to: url)
    }

    /// Updating the bundle does not update a running process. Keep that state
    /// visible in every window and in the Dock so a newly installed interaction
    /// is never mistaken for one that is already active.
    private func refreshInstallationIndicator() {
        restartRequired = WorkspaceBuildInfo.current.installationState == .restartRequired
        NSApp.dockTile.badgeLabel = restartRequired ? "更新" : nil
        windows.forEach(applyInstallationIndicator)
    }

    private func applyInstallationIndicator(to controller: WorkspaceWindowController) {
        controller.window?.subtitle = restartRequired ? "新版あり — 再起動で適用" : ""
    }

    // MARK: - Crash restoration

    /// 落ちる直前の構成を常に持っておく。書き込みはUserDefaultsへの小さなJSONで、
    /// 内容が変わったときだけ行う。
    private func captureSnapshot() {
        // 終了が始まったら、そこで見えていた構成のまま止める。
        //
        // 終了時はAppKitがウインドウを1枚ずつ閉じ、そのたびに`windowWillClose`が
        // ここを呼ぶ。最後には「0枚」で上書きされ、次の起動で戻すものが無くなる。
        // クラッシュではこの経路を通らないので、これまで表に出ていなかった。
        guard !isTerminating else { return }
        // パスと色は同じ並びで持つので、閉じた窓を落とすのも一度で行う。
        // 別々に compactMap すると、片方だけずれて別の窓の色が付く。
        let open = windows.filter { $0.window != nil }
        let snapshot = WorkspaceRestorationSnapshot(
            windowDirectoryPaths: open.map { $0.browser.currentDirectory.path },
            sessions: sessionManager.allSessions
                .filter(\.isRunning)
                .map { .init(directoryPath: $0.directoryURL.path, kind: $0.kind, target: $0.key.target) },
            windowTints: open.map { $0.manualTint?.rawValue ?? "" },
            windowGroups: open.map { $0.windowGroupName ?? "" }
        )
        guard snapshot != lastCapturedSnapshot else { return }
        lastCapturedSnapshot = snapshot
        restorationStore.snapshot = snapshot
    }

    private func offerRestore(of snapshot: WorkspaceRestorationSnapshot) {
        let alert = NSAlert()
        alert.messageText = "前回、FinderAIは正常に終了しませんでした"
        var lines = [
            "前回の構成（ウインドウ\(snapshot.windowDirectoryPaths.count)枚・Terminalセッション\(snapshot.sessions.count)件）を復元しますか？"
        ]
        if !snapshot.sessions.isEmpty {
            lines.append(sessionManager.persistenceEnabled
                ? "tmuxに残っている永続セッションへは再接続します。"
                : "Terminalは同じフォルダで新しく開始します（実行中だった内容は戻りません）。")
        }
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: "復元する")
        alert.addButton(withTitle: "復元しない")

        guard let window = windows.first?.window, window.isVisible else {
            if alert.runModal() == .alertFirstButtonReturn { performRestore(snapshot) }
            return
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.performRestore(snapshot)
        }
    }

    /// ウインドウの並びだけを開き直す。セッションには触らない。
    ///
    /// 正常終了からの再開はこちら。プロセスは自分で畳んだのだから、勝手に起こす
    /// のは行きすぎ——閉じた覚えのないウインドウだけを戻す。
    private func restoreWindowsOnly(from snapshot: WorkspaceRestorationSnapshot) {
        Task { [weak self] in
            guard let self else { return }
            for (index, path) in snapshot.windowDirectoryPaths.enumerated() {
                let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
                guard await Self.isReachableDirectory(url) else { continue }
                if index == 0 {
                    self.windows.first?.browser.navigate(to: url)
                    self.windows.first?.setTint(snapshot.tint(at: index))
                    self.windows.first?.setWindowGroupName(snapshot.groupName(at: index))
                } else if self.windows.count < Self.windowLimit {
                    if self.cascadePoint == .zero, let front = self.frontmostWindow {
                        self.cascadePoint = front.cascadeOrigin
                    }
                    let controller = self.makeWindow(directory: url)
                    controller.setTint(snapshot.tint(at: index))
                    controller.setWindowGroupName(snapshot.groupName(at: index))
                    self.cascadePoint = controller.cascade(from: self.cascadePoint)
                    controller.show()
                }
            }
        }
    }

    private func performRestore(_ snapshot: WorkspaceRestorationSnapshot) {
        Task { [weak self] in
            guard let self else { return }
            for (index, path) in snapshot.windowDirectoryPaths.enumerated() {
                let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
                // 消えたフォルダ（外部ボリュームなど）は黙って飛ばす。半端に
                // エラー状態のウインドウを並べても復元にはならない。
                guard await Self.isReachableDirectory(url) else { continue }
                if index == 0 {
                    self.windows.first?.browser.navigate(to: url)
                    self.windows.first?.setTint(snapshot.tint(at: index))
                    self.windows.first?.setWindowGroupName(snapshot.groupName(at: index))
                } else if self.windows.count < Self.windowLimit {
                    if self.cascadePoint == .zero, let front = self.frontmostWindow {
                        self.cascadePoint = front.cascadeOrigin
                    }
                    let controller = self.makeWindow(directory: url)
                    controller.setTint(snapshot.tint(at: index))
                    controller.setWindowGroupName(snapshot.groupName(at: index))
                    self.cascadePoint = controller.cascade(from: self.cascadePoint)
                    controller.show()
                }
            }
            for entry in snapshot.sessions {
                let url = URL(fileURLWithPath: entry.directoryPath, isDirectory: true)
                    .standardizedFileURL
                // sshは宛先で開き直す。tmuxで生きていればそこへ戻り、消えていれば
                // 繋ぎ直す（鍵が無ければパスワードを聞かれる——黙って消えるよりいい）。
                if entry.kind == .ssh {
                    if let target = entry.target {
                        _ = try? self.sessionManager.openServerSession(target: target)
                    }
                    continue
                }
                guard await Self.isReachableDirectory(url) else { continue }
                // CLIが消えている等の失敗は個別に握る。復元は全部か無かではない。
                _ = try? self.sessionManager.create(kind: entry.kind, directoryURL: url)
            }
            self.captureSnapshot()
        }
    }

    /// `applicationWillTerminate`から。ここに到達した終了だけがクラッシュ扱いを
    /// 免れる。
    func finalizeTermination() {
        restorationStore.markCleanShutdown()
        liveState.stop()
    }

    // MARK: - AIへ見せる写し

    private func observeForLiveState() {
        let names: [Notification.Name] = [
            .terminalSessionsDidChange,
            .terminalActiveSessionDidChange,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification
        ]
        liveStateObservers = names.map { name in
            NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.liveState.setNeedsUpdate() }
            }
        }
        liveState.setNeedsUpdate()
    }

    private func makeLiveState() -> FinderAILiveState {
        let front = frontmostWindow
        return LiveStateBuilder.state(
            windows: windows.map { controller in
                LiveStateBuilder.Window(
                    number: controller.serial,
                    folder: controller.displayedDirectory,
                    otherPaneFolder: controller.otherPaneDirectory,
                    isFrontmost: controller === front,
                    isMinimized: controller.window?.isMiniaturized == true,
                    selection: controller.browser.selectedURLs,
                    shownSession: controller.shownSession
                )
            },
            sessionManager: sessionManager,
            appVersion: WorkspaceBuildInfo.runningVersion,
            allowsSessionControl: preferences.allowsSessionControl
        )
    }

    /// New windows open on the key window's folder, which is nearly always what
    /// "another window of this" means.
    @objc func newWindow() {
        guard windows.count < Self.windowLimit else {
            let alert = NSAlert()
            alert.messageText = "ウインドウは\(Self.windowLimit)個までです"
            alert.informativeText = "使っていないウインドウを閉じてから開いてください。"
            if let window = NSApp.keyWindow {
                alert.beginSheetModal(for: window)
            } else {
                alert.runModal()
            }
            return
        }

        let front = frontmostWindow
        // 開く先を決めてあるならそこ。決めていなければ従来どおり手前と同じ。
        let directory = preferences.newWindowDirectory
            ?? front?.browser.currentDirectory
            ?? Self.defaultDirectory()
        // Seed the walk from the window this one came from, then let it run.
        if cascadePoint == .zero, let front {
            cascadePoint = front.cascadeOrigin
        }
        let controller = makeWindow(directory: directory)
        cascadePoint = controller.cascade(from: cascadePoint)
        controller.show()
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let controller = SettingsWindowController(
                sessionManager: sessionManager,
                preferences: preferences
            )
            controller.onEdgeTabsChanged = { [weak self] in
                self?.edgeTabs.reload()
            }
            // 設定は全ウインドウに効く。開いているウインドウが古い辺のままだと、
            // 「設定したのに変わらない」ように見える。
            controller.onTerminalEdgeChanged = { [weak self] edge in
                self?.windows.forEach { $0.applyTerminalEdge(edge) }
            }
            // 濃さは全ウインドウ共通の設定。掴んで動かしているあいだ、
            // 色を付けた窓がその場で変わる。
            controller.onWindowTintStrengthChanged = { [weak self] in
                self?.windows.forEach { $0.refreshTintStrength() }
            }
            controller.onAIAccessChanged = { [weak self] in
                self?.liveState.setNeedsUpdate()
            }
            settingsWindow = controller
        }
        settingsWindow?.show()
    }

    /// アプリ内の全セッションとtmux残存の俯瞰。tmuxが無くてもアプリ内セッションの
    /// 管理はできるので、ゲートは掛けない。
    @objc func showTerminalSessionsPanel() {
        if sessionsPanel == nil {
            let panel = TerminalSessionsPanelController(sessionManager: sessionManager)
            panel.onOpenFolder = { [weak self] url in
                guard let self else { return }
                let target = self.frontmostWindow ?? self.windows.first
                if let target {
                    target.browser.navigate(to: url)
                    target.show()
                } else {
                    let controller = self.makeWindow(directory: url)
                    controller.show()
                }
            }
            panel.onRevealFolder = { [weak self] url in
                guard let self else { return }
                let target = self.frontmostWindow ?? self.windows.first
                if let target {
                    target.browser.navigate(to: url)
                    target.showTerminal()
                    target.show()
                } else {
                    let controller = self.makeWindow(directory: url)
                    controller.showTerminal()
                    controller.show()
                }
            }
            sessionsPanel = panel
        }
        sessionsPanel?.show()
    }

    /// ⌃⌘Y。横目の窓を出す・閉じる。
    @objc func toggleYokomeWindow() {
        yokomeWindow.toggle()
    }

    /// 開いているウインドウの一覧。何十枚も開くので、ウインドウメニューの並び
    /// だけでは足りない——あちらはタイトルしか出ず、同名フォルダが並ぶと選べない。
    @objc func showWindowsPanel() {
        if windowsPanel == nil {
            let panel = WorkspaceWindowsPanelController()
            panel.rowsProvider = { [weak self] in self?.windowRows() ?? [] }
            panel.onSelect = { [weak self] id in
                // 押したら確定。浮かせていたぶんを下ろしてから、正面に持ってくる。
                self?.endWindowPreview()
                self?.windows.first { ObjectIdentifier($0) == id }?.show()
            }
            panel.onClose = { [weak self] id in
                self?.windows.first { ObjectIdentifier($0) == id }?.window?.performClose(nil)
            }
            panel.onOpenNew = { [weak self] in self?.newWindow() }
            panel.onPreview = { [weak self] id in self?.previewWindow(id) }
            panel.onEndPreview = { [weak self] in self?.endWindowPreview() }
            panel.groupActions = makeWindowGroupActions()
            panel.window?.appearance = preferences.browserAppearance.nsAppearance
            windowsPanel = panel
        }
        windowsPanel?.show()
    }

    /// 一覧のカードに触れているあいだ、そのウインドウを仮に前へ出す。
    ///
    /// カードには名前と置き場所しか書けない。同じフォルダを何枚も開いていると
    /// それでも足りず、結局どれか当てる作業が残る——中身を見せてしまうのが早い。
    /// 「仮に」なので、離れれば元の並びへ戻す。
    private func previewWindow(_ id: ObjectIdentifier) {
        guard let target = windows.first(where: { ObjectIdentifier($0) == id })?.window else { return }
        clearWindowPeek()
        switch preferences.windowPeek {
        case .off:
            return
        case .lift:
            target.level = Self.previewLevel
            previewLifted = target
            // 枠も一緒に回す。前に出すだけだと、覗いた1枚と元から手前にいた
            // 1枚が並んだとき、どちらを見ているのか分からない。
            peekOutline.show(around: target.frame)
        case .outline:
            peekOutline.show(around: target.frame)
        case .thumbnail:
            let list = edgeTabs.presentedWindowsList
            let panel = windowsPanel?.window
            let anchor = list?.frame
                ?? (panel?.isVisible == true ? panel?.frame : nil)
                ?? target.frame
            let edge = list?.edge ?? .right
            let screen = (target.screen ?? NSScreen.main)?.visibleFrame ?? .zero
            // 撮るのは非同期。返るころには別の行へ移っているかもしれないので、
            // 次の覗きが始まったら取り消す。
            peekTask?.cancel()
            peekTask = Task { [weak self] in
                let image = await WindowPeekThumbnail.snapshot(of: target)
                guard !Task.isCancelled, let self else { return }
                guard let image else {
                    // 撮れないなら枠で代える。許可がないだけかもしれないし、
                    // 覗いて何も起きないよりは場所が分かるほうがいい。
                    self.peekOutline.show(around: target.frame)
                    return
                }
                self.peekThumbnail.show(image, besides: anchor, edge: edge, on: screen)
            }
        }
        // 独立した一覧は上に残す。前に出した拍子に隠れると、次の行へ移れない。
        raiseWindowsPanelIfVisible()
    }

    /// 覗くのをやめた。出していたものを引っ込め、浮かせた1枚を元の高さへ戻す。
    ///
    /// 重なりそのものを操作する作りから改めた経緯がある。`orderFront`で前に出すと
    /// 戻し方が要るが、`order(.below:)`はこのアプリが前面にいないと効かない——
    /// 袖は非アクティブのまま使うので、その状況が常態だった。
    private func endWindowPreview() {
        clearWindowPeek()
    }

    private func clearWindowPeek() {
        peekTask?.cancel()
        peekTask = nil
        previewLifted?.level = .normal
        previewLifted = nil
        peekOutline.hide()
        peekThumbnail.hide()
    }

    var currentWindowPeek: WorkspaceWindowPeek { preferences.windowPeek }

    @objc func setBrowserAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = WorkspaceAppearance(rawValue: raw) else { return }
        preferences.browserAppearance = mode
        NotificationCenter.default.post(name: .workspaceAppearanceDidChange, object: nil)
    }

    @objc func setTerminalAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = WorkspaceAppearance(rawValue: raw) else { return }
        preferences.terminalAppearance = mode
        NotificationCenter.default.post(name: .workspaceAppearanceDidChange, object: nil)
    }

    @objc func increaseTerminalFontSize() {
        stepTerminalFontSize(by: 1)
    }

    @objc func decreaseTerminalFontSize() {
        stepTerminalFontSize(by: -1)
    }

    @objc func resetTerminalFontSize() {
        preferences.terminalFontSize = WorkspacePreferences.defaultTerminalFontSize
        NotificationCenter.default.post(
            name: .terminalFontSizeDidChange,
            object: nil,
            userInfo: ["fontSize": preferences.terminalFontSize]
        )
    }

    private func stepTerminalFontSize(by delta: Double) {
        preferences.terminalFontSize = preferences.terminalFontSize + delta
        NotificationCenter.default.post(
            name: .terminalFontSizeDidChange,
            object: nil,
            userInfo: ["fontSize": preferences.terminalFontSize]
        )
    }

    private func refreshAppearanceMenus() {
        for (title, current) in [
            ("ファイル一覧の明るさ", preferences.browserAppearance.rawValue),
            ("ターミナルの明るさ", preferences.terminalAppearance.rawValue)
        ] {
            guard let submenu = NSApp.mainMenu?
                .items.compactMap(\.submenu).first(where: { $0.title == "表示" })?
                .items.first(where: { $0.submenu?.title == title })?
                .submenu else { continue }
            for item in submenu.items {
                guard let raw = item.representedObject as? String else { continue }
                item.state = raw == current ? .on : .off
            }
        }
    }

    private func refreshWindowPeekMenu() {
        guard let submenu = NSApp.mainMenu?
            .items.compactMap(\.submenu).first(where: { $0.title == "表示" })?
            .items.first(where: { $0.submenu?.title == "ウインドウ一覧の覗き方" })?
            .submenu else { return }
        let current = preferences.windowPeek.rawValue
        for item in submenu.items {
            guard let raw = item.representedObject as? String else { continue }
            item.state = raw == current ? .on : .off
        }
    }

    /// 手前のウインドウ1枚に目印の色を掛ける。
    ///
    /// 覚える単位は窓ごと。アプリ全体で一色では「どれがどれか」に答えられないし、
    /// フォルダごとにすると、同じフォルダを2枚開いたときに区別が付かない。
    @objc func setWindowTint(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        // keyWindowが無いとき（メニューを開いた拍子や、パネルがkeyのとき）に
        // 最初に作った窓へ落ちると、見ている窓ではなく別の窓に色が付く——
        // 実機で踏んだ。その順序は`frontmostWindow`が持っている。
        guard let target = frontmostWindow else { return }
        // 保存とメニューの印の引き直しは`onTintChanged`が受ける。
        // ボタンから選んでもメニューから選んでも同じ道を通す。
        target.setTint(WorkspaceWindowTint.decoded(raw.isEmpty ? nil : raw))
    }

    /// 印は**手前のウインドウ**の色に付く。設定ではなく窓ごとの状態なので、
    /// 前面が入れ替わるたびに引き直す。
    private func refreshWindowTintMenu() {
        guard let submenu = NSApp.mainMenu?
            .items.compactMap(\.submenu).first(where: { $0.title == "表示" })?
            .items.first(where: { $0.submenu?.title == "このウインドウの色" })?
            .submenu else { return }
        let current = frontmostWindow?.tint?.rawValue ?? ""
        for item in submenu.items {
            guard let raw = item.representedObject as? String else { continue }
            item.state = raw == current ? .on : .off
        }
    }

    // MARK: - ウインドウグルーピング

    private struct WindowGroupAssignmentTarget {
        weak var controller: WorkspaceWindowController?
        let groupName: String?
    }

    private struct WindowTintAssignmentTarget {
        weak var controller: WorkspaceWindowController?
        let tint: WorkspaceWindowTint?
    }

    private struct WindowGroupActionTarget {
        let key: WorkspaceWindowGroupKey
    }

    private func makeWindowGroupActions() -> WorkspaceWindowGroupActions {
        WorkspaceWindowGroupActions(
            onBringGroupToFront: { [weak self] key in
                self?.endWindowPreview()
                self?.bringWindowGroupToFront(key)
            },
            onFocusOnlyGroup: { [weak self] key in
                self?.endWindowPreview()
                self?.focusOnlyWindowGroup(key)
            },
            onMoveGroupToActiveSpace: { [weak self] key in
                self?.endWindowPreview()
                self?.moveWindowGroupToActiveSpace(key, tileAfterMove: false)
            },
            onMoveAndTileGroupToActiveSpace: { [weak self] key in
                self?.endWindowPreview()
                self?.moveWindowGroupToActiveSpace(key, tileAfterMove: true)
            },
            onToggleGroupAllSpaces: { [weak self] key in
                self?.endWindowPreview()
                self?.toggleWindowGroupAllSpaces(key)
            },
            isGroupOnAllSpaces: { [weak self] key in
                self?.isWindowGroupOnAllSpaces(key) ?? false
            },
            onTileGroup: { [weak self] key in
                self?.endWindowPreview()
                self?.tileWindowGroup(key)
            },
            onMergeGroupTabs: { [weak self] key in
                self?.endWindowPreview()
                self?.mergeWindowGroupIntoTabs(key)
            },
            onSplitGroupTabs: { [weak self] key in
                self?.endWindowPreview()
                self?.splitWindowGroupTabs(key)
            },
            onMiniaturizeGroup: { [weak self] key in
                self?.endWindowPreview()
                self?.miniaturizeWindowGroup(key)
            },
            windowMenuProvider: { [weak self] id in
                self?.windowRowContextMenu(for: id)
            }
        )
    }

    private func existingNamedWindowGroups() -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for controller in windows {
            if let name = controller.windowGroupName, seen.insert(name).inserted {
                ordered.append(name)
            }
        }
        return ordered
    }

    private func windows(in key: WorkspaceWindowGroupKey) -> [WorkspaceWindowController] {
        windows.filter { $0.windowGroupKey == key && $0.window != nil }
    }

    /// 指定グループの全ウインドウをまとめて前面へ呼び出す（最小化中も戻す）。
    func bringWindowGroupToFront(_ key: WorkspaceWindowGroupKey) {
        let members = windows(in: key)
        guard !members.isEmpty else { return }
        for controller in members {
            if controller.window?.isMiniaturized == true {
                controller.window?.deminiaturize(nil)
            }
            controller.window?.orderFrontRegardless()
        }
        members.last?.show()
        windowsPanel?.refreshIfVisible()
    }

    /// 指定グループだけを前面に残し、他グループの FinderAI ウインドウを一括で Dock へしまう。
    func focusOnlyWindowGroup(_ key: WorkspaceWindowGroupKey) {
        let members = windows(in: key)
        guard !members.isEmpty else { return }
        let memberIDs = Set(members.map(ObjectIdentifier.init))
        for controller in windows where !memberIDs.contains(ObjectIdentifier(controller)) {
            if controller.window?.isMiniaturized == false {
                controller.window?.miniaturize(nil)
            }
        }
        bringWindowGroupToFront(key)
    }

    /// 指定グループのウインドウをまとめて Dock へしまう。
    func miniaturizeWindowGroup(_ key: WorkspaceWindowGroupKey) {
        let members = windows(in: key)
        for controller in members where controller.window?.isMiniaturized == false {
            controller.window?.miniaturize(nil)
        }
        windowsPanel?.refreshIfVisible()
    }

    /// 指定グループの全ウインドウを、いま開いている仮想デスクトップ（操作スペース）へまとめて移動する。
    ///
    /// AppKit 標準の `.moveToActiveSpace` を一時的に付与して前面化したあと元へ戻すことで、
    /// 非公開 API を使わずにグループごと現在の仮想デスクトップへ移動・定着させられる。
    func moveWindowGroupToActiveSpace(
        _ key: WorkspaceWindowGroupKey,
        tileAfterMove: Bool = false
    ) {
        let members = windows(in: key)
        guard !members.isEmpty else { return }
        var toSettle: [(NSWindow, NSWindow.CollectionBehavior)] = []
        for controller in members {
            guard let window = controller.window else { continue }
            let original = window.collectionBehavior
            // `.canJoinAllSpaces` と `.moveToActiveSpace` は同時指定できないため必ず先に外す。
            var moving = original
            moving.remove(.canJoinAllSpaces)
            moving.insert(.moveToActiveSpace)
            window.collectionBehavior = moving
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.orderFrontRegardless()
            var settled = original
            settled.remove(.moveToActiveSpace)
            settled.remove(.canJoinAllSpaces)
            toSettle.append((window, settled))
        }
        members.last?.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            for (window, settled) in toSettle {
                window.collectionBehavior = settled
            }
            if tileAfterMove {
                self?.tileWindowGroup(key)
            }
            self?.windowsPanel?.refreshIfVisible()
            self?.edgeTabs.refreshWindowsOverview()
        }
    }

    /// 指定グループの全ウインドウが「すべての仮想デスクトップに表示（常駐）」になっているか。
    func isWindowGroupOnAllSpaces(_ key: WorkspaceWindowGroupKey) -> Bool {
        let members = windows(in: key)
        guard !members.isEmpty else { return false }
        return members.allSatisfy {
            $0.window?.collectionBehavior.contains(.canJoinAllSpaces) == true
        }
    }

    /// 指定グループの全ウインドウを「すべての仮想デスクトップに表示」するか、現在のデスクトップへ固定するか切り替える。
    func toggleWindowGroupAllSpaces(_ key: WorkspaceWindowGroupKey) {
        let members = windows(in: key)
        guard !members.isEmpty else { return }
        let enableAllSpaces = !isWindowGroupOnAllSpaces(key)
        for controller in members {
            guard let window = controller.window else { continue }
            var behavior = window.collectionBehavior
            behavior.remove(.moveToActiveSpace)
            if enableAllSpaces {
                behavior.insert(.canJoinAllSpaces)
            } else {
                behavior.remove(.canJoinAllSpaces)
            }
            window.collectionBehavior = behavior
        }
        windowsPanel?.refreshIfVisible()
    }

    /// 指定グループのウインドウを重ならないように画面へタイル整列する。
    func tileWindowGroup(_ key: WorkspaceWindowGroupKey) {
        let members = windows(in: key)
        guard !members.isEmpty else { return }
        // タブ結合されている窓は整列前に別ウインドウへほどく。
        splitWindowGroupTabs(key)
        let screen = (members.first?.window?.screen ?? frontmostWindow?.window?.screen ?? NSScreen.main)
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frames = WorkspaceWindowTileLayout.frames(count: members.count, in: visibleFrame)
        for (controller, rect) in zip(members, frames) {
            guard let window = controller.window else { continue }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.setFrame(rect, display: true, animate: true)
            window.orderFrontRegardless()
        }
        members.first?.show()
        windowsPanel?.refreshIfVisible()
        edgeTabs.refreshWindowsOverview()
    }

    /// 指定グループの複数ウインドウを macOS 標準の 1 枚のタブ付きウインドウへ結合する。
    func mergeWindowGroupIntoTabs(_ key: WorkspaceWindowGroupKey) {
        let members = windows(in: key)
        guard members.count >= 2 else { return }
        // すでに前面に近い窓をホストにする。
        let front = lastKeyWorkspaceWindow ?? NSApp.keyWindow
        let hostController = members.first { $0.window === front } ?? members[0]
        guard let hostWindow = hostController.window else { return }
        if hostWindow.isMiniaturized { hostWindow.deminiaturize(nil) }

        for otherController in members where otherController !== hostController {
            guard let otherWindow = otherController.window else { continue }
            if otherWindow.isMiniaturized { otherWindow.deminiaturize(nil) }
            let alreadyTabbed = hostWindow.tabbedWindows?.contains(where: { $0 === otherWindow }) == true
            if !alreadyTabbed {
                hostWindow.addTabbedWindow(otherWindow, ordered: .above)
            }
        }
        if hostWindow.tabGroup?.isTabBarVisible == false {
            hostWindow.toggleTabBar(nil)
        }
        hostController.show()
        windowsPanel?.refreshIfVisible()
        edgeTabs.refreshWindowsOverview()
    }

    /// 指定グループ内でタブ結合されているウインドウをそれぞれ独立ウインドウへ分離する。
    func splitWindowGroupTabs(_ key: WorkspaceWindowGroupKey) {
        let members = windows(in: key)
        var seenHosts: Set<ObjectIdentifier> = []
        for controller in members {
            guard let window = controller.window,
                  let tabGroup = window.tabGroup,
                  tabGroup.windows.count > 1 else { continue }
            let groupID = ObjectIdentifier(tabGroup)
            if seenHosts.insert(groupID).inserted {
                // 先頭タブはその場に残し、2 枚目以降を分離する。
                continue
            }
            window.moveTabToNewWindow(nil)
        }
        windowsPanel?.refreshIfVisible()
        edgeTabs.refreshWindowsOverview()
    }

    private func promptWindowGroup(for controller: WorkspaceWindowController) {
        let alert = NSAlert()
        alert.messageText = "ウインドウグループを設定"
        alert.informativeText = "同じグループ名を付けたウインドウ同士を一覧でまとめ、一括で前面表示・整列・タブ結合できます。"
        alert.addButton(withTitle: "設定")
        alert.addButton(withTitle: "キャンセル")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "例：査読、個人開発、設計"
        field.stringValue = controller.windowGroupName ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        let apply: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            controller.setWindowGroupName(field.stringValue)
        }
        if let window = controller.window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: apply)
        } else {
            apply(alert.runModal())
        }
    }

    private func buildWindowGroupAssignmentMenu(for controller: WorkspaceWindowController) -> NSMenu {
        let submenu = NSMenu(title: "このウインドウのグループ")
        let existing = existingNamedWindowGroups()
        for name in existing {
            let item = NSMenuItem(
                title: name,
                action: #selector(assignWindowGroupFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = WindowGroupAssignmentTarget(controller: controller, groupName: name)
            item.state = controller.windowGroupName == name ? .on : .off
            submenu.addItem(item)
        }
        if !existing.isEmpty {
            submenu.addItem(.separator())
        }
        let create = NSMenuItem(
            title: "新しいグループ名を設定…",
            action: #selector(promptWindowGroupFromMenu(_:)),
            keyEquivalent: ""
        )
        create.target = self
        create.representedObject = WindowGroupAssignmentTarget(controller: controller, groupName: nil)
        submenu.addItem(create)

        if controller.windowGroupName != nil {
            let clear = NSMenuItem(
                title: "グループから外す",
                action: #selector(assignWindowGroupFromMenu(_:)),
                keyEquivalent: ""
            )
            clear.target = self
            clear.representedObject = WindowGroupAssignmentTarget(controller: controller, groupName: nil)
            submenu.addItem(clear)
        }
        return submenu
    }

    private func windowGroupMenuItems(for controller: WorkspaceWindowController) -> [NSMenuItem] {
        var items: [NSMenuItem] = []

        let groupItem = NSMenuItem(title: "ウインドウのグループ", action: nil, keyEquivalent: "")
        groupItem.submenu = buildWindowGroupAssignmentMenu(for: controller)
        items.append(groupItem)

        let key = controller.windowGroupKey
        let peerCount = windows(in: key).count
        if peerCount >= 2 {
            let groupOpsTitle = "「\(key.shortTitle)」(\(peerCount)枚) を操作"
            let opsMenu = NSMenu(title: groupOpsTitle)
            func addOp(_ title: String, _ selector: Selector) {
                let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
                entry.target = self
                entry.representedObject = WindowGroupActionTarget(key: key)
                opsMenu.addItem(entry)
            }
            addOp("すべて前面に出す", #selector(bringWindowGroupFromMenu(_:)))
            addOp("このグループだけ残して他をしまう", #selector(focusOnlyWindowGroupFromMenu(_:)))
            opsMenu.addItem(.separator())
            addOp("今の仮想デスクトップへまとめて移動", #selector(moveWindowGroupToActiveSpaceFromMenu(_:)))
            addOp("今の仮想デスクトップへ移動して整列", #selector(moveAndTileWindowGroupToActiveSpaceFromMenu(_:)))
            let allSpaces = NSMenuItem(
                title: "すべての仮想デスクトップに表示",
                action: #selector(toggleWindowGroupAllSpacesFromMenu(_:)),
                keyEquivalent: ""
            )
            allSpaces.target = self
            allSpaces.representedObject = WindowGroupActionTarget(key: key)
            allSpaces.state = isWindowGroupOnAllSpaces(key) ? .on : .off
            opsMenu.addItem(allSpaces)
            opsMenu.addItem(.separator())
            addOp("並べて整列（タイル配置）", #selector(tileWindowGroupFromMenu(_:)))
            addOp("タブで 1 枚に結合", #selector(mergeWindowGroupTabsFromMenu(_:)))
            addOp("タブを別ウインドウに分離", #selector(splitWindowGroupTabsFromMenu(_:)))
            opsMenu.addItem(.separator())
            addOp("まとめてしまう", #selector(miniaturizeWindowGroupFromMenu(_:)))

            let opsItem = NSMenuItem(title: groupOpsTitle, action: nil, keyEquivalent: "")
            opsItem.submenu = opsMenu
            items.append(opsItem)
        }
        return items
    }

    private func windowRowContextMenu(for id: ObjectIdentifier) -> NSMenu? {
        guard let controller = windows.first(where: { ObjectIdentifier($0) == id }) else { return nil }
        let menu = NSMenu(title: "ウインドウ操作")

        let groupSub = NSMenuItem(title: "ウインドウのグループ", action: nil, keyEquivalent: "")
        groupSub.submenu = buildWindowGroupAssignmentMenu(for: controller)
        menu.addItem(groupSub)

        let tintMenu = NSMenu(title: "ウインドウの色")
        let none = NSMenuItem(title: "色なし（自動継承）", action: #selector(assignWindowTintFromMenu(_:)), keyEquivalent: "")
        none.target = self
        none.representedObject = WindowTintAssignmentTarget(controller: controller, tint: nil)
        none.state = controller.manualTint == nil ? .on : .off
        tintMenu.addItem(none)
        tintMenu.addItem(.separator())
        for tint in WorkspaceWindowTint.allCases {
            let entry = NSMenuItem(title: tint.title, action: #selector(assignWindowTintFromMenu(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = WindowTintAssignmentTarget(controller: controller, tint: tint)
            entry.image = WorkspaceWindowTintPalette.swatch(for: tint)
            entry.state = controller.manualTint == tint ? .on : .off
            tintMenu.addItem(entry)
        }
        let tintSub = NSMenuItem(title: "ウインドウの色", action: nil, keyEquivalent: "")
        tintSub.submenu = tintMenu
        menu.addItem(tintSub)

        if (controller.window?.tabbedWindows?.count ?? 0) > 1 {
            menu.addItem(.separator())
            let detach = NSMenuItem(title: "タブを別ウインドウに分離", action: #selector(detachWindowTabFromMenu(_:)), keyEquivalent: "")
            detach.target = self
            detach.representedObject = WindowGroupAssignmentTarget(controller: controller, groupName: nil)
            menu.addItem(detach)
        }
        return menu
    }

    private func refreshWindowGroupMenu() {
        guard let windowMenu = NSApp.mainMenu?
            .items.compactMap(\.submenu).first(where: { $0.title == "ウインドウ" }),
              let groupMenuItem = windowMenu.items.first(where: { $0.title == "このウインドウのグループ" }),
              let target = frontmostWindow ?? windows.first else { return }
        groupMenuItem.submenu = buildWindowGroupAssignmentMenu(for: target)
    }

    @objc private func assignWindowGroupFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupAssignmentTarget,
              let controller = target.controller ?? frontmostWindow else { return }
        controller.setWindowGroupName(target.groupName)
    }

    @objc private func assignWindowTintFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowTintAssignmentTarget,
              let controller = target.controller ?? frontmostWindow else { return }
        controller.setTint(target.tint)
    }

    @objc private func promptWindowGroupFromMenu(_ sender: NSMenuItem) {
        let controller = (sender.representedObject as? WindowGroupAssignmentTarget)?.controller
            ?? frontmostWindow
        guard let controller else { return }
        promptWindowGroup(for: controller)
    }

    @objc private func detachWindowTabFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupAssignmentTarget,
              let window = target.controller?.window else { return }
        window.moveTabToNewWindow(nil)
        windowsPanel?.refreshIfVisible()
    }

    @objc private func bringWindowGroupFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupActionTarget else { return }
        bringWindowGroupToFront(target.key)
    }

    @objc private func focusOnlyWindowGroupFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupActionTarget else { return }
        focusOnlyWindowGroup(target.key)
    }

    @objc private func moveWindowGroupToActiveSpaceFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupActionTarget else { return }
        moveWindowGroupToActiveSpace(target.key, tileAfterMove: false)
    }

    @objc private func moveAndTileWindowGroupToActiveSpaceFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupActionTarget else { return }
        moveWindowGroupToActiveSpace(target.key, tileAfterMove: true)
    }

    @objc private func toggleWindowGroupAllSpacesFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupActionTarget else { return }
        toggleWindowGroupAllSpaces(target.key)
    }

    @objc private func tileWindowGroupFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupActionTarget else { return }
        tileWindowGroup(target.key)
    }

    @objc private func mergeWindowGroupTabsFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupActionTarget else { return }
        mergeWindowGroupIntoTabs(target.key)
    }

    @objc private func splitWindowGroupTabsFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupActionTarget else { return }
        splitWindowGroupTabs(target.key)
    }

    @objc private func miniaturizeWindowGroupFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? WindowGroupActionTarget else { return }
        miniaturizeWindowGroup(target.key)
    }

    @objc func bringFrontWindowGroupToFront() {
        guard let target = frontmostWindow else { return }
        bringWindowGroupToFront(target.windowGroupKey)
    }

    @objc func moveFrontWindowGroupToActiveSpace() {
        guard let target = frontmostWindow else { return }
        moveWindowGroupToActiveSpace(target.windowGroupKey, tileAfterMove: false)
    }

    @objc func toggleFrontWindowGroupAllSpaces() {
        guard let target = frontmostWindow else { return }
        toggleWindowGroupAllSpaces(target.windowGroupKey)
    }

    @objc func tileFrontWindowGroup() {
        guard let target = frontmostWindow else { return }
        tileWindowGroup(target.windowGroupKey)
    }

    @objc func mergeFrontWindowGroupIntoTabs() {
        guard let target = frontmostWindow else { return }
        mergeWindowGroupIntoTabs(target.windowGroupKey)
    }

    @objc func miniaturizeFrontWindowGroup() {
        guard let target = frontmostWindow else { return }
        miniaturizeWindowGroup(target.windowGroupKey)
    }

    /// 覗き方を選ぶ。縮小はここで許可を確かめる——覗いた拍子に許可を訊かれる
    /// のは唐突なので、選んだ時点で1度だけ。
    @objc func setWindowPeek(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = WorkspaceWindowPeek(rawValue: raw) else { return }
        if mode == .thumbnail, !WindowPeekThumbnail.isPermitted {
            let granted = CGRequestScreenCaptureAccess()
            if !granted {
                let alert = NSAlert()
                alert.messageText = "「画面収録」の許可が要ります"
                alert.informativeText = """
                システム設定 → プライバシーとセキュリティ → 画面収録 でFinderAIを許可すると、\
                覗いた1枚の中身を縮小して出せます。許可するまでは枠で場所を示します。
                """
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }
        preferences.windowPeek = mode
        sender.menu?.items.forEach { $0.state = ($0 === sender) ? .on : .off }
    }

    /// 開いているときだけ前に戻す。閉じている一覧を開いてしまわない。
    private func raiseWindowsPanelIfVisible() {
        guard let panel = windowsPanel?.window, panel.isVisible else { return }
        panel.orderFrontRegardless()
    }

    private func windowRows() -> [WorkspaceWindowsPanelController.Row] {
        // 一覧パネルがkeyになっても、直前まで前にいたウインドウを前面として扱う。
        let front = lastKeyWorkspaceWindow ?? NSApp.keyWindow
        return windows.map { controller in
            let directory = controller.displayedDirectory
            let frame = controller.window?.frame ?? .zero
            let screen = controller.window?.screen ?? NSScreen.main
            let baseName = directory.lastPathComponent.isEmpty
                ? directory.path
                : directory.lastPathComponent
            return .init(
                id: ObjectIdentifier(controller),
                serial: controller.serial,
                name: baseName,
                parent: directory.deletingLastPathComponent().path(percentEncoded: false),
                path: directory.path(percentEncoded: false),
                runningSessions: sessionManager.sessions(for: directory)
                    .filter(\.isRunning).count,
                isFrontmost: controller.window === front,
                tint: controller.tint,
                groupName: controller.windowGroupName,
                isMiniaturized: controller.window?.isMiniaturized == true,
                isTabbed: (controller.window?.tabbedWindows?.count ?? 0) > 1,
                isOnActiveSpace: controller.window?.isOnActiveSpace ?? true,
                windowFrame: frame,
                screenFrame: screen?.visibleFrame ?? .zero,
                screenName: Self.screenName(for: screen),
                sizeText: "\(Int(frame.width))×\(Int(frame.height))"
            )
        }
    }

    /// 「主画面」「外部1」のように、どのモニタかを短く言う。
    private static func screenName(for screen: NSScreen?) -> String {
        guard let screen else { return "画面" }
        guard let index = NSScreen.screens.firstIndex(of: screen) else { return "画面" }
        return index == 0 ? "主画面" : "外部\(index)"
    }

    /// いま見ているフォルダを画面の縁に置く／外す。
    @objc func toggleEdgeTabForCurrentFolder() {
        let target = frontmostWindow ?? windows.first
        guard let directory = target?.browser.currentDirectory else { return }
        guard edgeTabs.canAdd(directory) else {
            let alert = NSAlert()
            alert.messageText = "画面端に置けるのは\(WorkspaceEdgeTabs.capacity)個までです"
            alert.informativeText = "どれかのタブを右クリックして「画面端から外す」を選ぶと空きが作れます。"
            alert.addButton(withTitle: "OK")
            if let window = target?.window, window.isVisible {
                alert.beginSheetModal(for: window)
            } else {
                alert.runModal()
            }
            return
        }
        edgeTabs.toggle(directory)
    }

    /// 縁のタブをまとめて消す／戻す。登録は消さないので、戻せば同じ並びが出る。
    @objc func toggleEdgeTabsVisibility() {
        edgeTabs.setEnabled(!edgeTabs.isEnabledSetting)
    }

    @objc func toggleEdgeTabsSide() {
        edgeTabs.setEdge(edgeTabs.currentEdge.opposite)
    }

    /// 普段は画面の外へ引っ込め、縁に触れたときだけ滑り出す。
    @objc func toggleEdgeTabsAutoHide() {
        edgeTabs.setAutoHide(!edgeTabs.isAutoHiding)
    }

    private var cascadePoint: NSPoint = .zero

    /// いま相手にすべきワークスペースの窓。
    ///
    /// `NSApp.keyWindow`だけでは足りない。**袖は非アクティブのまま使う場所で、
    /// アプリが非アクティブなあいだkeyWindowは無い。** そこで配列の先頭——
    /// 最初に作った窓——へ落ちていたので、袖から何かを開くたび、見ていた窓では
    /// なく別の窓が前に出て、その窓の中身だけが書き換わっていた。
    /// 最後にkeyだったワークスペース窓を間に挟む。
    private var frontmostWindow: WorkspaceWindowController? {
        windows.first { $0.window === NSApp.keyWindow }
            ?? windows.first { $0.window === lastKeyWorkspaceWindow }
            ?? windows.first { $0.window?.isVisible == true }
    }

    /// The window opens on the always-known home URL first, then moves to the
    /// previous folder once it is confirmed to exist.
    ///
    /// The check has to stay off the launch path: `fileExists` on a protected or
    /// File Provider folder blocks, and doing it before the first window is what
    /// made launch take 15 seconds instead of 0.4.
    private func restoreLastDirectory() {
        guard let candidate = preferences.lastDirectory,
              candidate != Self.defaultDirectory() else { return }
        Task { [weak self] in
            guard await Self.isReachableDirectory(candidate) else { return }
            self?.workspace.browser.navigate(to: candidate)
        }
    }

    /// `nonisolated` so the blocking `fileExists` runs off the main actor.
    nonisolated static func isReachableDirectory(_ url: URL) async -> Bool {
        await Task.detached(priority: .utility) {
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(
                atPath: url.path,
                isDirectory: &isDirectory
            )
            return exists && isDirectory.boolValue
        }.value
    }

    /// Clicking the Dock icon with every window closed has to produce a window,
    /// not silently do nothing.
    /// Finderの「このアプリケーションで開く」や`open -a`から渡された場所。
    ///
    /// フォルダはそのまま開き、ファイルは入れ物のフォルダを開いて選ぶ——
    /// Finderの代わりに使う道具なので、`.tex`を渡されて何も起きないより、
    /// その隣を見せたほうが期待に近い。1つ目は今の窓、2つ目以降は別の窓へ。
    /// まとめて渡されたものを1枚に上書きし合っても意味がない。
    func openExternally(_ urls: [URL]) {
        let targets = urls.compactMap { url -> ExternalOpenTarget? in
            var isDirectory: ObjCBool = false
            let standardized = url.standardizedFileURL
            guard FileManager.default.fileExists(
                atPath: standardized.path,
                isDirectory: &isDirectory
            ) else { return nil }
            return ExternalOpenTarget(url: standardized, isDirectory: isDirectory.boolValue)
        }
        let steps = ExternalOpenPlanner.steps(
            for: targets,
            availableNewWindows: Self.windowLimit - windows.count,
            isAlreadyShown: { [weak self] folder in self?.window(showing: folder) != nil }
        )
        guard !steps.isEmpty else { return }

        for step in steps {
            let target: WorkspaceWindowController
            if step.usesNewWindow {
                let controller = makeWindow(directory: step.folder)
                cascadePoint = controller.cascade(from: cascadePoint)
                target = controller
            } else if let existing = window(showing: step.folder) {
                target = existing
            } else {
                continue
            }
            target.show()
            // 既にその場所を映している窓は動かさない。選ぶものがあるときだけ
            // 一覧の中で拾う。
            if let selection = step.selection {
                target.browser.reveal(selection)
            } else if step.usesNewWindow {
                target.browser.navigate(to: step.folder)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func showWorkspace() {
        if let existing = frontmostWindow ?? windows.first {
            existing.show()
            return
        }
        let controller = makeWindow(directory: preferences.lastDirectory ?? Self.defaultDirectory())
        controller.show()
    }

    func prepareForTermination() -> NSApplication.TerminateReply {
        // ここから先、ウインドウが閉じられてもスナップショットは動かさない。
        // 終了をやめたときは解く。
        isTerminating = true
        let ephemeralCount = sessionManager.runningEphemeralCount
        let persistentCount = sessionManager.runningCount - ephemeralCount
        // 失われるものが無ければ聞くことも無い。永続セッションのクライアント終了は
        // デタッチで、tmux側の本体は生き残る。
        guard ephemeralCount > 0 else {
            sessionManager.shutdownOwnedProcesses()
            return .terminateNow
        }

        let alert = NSAlert()
        alert.messageText = "FinderAIを終了しますか？"
        var lines = ["実行中のPTYセッションが\(ephemeralCount)件あります。このアプリが開始したプロセスだけを終了します。"]
        if persistentCount > 0 {
            lines.append("永続セッション\(persistentCount)件はtmuxが保持し、次回起動時に再接続できます。")
        }
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: "終了")
        alert.addButton(withTitle: "キャンセル")

        // Without a window there is no sheet to attach to, so fall back to a modal
        // rather than deferring a reply that nothing would ever send.
        guard let window = workspace.window, window.isVisible else {
            guard alert.runModal() == .alertFirstButtonReturn else {
                isTerminating = false
                return .terminateCancel
            }
            sessionManager.shutdownOwnedProcesses()
            return .terminateNow
        }

        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else {
                self?.isTerminating = false
                NSApp.reply(toApplicationShouldTerminate: false)
                return
            }
            self?.sessionManager.shutdownOwnedProcesses()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func configureMainMenu() {
        let main = Self.makeMainMenu(coordinator: self)
        // Populates the window list and keeps the checkmark on the key window.
        NSApp.windowsMenu = main.items.compactMap(\.submenu).first { $0.title == "ウインドウ" }
        NSApp.mainMenu = main
        // 印は組み上げたあとで付ける。`makeMainMenu`はテストのためにアプリの
        // 状態へ触れない約束になっている。
        refreshWindowPeekMenu()
        refreshAppearanceMenus()
    }

    /// Built without touching app state so the key-equivalent table can be
    /// asserted in tests. `coordinator` is only the target for the two commands
    /// that own the window list; everything else rides the responder chain.
    static func makeMainMenu(coordinator: WorkspaceAppCoordinator?) -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "FinderAI")
        let about = NSMenuItem(title: "FinderAIについて", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        about.target = NSApp
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let update = NSMenuItem(
            title: "アップデートを確認…",
            action: #selector(WorkspaceUpdater.checkForUpdates(_:)),
            keyEquivalent: ""
        )
        update.target = coordinator?.updater
        appMenu.addItem(update)
        appMenu.addItem(.separator())
        let settings = NSMenuItem(
            title: "設定…",
            action: #selector(showSettings),
            keyEquivalent: ","
        )
        settings.target = coordinator
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "FinderAIを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "ファイル")
        // The coordinator owns the window list, so this one keeps an explicit
        // target instead of riding the responder chain.
        let newWindowItem = NSMenuItem(
            title: "新規ウインドウ",
            action: #selector(WorkspaceAppCoordinator.newWindow),
            keyEquivalent: "n"
        )
        newWindowItem.target = coordinator
        fileMenu.addItem(newWindowItem)
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("フォルダを開く…", action: #selector(WorkspaceBrowserViewController.openFolderChooser), key: "o"))
        let newFolder = item("新規フォルダ", action: #selector(WorkspaceBrowserViewController.createFolder), key: "n")
        newFolder.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(newFolder)
        let open = item("開く", action: #selector(WorkspaceBrowserViewController.openSelection), key: "\u{F701}")
        open.keyEquivalentModifierMask = [.command]
        fileMenu.addItem(open)
        let quickLook = item("クイックルック", action: #selector(WorkspaceBrowserViewController.toggleQuickLook), key: "y")
        fileMenu.addItem(quickLook)
        fileMenu.addItem(item("名前を変更…", action: #selector(WorkspaceBrowserViewController.renameSelection), key: ""))
        fileMenu.addItem(.separator())
        // These existed only in the context menu, so a user who never
        // right-clicked had no way to reach them — or to learn they existed.
        // Keys match Finder: ⌘I, ⌘D, ⌃⌘A.
        fileMenu.addItem(item("情報を見る", action: #selector(WorkspaceBrowserViewController.showInfo), key: "i"))
        fileMenu.addItem(item("複製", action: #selector(WorkspaceBrowserViewController.duplicateSelection), key: "d"))
        let alias = item(
            "エイリアスを作成",
            action: #selector(WorkspaceBrowserViewController.makeAliasForSelection),
            key: "a"
        )
        alias.keyEquivalentModifierMask = [.command, .control]
        fileMenu.addItem(alias)
        fileMenu.addItem(item("圧縮", action: #selector(WorkspaceBrowserViewController.compressSelection), key: ""))
        fileMenu.addItem(.separator())
        let trash = item("ゴミ箱に入れる…", action: #selector(WorkspaceBrowserViewController.trashSelection), key: "\u{8}")
        trash.keyEquivalentModifierMask = [.command]
        fileMenu.addItem(trash)
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        // Undo targets nil so it walks the responder chain to the window's
        // UndoManager, which is where the browser registers its operations.
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(NSMenuItem(title: "取り消す", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "やり直す", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        // Standard selectors deliberately stay on the responder chain. Text
        // fields and Terminal consume them first; a workspace view falls
        // through to WorkspaceBrowserViewController's file operations.
        editMenu.addItem(NSMenuItem(
            title: "カット",
            action: #selector(WorkspaceBrowserViewController.cut(_:)),
            keyEquivalent: "x"
        ))
        editMenu.addItem(NSMenuItem(
            title: "コピー",
            action: #selector(WorkspaceBrowserViewController.copy(_:)),
            keyEquivalent: "c"
        ))
        editMenu.addItem(NSMenuItem(
            title: "ペースト",
            action: #selector(WorkspaceBrowserViewController.paste(_:)),
            keyEquivalent: "v"
        ))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "すべてを選択", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu
        main.addItem(editItem)

        let goItem = NSMenuItem()
        let goMenu = NSMenu(title: "移動")
        goMenu.addItem(item("戻る", action: #selector(WorkspaceBrowserViewController.goBack), key: "["))
        goMenu.addItem(item("進む", action: #selector(WorkspaceBrowserViewController.goForward), key: "]"))
        let up = item("親フォルダ", action: #selector(WorkspaceBrowserViewController.goUp), key: "\u{F700}")
        up.keyEquivalentModifierMask = [.command]
        goMenu.addItem(up)
        goMenu.addItem(item("再読み込み", action: #selector(WorkspaceBrowserViewController.refresh), key: "r"))
        goMenu.addItem(.separator())
        let finderHere = item(
            "Finderの現在地を開く",
            action: #selector(WorkspaceBrowserViewController.openFinderLocation),
            key: "f"
        )
        finderHere.keyEquivalentModifierMask = [.command, .shift]
        goMenu.addItem(finderHere)
        goMenu.addItem(.separator())
        // Finderの「サーバへ接続」と同じ⌘K。ここでは繋ぐだけでなく、サイドバーに
        // 残して次からは押すだけにする。
        goMenu.addItem(item(
            "ネットワークの場所を登録…",
            action: #selector(WorkspaceBrowserViewController.registerNetworkPlace(_:)),
            key: "k"
        ))
        goItem.submenu = goMenu
        main.addItem(goItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "表示")
        // ⌘2/⌘3/⌘4 are where Finder puts list/column/gallery. The cycle keeps
        // its own key so the older habit still works.
        viewMenu.addItem(item("リスト表示", action: #selector(WorkspaceBrowserViewController.selectListView), key: "2"))
        viewMenu.addItem(item("カラム表示", action: #selector(WorkspaceBrowserViewController.selectColumnView), key: "3"))
        viewMenu.addItem(item("ギャラリー表示", action: #selector(WorkspaceBrowserViewController.selectGalleryView), key: "4"))
        // Finderには対応するものが無いので、その次の番号を継ぐ。
        viewMenu.addItem(item("マップ表示", action: #selector(WorkspaceBrowserViewController.selectMapView), key: "5"))
        // ⌘Gで地図と行き来する。寄り道して戻るのが一手で済まないと見に行かない。
        viewMenu.addItem(item(
            "マップ表示と行き来",
            action: #selector(WorkspaceBrowserViewController.toggleMapView),
            key: "g"
        ))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item(
            "グループでまとめる",
            action: #selector(WorkspaceBrowserViewController.toggleListGrouping),
            key: ""
        ))
        viewMenu.addItem(item(
            "「グループ」の列を表示",
            action: #selector(WorkspaceBrowserViewController.toggleGroupColumn),
            key: ""
        ))
        viewMenu.addItem(item(
            "未分類だけを表示",
            action: #selector(WorkspaceBrowserViewController.toggleUngroupedOnly),
            key: ""
        ))
        viewMenu.addItem(item(
            "グループのものだけを表示",
            action: #selector(WorkspaceBrowserViewController.toggleGroupedOnly),
            key: ""
        ))
        let cycleView = item(
            "表示モードを切り替え",
            action: #selector(WorkspaceBrowserViewController.toggleColumnView),
            key: "2"
        )
        cycleView.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(cycleView)
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("Terminalを開く／隠す", action: #selector(WorkspaceWindowController.toggleTerminal), key: "j"))
        let terminalEdge = item(
            "Terminalを右／下に移動",
            action: #selector(WorkspaceWindowController.toggleTerminalEdge),
            key: "j"
        )
        terminalEdge.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(terminalEdge)
        let terminalSize = item(
            "Terminalの大きさを切り替え",
            action: #selector(WorkspaceWindowController.cycleTerminalSize),
            key: "j"
        )
        terminalSize.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(terminalSize)
        let fontLarger = NSMenuItem(
            title: "Terminalの文字を大きく",
            action: #selector(WorkspaceAppCoordinator.increaseTerminalFontSize),
            keyEquivalent: "+"
        )
        fontLarger.target = coordinator
        viewMenu.addItem(fontLarger)
        let fontSmaller = NSMenuItem(
            title: "Terminalの文字を小さく",
            action: #selector(WorkspaceAppCoordinator.decreaseTerminalFontSize),
            keyEquivalent: "-"
        )
        fontSmaller.target = coordinator
        viewMenu.addItem(fontSmaller)
        let fontReset = NSMenuItem(
            title: "Terminalの文字を標準サイズに戻す",
            action: #selector(WorkspaceAppCoordinator.resetTerminalFontSize),
            keyEquivalent: "0"
        )
        fontReset.target = coordinator
        viewMenu.addItem(fontReset)
        // タブが増えるほど、狙って押すより回したほうが速い。
        //
        // ⌃Tabではなく⌘⌥矢印にしてある。⌃Tabはターミナルが自分宛ての入力と
        // して食べてしまい、メニューまで届かなかった（実機で確認）。⌘つきの
        // 組み合わせなら通る。矢印はJISでも英字配列でも同じ的なので、
        // ⌘⇧[ ／ ⌘⇧] のように配列で位置が変わることもない。
        let nextSession = item(
            "次のTerminalセッション",
            action: #selector(WorkspaceWindowController.selectNextSession),
            key: String(UnicodeScalar(NSRightArrowFunctionKey)!)
        )
        nextSession.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(nextSession)
        let previousSession = item(
            "前のTerminalセッション",
            action: #selector(WorkspaceWindowController.selectPreviousSession),
            key: String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        )
        previousSession.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(previousSession)
        // 外の窓で同じセッションを見たい・打ちたいとき。⌘J系（Terminal）の並びで、
        // ⌃⌘はこのアプリの⌃⌘A／⌃⌘T／⌃⌘E／⌃⌘Sと同じ組。
        let handOff = item(
            "このセッションをTerminal.appでも開く",
            action: #selector(WorkspaceWindowController.handOffTerminalSession),
            key: "j"
        )
        handOff.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(handOff)
        // Claudeが開いたページの窓（web-shitei）。入っていない人には項目ごと見せない。
        let browserWindow = item(
            "このセッションのWebブラウザのウインドウを前に出す",
            action: #selector(WorkspaceWindowController.bringBrowserWindow),
            key: "b"
        )
        browserWindow.keyEquivalentModifierMask = [.command, .control]
        browserWindow.isHidden = !BrowserWindowLauncher().isAvailable
        viewMenu.addItem(browserWindow)
        // yokome（Claude Code の mod）の要約を、端末の外の小窓で見る。⌘Yはクイック
        // ルックなので、同じ⌃⌘の組に置く。
        let yokome = NSMenuItem(
            title: "横目の窓（yokome）",
            action: #selector(WorkspaceAppCoordinator.toggleYokomeWindow),
            keyEquivalent: "y"
        )
        yokome.keyEquivalentModifierMask = [.command, .control]
        yokome.target = coordinator
        viewMenu.addItem(yokome)
        // 永続化と出力ログのトグルは設定ウインドウ（⌘,）にある。メニューに残すのは
        // 動作だけで、状態の置き場にはしない。
        // ⌥⌘Tではなく⌘⇧T。⌥⌘TはmacOSが「ツールバーを表示/隠す」用に押さえて
        // いて、こちらの項目まで届かない（⌥⌘Jや⌘,は同じ経路で届くので、
        // ⌥⌘Tだけの問題だと切り分け済み）。メニューに書いてあるのに押しても
        // 何も起きない鍵は、無いより悪い。
        let manageSessions = NSMenuItem(
            title: "Terminalセッションを管理…",
            action: #selector(WorkspaceAppCoordinator.showTerminalSessionsPanel),
            keyEquivalent: "t"
        )
        manageSessions.keyEquivalentModifierMask = [.command, .shift]
        manageSessions.target = coordinator
        viewMenu.addItem(manageSessions)
        // ⌥⌘Sではなく⌃⌘S。⌥⌘Sはこの環境でアプリまで届かない（3回送っても
        // 無反応、メニューから選べば動く。⌥⌘Jや⌥⌘2は同じ経路で届くので、
        // ⌥⌘Sだけが誰かに押さえられている）。⌃⌘系はこのアプリの
        // ⌃⌘A／⌃⌘T／⌃⌘Eと同じ並びでもある。
        let split = item("2画面に分割／解除", action: #selector(WorkspaceWindowController.toggleSplit), key: "s")
        split.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(split)
        let hidden = item("隠しファイルを表示／隠す", action: #selector(WorkspaceBrowserViewController.toggleHiddenFiles), key: ".")
        hidden.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(hidden)
        // ⌘D belongs to 複製 in Finder; pinning takes ⌃⌘T, where Finder puts
        // "サイドバーに追加".
        let pin = item(
            "サイドバーにピン留め／解除",
            action: #selector(WorkspaceBrowserViewController.togglePin),
            key: "t"
        )
        pin.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(pin)
        // 画面端のタブはウインドウに属さないので、コマンドはレスポンダチェーンでは
        // なくコーディネータへ直接向ける。
        let edgeTab = NSMenuItem(
            title: "このフォルダを画面端に置く／外す",
            action: #selector(WorkspaceAppCoordinator.toggleEdgeTabForCurrentFolder),
            keyEquivalent: "e"
        )
        edgeTab.keyEquivalentModifierMask = [.command, .control]
        edgeTab.target = coordinator
        viewMenu.addItem(edgeTab)
        let edgeTabsVisibility = NSMenuItem(
            title: "画面端のフォルダを表示／隠す",
            action: #selector(WorkspaceAppCoordinator.toggleEdgeTabsVisibility),
            keyEquivalent: ""
        )
        edgeTabsVisibility.target = coordinator
        viewMenu.addItem(edgeTabsVisibility)
        let edgeTabsSide = NSMenuItem(
            title: "画面端のフォルダを左右に切り替え",
            action: #selector(WorkspaceAppCoordinator.toggleEdgeTabsSide),
            keyEquivalent: ""
        )
        edgeTabsSide.target = coordinator
        viewMenu.addItem(edgeTabsSide)
        let edgeTabsAutoHide = NSMenuItem(
            title: "画面端のフォルダを自動的に隠す",
            action: #selector(WorkspaceAppCoordinator.toggleEdgeTabsAutoHide),
            keyEquivalent: ""
        )
        edgeTabsAutoHide.target = coordinator
        viewMenu.addItem(edgeTabsAutoHide)

        // 一覧の行に触れたとき、そのウインドウをどう見せるか。
        //
        // 前面へ浮かせるのがいちばん確かだが、探しているあいだじゅう他のアプリ
        // が覆われる。覆わない出し方も要る、という話から選べるようにした。
        let peekMenu = NSMenu(title: "ウインドウ一覧の覗き方")
        for mode in WorkspaceWindowPeek.allCases {
            let item = NSMenuItem(
                title: mode.title,
                action: #selector(WorkspaceAppCoordinator.setWindowPeek(_:)),
                keyEquivalent: ""
            )
            item.target = coordinator
            item.representedObject = mode.rawValue
            peekMenu.addItem(item)
        }
        let peekItem = NSMenuItem(title: "ウインドウ一覧の覗き方", action: nil, keyEquivalent: "")
        peekItem.submenu = peekMenu
        viewMenu.addItem(peekItem)

        // 何十枚と開くので、名前だけでは追えない。色は名前を読まずに済む
        // 手掛かりで、覚える単位は窓ごと。
        let tintMenu = NSMenu(title: "このウインドウの色")
        let noTint = NSMenuItem(
            title: "色なし",
            action: #selector(WorkspaceAppCoordinator.setWindowTint(_:)),
            keyEquivalent: ""
        )
        noTint.target = coordinator
        noTint.representedObject = ""
        tintMenu.addItem(noTint)
        tintMenu.addItem(.separator())
        for tint in WorkspaceWindowTint.allCases {
            let entry = NSMenuItem(
                title: tint.title,
                action: #selector(WorkspaceAppCoordinator.setWindowTint(_:)),
                keyEquivalent: ""
            )
            entry.target = coordinator
            entry.representedObject = tint.rawValue
            // 名前だけでは何色か分からない。選ぶ前に見えている必要がある。
            entry.image = WorkspaceWindowTintPalette.swatch(for: tint)
            tintMenu.addItem(entry)
        }
        let tintItem = NSMenuItem(title: "このウインドウの色", action: nil, keyEquivalent: "")
        tintItem.submenu = tintMenu
        viewMenu.addItem(tintItem)

        viewMenu.addItem(.separator())
        // 一覧とターミナルで別々に選べる。一覧は明るく、ターミナルは暗く、と
        // いう組み合わせが要る。
        for (title, selector) in [
            ("ファイル一覧の明るさ", #selector(WorkspaceAppCoordinator.setBrowserAppearance(_:))),
            ("ターミナルの明るさ", #selector(WorkspaceAppCoordinator.setTerminalAppearance(_:)))
        ] {
            let submenu = NSMenu(title: title)
            for mode in WorkspaceAppearance.allCases {
                let entry = NSMenuItem(title: mode.title, action: selector, keyEquivalent: "")
                entry.target = coordinator
                entry.representedObject = mode.rawValue
                submenu.addItem(entry)
            }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            viewMenu.addItem(item)
        }
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("このフォルダを検索", action: #selector(WorkspaceBrowserViewController.focusSearchField), key: "f"))
        viewMenu.addItem(item("パスを入力…", action: #selector(WorkspaceBrowserViewController.beginPathEditing), key: "l"))
        let copyPath = item("パス名をコピー", action: #selector(WorkspaceBrowserViewController.copyCurrentPath), key: "c")
        copyPath.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(copyPath)
        viewMenu.addItem(item(
            "“cd” コマンドをコピー",
            action: #selector(WorkspaceBrowserViewController.copyChangeDirectoryCommand),
            key: ""
        ))
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "ウインドウ")
        windowMenu.addItem(NSMenuItem(title: "しまう", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: "閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(.separator())
        let windowGroupItem = NSMenuItem(title: "このウインドウのグループ", action: nil, keyEquivalent: "")
        let initialGroupMenu = NSMenu(title: "このウインドウのグループ")
        let createGroupEntry = NSMenuItem(
            title: "新しいグループ名を設定…",
            action: #selector(WorkspaceAppCoordinator.promptWindowGroupFromMenu(_:)),
            keyEquivalent: ""
        )
        createGroupEntry.target = coordinator
        initialGroupMenu.addItem(createGroupEntry)
        windowGroupItem.submenu = initialGroupMenu
        windowMenu.addItem(windowGroupItem)

        let bringGroup = NSMenuItem(
            title: "同じグループのウインドウを前面に集める",
            action: #selector(WorkspaceAppCoordinator.bringFrontWindowGroupToFront),
            keyEquivalent: ""
        )
        bringGroup.target = coordinator
        windowMenu.addItem(bringGroup)
        let moveGroupSpace = NSMenuItem(
            title: "同じグループのウインドウを今の仮想デスクトップへ移動",
            action: #selector(WorkspaceAppCoordinator.moveFrontWindowGroupToActiveSpace),
            keyEquivalent: ""
        )
        moveGroupSpace.target = coordinator
        windowMenu.addItem(moveGroupSpace)
        let allSpacesGroup = NSMenuItem(
            title: "同じグループのウインドウを全仮想デスクトップに表示",
            action: #selector(WorkspaceAppCoordinator.toggleFrontWindowGroupAllSpaces),
            keyEquivalent: ""
        )
        allSpacesGroup.target = coordinator
        windowMenu.addItem(allSpacesGroup)
        let tileGroup = NSMenuItem(
            title: "同じグループのウインドウを並べて整列",
            action: #selector(WorkspaceAppCoordinator.tileFrontWindowGroup),
            keyEquivalent: ""
        )
        tileGroup.target = coordinator
        windowMenu.addItem(tileGroup)
        let mergeGroupTabs = NSMenuItem(
            title: "同じグループのウインドウをタブに結合",
            action: #selector(WorkspaceAppCoordinator.mergeFrontWindowGroupIntoTabs),
            keyEquivalent: ""
        )
        mergeGroupTabs.target = coordinator
        windowMenu.addItem(mergeGroupTabs)
        let miniaturizeGroup = NSMenuItem(
            title: "同じグループのウインドウをしまう",
            action: #selector(WorkspaceAppCoordinator.miniaturizeFrontWindowGroup),
            keyEquivalent: ""
        )
        miniaturizeGroup.target = coordinator
        windowMenu.addItem(miniaturizeGroup)

        windowMenu.addItem(.separator())
        windowMenu.addItem(NSMenuItem(title: "すべてのウインドウをタブに結合", action: #selector(NSWindow.mergeAllWindows(_:)), keyEquivalent: ""))
        windowMenu.addItem(NSMenuItem(title: "タブを新しいウインドウに移動", action: #selector(NSWindow.moveTabToNewWindow(_:)), keyEquivalent: ""))
        windowMenu.addItem(NSMenuItem(title: "タブバーを表示／隠す", action: #selector(NSWindow.toggleTabBar(_:)), keyEquivalent: ""))
        windowMenu.addItem(.separator())
        windowMenu.addItem(NSMenuItem(title: "すべてを手前に移動", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))
        let windowList = NSMenuItem(
            title: "ウインドウの一覧…",
            action: #selector(WorkspaceAppCoordinator.showWindowsPanel),
            keyEquivalent: "w"
        )
        // ⌘⌥WはmacOSが「すべてを閉じる」に使う。奪うと閉じるほうが効かなくなる。
        windowList.keyEquivalentModifierMask = [.command, .control]
        windowList.target = coordinator
        windowMenu.addItem(windowList)
        // 開いているウインドウをAppKitがここへ並べる（`configureMainMenu`で
        // `windowsMenu`に繋いである）。20枚まで開ける作りなので、「どれがどれか」
        // を辿れる場所として要る。
        windowMenu.addItem(.separator())
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        return main
    }

    /// Target stays nil so AppKit walks the responder chain and the command lands
    /// on whichever window is key.
    ///
    /// These used to target `workspace.browser` — the first window's browser —
    /// which was invisible with one window and would have sent every menu command
    /// to window 1 regardless of what the user was looking at.
    private static func item(
        _ title: String,
        action: Selector,
        key: String
    ) -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: key)
    }

    private static func defaultDirectory() -> URL {
        // Protected/File Provider folders can block synchronous metadata calls.
        // Start from the always-known home URL so the first window is immediate;
        // project roots remain one click away in the sidebar.
        //
        // Restoring the previous folder resolves a bookmark, which stays local and
        // returns nil rather than blocking when the volume is gone.
        //
        // ユーザーが「開く先」を決めているなら、それが最優先。
        let preferences = WorkspacePreferences()
        return preferences.newWindowDirectory
            ?? preferences.lastDirectory
            ?? FileManager.default.homeDirectoryForCurrentUser
    }
}
