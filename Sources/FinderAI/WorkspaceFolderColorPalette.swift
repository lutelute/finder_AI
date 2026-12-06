import AppKit
import FinderAICore

extension Notification.Name {
    /// フォルダの色を変更した。開いている全部のウインドウ・サイドバー・袖の一覧へ知らせる。
    static let workspaceFolderColorDidChange = Notification.Name("workspaceFolderColorDidChange")
}

/// `WorkspaceFolderColor` を AppKit の色とベクター描画のフォルダアイコンへ写す層。
///
/// MS Teams や macOS 標準フォルダのように「一目で色が分かる」立体的なフォルダを描画する。
/// `NSImage(size:flipped:drawingHandler:)` で描くため、14pt（サイドバー）から
/// 60pt（ギャラリー）・Retina 2x までくっきり描画され、Launch Services の XPC も踏まない。
@MainActor
enum WorkspaceFolderColorPalette {
    private static var cachedFolderIcons: [WorkspaceFolderColor: NSImage] = [:]
    private static var cachedMenuIcons: [WorkspaceFolderColor: NSImage] = [:]
    private static var cachedClearMenuIcon: NSImage?

    static func swatchColor(for color: WorkspaceFolderColor) -> NSColor {
        nsColor(hex: color.swatchHex)
    }

    /// 一覧・カラム・ギャラリー・サイドバー・情報パネルで使う色付きフォルダアイコン。
    static func folderIcon(for color: WorkspaceFolderColor) -> NSImage {
        if let cached = cachedFolderIcons[color] {
            return cached
        }
        let image = makeFolderImage(color: color, size: NSSize(width: 64, height: 64))
        cachedFolderIcons[color] = image
        return image
    }

    /// 右クリックメニューに並べるミニフォルダ見本。`nil` は「色なし」（輪郭だけのフォルダ）。
    static func menuSwatch(for color: WorkspaceFolderColor?, size: CGFloat = 15) -> NSImage {
        if let color {
            if let cached = cachedMenuIcons[color] {
                return cached
            }
            let image = makeFolderImage(color: color, size: NSSize(width: size, height: size))
            cachedMenuIcons[color] = image
            return image
        }
        if let cached = cachedClearMenuIcon {
            return cached
        }
        let image = makeOutlineFolderImage(size: NSSize(width: size, height: size))
        cachedClearMenuIcon = image
        return image
    }

    private static func makeFolderImage(color: WorkspaceFolderColor, size: NSSize) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            drawFilledFolder(color: color, in: rect)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "フォルダ（\(color.title)）"
        return image
    }

    private static func makeOutlineFolderImage(size: NSSize) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            let side = min(rect.width, rect.height)
            let box = NSRect(
                x: rect.midX - side / 2,
                y: rect.midY - side / 2,
                width: side,
                height: side
            )
            let back = folderBackPath(in: box)
            back.lineWidth = max(1.1, side * 0.07)
            IntegratedPanelTheme.secondaryText.setStroke()
            back.stroke()

            let frontTop = box.minY + side * 0.69
            let seam = NSBezierPath()
            seam.move(to: NSPoint(x: box.minX + side * 0.08, y: frontTop))
            seam.line(to: NSPoint(x: box.maxX - side * 0.08, y: frontTop))
            seam.lineWidth = max(0.9, side * 0.055)
            IntegratedPanelTheme.secondaryText.withAlphaComponent(0.75).setStroke()
            seam.stroke()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "フォルダ（色なし）"
        return image
    }

    private static func drawFilledFolder(color: WorkspaceFolderColor, in rect: NSRect) {
        let side = min(rect.width, rect.height)
        let box = NSRect(
            x: rect.midX - side / 2,
            y: rect.midY - side / 2,
            width: side,
            height: side
        )

        // 1. 背面とタブ
        let backPath = folderBackPath(in: box)
        nsColor(hex: color.tabHex).setFill()
        backPath.fill()

        // 2. 前面（上→下の自然なグラデーション）
        let frontRect = NSRect(
            x: box.minX + side * 0.07,
            y: box.minY + side * 0.13,
            width: side * 0.86,
            height: side * 0.59
        )
        let frontRadius = side * 0.095
        let frontPath = NSBezierPath(
            roundedRect: frontRect,
            xRadius: frontRadius,
            yRadius: frontRadius
        )

        NSGraphicsContext.saveGraphicsState()
        frontPath.addClip()
        let gradient = NSGradient(
            starting: nsColor(hex: color.bodyBottomHex),
            ending: nsColor(hex: color.bodyTopHex)
        )
        gradient?.draw(in: frontRect, angle: 90)

        // 上縁のハイライト帯で、タブと前面の境目を小さくてもくっきり分ける。
        let highlightHeight = max(0.8, side * 0.032)
        let highlightRect = NSRect(
            x: frontRect.minX,
            y: frontRect.maxY - highlightHeight,
            width: frontRect.width,
            height: highlightHeight
        )
        NSColor.white.withAlphaComponent(0.36).setFill()
        highlightRect.fill()
        NSGraphicsContext.restoreGraphicsState()

        // 3. 明暗どちらの背景でも輪郭が沈まない薄い縁取り
        let strokeWidth = max(0.6, side * 0.025)
        NSColor.black.withAlphaComponent(0.20).setStroke()
        backPath.lineWidth = strokeWidth
        backPath.stroke()
        frontPath.lineWidth = strokeWidth * 0.85
        NSColor.black.withAlphaComponent(0.14).setStroke()
        frontPath.stroke()
    }

    /// フォルダ全体のシルエット（左上のタブ付き背面）。
    private static func folderBackPath(in box: NSRect) -> NSBezierPath {
        let s = box.width
        let x0 = box.minX + s * 0.07
        let x1 = box.maxX - s * 0.07
        let y0 = box.minY + s * 0.13
        let yTop = box.minY + s * 0.85
        let yShoulder = box.minY + s * 0.74
        let tabEnd = box.minX + s * 0.43
        let slopeEnd = box.minX + s * 0.51
        let r = s * 0.085

        let path = NSBezierPath()
        path.move(to: NSPoint(x: x0 + r, y: y0))
        path.line(to: NSPoint(x: x1 - r, y: y0))
        path.appendArc(
            withCenter: NSPoint(x: x1 - r, y: y0 + r),
            radius: r,
            startAngle: 270,
            endAngle: 0,
            clockwise: false
        )
        path.line(to: NSPoint(x: x1, y: yShoulder - r))
        path.appendArc(
            withCenter: NSPoint(x: x1 - r, y: yShoulder - r),
            radius: r,
            startAngle: 0,
            endAngle: 90,
            clockwise: false
        )
        path.line(to: NSPoint(x: slopeEnd, y: yShoulder))
        path.line(to: NSPoint(x: tabEnd, y: yTop))
        path.line(to: NSPoint(x: x0 + r, y: yTop))
        path.appendArc(
            withCenter: NSPoint(x: x0 + r, y: yTop - r),
            radius: r,
            startAngle: 90,
            endAngle: 180,
            clockwise: false
        )
        path.line(to: NSPoint(x: x0, y: y0 + r))
        path.appendArc(
            withCenter: NSPoint(x: x0 + r, y: y0 + r),
            radius: r,
            startAngle: 180,
            endAngle: 270,
            clockwise: false
        )
        path.close()
        return path
    }

    private static func nsColor(hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1
        )
    }
}
