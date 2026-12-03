import Foundation

/// yokome（Claude Code の mod「横目」）が書く、セッションの要約の写し。
///
/// yokome は返答のたびに、目的・判断・いま動いていること・決めること・変えた
/// ファイルを `~/.claude/yokome/sessions/<セッション id>.json` に書き直す。
/// 端末の中のペインに出すと、ドロワーのような狭い所では会話の幅を食うので、
/// FinderAI は同じ中身を自分の小窓（横目の窓）に出す。
///
/// 書くのは別の道具なので、知らない項目が増えても、欠けていても読めるように
/// 全部を任意で受ける。形の名前（`format`）が `yokome-window-` で始まらない
/// ものは読まない。
public struct YokomeSnapshot: Decodable, Equatable, Sendable {
    public struct Decision: Decodable, Equatable, Sendable {
        public var text: String
        /// 頼まれていないのに AI が自分で決めたもの（⚑）。
        public var isAi: Bool

        public init(text: String, isAi: Bool) {
            self.text = text
            self.isAi = isAi
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
            isAi = try c.decodeIfPresent(Bool.self, forKey: .isAi) ?? false
        }

        private enum CodingKeys: String, CodingKey { case text, isAi }
    }

    public struct Ask: Decodable, Equatable, Sendable {
        public var text: String
        /// おすすめの選択肢（★）。
        public var isRecommended: Bool

        public init(text: String, isRecommended: Bool) {
            self.text = text
            self.isRecommended = isRecommended
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
            isRecommended = try c.decodeIfPresent(Bool.self, forKey: .isRecommended) ?? false
        }

        private enum CodingKeys: String, CodingKey { case text, isRecommended }
    }

    /// モデルが書き直す要約。モデルの要約を切っているセッションでは無い。
    public struct Summary: Decodable, Equatable, Sendable {
        public var goal: [String]
        public var plan: [String]
        public var decisions: [Decision]
        public var now: [String]
        public var asks: [Ask]
        public var flows: [[String]]

        public init(
            goal: [String] = [],
            plan: [String] = [],
            decisions: [Decision] = [],
            now: [String] = [],
            asks: [Ask] = [],
            flows: [[String]] = []
        ) {
            self.goal = goal
            self.plan = plan
            self.decisions = decisions
            self.now = now
            self.asks = asks
            self.flows = flows
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            goal = try c.decodeIfPresent([String].self, forKey: .goal) ?? []
            plan = try c.decodeIfPresent([String].self, forKey: .plan) ?? []
            decisions = try c.decodeIfPresent([Decision].self, forKey: .decisions) ?? []
            now = try c.decodeIfPresent([String].self, forKey: .now) ?? []
            asks = try c.decodeIfPresent([Ask].self, forKey: .asks) ?? []
            flows = try c.decodeIfPresent([[String]].self, forKey: .flows) ?? []
        }

        private enum CodingKeys: String, CodingKey { case goal, plan, decisions, now, asks, flows }
    }

    /// 道具の呼び出し1つ。`label` は「読んでいる」「読んだ」など yokome が付けた言葉。
    public struct Activity: Decodable, Equatable, Sendable {
        public var id: String
        public var label: String
        public var target: String
        /// サブエージェントの呼び出し。
        public var isAgent: Bool
        /// 拒否・失敗で終わった（✗）。
        public var isFailed: Bool

        public init(id: String, label: String, target: String, isAgent: Bool = false, isFailed: Bool = false) {
            self.id = id
            self.label = label
            self.target = target
            self.isAgent = isAgent
            self.isFailed = isFailed
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
            label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
            target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
            isAgent = try c.decodeIfPresent(Bool.self, forKey: .isAgent) ?? false
            isFailed = try c.decodeIfPresent(Bool.self, forKey: .isFailed) ?? false
        }

        private enum CodingKeys: String, CodingKey { case id, label, target, isAgent, isFailed }
    }

    public struct TaskItem: Decodable, Equatable, Sendable {
        public enum Status: String, Decodable, Sendable {
            case pending
            case inProgress = "in_progress"
            case completed
        }

        public var id: String
        public var subject: String
        public var status: Status
        public var activeForm: String

        public init(id: String, subject: String, status: Status, activeForm: String = "") {
            self.id = id
            self.subject = subject
            self.status = status
            self.activeForm = activeForm
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
            subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
            status = (try? c.decodeIfPresent(Status.self, forKey: .status)) ?? .pending
            activeForm = try c.decodeIfPresent(String.self, forKey: .activeForm) ?? ""
        }

