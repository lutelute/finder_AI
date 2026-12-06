import AppKit
import Darwin
import FinderAICore
import Foundation
@preconcurrency import SwiftTerm

/// SwiftTerm 1.14の`LocalProcess.terminate()`はprocess monitorを先にcancelするため、
/// SIGTERMを無視するinteractive shellが後から終了すると`waitpid`されずzombieになる。
/// FinderAI所有のPTY process groupへTERMを送り、十分な終了猶予を置く。それでも
/// 残った場合だけKILLし、必ず回収する。
@MainActor
enum OwnedProcessTerminator {
    private static let reaperQueue = DispatchQueue(
        label: "com.shigenoburyuto.finderai.terminal-reaper",
        qos: .utility
    )

    static func terminate(
        _ process: LocalProcess,
        gracePeriod: TimeInterval = 3
    ) {
        let pid = process.shellPid
        process.terminate()
        guard pid > 1 else { return }

        reaperQueue.async {
            signalProcessGroupAndLeader(pid: pid, signal: SIGTERM)
            var status: Int32 = 0
            let interval: useconds_t = 20_000
            let attempts = max(1, Int((max(0, gracePeriod) * 1_000_000) / Double(interval)))
            for _ in 0..<attempts {
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid || (result == -1 && errno == ECHILD) { return }
                if result == -1 && errno != EINTR { return }
                usleep(interval)
            }

            signalProcessGroupAndLeader(pid: pid, signal: SIGKILL)
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        }
    }

    private nonisolated static func signalProcessGroupAndLeader(
        pid: pid_t,
        signal: Int32
    ) {
        _ = Darwin.kill(-pid, signal)
        _ = Darwin.kill(pid, signal)
    }
}

/// ホストからの生バイトをターミナルへ流す前にログへ複製する。SwiftTerm組み込みの
/// `setHostLogging`は読み取りチャンクごとに別ファイルを作るデバッグ機構で、
/// 1本の追記ログにはならないため使わない。
@MainActor
final class LoggingTerminalView: LocalProcessTerminalView {
    var outputLog: SessionOutputLog?

