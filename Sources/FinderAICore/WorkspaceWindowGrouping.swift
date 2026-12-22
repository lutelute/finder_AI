import CoreGraphics
import Foundation

/// 開いている FinderAI ウインドウ同士を束ねるグループ識別子。
///
/// 1. 明示的にグループ名（例：「査読」「個人開発」）を付けた窓はその名前で束ねる。
/// 2. 名前が無くてもウインドウの色（手動または親フォルダ色からの自動継承）が付いていれば、
///    同じ色どうしで自動的にまとまる（設定ゼロで即使える）。
/// 3. どちらもない窓は `.ungrouped` に入る。
public enum WorkspaceWindowGroupKey: Hashable, Sendable {
    case named(String)
    case tinted(WorkspaceWindowTint)
    case ungrouped

    /// グループ名（空白除去して空なら `nil`）とウインドウ色から識別子を決める。
    public static func resolve(
        groupName: String?,
        tint: WorkspaceWindowTint?
    ) -> WorkspaceWindowGroupKey {
        if let normalized = normalizedName(groupName) {
            return .named(normalized)
        }
        if let tint {
            return .tinted(tint)
        }
        return .ungrouped
    }

    public static func normalizedName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var title: String {
        switch self {
        case .named(let name): return name
        case .tinted(let tint): return "\(tint.title)（色グループ）"
        case .ungrouped: return "未分類"
        }
    }

    public var shortTitle: String {
        switch self {
        case .named(let name): return name
        case .tinted(let tint): return tint.title
        case .ungrouped: return "未分類"
        }
    }

    public var explicitName: String? {
        if case .named(let name) = self { return name }
        return nil
    }

    public var tintHint: WorkspaceWindowTint? {
        if case .tinted(let tint) = self { return tint }
        return nil
    }
}

/// ウインドウ一覧に表示する 1 グループぶんの束。
public struct WorkspaceWindowGroupSection<Item> {
    public let key: WorkspaceWindowGroupKey
    public let accentTint: WorkspaceWindowTint?
    public let items: [Item]

    public var title: String { key.title }
    public var isExplicitNamed: Bool { key.explicitName != nil }

    public init(
        key: WorkspaceWindowGroupKey,
        accentTint: WorkspaceWindowTint?,
        items: [Item]
    ) {
        self.key = key
        self.accentTint = accentTint
        self.items = items
    }
}

/// ウインドウ一覧をグループ見出しごとに並べ替える純粋ロジック。
public enum WorkspaceWindowGrouping {
    /// 名前付きグループ（出現順）→ 色グループ（パレット順）→ 未分類の順で束ねる。
    public static func sections<Item>(
        from items: [Item],
        groupName: (Item) -> String?,
        tint: (Item) -> WorkspaceWindowTint?
    ) -> [WorkspaceWindowGroupSection<Item>] {
        var namedOrder: [String] = []
        var namedBuckets: [String: [Item]] = [:]
        var tintedBuckets: [WorkspaceWindowTint: [Item]] = [:]
        var ungrouped: [Item] = []

        for item in items {
            switch WorkspaceWindowGroupKey.resolve(groupName: groupName(item), tint: tint(item)) {
            case .named(let name):
                if namedBuckets[name] == nil { namedOrder.append(name) }
                namedBuckets[name, default: []].append(item)
            case .tinted(let color):
                tintedBuckets[color, default: []].append(item)
            case .ungrouped:
                ungrouped.append(item)
            }
        }

        var result: [WorkspaceWindowGroupSection<Item>] = []
        for name in namedOrder {
            guard let members = namedBuckets[name], !members.isEmpty else { continue }
            let accent = members.compactMap(tint).first
            result.append(.init(key: .named(name), accentTint: accent, items: members))
        }
        for color in WorkspaceWindowTint.allCases {
            guard let members = tintedBuckets[color], !members.isEmpty else { continue }
            result.append(.init(key: .tinted(color), accentTint: color, items: members))
        }
        if !ungrouped.isEmpty {
            result.append(.init(key: .ungrouped, accentTint: nil, items: ungrouped))
        }
        return result
    }

    /// 1 枚でもグループ名または色が付いていれば、見出し付きグループ表示へ切り替える。
    public static func shouldShowHeaders<Item>(
        for sections: [WorkspaceWindowGroupSection<Item>]
    ) -> Bool {
        sections.contains { $0.key != .ungrouped }
    }
}

/// 同グループの複数ウインドウを画面内に隙間なく整列（タイル配置）するための計算。
///
/// AppKit の座標系（左下原点・上向き Y）で矩形を返す。
public enum WorkspaceWindowTileLayout {
    public static func frames(
        count: Int,
        in visibleFrame: CGRect,
        gap: CGFloat = 10
    ) -> [CGRect] {
        guard count > 0, visibleFrame.width > 0, visibleFrame.height > 0 else { return [] }
        let usable = visibleFrame.insetBy(dx: gap, dy: gap)
        guard usable.width > 0, usable.height > 0 else {
            return Array(repeating: visibleFrame, count: count)
        }

        if count == 1 {
            return [usable.integral]
        }
        if count == 2 {
            let w = (usable.width - gap) / 2
            return [
                CGRect(x: usable.minX, y: usable.minY, width: w, height: usable.height).integral,
                CGRect(x: usable.minX + w + gap, y: usable.minY, width: w, height: usable.height).integral
            ]
        }
        if count == 3 {
            // ウルトラワイド（縦横比 2.0 以上）は 3 列並びのほうが一覧もターミナルも読みやすい。
            if usable.width / usable.height >= 2.0 {
                let w = (usable.width - gap * 2) / 3
                return (0..<3).map { col in
                    CGRect(
                        x: usable.minX + CGFloat(col) * (w + gap),
                        y: usable.minY,
                        width: w,
                        height: usable.height
                    ).integral
                }
            }
            // 標準モニタは左 1 枚＋右上下 2 枚。
            let w = (usable.width - gap) / 2
            let h = (usable.height - gap) / 2
            return [
                CGRect(x: usable.minX, y: usable.minY, width: w, height: usable.height).integral,
                CGRect(x: usable.minX + w + gap, y: usable.minY + h + gap, width: w, height: h).integral,
                CGRect(x: usable.minX + w + gap, y: usable.minY, width: w, height: h).integral
            ]
        }

        let columns = Int(ceil(sqrt(Double(count))))
        let rows = Int(ceil(Double(count) / Double(columns)))
        let cellW = (usable.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let cellH = (usable.height - gap * CGFloat(rows - 1)) / CGFloat(rows)

        var rects: [CGRect] = []
        rects.reserveCapacity(count)
        for index in 0..<count {
            let rowFromTop = index / columns
            let col = index % columns
            // 最後の行に余りがある場合は横幅を広げて空きを残さない。
            let isLastRow = rowFromTop == rows - 1
            let itemsInThisRow = isLastRow ? (count - rowFromTop * columns) : columns
            let effectiveW = isLastRow && itemsInThisRow < columns
                ? (usable.width - gap * CGFloat(itemsInThisRow - 1)) / CGFloat(itemsInThisRow)
                : cellW
            let x = usable.minX + CGFloat(col) * (effectiveW + gap)
            // AppKit は下が原点なので、先頭行を上側（maxY 側）へ置く。
            let y = usable.maxY - CGFloat(rowFromTop + 1) * cellH - CGFloat(rowFromTop) * gap
            rects.append(CGRect(x: x, y: y, width: effectiveW, height: cellH).integral)
        }
        return rects
    }
}