        private enum CodingKeys: String, CodingKey { case id, subject, status, activeForm }
    }

    /// モデルに聞かずに yokome が拾っているもの。トークンを使わない。
    public struct Live: Decodable, Equatable, Sendable {
        public enum Phase: String, Decodable, Sendable {
            case idle
            case thinking
            case working
        }

        public var phase: Phase
        /// 返答の途中で Claude が書いた最新の一文（▸）。
        public var narration: String?
        public var running: [Activity]
        /// 新しい順。
        public var recent: [Activity]
        public var tasks: [TaskItem]
        /// 直近の返答の中の問い（「？」で終わる文）。
        public var asks: [String]

        public init(
            phase: Phase = .idle,
            narration: String? = nil,
            running: [Activity] = [],
            recent: [Activity] = [],
            tasks: [TaskItem] = [],
            asks: [String] = []
        ) {
            self.phase = phase
            self.narration = narration
            self.running = running
            self.recent = recent
            self.tasks = tasks
            self.asks = asks
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            phase = (try? c.decodeIfPresent(Phase.self, forKey: .phase)) ?? .idle
            narration = try c.decodeIfPresent(String.self, forKey: .narration)
            running = try c.decodeIfPresent([Activity].self, forKey: .running) ?? []
            recent = try c.decodeIfPresent([Activity].self, forKey: .recent) ?? []
            tasks = try c.decodeIfPresent([TaskItem].self, forKey: .tasks) ?? []
            asks = try c.decodeIfPresent([String].self, forKey: .asks) ?? []
        }

        private enum CodingKeys: String, CodingKey { case phase, narration, running, recent, tasks, asks }
    }

    public struct FileChange: Decodable, Equatable, Sendable {
        public var path: String
        /// セッションのフォルダからの相対パス。外なら絶対パス。
        public var display: String
        public var added: Int
        public var deleted: Int
        /// 直近の返答で変えたもの。
        public var isThisTurn: Bool

        public init(path: String, display: String, added: Int, deleted: Int, isThisTurn: Bool = false) {
            self.path = path
            self.display = display
            self.added = added
            self.deleted = deleted
            self.isThisTurn = isThisTurn
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
            display = try c.decodeIfPresent(String.self, forKey: .display) ?? path
            added = try c.decodeIfPresent(Int.self, forKey: .added) ?? 0
            deleted = try c.decodeIfPresent(Int.self, forKey: .deleted) ?? 0
            isThisTurn = try c.decodeIfPresent(Bool.self, forKey: .isThisTurn) ?? false
        }

        private enum CodingKeys: String, CodingKey { case path, display, added, deleted, isThisTurn }
    }

    public struct Usage: Decodable, Equatable, Sendable {
        public var inputTokens: Int
        public var outputTokens: Int
        public var cacheReadTokens: Int
        public var cacheCreationTokens: Int

        public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheReadTokens: Int = 0, cacheCreationTokens: Int = 0) {
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
            self.cacheReadTokens = cacheReadTokens
            self.cacheCreationTokens = cacheCreationTokens
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            inputTokens = try c.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
            outputTokens = try c.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
            cacheReadTokens = try c.decodeIfPresent(Int.self, forKey: .cacheReadTokens) ?? 0
            cacheCreationTokens = try c.decodeIfPresent(Int.self, forKey: .cacheCreationTokens) ?? 0
        }