    /// ホイールを↑↓キーに変換してよい相手かを見分けるための、DECSET 1007の追跡。
    /// 詳しい経緯は`TerminalWheelRouting`側に書いてある。
    private var alternateScroll = AlternateScrollTracker()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        observeFontSizeChanges()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeFontSizeChanges()
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: .terminalFontSizeDidChange, object: nil)
    }

    private func observeFontSizeChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFontSizeDidChange(_:)),
            name: .terminalFontSizeDidChange,
            object: nil
        )
    }

    @objc private func handleFontSizeDidChange(_ notification: Notification) {
        let size = (notification.userInfo?["fontSize"] as? Double)
            ?? WorkspacePreferences().terminalFontSize
        applyFontSize(CGFloat(size))
    }

    func applyFontSize(_ size: CGFloat) {
        let clamped = CGFloat(min(
            max(Double(size).rounded(), WorkspacePreferences.terminalFontSizeRange.lowerBound),
            WorkspacePreferences.terminalFontSizeRange.upperBound
        ))
        guard abs(font.pointSize - clamped) > 0.01 else { return }
        font = .monospacedSystemFont(ofSize: clamped, weight: .regular)
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        outputLog?.append(Array(slice))
        alternateScroll.consume(slice)
        super.dataReceived(slice: slice)
    }

    /// このホイールをSwiftTermへ渡してよいか。`TerminalWheelGuard`から呼ばれる。
    ///
    /// SwiftTerm 1.14はalternate screenならホイールを無条件で↑↓キーへ変換する。
    /// tmuxのシェルもclaudeもalternate screenなので、スクロールのつもりで回すたびに
    /// シェルの履歴や直前のプロンプトが呼び出されていた。1007を立てたアプリにだけ
    /// 従来の変換を残し、それ以外では何もしない。
    func wheelAction(for event: NSEvent) -> TerminalWheelRouting.Action {
        let terminal = getTerminal()
        // SwiftTerm自身の判定（`MacTerminalView.scrollWheel`）と同じ条件。⇧は
        // マウス報告を迂回して選択・スクロールに使う——アプリが⇧を要求している
        // ときだけ、そのまま報告へ回す。
        let shiftBypassesReporting = event.modifierFlags.contains(.shift)
            && !terminal.mouseShiftCapture
        let reportsMouse = allowMouseReporting
            && !shiftBypassesReporting
            && terminal.mouseMode != .off

        return TerminalWheelRouting.action(
            isAlternateBuffer: terminal.isCurrentBufferAlternate,
            reportsMouse: reportsMouse,
            alternateScrollEnabled: alternateScroll.isEnabled
        )
    }

    /// SwiftTermは`nativeForegroundColor`/`nativeBackgroundColor`を代入した瞬間の
    /// 外観でRGBへ解決して固定し、その値をOSC 10/11（前景・背景色の照会）への
    /// 応答に使う。動的NSColorを渡すだけでは、まだパネルへ入る前のシステム外観で
    /// 固まる——claudeのようなTUIは照会の答えで配色を決めるので、暗い画面に
    /// 「背景は明るい」と答えると、暗い文字を書かれて何も見えなくなる。
    /// 外観が確定・変更される度に、その外観で解き直し、明暗それぞれに最適化された
    /// ANSI 16 色パレットも併せて適用する。
    private(set) var installedAnsiPaletteForTesting: [SwiftTerm.Color] = []

    func resolveThemeColors() {
        let isDark = effectiveAppearance.isDark
        effectiveAppearance.performAsCurrentDrawingAppearance {
            nativeBackgroundColor = IntegratedPanelTheme.terminalBackground
            nativeForegroundColor = IntegratedPanelTheme.text
        }
        let palette = isDark ? Self.darkAnsiPalette : Self.lightAnsiPalette
        installedAnsiPaletteForTesting = palette
        installColors(palette)
        needsDisplay = true
    }

    private static func ansiColor(_ hex: UInt32) -> SwiftTerm.Color {
        let r = UInt16((hex >> 16) & 0xFF) * 257
        let g = UInt16((hex >> 8) & 0xFF) * 257
        let b = UInt16(hex & 0xFF) * 257
        return SwiftTerm.Color(red: r, green: g, blue: b)
    }

    /// 暗い背景（#121212）向けの高視認 ANSI 16 色パレット。
    private static let darkAnsiPalette: [SwiftTerm.Color] = [
        ansiColor(0x282C34), // 0 black
        ansiColor(0xE06C75), // 1 red
        ansiColor(0x73C991), // 2 green
        ansiColor(0xE5C07B), // 3 yellow
        ansiColor(0x61AFEF), // 4 blue
        ansiColor(0xC678DD), // 5 magenta
        ansiColor(0x56B6C2), // 6 cyan
        ansiColor(0xD7DAE0), // 7 white
        ansiColor(0x6B7280), // 8 bright black
        ansiColor(0xF87171), // 9 bright red
        ansiColor(0x86EFAC), // 10 bright green
        ansiColor(0xFDE047), // 11 bright yellow
        ansiColor(0x93C5FD), // 12 bright blue
        ansiColor(0xE879F9), // 13 bright magenta
        ansiColor(0x67E8F9), // 14 bright cyan
        ansiColor(0xF8FAFC)  // 15 bright white
    ]

    /// 明るい背景（#FCFCFC）向けの高コントラスト ANSI 16 色パレット。
    /// SwiftTerm 既定の明るい黄・シアン・白は白地で読めなくなるため、濃い色へ切り替える。
    private static let lightAnsiPalette: [SwiftTerm.Color] = [
        ansiColor(0x1F2937), // 0 black
        ansiColor(0xC81E1E), // 1 red
        ansiColor(0x15803D), // 2 green
        ansiColor(0xA16207), // 3 yellow
        ansiColor(0x1D4ED8), // 4 blue
        ansiColor(0x9333EA), // 5 magenta
        ansiColor(0x0E7490), // 6 cyan
        ansiColor(0x4B5563), // 7 white (readable slate on light bg)
        ansiColor(0x6B7280), // 8 bright black
        ansiColor(0xDC2626), // 9 bright red
        ansiColor(0x16A34A), // 10 bright green
        ansiColor(0xB45309), // 11 bright yellow
        ansiColor(0x2563EB), // 12 bright blue
        ansiColor(0xA855F7), // 13 bright magenta
        ansiColor(0x0891B2), // 14 bright cyan
        ansiColor(0x111827)  // 15 bright white (crisp ink on light bg)
    ]

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        resolveThemeColors()
    }
}

