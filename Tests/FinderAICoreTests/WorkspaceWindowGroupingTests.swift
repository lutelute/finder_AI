import CoreGraphics
import FinderAICore
import Foundation
import Testing

@Suite("ウインドウグルーピングとタイル整列")
struct WorkspaceWindowGroupingTests {
    private struct StubWindow: Equatable {
        let id: String
        let group: String?
        let tint: WorkspaceWindowTint?
    }

    @Test("名前付きグループ → 色グループ → 未分類の順で束ね、1つでもあれば見出しを出す")
    func sectionsOrderNamedThenTintedThenUngrouped() {
        let windows = [
            StubWindow(id: "w1", group: nil, tint: nil),
            StubWindow(id: "w2", group: "査読", tint: .moss),
            StubWindow(id: "w3", group: nil, tint: .azuki),
            StubWindow(id: "w4", group: "  査読  ", tint: nil),
            StubWindow(id: "w5", group: "設計", tint: nil),
            StubWindow(id: "w6", group: nil, tint: .teal)
        ]

        let sections = WorkspaceWindowGrouping.sections(
            from: windows,
            groupName: \.group,
            tint: \.tint
        )
        #expect(WorkspaceWindowGrouping.shouldShowHeaders(for: sections))
        #expect(sections.map(\.key) == [
            .named("査読"),
            .named("設計"),
            .tinted(.teal),
            .tinted(.azuki),
            .ungrouped
        ])
        #expect(sections[0].items.map(\.id) == ["w2", "w4"])
        #expect(sections[0].accentTint == .moss)
        #expect(sections[1].items.map(\.id) == ["w5"])
        #expect(sections[1].accentTint == nil)
        #expect(sections[2].items.map(\.id) == ["w6"])
        #expect(sections[4].items.map(\.id) == ["w1"])
    }

    @Test("全ウインドウが未分類のときは見出しを出さない")
    func hidesHeadersWhenAllUngrouped() {
        let windows = [
            StubWindow(id: "a", group: nil, tint: nil),
            StubWindow(id: "b", group: "   ", tint: nil)
        ]
        let sections = WorkspaceWindowGrouping.sections(
            from: windows,
            groupName: \.group,
            tint: \.tint
        )
        #expect(sections.count == 1)
        #expect(sections[0].key == .ungrouped)
        #expect(!WorkspaceWindowGrouping.shouldShowHeaders(for: sections))
    }

    @Test("タイル整列は画面内に収まり重ならず、ウルトラワイドの3枚は3列並びになる")
    func tileLayoutFitsWithoutOverlapAndAdaptsToUltrawide() {
        let standard = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for count in 1...5 {
            let rects = WorkspaceWindowTileLayout.frames(count: count, in: standard, gap: 10)
            #expect(rects.count == count)
            for rect in rects {
                #expect(standard.contains(rect))
                #expect(rect.width > 100 && rect.height > 100)
            }
            for i in 0..<rects.count {
                for j in (i + 1)..<rects.count {
                    #expect(!rects[i].intersects(rects[j]))
                }
            }
        }

        // ウルトラワイド（3440×1410）で3枚なら3列均等並び
        let ultrawide = CGRect(x: 0, y: 0, width: 3440, height: 1410)
        let threeUltra = WorkspaceWindowTileLayout.frames(count: 3, in: ultrawide, gap: 10)
        #expect(threeUltra.count == 3)
        #expect(threeUltra[0].height == threeUltra[1].height)
        #expect(threeUltra[1].height == threeUltra[2].height)
        #expect(threeUltra[0].maxX < threeUltra[1].minX)
        #expect(threeUltra[1].maxX < threeUltra[2].minX)
    }

    @Test("スナップショットはウインドウグループ名を往復でき、古い形式も互換読み込みできる")
    func snapshotRoundTripsWindowGroupsAndReadsLegacy() throws {
        let snapshot = WorkspaceRestorationSnapshot(
            windowDirectoryPaths: ["/tmp/a", "/tmp/b", "/tmp/c"],
            sessions: [],
            windowTints: ["moss", "", "azuki"],
            windowGroups: ["査読", "", "開発"]
        )
        let data = try #require(snapshot.encoded())
        let decoded = try #require(WorkspaceRestorationSnapshot.decoded(from: data))
        #expect(decoded.groupName(at: 0) == "査読")
        #expect(decoded.groupName(at: 1) == nil)
        #expect(decoded.groupName(at: 2) == "開発")
        #expect(decoded.groupName(at: 99) == nil)

        // 古いスナップショット（windowGroups なし）もそのまま読める
        let legacyJSON = """
        {"windowDirectoryPaths":["/tmp/a"],"sessions":[],"windowTints":["teal"]}
        """
        let legacy = try #require(WorkspaceRestorationSnapshot.decoded(from: Data(legacyJSON.utf8)))
        #expect(legacy.groupName(at: 0) == nil)
        #expect(legacy.tint(at: 0) == .teal)
    }
}