        private enum CodingKeys: String, CodingKey {
            case inputTokens, outputTokens, cacheReadTokens, cacheCreationTokens
        }
    }

    public static let formatPrefix = "yokome-window-"
    public static let defaultDiffSkill = "yokome:explain-me"
    /// 窓から頼めるのは、モデルの要約のオン・オフだけ（端末のペインの m と同じ）。
    public static let modelSummarySwitch = "isModelSummaryOn"

    /// 窓から要約を切り替えられるか。終わったセッションと、頼みを読まない古い yokome では切り替えない。
    public var canSwitchModelSummary: Bool {
        !isEnded && accepts.contains(Self.modelSummarySwitch)
    }

    public var format: String
    public var sessionID: String
    /// セッションが動いているフォルダ。
    public var cwd: String
    /// FinderAI が作った tmux のセッションの中なら、その名前（finderai-…）。
    public var tmuxSessionName: String?
    public var termProgram: String?
    /// 差分を説明するスキル（yokome の設定 diffSkill）。窓は走らせず、会話で打つよう案内する。
    public var diffSkill: String
    /// 窓から切り替えられるもの（yokome が頼みを読む版か）。
    public var accepts: Set<String>
    public var isEnded: Bool
    /// 中身が変わった時刻。
    public var changedAt: Date
    public var isModelSummaryOn: Bool
    public var summary: Summary?
    public var isSummarizing: Bool
    public var error: String?
    public var notice: String?
    public var summaryUpdatedAt: Date?
    public var lastUsage: Usage?
    public var totalUsage: Usage?
    public var live: Live
    public var files: [FileChange]

    public init(
        format: String = "yokome-window-1",
        sessionID: String,
        cwd: String,
        tmuxSessionName: String? = nil,
        termProgram: String? = nil,
        diffSkill: String = YokomeSnapshot.defaultDiffSkill,
        accepts: Set<String> = [YokomeSnapshot.modelSummarySwitch],
        isEnded: Bool = false,
        changedAt: Date,
        isModelSummaryOn: Bool = true,
        summary: Summary? = nil,
        isSummarizing: Bool = false,
        error: String? = nil,
        notice: String? = nil,
        summaryUpdatedAt: Date? = nil,
        lastUsage: Usage? = nil,
        totalUsage: Usage? = nil,
        live: Live = Live(),
        files: [FileChange] = []
    ) {
        self.format = format
        self.sessionID = sessionID
        self.cwd = cwd
        self.tmuxSessionName = tmuxSessionName
        self.termProgram = termProgram
        self.diffSkill = diffSkill
        self.accepts = accepts
        self.isEnded = isEnded
        self.changedAt = changedAt
        self.isModelSummaryOn = isModelSummaryOn
        self.summary = summary
        self.isSummarizing = isSummarizing
        self.error = error
        self.notice = notice
        self.summaryUpdatedAt = summaryUpdatedAt
        self.lastUsage = lastUsage
        self.totalUsage = totalUsage
        self.live = live
        self.files = files
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? ""
        guard format.hasPrefix(Self.formatPrefix) else {
            throw DecodingError.dataCorruptedError(
                forKey: .format,
                in: c,
                debugDescription: "yokome の写しではない: \(format)"
            )
        }
        sessionID = try c.decode(String.self, forKey: .sessionId)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        tmuxSessionName = try c.decodeIfPresent(String.self, forKey: .tmuxSession)
        termProgram = try c.decodeIfPresent(String.self, forKey: .termProgram)
        let skill = (try? c.decodeIfPresent(String.self, forKey: .diffSkill))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        diffSkill = skill.flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultDiffSkill
        accepts = Set((try? c.decodeIfPresent([String].self, forKey: .accepts)) ?? [])
        isEnded = try c.decodeIfPresent(Bool.self, forKey: .isEnded) ?? false
        changedAt = Self.date(fromMilliseconds: try c.decodeIfPresent(Double.self, forKey: .changedAt)) ?? .distantPast
        isModelSummaryOn = try c.decodeIfPresent(Bool.self, forKey: .isModelSummaryOn) ?? true
        summary = try c.decodeIfPresent(Summary.self, forKey: .summary)
        isSummarizing = try c.decodeIfPresent(Bool.self, forKey: .isSummarizing) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
        notice = try c.decodeIfPresent(String.self, forKey: .notice)
        summaryUpdatedAt = Self.date(fromMilliseconds: try c.decodeIfPresent(Double.self, forKey: .summaryUpdatedAt))
        lastUsage = try c.decodeIfPresent(Usage.self, forKey: .lastUsage)
        totalUsage = try c.decodeIfPresent(Usage.self, forKey: .totalUsage)
        live = try c.decodeIfPresent(Live.self, forKey: .live) ?? Live()
        files = try c.decodeIfPresent([FileChange].self, forKey: .files) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case format, sessionId, cwd, tmuxSession, termProgram, diffSkill, accepts, isEnded, changedAt
        case isModelSummaryOn, summary, isSummarizing, error, notice, summaryUpdatedAt
        case lastUsage, totalUsage, live, files
    }

    private static func date(fromMilliseconds value: Double?) -> Date? {
        guard let value, value > 0 else { return nil }
        return Date(timeIntervalSince1970: value / 1000)
    }

    /// 人に聞いていること。モデルの要約があればそれ、無ければ返答の中の問い。
    public var asks: [Ask] {
        if isModelSummaryOn, let summary, !summary.asks.isEmpty {
            return summary.asks
        }
        return live.asks.map { Ask(text: $0, isRecommended: false) }
    }

    /// 返答が終わって、人の番で止まっている。考え中・動いている間は、人がもう
    /// 何か送ったあとなので、前の返答の問いには答えてある。
    public var isWaitingForPerson: Bool {
        !isEnded && live.phase == .idle
    }

    /// いま出す「決めること」。人の番のときだけ（答えたあとの問いを残さない）。
    public var openAsks: [Ask] {
        isWaitingForPerson ? asks : []
    }

    /// フォルダの名前。窓の見出しと、セッションを選ぶ一覧に出す。
    public var folderName: String {
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty ? cwd : name
    }
}