@MainActor
final class TerminalSession: NSObject, @preconcurrency LocalProcessTerminalViewDelegate {
    let id = UUID()
    private(set) var key: TerminalSessionKey
    private(set) var directoryURL: URL
    let kind: TerminalSessionKind

    /// An anchored shell stays in its folder instead of following browser
    /// navigation. AI sessions never follow regardless — this flag only
    /// matters for plain shells.
    var isAnchored = false {
        didSet { onChange?() }
    }
    let persistence: TerminalSessionPersistence?
    let terminalView: LocalProcessTerminalView
    private let outputLog: SessionOutputLog?

    var onChange: (() -> Void)?
    private(set) var lifecycle: SessionLifecycle = .starting {
        didSet { onChange?() }
    }
    private(set) var terminalTitle: String?

    var isRunning: Bool {
        terminalView.process.running
    }

    init(
        directoryURL: URL,
        kind: TerminalSessionKind,
        executableURL: URL?,
        persistence: TerminalSessionPersistence?,
        logsOutput: Bool,
        resumesConversation: ConversationResume? = nil,
        role: String? = nil,
        target: String? = nil,
        sshHostOverride: String? = nil
    ) throws {
        self.directoryURL = directoryURL.standardizedFileURL
        self.kind = kind
        self.key = TerminalSessionKey(directoryURL: directoryURL, kind: kind, target: target)
        self.persistence = persistence
        let view = LoggingTerminalView(frame: .zero)
        self.terminalView = view

        guard let plan = TerminalLaunchPlanner.plan(
            kind: kind,
            commandURL: executableURL,
            persistence: persistence,
            directoryPath: self.directoryURL.path,
            resumesConversation: resumesConversation,
            role: role,
            target: target,
            sshHostOverride: sshHostOverride
        ) else {
            throw SessionCreationError.executableNotFound(kind.displayName)
        }

        // ログはオプトイン。作れなくてもセッションは開始する — 検死ログは保険で
        // あって前提ではない。
        let log: SessionOutputLog?
        if logsOutput {
            log = SessionOutputLog(
                directory: SessionLogStore.directory,
                fileName: SessionLogStore.fileName(kind: kind, directoryURL: self.directoryURL, target: target),
                header: SessionLogStore.header(kind: kind, directoryURL: self.directoryURL, target: target)
            )
        } else {
            log = nil
        }
        self.outputLog = log
        view.outputLog = log
        super.init()

        terminalView.processDelegate = self
        // プロセス起動（OSC 10/11 照会）より前にターミナル設定の外観と文字サイズを適用しておく。
        // まだウインドウへ入る前でも macOS のライト外観で白背景として誤応答しないようにする。
        let prefs = WorkspacePreferences()
        terminalView.font = .monospacedSystemFont(
            ofSize: CGFloat(prefs.terminalFontSize),
            weight: .regular
        )
        view.appearance = prefs.terminalAppearance.resolvedForChildPane(
            parentWindowAppearance: prefs.browserAppearance
        )
        view.resolveThemeColors()
        terminalView.caretColor = IntegratedPanelTheme.accent
        terminalView.setHostLogging(directory: nil)

        terminalView.startProcess(
            executable: plan.executable,
            args: plan.arguments,
            environment: Self.childEnvironment(
                directoryURL: self.directoryURL,
                persistent: persistence != nil
            ),
            currentDirectory: self.directoryURL.path
        )
        guard terminalView.process.running else {
            lifecycle = .failed(message: "PTYプロセスを開始できませんでした。")
            outputLog?.close()
            throw SessionCreationError.processStartFailed
        }
        lifecycle = .running
    }

    func terminate() {
        guard isRunning else { return }
        OwnedProcessTerminator.terminate(terminalView.process)
    }

