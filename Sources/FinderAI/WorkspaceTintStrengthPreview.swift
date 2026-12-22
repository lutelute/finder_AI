import AppKit
import FinderAICore

/// 濃さのスライダーに添える見本。6色を、いまの濃さで額縁に敷いた姿で並べる。
///
/// 数字（45%）だけでは決められない。「どれくらい色が付くか」は見ないと分からず、
/// 見るために毎回スライダーを動かして窓を確かめるのでは、行ったり来たりになる。
/// 手元に答えを置く。
///
/// 一枚ずつが小さな窓の形をしているのは、実際に色が乗る面の比率——上の帯、
/// 左のサイドバー、右のファイル一覧——をそのまま写すため。**ファイル一覧の
/// ぶんは色が付かない**ことも、ここで分かる。
@MainActor
final class WorkspaceTintStrengthPreview: NSView {
    var strength: Double = WorkspaceWindowTint.defaultStrength {
        didSet {
            guard strength != oldValue else { return }
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let tints = WorkspaceWindowTint.allCases
        guard !tints.isEmpty else { return }
        let isDark = effectiveAppearance.isDark
        let gap: CGFloat = 4
        let cellWidth = (bounds.width - gap * CGFloat(tints.count - 1)) / CGFloat(tints.count)
        guard cellWidth > 0 else { return }

        for (index, tint) in tints.enumerated() {
            let cell = NSRect(
                x: CGFloat(index) * (cellWidth + gap),
                y: 0,
                width: cellWidth,
                height: bounds.height
            )
            draw(tint: tint, in: cell, isDark: isDark)
        }
    }

    private func draw(tint: WorkspaceWindowTint, in cell: NSRect, isDark: Bool) {
        let radius: CGFloat = 3
        let clip = NSBezierPath(roundedRect: cell, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()

        // ファイル一覧の地。ここには色を敷かない。
        ThemedLayerPainter
            .blend(nil, into: IntegratedPanelTheme.background, isDark: isDark)
            .setFill()
        cell.fill()

        // 上の見出し（ネイティブのニュートラルなタイトルバー＋右上にカラーバッジ）
        ThemedLayerPainter
            .blend(nil, into: IntegratedPanelTheme.header, isDark: isDark)
            .setFill()
        let headerHeight = cell.height * 0.34
        NSRect(x: cell.minX, y: cell.minY, width: cell.width, height: headerHeight).fill()

        // 左のサイドバー（すりガラス地にほのかに色を重ねた雰囲気）
        let sidebarRect = NSRect(
            x: cell.minX,
            y: cell.minY + headerHeight,
            width: cell.width * 0.34,
            height: cell.height - headerHeight
        )
        ThemedLayerPainter
            .blend(nil, into: IntegratedPanelTheme.sidebar, isDark: isDark)
            .setFill()
        sidebarRect.fill()
        let veilAlpha = 0.06 + 0.16 * CGFloat(WorkspaceWindowTint.clampedStrength(strength))
        let accent = WorkspaceWindowTintPalette.color(for: tint)
        accent.withAlphaComponent(veilAlpha).setFill()
        sidebarRect.fill()

        // タイトルバー右端のカラーバッジ
        let pill = NSRect(
            x: cell.maxX - 13,
            y: cell.minY + (headerHeight - 6) * 0.5,
            width: 10,
            height: 6
        )
        accent.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 3, yRadius: 3).fill()

        // 上端と左端の L 字帯。混ぜない一色なので濃さでは変わらない。
        NSRect(x: cell.minX, y: cell.minY + headerHeight - 2, width: cell.width, height: 2.5).fill()
        NSRect(x: cell.minX, y: cell.minY + headerHeight, width: 2.5, height: cell.height - headerHeight).fill()

        NSGraphicsContext.restoreGraphicsState()
        IntegratedPanelTheme.border.setStroke()
        clip.lineWidth = 1
        clip.stroke()
    }

    /// 画面に触らずに見た目を確かめるための口。
    func renderForTesting(size: NSSize) -> NSBitmapImageRep? {
        frame = NSRect(origin: .zero, size: size)
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep
    }
}
