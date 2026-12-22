import Foundation

/// フォルダや項目に付ける色。macOS 標準の Finder カラータグ（`labelNumber` 1〜7）と
/// 1対1で対応するため、FinderAI で付けた色は macOS Finder 側でもそのまま反映され、
/// 逆に Finder で付けた色も FinderAI のフォルダアイコンへそのまま現れる。
///
/// `Icon\r` ファイルをフォルダ内に作る方式は Git リポジトリや OneDrive 同期で
/// 差分・衝突の原因になるため採らない。ファイルシステムのメタデータ（ラベル／タグ）
/// だけを使うので、リポジトリや同期フォルダでも安全に色分けできる。
public enum WorkspaceFolderColor: Int, CaseIterable, Sendable, Codable, Hashable {
    case red = 6
    case orange = 7
    case yellow = 5
    case green = 2
    case blue = 4
    case purple = 3
    case gray = 1

    /// macOS `URLResourceKey.labelNumberKey` の番号（1〜7）。
    public var labelNumber: Int { rawValue }

    /// 番号から色へ戻す。0 や範囲外は「色なし」。
    public init?(labelNumber: Int?) {
        guard let labelNumber, let color = WorkspaceFolderColor(rawValue: labelNumber) else {
            return nil
        }
        self = color
    }

    /// JSON（`.finderai-groups.json`）で読み書きする安定した英語キー。
    public var key: String {
        switch self {
        case .red: "red"
        case .orange: "orange"
        case .yellow: "yellow"
        case .green: "green"
        case .blue: "blue"
        case .purple: "purple"
        case .gray: "gray"
        }
    }

    /// JSON キーまたは日英タグ名から復元する。読めない値は `nil`。
    public init?(key: String?) {
        guard let raw = key?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return nil }
        switch raw {
        case "red", "レッド", "赤": self = .red
        case "orange", "オレンジ", "橙": self = .orange
        case "yellow", "イエロー", "黄": self = .yellow
        case "green", "グリーン", "緑": self = .green
        case "blue", "ブルー", "青": self = .blue
        case "purple", "パープル", "紫": self = .purple
        case "gray", "grey", "グレイ", "グレー", "灰": self = .gray
        default: return nil
        }
    }

    /// 親フォルダやグループの色をウインドウの目印へ引き継ぐときの対応色。
    public var windowTint: WorkspaceWindowTint {
        switch self {
        case .red: .azuki
        case .orange: .amber
        case .yellow: .amber
        case .green: .moss
        case .blue: .slate
        case .purple: .wisteria
        case .gray: .slate
        }
    }

    /// メニューに表示する名前。macOS 標準の Finder カラータグ名に揃える。
    public var title: String {
        switch self {
        case .red: "レッド"
        case .orange: "オレンジ"
        case .yellow: "イエロー"
        case .green: "グリーン"
        case .blue: "ブルー"
        case .purple: "パープル"
        case .gray: "グレイ"
        }
    }

    /// 英語ロケールの Finder 標準カラータグ名。
    public var englishTagName: String {
        switch self {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        case .gray: "Gray"
        }
    }

    /// フォルダ背面（タブ部分）の色。前面より一段深くして立体感を出す。
    public var tabHex: UInt32 {
        switch self {
        case .red: 0xC63532
        case .orange: 0xCF6814
        case .yellow: 0xC4920E
        case .green: 0x1F8A42
        case .blue: 0x1A68C4
        case .purple: 0x733AC0
        case .gray: 0x626A78
        }
    }

    /// フォルダ前面の上端の色（グラデーションの明るい側）。
    public var bodyTopHex: UInt32 {
        switch self {
        case .red: 0xFC6760
        case .orange: 0xFFA242
        case .yellow: 0xFFD64F
        case .green: 0x4BD673
        case .blue: 0x4EA7FF
        case .purple: 0xB67DFF
        case .gray: 0xA0A9B8
        }
    }

    /// フォルダ前面の下端の色（グラデーションの濃い側）。
    public var bodyBottomHex: UInt32 {
        switch self {
        case .red: 0xDC3C37
        case .orange: 0xE8791B
        case .yellow: 0xE8B014
        case .green: 0x2AA34F
        case .blue: 0x227CE8
        case .purple: 0x8C4AE6
        case .gray: 0x798291
        }
    }

    /// タグの丸やメニュー見本に単色で置くときの色。
    public var swatchHex: UInt32 {
        switch self {
        case .red: 0xEB4B46
        case .orange: 0xF28524
        case .yellow: 0xF0BC1D
        case .green: 0x33B85A
        case .blue: 0x2F8EF0
        case .purple: 0x9C5CF0
        case .gray: 0x8A93A2
        }
    }

    /// 日本語・英語の既知の標準カラータグ名すべて（色切り替え時に古い色タグだけを外すため）。
    public static let standardTagNames: Set<String> = {
        var names: Set<String> = ["Grey", "グレー"]
        for color in allCases {
            names.insert(color.title)
            names.insert(color.englishTagName)
        }
        return names
    }()

    /// 既存のタグ配列から古い標準カラータグだけを外し、新しい色タグを反映した配列を返す。
    ///
    /// ユーザーが付けた独自タグ（例：「仕事」「確定申告」）は一切消さない。
    /// macOS の `tagNamesKey` へ書き込む形式（`"<名前>\n<番号>"`）で返すため、
    /// `labelNumberKey` と Finder のカラー表示が確実に揃う。
    public static func updatingTagEntries(
        existingTags: [String],
        to color: WorkspaceFolderColor?,
        localizedTagName: String? = nil,
        extraStandardTagNames: Set<String> = []
    ) -> [String] {
        let removable = standardTagNames.union(extraStandardTagNames)
        var kept = existingTags.filter { raw in
            let bare = raw.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? raw
            return !removable.contains(bare)
        }
        if let color {
            let trimmed = localizedTagName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (trimmed?.isEmpty == false) ? trimmed! : color.title
            kept.append("\(name)\n\(color.labelNumber)")
        }
        return kept
    }
}