/// 横目の窓が、いま誰の写しを出すかを決める手がかり。
/// 手前の FinderAI の窓で選んでいる Claude のタブから作る。
public struct YokomeFocus: Equatable, Sendable {
    public var directoryPath: String
    /// tmux で持続させているセッションなら、その名前。
    public var tmuxSessionName: String?

    public init(directoryPath: String, tmuxSessionName: String? = nil) {
        self.directoryPath = directoryPath
        self.tmuxSessionName = tmuxSessionName
    }
}

public enum YokomeSnapshotPicker {
    /// 選んでいるタブが無いときに出す、ほかの端末のセッションの古さの上限。
    public static let unfocusedMaxAge: TimeInterval = 12 * 60 * 60

    /// FinderAI の端末が子に渡す `TERM_PROGRAM`。tmux の中では tmux が書き換える。
    public static let finderAITermProgram = "FinderAI"

    /// 選んでいるタブの写しを選ぶ。
    ///
    /// - tmux のタブなら、tmux のセッション名が同じものだけ（同じフォルダで Claude を
    ///   2 本動かしていても取り違えない）。
    /// - tmux でないタブなら、同じフォルダで、tmux の外の FinderAI の端末で書かれた
    ///   ものだけ。`/private/var` と `/var` のような書き方の違いは揃えてから比べる。
    /// - どちらでも、Terminal.app など FinderAI の外の端末や `claude -p` の写しは、
    ///   同じフォルダでもタブの分にしない（別の会話の要約をタブの分として見せない）。
    ///   それらは上の一覧で選べる。
    /// - 当たったものが複数なら、終わっていないものを先に、その中で新しいもの。
    /// - タブを選んでいない（Claude のタブではない）ときは、半日以内に変わった
    ///   うちで一番新しいもの。どれも無ければ nil。
    public static func pick(
        from snapshots: [YokomeSnapshot],
        focus: YokomeFocus?,
        now: Date = Date()
    ) -> YokomeSnapshot? {
        let candidates: [YokomeSnapshot]
        if let focus {
            let focusPath = canonicalPath(focus.directoryPath)
            candidates = snapshots.filter { belongs($0, to: focus, focusPath: focusPath) }
        } else {
            candidates = snapshots.filter { now.timeIntervalSince($0.changedAt) <= unfocusedMaxAge }
        }
        return newestFirst(candidates).first
    }

    /// 写しが、選んでいるタブで動いている会話のものか。
    static func belongs(_ snapshot: YokomeSnapshot, to focus: YokomeFocus, focusPath: String) -> Bool {
        if let wanted = focus.tmuxSessionName {
            return snapshot.tmuxSessionName == wanted
        }
        return snapshot.tmuxSessionName == nil
            && snapshot.termProgram == finderAITermProgram
            && canonicalPath(snapshot.cwd) == focusPath
    }

    /// 選ぶ一覧に出す順。終わっていないものを先に、その中で新しい順。
    public static func newestFirst(_ snapshots: [YokomeSnapshot]) -> [YokomeSnapshot] {
        snapshots.sorted { lhs, rhs in
            if lhs.isEnded != rhs.isEnded { return !lhs.isEnded }
            if lhs.changedAt != rhs.changedAt { return lhs.changedAt > rhs.changedAt }
            return lhs.sessionID < rhs.sessionID
        }
    }

    /// 比べるためのパス。シンボリックリンクと `/private` の前置きを解いて揃える。
    public static func canonicalPath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        var resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        // Foundation が `/private` を外すのは実在するパスだけ。カーネルの cwd は
        // `/private/var/…`、Foundation は `/var/…` と書くので、消えたフォルダでも揃える。
        for alias in ["/private/var/", "/private/tmp/", "/private/etc/"] where resolved.hasPrefix(alias) {
            resolved = String(resolved.dropFirst("/private".count))
        }
        return resolved.count > 1 && resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
    }
}

/// `~/.claude/yokome/sessions` の写しをまとめて読む。
public enum YokomeSnapshotStore {
    public static func directory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".claude/yokome/sessions", isDirectory: true)
    }

    /// 読めないもの・形の違うものは黙って飛ばす。書きかけ（.tmp）は読まない。
    public static func loadAll(
        from directory: URL,
        fileManager: FileManager = .default
    ) -> [YokomeSnapshot] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        let decoder = JSONDecoder()
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(YokomeSnapshot.self, from: data)
        }
    }
}