    /// True only while a plain, app-owned shell sits at its prompt: the
    /// foreground process group on the PTY is the shell itself. Commands,
    /// full-screen TUIs and tmux clients all fail this gate, so nothing is
    /// ever typed into them.
    var isShellIdleAtPrompt: Bool {
        guard kind == .shell, persistence == nil, isRunning,
              let process = terminalView.process else { return false }
        let descriptor = process.childfd
        let shellPid = process.shellPid
        guard descriptor >= 0, shellPid > 0 else { return false }
        let foreground = tcgetpgrp(descriptor)
        guard foreground > 0, foreground == getpgid(shellPid) else { return false }
        // The line editor draws its prompt in raw mode (ICANON off); a shell
        // that is still starting up sits in the default cooked mode with its
        // SIGINT handler not yet installed — our ^C would kill it outright
        // (measured, not theory). Cooked mode with the shell in the foreground
        // also covers `read`: input meant for it must never be ours.
        var attributes = termios()
        guard tcgetattr(descriptor, &attributes) == 0 else { return false }
        return attributes.c_lflag & UInt(ICANON) == 0
    }

    /// The shell's real working directory, straight from the kernel.
    var shellWorkingDirectoryPath: String? {
        guard isRunning, let process = terminalView.process else { return nil }
        return ProcessWorkingDirectory.path(for: process.shellPid)
    }

    /// Sends a follow-`cd` when — and only when — that is safe. Every guard
    /// for injecting bytes into the PTY lives here.
    func followDirectory(to url: URL) -> Bool {
        guard isShellIdleAtPrompt else { return false }
        let target = url.standardizedFileURL.path
        // The kernel answers /private/var/… where Foundation says /var/…;
        // normalize through URL so "already there" is recognized either way.
        if let current = shellWorkingDirectoryPath,
           URL(fileURLWithPath: current).standardizedFileURL.path == target {
            return true
        }
        terminalView.send(txt: ShellFollow.command(forPath: target))
        return true
    }

    /// Re-homes the session after a successful follow. The manager owns the
    /// key-indexed dictionaries; this only updates the session's own identity.
    func rebind(to url: URL) {
        directoryURL = url.standardizedFileURL
        key = TerminalSessionKey(directoryURL: directoryURL, kind: kind, target: key.target)
        onChange?()
    }

    func transcriptData() -> Data? {
        guard terminalView.terminal != nil else { return nil }
        return terminalView.terminal.getBufferAsData(kind: .active)
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        terminalTitle = String(title.prefix(80))
        onChange?()
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        // The shell may report OSC 7, but FinderAI intentionally never uses it
        // to mutate the Finder/session association.
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        lifecycle = .exited(code: exitCode)
        outputLog?.appendLine("# FinderAI: process exited (code: \(exitCode.map(String.init) ?? "nil"))")
        outputLog?.close()
    }

    static func childEnvironment(
        directoryURL: URL,
        persistent: Bool,
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        var environment = base
        environment["PATH"] = ExecutableLocator.augmentedPath(environment: environment)
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "FinderAI"
        environment["SHELL"] = "/bin/zsh"
        environment["PWD"] = directoryURL.path
        if environment["LANG"] == nil,
           environment["LC_ALL"] == nil,
           environment["LC_CTYPE"] == nil {
            // Finder/Dockから起動したGUIアプリの子はロケールを持たない。素のまま
            // だとtmuxがクライアントを非UTF-8とみなし、日本語・絵文字・罫線を
            // 全部 `_` で埋めて描く（画面が謎のアンダーバーだらけになる）。
            // 明示的なロケールがあるときは一切上書きしない。
            environment["LANG"] = "en_US.UTF-8"
        }
        if persistent {
            // TMUXが残っているとtmuxはネスト起動とみなして拒否する。FinderAI自身が
            // tmux内から起動された場合でも、子のtmuxクライアントは独立させる。
            environment.removeValue(forKey: "TMUX")
        }
        return environment.keys.sorted().compactMap { key in
            environment[key].map { "\(key)=\($0)" }
        }
    }
}

extension TerminalSession: ManagedTerminalSession {
    var contentView: NSView { terminalView }
}

enum SessionCreationError: LocalizedError {
    case executableNotFound(String)
    case processStartFailed

    var errorDescription: String? {
        switch self {
        case .executableNotFound(let name):
            "\(name)コマンドが見つかりません。FinderAIは自動インストールしません。"
        case .processStartFailed:
            "PTYプロセスを開始できませんでした。"
        }
    }
}
