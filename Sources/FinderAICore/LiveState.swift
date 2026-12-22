import Foundation

/// いま開いている窓とTerminalセッションの写し。AIが読むためにFinderAIが書く。
///
/// 置き場は`~/Library/Application Support/FinderAI/state.json`。読むのは同梱の
/// MCPサーバー`finderai-mcp`で、ClaudeやCodexはそれを通して「どの窓で何を
/// 見ているか」「その窓のtmuxはどれか」を知る。
///
/// 逆向き——ファイルを置くとFinderAIが何かを実行する口——は作らない。指示は
/// MCPサーバーがtmuxへ直接送る。
public struct FinderAILiveState: Codable, Equatable, Sendable {
    public static let currentFormat = "finderai-state-1"

    public struct Window: Codable, Equatable, Sendable {
        /// 窓の通し番号。閉じても詰め直さないので、同じ番号は同じ窓を指し続ける。
        public var number: Int
        public var folder: String
        /// 2ペインのときの、手を付けていないほうのフォルダ。
        public var otherPaneFolder: String?
        public var isFrontmost: Bool
        public var isMinimized: Bool
        /// 選んでいる項目のパス。多いときは先頭だけで、総数は`selectionCount`。
        public var selection: [String]
        public var selectionCount: Int
        /// この窓のドロワーに出ているセッション。フォルダが違うこともある。
        public var shownSessionID: String?
        /// この窓のフォルダで動いているセッション。
        public var folderSessionIDs: [String]

        public init(
            number: Int,
            folder: String,
            otherPaneFolder: String? = nil,
            isFrontmost: Bool = false,
            isMinimized: Bool = false,
            selection: [String] = [],
            selectionCount: Int? = nil,
            shownSessionID: String? = nil,
            folderSessionIDs: [String] = []
        ) {
            self.number = number
            self.folder = folder
            self.otherPaneFolder = otherPaneFolder
            self.isFrontmost = isFrontmost
            self.isMinimized = isMinimized
            self.selection = selection
            self.selectionCount = selectionCount ?? selection.count
            self.shownSessionID = shownSessionID
            self.folderSessionIDs = folderSessionIDs
        }

        /// この窓に紐づくセッション。ドロワーに出ているものが先。
        public var linkedSessionIDs: [String] {
            var seen = Set<String>()
            return ([shownSessionID].compactMap { $0 } + folderSessionIDs)
                .filter { seen.insert($0).inserted }
        }
    }

    public struct Session: Codable, Equatable, Identifiable, Sendable {
        /// tmuxの上で動いていればその名前。そうでなければアプリ内だけの印。
        public var id: String
        public var kind: TerminalSessionKind
        public var folder: String
        public var name: String?
        public var role: String?
        /// tmuxのセッション名。nilなら、外から読むことも送ることもできない。
        public var tmuxSession: String?
        /// FinderAIが繋いでいるか。falseはtmuxに残っているだけのもの。
        public var isAttached: Bool

        public init(
            id: String,
            kind: TerminalSessionKind,
            folder: String,
            name: String? = nil,
            role: String? = nil,
            tmuxSession: String? = nil,
            isAttached: Bool = true
        ) {
            self.id = id
            self.kind = kind
            self.folder = folder
            self.name = name
            self.role = role
            self.tmuxSession = tmuxSession
            self.isAttached = isAttached
        }
    }

    public var format: String
    public var processID: Int32
    public var appVersion: String
    /// AIが画面を読み、指示を送ってよいか（設定の「AIとの連携」）。
    public var allowsSessionControl: Bool
    public var windows: [Window]
    public var sessions: [Session]

    public init(
        processID: Int32,
        appVersion: String,
        allowsSessionControl: Bool,
        windows: [Window],
        sessions: [Session]
    ) {
        format = Self.currentFormat
        self.processID = processID
        self.appVersion = appVersion
        self.allowsSessionControl = allowsSessionControl
        self.windows = windows
        self.sessions = sessions
    }

    /// 1つの窓について書き出す選択の上限。数千件を選んだだけで写しが膨らまないように。
    public static let selectionLimit = 50

    public func session(id: String) -> Session? {
        sessions.first { $0.id == id }
    }

    public func windows(linkedTo sessionID: String) -> [Window] {
        windows.filter { $0.linkedSessionIDs.contains(sessionID) }
    }
}

/// 写しの置き場と読み書き。
public enum FinderAILiveStateStore {
    public static func fileURL(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        home.appendingPathComponent(
            "Library/Application Support/FinderAI/state.json",
            isDirectory: false
        )
    }

    /// フォルダ名と選択中のファイル名を含むので、本人だけが読める権限で置く。
    /// 隣に書いてから名前を変えるので、読む側が書きかけを見ることはない。
    public static func write(
        _ state: FinderAILiveState,
        to url: URL,
        fileManager: FileManager = .default
    ) throws {
        let directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(state)
        let temporary = directory.appendingPathComponent(".state-\(UUID().uuidString).tmp")
        guard fileManager.createFile(
            atPath: temporary.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else { throw CocoaError(.fileWriteUnknown) }
        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            try? fileManager.removeItem(at: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    public static func remove(at url: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: url)
    }

    /// 無い・壊れている・形が違うものはnil。
    public static func read(from url: URL) -> FinderAILiveState? {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(FinderAILiveState.self, from: data),
              state.format == FinderAILiveState.currentFormat else { return nil }
        return state
    }
}