/// 写しを読み置きして、変わったファイル（更新時刻か大きさが違う）だけを読み直す。
///
/// - フォルダの見張りは、隣に書いて名前を変える置き方にしか気づかない。`$.fs.rename` が
///   通らない古い Claude Code の yokome は同じファイルをその場で上書きするので、窓は
///   時計でも見て回る。変わっていなければファイルの属性を見るだけで、読まない。
/// - 読めなかったファイル（上書きの途中など）は、前に読めた写しを残す。選んでいる
///   セッションが一瞬消えて表示が外れないように。次に見たときに読み直す。
public struct YokomeSnapshotCache: Sendable {
    private struct Stamp: Equatable, Sendable {
        var modified: Date?
        var size: Int?
    }

    private struct Entry: Sendable {
        var stamp: Stamp
        var snapshot: YokomeSnapshot
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public var snapshots: [YokomeSnapshot] {
        entries.keys.sorted().compactMap { entries[$0]?.snapshot }
    }

    /// 読み直す。出す写しが変わったら true。書きかけ（.tmp）は読まない。
    @discardableResult
    public mutating func refresh(from directory: URL, fileManager: FileManager = .default) -> Bool {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
            let hadAny = !entries.isEmpty
            entries = [:]
            return hadAny
        }
        let jsonNames = Set(names.filter { $0.hasSuffix(".json") })
        var changed = false
        for name in Array(entries.keys) where !jsonNames.contains(name) {
            entries[name] = nil
            changed = true
        }
        let decoder = JSONDecoder()
        for name in jsonNames {
            let url = directory.appendingPathComponent(name)
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            let stamp = Stamp(
                modified: attributes?[.modificationDate] as? Date,
                size: (attributes?[.size] as? NSNumber)?.intValue
            )
            if let entry = entries[name], entry.stamp == stamp { continue }
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? decoder.decode(YokomeSnapshot.self, from: data)
            else { continue }
            if entries[name]?.snapshot != snapshot { changed = true }
            entries[name] = Entry(stamp: stamp, snapshot: snapshot)
        }
        return changed
    }
}

/// 窓から yokome への頼み。`~/.claude/yokome/requests/<セッションid>.json` に置くと、
/// yokome が 0.5 秒ごとの見回りで読んで消す。写し（sessions）とは置き場を分ける。
/// 窓が見張っているのは sessions なので、頼みを置くたびに読み直させないため。
///
/// 頼めるのはモデルの要約のオン・オフだけ。切り替えではなく、どちらにするかを書く
/// （二度押しても、届くのが遅れても狂わない）。コマンドを走らせる頼みは作らない。
public enum YokomeRequestStore {
    public static func directory(forSessions sessions: URL) -> URL {
        sessions.deletingLastPathComponent().appendingPathComponent("requests", isDirectory: true)
    }

    /// yokome と同じ決め方のファイル名（uuid 以外の文字は `_` にする）。
    public static func fileURL(sessionID: String, in directory: URL) -> URL {
        let safe = String(sessionID.unicodeScalars.map { scalar -> Character in
            let isSafe = (scalar.value < 128)
                && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar))
            return isSafe ? Character(scalar) : "_"
        })
        return directory.appendingPathComponent("\(safe).json")
    }

    public static func writeModelSummary(
        isOn: Bool,
        sessionID: String,
        in directory: URL,
        fileManager: FileManager = .default
    ) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = Data("{\"isModelSummaryOn\": \(isOn)}".utf8)
        try data.write(to: fileURL(sessionID: sessionID, in: directory), options: .atomic)
    }

    /// 届かなかった頼みを引っ込める（あとで不意に効かないように）。
    public static func withdraw(sessionID: String, in directory: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: fileURL(sessionID: sessionID, in: directory))
    }
}

public enum YokomeTimeText {
    /// 「たった今」「3分前」「2時間前」「昨日」「5日前」。
    public static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 45 { return "たった今" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(max(1, minutes))分前" }
        let hours = Int(seconds / 3600)
        if hours < 24 { return "\(hours)時間前" }
        let days = Int(seconds / 86400)
        return days == 1 ? "昨日" : "\(days)日前"
    }

    /// トークン数を 3 桁区切りで。
    public static func tokens(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter.string(from: NSNumber(value: count)) ?? String(count)
    }
}
