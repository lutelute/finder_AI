import Foundation
import Testing

@testable import FinderAICore

@Suite("フォルダの色（Finder カラータグ連動）")
struct WorkspaceFolderColorTests {
    @Test("1〜7 の Finder ラベル番号と 7 色が 1 対 1 で対応する")
    func roundTripsLabelNumbers() {
        for color in WorkspaceFolderColor.allCases {
            #expect(WorkspaceFolderColor(labelNumber: color.labelNumber) == color)
        }
        #expect(WorkspaceFolderColor(labelNumber: nil) == nil)
        #expect(WorkspaceFolderColor(labelNumber: 0) == nil)
        #expect(WorkspaceFolderColor(labelNumber: 8) == nil)
        #expect(WorkspaceFolderColor(labelNumber: -1) == nil)
    }

    @Test("7 色すべてに固有の名前と描画色がある")
    func colorsAndTitlesAreUnique() {
        let all = WorkspaceFolderColor.allCases
        #expect(all.count == 7)
        #expect(Set(all.map(\.title)).count == all.count)
        #expect(Set(all.map(\.englishTagName)).count == all.count)
        #expect(Set(all.map(\.labelNumber)).count == all.count)
        #expect(Set(all.map(\.bodyTopHex)).count == all.count)
        #expect(Set(all.map(\.bodyBottomHex)).count == all.count)
        #expect(Set(all.map(\.tabHex)).count == all.count)
        #expect(Set(all.map(\.swatchHex)).count == all.count)
    }

    @Test("色を変えても独自タグは消えず、古い標準カラータグだけが置き換わる")
    func updatingTagEntriesPreservesCustomTags() {
        let initial = ["仕事", "レッド", "確定申告", "Blue"]
        let switched = WorkspaceFolderColor.updatingTagEntries(
            existingTags: initial,
            to: .green,
            localizedTagName: "グリーン"
        )
        #expect(switched == ["仕事", "確定申告", "グリーン\n2"])

        let cleared = WorkspaceFolderColor.updatingTagEntries(
            existingTags: switched,
            to: nil
        )
        #expect(cleared == ["仕事", "確定申告"])
    }

    @Test("標準タグしか無いフォルダの色を外すと空になる")
    func clearingColorOnlyTagsYieldsEmptyArray() {
        let cleared = WorkspaceFolderColor.updatingTagEntries(
            existingTags: ["パープル", "Red\n6"],
            to: nil
        )
        #expect(cleared.isEmpty)
    }

    @Test("ディレクトリ一覧がフォルダの色（labelNumberKey）を読み取る")
    func directoryListingReadsFolderColor() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("finderai-folder-color-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let redFolder = root.appendingPathComponent("重要", isDirectory: true)
        let plainFolder = root.appendingPathComponent("通常", isDirectory: true)
        try FileManager.default.createDirectory(at: redFolder, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: false)
        try (redFolder as NSURL).setResourceValue(
            NSNumber(value: WorkspaceFolderColor.red.labelNumber),
            forKey: .labelNumberKey
        )

        let items = try WorkspaceDirectoryListing.contents(of: root)
        let redItem = try #require(items.first { $0.name == "重要" })
        let plainItem = try #require(items.first { $0.name == "通常" })
        #expect(redItem.isColorableFolder)
        #expect(redItem.folderColor == .red)
        #expect(plainItem.isColorableFolder)
        #expect(plainItem.folderColor == nil)
    }

    @Test("JSON キーの往復とグループ色・親グループ色継承が動く")
    func groupColorRoundTripsAndInherits() throws {
        for color in WorkspaceFolderColor.allCases {
            #expect(WorkspaceFolderColor(key: color.key) == color)
            #expect(WorkspaceFolderColor(key: color.title) == color)
        }
        #expect(WorkspaceFolderColor(key: "unknown") == nil)
        #expect(WorkspaceFolderColor(key: nil) == nil)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("finderai-group-color-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var groups = WorkspaceItemGroups()
        let createdParent = groups.createGroup(named: "研究", color: .green)
        let createdChild = groups.createGroup(named: "可視化")
        let nested = groups.nest("可視化", inside: "研究")
        #expect(createdParent)
        #expect(createdChild)
        #expect(nested)
        groups.add("viz_flow", to: "可視化")
        try groups.save(to: root)

        let loaded = try #require(try WorkspaceItemGroups.load(from: root))
        #expect(loaded.groups.first(where: { $0.name == "研究" })?.folderColor == .green)
        #expect(loaded.effectiveColor(of: "可視化") == .green)
        #expect(loaded.effectiveFolderColor(for: "viz_flow") == .green)
        #expect(loaded.effectiveFolderColor(for: "unrelated") == nil)

        // color キーの無い旧形式 JSON もそのまま読める。
        let legacy = Data(#"{"version":1,"groups":[{"name":"旧","members":["a"]}]}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(WorkspaceItemGroups.self, from: legacy)
        #expect(decodedLegacy.groups.first?.folderColor == nil)
    }

    @Test("祖先フォルダの色や親フォルダの色付きグループから継承色を解決できる")
    func resolvesInheritedColorFromAncestorsAndParentGroup() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("finderai-inherit-color-\(UUID().uuidString)", isDirectory: true)
        let project = root.appendingPathComponent("研究", isDirectory: true)
        let nested = project.appendingPathComponent("logs/2026", isDirectory: true)
        let childOverride = project.appendingPathComponent("urgent", isDirectory: true)
        let groupMember = root.appendingPathComponent("group-proj/src", isDirectory: true)
        for dir in [nested, childOverride, groupMember] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. 親フォルダの Finder 色を深い子フォルダへ継承
        try (project as NSURL).setResourceValue(
            NSNumber(value: WorkspaceFolderColor.green.labelNumber),
            forKey: .labelNumberKey
        )
        let inherited = try #require(
            WorkspaceInheritedFolderColor.resolve(for: nested, homeDirectory: root)
        )
        #expect(inherited.color == .green)
        #expect(inherited.sourceName == "研究")
        #expect(inherited.windowTint == .moss)

        // 2. 近い子フォルダに別色があればそちらが優先される
        try (childOverride as NSURL).setResourceValue(
            NSNumber(value: WorkspaceFolderColor.red.labelNumber),
            forKey: .labelNumberKey
        )
        let overridden = try #require(
            WorkspaceInheritedFolderColor.resolve(for: childOverride, homeDirectory: root)
        )
        #expect(overridden.color == .red)
        #expect(overridden.sourceName == "urgent")

        // 3. 親フォルダの `.finderai-groups.json` に色付きグループがあればそれも継承する
        var groups = WorkspaceItemGroups()
        groups.createGroup(named: "開発", color: .purple)
        groups.add("group-proj", to: "開発")
        try groups.save(to: root)

        let fromGroup = try #require(
            WorkspaceInheritedFolderColor.resolve(for: groupMember, homeDirectory: root)
        )
        #expect(fromGroup.color == .purple)
        #expect(fromGroup.sourceName == "group-proj")
        #expect(fromGroup.windowTint == .wisteria)

        // 4. 色が無い場所は nil
        #expect(WorkspaceInheritedFolderColor.resolve(for: root, homeDirectory: root) == nil)
    }
}
