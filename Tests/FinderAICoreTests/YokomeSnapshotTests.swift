import FinderAICore
import Foundation
import Testing

@Suite("yokome snapshot")
struct YokomeSnapshotTests {
    /// yokome（hooks/window.ts の buildWindowSnapshot）が書く形そのもの。
    static let written = """
    {
     "format": "yokome-window-1",
     "sessionId": "sess-1",
     "cwd": "/repo",
     "tmuxSession": "finderai-claude-c46b3f1dfcba",
     "termProgram": "tmux",
     "language": "ja",
     "isEnded": false,
     "changedAt": 1764644400000,
     "isModelSummaryOn": true,
     "summary": {
      "goal": ["横目を窓の外に出す"],
      "plan": ["JSON に書く"],
      "decisions": [{"text": "0.5 秒ごとに見る", "isAi": true}],
      "now": ["テストを書いている"],
      "asks": [{"text": "このまま進めるか", "isRecommended": true}],
      "flows": [["hooks/register.tsx", "hooks/window.ts"]]
     },
     "isSummarizing": false,
     "error": null,
     "notice": null,
     "summaryUpdatedAt": 1764644300000,
     "lastUsage": null,
     "totalUsage": {"inputTokens": 1, "outputTokens": 2, "cacheReadTokens": 3200, "cacheCreationTokens": 4},
     "live": {
      "phase": "working",
      "narration": "テストを走らせます。",
      "running": [{"id": "r1", "verb": "run", "label": "動かしている", "target": "npm test", "isAgent": false, "isFailed": false}],
      "recent": [{"id": "r0", "verb": "read", "label": "読んだ", "target": "README.md", "isAgent": true, "isFailed": true}],
      "tasks": [{"id": "1", "subject": "書く", "status": "in_progress", "activeForm": "書いている"}],
      "asks": ["どちらにしますか？"]
     },
     "files": [
      {"path": "/repo/hooks/window.ts", "display": "hooks/window.ts", "added": 10, "deleted": 0, "isThisTurn": true}
     ],
     "someFutureField": {"x": 1}
    }
    """

    @Test("reads what yokome writes, unknown fields included")
    func decodesWrittenSnapshot() throws {
        let snapshot = try JSONDecoder().decode(YokomeSnapshot.self, from: Data(Self.written.utf8))
        #expect(snapshot.sessionID == "sess-1")
        #expect(snapshot.tmuxSessionName == "finderai-claude-c46b3f1dfcba")
        #expect(snapshot.changedAt == Date(timeIntervalSince1970: 1_764_644_400))
        #expect(snapshot.summary?.decisions == [.init(text: "0.5 秒ごとに見る", isAi: true)])
        #expect(snapshot.summary?.flows == [["hooks/register.tsx", "hooks/window.ts"]])
        #expect(snapshot.live.phase == .working)
        #expect(snapshot.live.running.first?.label == "動かしている")
        #expect(snapshot.live.recent.first?.isFailed == true)
        #expect(snapshot.live.tasks.first?.status == .inProgress)
        #expect(snapshot.files.first?.isThisTurn == true)
        #expect(snapshot.totalUsage?.cacheReadTokens == 3200)
        #expect(snapshot.lastUsage == nil)
        #expect(snapshot.folderName == "repo")
        // モデルの要約が出ていれば、決めることはそちらから。
        #expect(snapshot.asks == [.init(text: "このまま進めるか", isRecommended: true)])
    }

    @Test("a sparse file still reads, and the model-off questions come from the reply")
    func decodesSparseSnapshot() throws {
        let json = """
        {"format": "yokome-window-1", "sessionId": "s", "isModelSummaryOn": false,
         "live": {"asks": ["進めますか？"], "tasks": [{"id": "1", "subject": "x", "status": "deleted"}]}}
        """
        let snapshot = try JSONDecoder().decode(YokomeSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.summary == nil)
        #expect(snapshot.live.phase == .idle)
        #expect(snapshot.live.tasks.first?.status == .pending)
        #expect(snapshot.changedAt == .distantPast)
        #expect(snapshot.asks == [.init(text: "進めますか？", isRecommended: false)])
    }

    @Test("a file of another format is refused")
    func refusesOtherFormats() {
        let json = #"{"format": "something-else", "sessionId": "s"}"#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(YokomeSnapshot.self, from: Data(json.utf8))
        }
    }
}

