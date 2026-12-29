import AppKit
import FinderAICore
import Foundation
import Testing

@testable import FinderAIApp

/// 返事の遅いフォルダへ移ったときの見え方。
///
/// OneDriveの同期が重いとき、パスと題名は移動先に変わるのに一覧だけ前のフォルダの
/// ままで、「フォルダ移動ができていない」と見えた。
@MainActor
@Suite("遅いフォルダへの移動")
struct SlowFolderLoadingTests {
    /// 名前が`slow`のフォルダだけ、開けるまで読み込みを止める。
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isOpen = false
        private var count = 0

        /// `slow`を読みに来た回数。
        var reads: Int { lock.withLock { count } }
        func open() { lock.withLock { isOpen = true } }
        func close() { lock.withLock { isOpen = false } }

        /// スレッドを塞がずに待つ。眠って塞ぐと、同時に走っている端末の試験まで遅れる。
        func read(_ url: URL, _ showHidden: Bool) async throws -> [WorkspaceItem] {
            if url.lastPathComponent == "slow" {
                lock.withLock { count += 1 }
                // 開け忘れても試験が固まらないよう、上限を付ける。
                for _ in 0..<500 where !lock.withLock({ isOpen }) {
                    // 本物の読み込みは途中で止められないので、キャンセルされても待ち続ける。
                    await Task.detached { try? await Task.sleep(for: .milliseconds(20)) }.value
                }
            }
            return try WorkspaceDirectoryListing.contents(of: url, showHiddenFiles: showHidden)
        }
    }

    private struct Fixture {
        let root: URL
        let near: URL
        let slow: URL
        let gate: Gate
        let preferences: WorkspacePreferences
        let browser: WorkspaceBrowserViewController
    }

    private func makeFixture(visits: [WorkspaceVisitLog.Visit] = []) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("finderai-slow-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let near = root.appendingPathComponent("near", isDirectory: true)
        let slow = root.appendingPathComponent("slow", isDirectory: true)
        for (folder, file) in [(near, "前の中身.txt"), (slow, "移動先の中身.txt")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent(file))
        }
        let preferences = WorkspacePreferences(
            defaults: try #require(UserDefaults(suiteName: "slow-folder-\(UUID().uuidString)"))
        )
        if !visits.isEmpty { preferences.visitLog = WorkspaceVisitLog(visits: visits) }
        let gate = Gate()
        let browser = WorkspaceBrowserViewController(initialDirectory: near, preferences: preferences)
        browser.readDirectory = { try await gate.read($0, $1) }
        browser.view.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        browser.view.layoutSubtreeIfNeeded()
        return Fixture(
            root: root, near: near, slow: slow, gate: gate, preferences: preferences, browser: browser
        )
    }

    /// 条件が揃うまで待つ。揃わなければ`false`。
    private func wait(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func names(_ browser: WorkspaceBrowserViewController) -> [String] {
        browser.displayedItemsForTesting.map(\.name)
    }

    @Test("待つあいだは前の一覧を片付け、どこを読んでいるかを出す")
    func clearsPreviousListingWhileWaiting() async throws {
        let f = try makeFixture()
        defer { f.gate.open(); try? FileManager.default.removeItem(at: f.root) }
        #expect(try await wait { names(f.browser) == ["前の中身.txt"] })
        #expect(f.browser.canEditGroups)

        f.browser.navigate(to: f.slow)
        // 手元のグループ定義は前のフォルダのもの。保存すると移動先の定義を上書きする。
        #expect(!f.browser.canEditGroups)

        #expect(try await wait { f.browser.listingMessageForTesting == "“slow”を読み込み中…" })
        #expect(names(f.browser).isEmpty)
        #expect(f.browser.statusTextForTesting == "読み込み中…")

        f.gate.open()
        #expect(try await wait { names(f.browser) == ["移動先の中身.txt"] })
        #expect(f.browser.listingMessageForTesting == nil)
        #expect(f.browser.statusTextForTesting.hasPrefix("1項目"))
        #expect(f.browser.canEditGroups)
    }

    @Test("待っている途中で元のフォルダへ戻れる")
    func canLeaveWhileWaiting() async throws {
        let f = try makeFixture()
        defer { f.gate.open(); try? FileManager.default.removeItem(at: f.root) }
        #expect(try await wait { names(f.browser) == ["前の中身.txt"] })

        f.browser.navigate(to: f.slow)
        #expect(try await wait { f.browser.listingMessageForTesting != nil })
        f.browser.navigate(to: f.near)
        #expect(try await wait { names(f.browser) == ["前の中身.txt"] })
        #expect(f.browser.listingMessageForTesting == nil)
    }

    @Test("同じフォルダの読み直しが遅くても、一覧は消えない")
    func refreshKeepsListing() async throws {
        let f = try makeFixture()
        defer { f.gate.open(); try? FileManager.default.removeItem(at: f.root) }
        f.gate.open()
        f.browser.navigate(to: f.slow)
        #expect(try await wait { names(f.browser) == ["移動先の中身.txt"] })

        f.gate.close()
        let before = f.gate.reads
        try Data().write(to: f.slow.appendingPathComponent("追加.txt"))
        #expect(try await wait { f.gate.reads > before })
        // 片付けるまでの猶予（150ms）を過ぎても残っている。
        try await Task.sleep(for: .milliseconds(400))
        #expect(names(f.browser) == ["移動先の中身.txt"])
        #expect(f.browser.listingMessageForTesting == nil)

        f.gate.open()
        #expect(try await wait { names(f.browser).count == 2 })
    }

    @Test("変わり続けるフォルダでも、最初の一覧を捨てずに待つ")
    func changesWhileWaitingDoNotRestart() async throws {
        let f = try makeFixture()
        defer { f.gate.open(); try? FileManager.default.removeItem(at: f.root) }
        #expect(try await wait { names(f.browser) == ["前の中身.txt"] })

        f.browser.navigate(to: f.slow)
        #expect(try await wait { f.gate.reads == 1 })
        // 見張りは200msの静けさを待って知らせるので、それより長く間を空ける。
        for i in 0..<3 {
            try Data().write(to: f.slow.appendingPathComponent("同期\(i).txt"))
            try await Task.sleep(for: .milliseconds(350))
        }
        #expect(f.gate.reads == 1)

        f.gate.open()
        #expect(try await wait { names(f.browser).count == 4 })
        // 待っているあいだの変化は、届いたあとに一度だけ読み直す。
        #expect(try await wait { f.gate.reads == 2 })
    }

    @Test("もう無いフォルダは「よく使う」に出さず、開いて無かったものも消える")
    func hidesMissingVisits() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("finderai-visits-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let here = base.appendingPathComponent("今もある", isDirectory: true)
        let gone = base.appendingPathComponent("もう無い", isDirectory: true)
        try FileManager.default.createDirectory(at: here, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let f = try makeFixture(visits: [here, gone].map {
            .init(path: $0.standardizedFileURL.path, count: 9, lastVisited: Date())
        })
        defer { f.gate.open(); try? FileManager.default.removeItem(at: f.root) }

        #expect(try await wait { f.browser.sidebarRowForTesting(named: "もう無い") == nil })
        #expect(f.browser.sidebarRowForTesting(named: "今もある") != nil)

        try FileManager.default.removeItem(at: here)
        f.browser.navigate(to: here)
        #expect(try await wait { f.browser.sidebarRowForTesting(named: "今もある") == nil })
        #expect(f.browser.listingMessageForTesting?.hasPrefix("フォルダを読み込めません") == true)
        // 読めなかったフォルダに、空から作った定義を書かせない。
        #expect(!f.browser.canEditGroups)
    }
}
