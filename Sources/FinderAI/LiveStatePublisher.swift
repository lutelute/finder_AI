import FinderAICore
import Foundation

/// 窓とセッションの今の様子を、AIが読む写しに書き出す。
///
/// 書くのは中身が変わったときだけ。端末のタイトルはAIが動いているあいだ何度も
/// 書き換わり、そのたびに呼ばれるので、まとめてから比べる。
@MainActor
final class LiveStatePublisher {
    private let fileURL: URL
    private let delay: Duration
    /// nilを返したら、写しを置かない（あれば消す）。
    private let makeState: () -> FinderAILiveState?
    /// 書き込みで画面を待たせない。順番は守る。
    private let queue = DispatchQueue(label: "FinderAI.liveState", qos: .utility)
    private var pending: Task<Void, Never>?
    private var lastWritten: FinderAILiveState?
    private var isStopped = false

    init(
        fileURL: URL = FinderAILiveStateStore.fileURL(),
        delay: Duration = .milliseconds(200),
        makeState: @escaping () -> FinderAILiveState?
    ) {
        self.fileURL = fileURL
        self.delay = delay
        self.makeState = makeState
    }

    func setNeedsUpdate() {
        guard !isStopped, pending == nil else { return }
        pending = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.update()
        }
    }

    private func update() {
        guard !isStopped else { return }
        let state = makeState()
        guard state != lastWritten || state == nil else { return }
        lastWritten = state
        queue.async { [fileURL] in
            if let state {
                try? FinderAILiveStateStore.write(state, to: fileURL)
            } else {
                FinderAILiveStateStore.remove(at: fileURL)
            }
        }
    }

    /// 終了時。閉じたあとの窓を「開いている」と言い続けないよう、写しを消す。
    func stop() {
        isStopped = true
        pending?.cancel()
        queue.sync { FinderAILiveStateStore.remove(at: fileURL) }
    }
}

/// 窓とセッションマネージャから写しを組む。
@MainActor
enum LiveStateBuilder {
    struct Window {
        var number: Int
        var folder: URL
        var otherPaneFolder: URL?
        var isFrontmost = false
        var isMinimized = false
        var selection: [URL] = []
        var shownSession: (any ManagedTerminalSession)?
    }

    static func state(
        windows: [Window],
        sessionManager: any TerminalSessionManaging,
        appVersion: String,
        allowsSessionControl: Bool
    ) -> FinderAILiveState {
        let running = sessionManager.allSessions.filter(\.isRunning)
        let attachedNames = Set(running.compactMap { $0.persistence?.sessionName })
        // アプリを開き直した直後は、動いているAIが全部こちらに居る。
        let detached = sessionManager.persistentSessions.filter {
            !attachedNames.contains($0.name) && $0.kind != nil
        }
        let records = sessionManager.sessionRecords

        var sessions = running.map { session in
            FinderAILiveState.Session(
                id: id(of: session),
                kind: session.kind,
                folder: path(session.directoryURL),
                name: sessionManager.customName(for: session),
                role: sessionManager.role(for: session),
                tmuxSession: session.persistence?.sessionName
            )
        }
        sessions += detached.compactMap { info in
            guard let kind = info.kind else { return nil }
            let record = records.first { $0.persistentName == info.name }
            return FinderAILiveState.Session(
                id: info.name,
                kind: kind,
                folder: info.workingDirectoryPath,
                name: record?.customName,
                role: record?.role,
                tmuxSession: info.name,
                isAttached: false
            )
        }

        // sshはホームで開いているだけで、ホームのものではない。
        var idsByFolder: [String: [String]] = [:]
        for session in running where session.kind != .ssh {
            idsByFolder[session.key.directoryKey, default: []].append(id(of: session))
        }
        for info in detached where info.kind != .ssh {
            let folder = URL(fileURLWithPath: info.workingDirectoryPath, isDirectory: true)
            idsByFolder[folderKey(folder), default: []].append(info.name)
        }

        return FinderAILiveState(
            processID: ProcessInfo.processInfo.processIdentifier,
            appVersion: appVersion,
            allowsSessionControl: allowsSessionControl,
            windows: windows.map { window in
                FinderAILiveState.Window(
                    number: window.number,
                    folder: path(window.folder),
                    otherPaneFolder: window.otherPaneFolder.map(path),
                    isFrontmost: window.isFrontmost,
                    isMinimized: window.isMinimized,
                    selection: window.selection.prefix(FinderAILiveState.selectionLimit).map(path),
                    selectionCount: window.selection.count,
                    shownSessionID: window.shownSession.flatMap { $0.isRunning ? id(of: $0) : nil },
                    folderSessionIDs: idsByFolder[folderKey(window.folder)] ?? []
                )
            },
            sessions: sessions
        )
    }

    private static func id(of session: any ManagedTerminalSession) -> String {
        session.persistence?.sessionName
            ?? "app-\(session.kind.rawValue)-\(session.id.uuidString.prefix(8).lowercased())"
    }

    private static var folderKeys: [URL: String] = [:]

    /// リンクを辿るのでディスクに触る。端末のタイトルが変わるたびに窓の数だけ
    /// 引き直すと、届かないネットワークの場所を開いた窓があるだけで画面が止まる。
    private static func folderKey(_ url: URL) -> String {
        if let known = folderKeys[url] { return known }
        if folderKeys.count > 512 { folderKeys.removeAll() }
        let key = FinderDocumentURLParser.canonicalKey(for: url)
        folderKeys[url] = key
        return key
    }

    private static func path(_ url: URL) -> String {
        url.standardizedFileURL.path
    }
}