@Suite("yokome snapshot picker")
struct YokomeSnapshotPickerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func snapshot(
        _ id: String,
        cwd: String,
        tmux: String? = nil,
        term: String? = YokomeSnapshotPicker.finderAITermProgram,
        minutesAgo: Double,
        isEnded: Bool = false
    ) -> YokomeSnapshot {
        YokomeSnapshot(
            sessionID: id,
            cwd: cwd,
            tmuxSessionName: tmux,
            termProgram: tmux != nil ? "tmux" : term,
            isEnded: isEnded,
            changedAt: now.addingTimeInterval(-minutesAgo * 60)
        )
    }

    @Test("the tmux session name decides between two sessions in one folder")
    func tmuxNameWins() {
        let snapshots = [
            snapshot("a", cwd: "/repo", tmux: "finderai-claude-aaa", minutesAgo: 1),
            snapshot("b", cwd: "/repo", tmux: "finderai-claude-bbb", minutesAgo: 5)
        ]
        let focus = YokomeFocus(directoryPath: "/repo", tmuxSessionName: "finderai-claude-bbb")
        #expect(YokomeSnapshotPicker.pick(from: snapshots, focus: focus, now: now)?.sessionID == "b")
    }

    @Test("without tmux the folder decides, spelled either way")
    func folderMatch() {
        let snapshots = [
            snapshot("other", cwd: "/elsewhere", minutesAgo: 0),
            snapshot("old", cwd: "/private/tmp/yokome-pick", minutesAgo: 30),
            snapshot("new", cwd: "/tmp/yokome-pick/", minutesAgo: 2)
        ]
        let focus = YokomeFocus(directoryPath: "/tmp/yokome-pick")
        #expect(YokomeSnapshotPicker.pick(from: snapshots, focus: focus, now: now)?.sessionID == "new")
    }

    @Test("a session still running comes before a newer one that ended")
    func runningBeforeEnded() {
        let snapshots = [
            snapshot("ended", cwd: "/repo", minutesAgo: 1, isEnded: true),
            snapshot("running", cwd: "/repo", minutesAgo: 20)
        ]
        let focus = YokomeFocus(directoryPath: "/repo")
        #expect(YokomeSnapshotPicker.pick(from: snapshots, focus: focus, now: now)?.sessionID == "running")
    }

    @Test("a tmux tab never takes a session from another terminal in the same folder")
    func tmuxTabSkipsOtherTerminals() {
        let snapshots = [
            snapshot("terminal-app", cwd: "/repo", term: "Apple_Terminal", minutesAgo: 0),
            snapshot("finderai-plain", cwd: "/repo", minutesAgo: 1),
            snapshot("other-tab", cwd: "/repo", tmux: "finderai-claude-aaa", minutesAgo: 2)
        ]
        let focus = YokomeFocus(directoryPath: "/repo", tmuxSessionName: "finderai-claude-bbb")
        #expect(YokomeSnapshotPicker.pick(from: snapshots, focus: focus, now: now) == nil)
    }

    @Test("a plain tab takes only what FinderAI's own terminal wrote in that folder")
    func plainTabSkipsOtherTerminals() {
        let others = [
            snapshot("terminal-app", cwd: "/repo", term: "Apple_Terminal", minutesAgo: 0),
            snapshot("headless", cwd: "/repo", term: nil, minutesAgo: 0, isEnded: true),
            snapshot("tmux-tab", cwd: "/repo", tmux: "finderai-claude-aaa", minutesAgo: 0)
        ]
        let focus = YokomeFocus(directoryPath: "/repo")
        #expect(YokomeSnapshotPicker.pick(from: others, focus: focus, now: now) == nil)
        let mine = snapshot("mine", cwd: "/repo", minutesAgo: 30)
        #expect(YokomeSnapshotPicker.pick(from: others + [mine], focus: focus, now: now)?.sessionID == "mine")
    }

    @Test("a focused tab with no file shows nothing, not another session")
    func focusWithoutMatch() {
        let snapshots = [snapshot("a", cwd: "/elsewhere", minutesAgo: 1)]
        let focus = YokomeFocus(directoryPath: "/repo", tmuxSessionName: "finderai-claude-x")
        #expect(YokomeSnapshotPicker.pick(from: snapshots, focus: focus, now: now) == nil)
    }

    @Test("with no Claude tab chosen, the newest within half a day")
    func noFocus() {
        let snapshots = [
            snapshot("stale", cwd: "/a", minutesAgo: 13 * 60),
            snapshot("recent", cwd: "/b", minutesAgo: 10)
        ]
        #expect(YokomeSnapshotPicker.pick(from: snapshots, focus: nil, now: now)?.sessionID == "recent")
        #expect(YokomeSnapshotPicker.pick(from: [snapshots[0]], focus: nil, now: now) == nil)
    }
}

@Suite("yokome snapshot store")
struct YokomeSnapshotStoreTests {
    @Test("reads the json files, skipping broken ones and half-written temp files")
    func loadsDirectory() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yokome-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data(YokomeSnapshotTests.written.utf8).write(to: dir.appendingPathComponent("sess-1.json"))
        try Data("{not json".utf8).write(to: dir.appendingPathComponent("broken.json"))
        try Data(YokomeSnapshotTests.written.utf8).write(to: dir.appendingPathComponent("sess-2.json.tmp"))