/// 現在のフォルダまたは祖先フォルダ／親のグループから引き継がれた色。
public struct WorkspaceInheritedFolderColor: Equatable, Sendable {
    public let color: WorkspaceFolderColor
    /// 色の出どころになったフォルダ（自分自身、または祖先フォルダ）。
    public let sourceURL: URL
    /// ツールチップ等に出す出どころ名（フォルダ名）。
    public let sourceName: String

    public var windowTint: WorkspaceWindowTint {
        color.windowTint
    }

    public init(color: WorkspaceFolderColor, sourceURL: URL, sourceName: String) {
        self.color = color
        self.sourceURL = sourceURL.standardizedFileURL
        self.sourceName = sourceName
    }

    /// `directory` 自身から上位フォルダへ最大 `maxDepth` 階層まで辿り、最初に見つかった
    /// フォルダ色（Finder カラータグ）または親フォルダのグループ色を返す。
    ///
    /// - ネットワーク共有やボリューム境界を越えないよう、ホームフォルダまたは `/`・`/Volumes` で止める。
    public static func resolve(
        for directory: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        maxDepth: Int = 8,
        fileManager: FileManager = .default
    ) -> WorkspaceInheritedFolderColor? {
        var current = directory.standardizedFileURL
        guard current.isFileURL else { return nil }
        let stopAt = homeDirectory.standardizedFileURL.path

        for _ in 0..<max(maxDepth, 1) {
            let path = current.path
            if path == "/" || path == "/Volumes" { break }

            // 1. フォルダ自身の Finder カラータグ
            (current as NSURL).removeCachedResourceValue(forKey: .labelNumberKey)
            if let labelNumber = (try? current.resourceValues(forKeys: [.labelNumberKey]))?.labelNumber,
               let direct = WorkspaceFolderColor(labelNumber: labelNumber) {
                let name = current.lastPathComponent.isEmpty ? path : current.lastPathComponent
                return WorkspaceInheritedFolderColor(
                    color: direct,
                    sourceURL: current,
                    sourceName: name
                )
            }

            // 2. 親フォルダの `.finderai-groups.json` に色付きグループ所属があるか
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path != path {
                let defURL = WorkspaceItemGroups.definitionURL(in: parent)
                if fileManager.fileExists(atPath: defURL.path),
                   let groups = try? WorkspaceItemGroups.load(from: parent, fileManager: fileManager),
                   let groupColor = groups.effectiveFolderColor(for: current.lastPathComponent) {
                    return WorkspaceInheritedFolderColor(
                        color: groupColor,
                        sourceURL: current,
                        sourceName: current.lastPathComponent
                    )
                }
            }

            if path == stopAt || parent.path == path { break }
            current = parent
        }
        return nil
    }
}
