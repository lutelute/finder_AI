import Foundation

/// FinderAIがクラッシュ後に作業一式を組み立て直すための最小情報。どのウインドウが
/// どのフォルダを開き、どのPTYセッションが存在したかだけを持つ。プロセスの中身は
/// 対象外で、復元は「同じ構成で作り直す（永続セッションなら再接続する）」であって、
/// 死んだプロセスの蘇生ではない。
public struct WorkspaceRestorationSnapshot: Codable, Equatable, Sendable {
    public struct Session: Codable, Equatable, Sendable {
        public let directoryPath: String
        public let kind: TerminalSessionKind
        /// sshの宛先。無かった頃のスナップショットも読めるよう省略可能。
        public let target: String?

        public init(directoryPath: String, kind: TerminalSessionKind, target: String? = nil) {
            self.directoryPath = directoryPath
            self.kind = kind
            self.target = target
        }
    }

    /// ウインドウの表示順どおりのフォルダパス。先頭が1枚目。
    public var windowDirectoryPaths: [String]
    public var sessions: [Session]
    /// 窓ごとの目印の色。`windowDirectoryPaths`と同じ並びで、色なしは空文字。
    ///
    /// optionalにしてあるのは、この項目が無かった頃のスナップショットを
    /// 読めなくしないため。無ければ全部「色なし」として開く——目印が
    /// 戻らないだけで、ウインドウの復元そのものは通る。
    public var windowTints: [String]?
    /// 窓ごとの明示的なウインドウグループ名。`windowDirectoryPaths` と同じ並びで、未設定は空文字。
    /// 古いスナップショットでも読めるよう optional にしている。
    public var windowGroups: [String]?

    public init(
        windowDirectoryPaths: [String],
        sessions: [Session],
        windowTints: [String]? = nil,
        windowGroups: [String]? = nil
    ) {
        self.windowDirectoryPaths = windowDirectoryPaths
        self.sessions = sessions
        self.windowTints = windowTints
        self.windowGroups = windowGroups
    }

    /// 指定した位置のウインドウの色。並びがずれていても落ちない。
    public func tint(at index: Int) -> WorkspaceWindowTint? {
        guard let windowTints, index >= 0, index < windowTints.count else { return nil }
        return WorkspaceWindowTint.decoded(windowTints[index])
    }

    /// 指定した位置のウインドウグループ名。未設定または範囲外は `nil`。
    public func groupName(at index: Int) -> String? {
        guard let windowGroups, index >= 0, index < windowGroups.count else { return nil }
        return WorkspaceWindowGroupKey.normalizedName(windowGroups[index])
    }

    /// 1枚のウインドウにセッションなしの構成は`lastDirectory`の復元と同じなので、
    /// ダイアログを出す価値がない。
    public var isWorthRestoring: Bool {
        !sessions.isEmpty || windowDirectoryPaths.count > 1
    }

    public func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// 壊れたスナップショットは復元を諦めるだけで、エラーにはしない。
    public static func decoded(from data: Data) -> WorkspaceRestorationSnapshot? {
        try? JSONDecoder().decode(WorkspaceRestorationSnapshot.self, from: data)
    }
}