        let loaded = YokomeSnapshotStore.loadAll(from: dir)
        #expect(loaded.map(\.sessionID) == ["sess-1"])
        #expect(YokomeSnapshotStore.loadAll(from: dir.appendingPathComponent("missing")).isEmpty)
    }

    @Test("the cache rereads a file overwritten in place, and keeps the last good copy while it is broken")
    func cacheFollowsInPlaceWrites() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yokome-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.json")
        func write(_ text: String, at seconds: TimeInterval) throws {
            // その場で上書きする（古い Claude Code の yokome と同じ）。フォルダは変わらない。
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: seconds)],
                ofItemAtPath: file.path
            )
        }
        func snapshot(_ cwd: String) -> String {
            #"{"format": "yokome-window-1", "sessionId": "s", "cwd": "\#(cwd)"}"#
        }

        var cache = YokomeSnapshotCache()
        func refresh() -> Bool { cache.refresh(from: dir) }
        try write(snapshot("/first"), at: 1_000)
        #expect(refresh())
        #expect(cache.snapshots.map(\.cwd) == ["/first"])
        // 変わっていなければ読まない。
        #expect(!refresh())

        try write(snapshot("/second"), at: 2_000)
        #expect(refresh())
        #expect(cache.snapshots.map(\.cwd) == ["/second"])

        // 書いている途中に当たった。前の写しを残し、次に読み直す。
        try write("{\"format\": \"yokome-wi", at: 3_000)
        #expect(!refresh())
        #expect(cache.snapshots.map(\.cwd) == ["/second"])
        try write(snapshot("/third"), at: 3_000)
        #expect(refresh())
        #expect(cache.snapshots.map(\.cwd) == ["/third"])

        // 書きかけの .tmp は読まない。消えたら外す。
        try Data(snapshot("/tmp").utf8).write(to: dir.appendingPathComponent("t.json.tmp"))
        #expect(!refresh())
        try FileManager.default.removeItem(at: file)
        #expect(refresh())
        #expect(cache.snapshots.isEmpty)
    }

    @Test("the folder is under ~/.claude/yokome/sessions")
    func directoryPath() {
        let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)
        #expect(YokomeSnapshotStore.directory(home: home).path == "/Users/me/.claude/yokome/sessions")
    }
}

@Suite("yokome time text")
struct YokomeTimeTextTests {
    @Test("relative times read naturally")
    func relative() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(YokomeTimeText.relative(now.addingTimeInterval(-10), now: now) == "たった今")
        #expect(YokomeTimeText.relative(now.addingTimeInterval(-180), now: now) == "3分前")
        #expect(YokomeTimeText.relative(now.addingTimeInterval(-2 * 3600), now: now) == "2時間前")
        #expect(YokomeTimeText.relative(now.addingTimeInterval(-30 * 3600), now: now) == "昨日")
        #expect(YokomeTimeText.relative(now.addingTimeInterval(-5 * 86400), now: now) == "5日前")
        #expect(YokomeTimeText.tokens(1234567) == "1,234,567")
    }
}

@Suite("yokome requests")
struct YokomeRequestStoreTests {
    @Test("頼みの置き場は sessions の隣。ファイル名は yokome と同じ決め方")
    func requestStorePaths() {
        let sessions = URL(fileURLWithPath: "/Users/me/.claude/yokome/sessions", isDirectory: true)
        let requests = YokomeRequestStore.directory(forSessions: sessions)
        #expect(requests.path == "/Users/me/.claude/yokome/requests")
        #expect(YokomeRequestStore.fileURL(sessionID: "ab-12.c_d", in: requests).lastPathComponent == "ab-12.c_d.json")
        #expect(YokomeRequestStore.fileURL(sessionID: "a/b c", in: requests).lastPathComponent == "a_b_c.json")
    }

    @Test("古い写し（diffSkill・accepts が無い）は既定のスキル名で、切り替えはできない")
    func olderSnapshotsCannotSwitch() throws {
        let json = #"{"format": "yokome-window-1", "sessionId": "s", "cwd": "/r", "changedAt": 1}"#
        let snapshot = try JSONDecoder().decode(YokomeSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.diffSkill == "yokome:explain-me")
        #expect(snapshot.canSwitchModelSummary == false)

        let newer = #"{"format": "yokome-window-1", "sessionId": "s", "cwd": "/r", "changedAt": 1, "diffSkill": " team:x ", "accepts": ["isModelSummaryOn"]}"#
        let decoded = try JSONDecoder().decode(YokomeSnapshot.self, from: Data(newer.utf8))
        #expect(decoded.diffSkill == "team:x")
        #expect(decoded.canSwitchModelSummary)
    }
}
