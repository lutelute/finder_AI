import AppKit

/// ホバーヒントカード内に再生する軽量 GIF 風マイクロデモの種類。
enum WorkspaceHoverDemo: String, CaseIterable, Equatable, Hashable, Sendable {
    // ブラウザ・表示モード・色・グループ
    case viewList
    case viewColumn
    case viewGallery
    case viewMap
    case group
    case folderColor
    case windowTint
    case copyCD
    // ターミナルドロワー
    case drawerToggle
    case drawerEdge
    case sessions
    case newSession
    case handOff
    // ウインドウグループ＆仮想デスクトップ操作
    case windowGroupFront
    case windowGroupSpace
    case windowGroupTile
    case windowGroupMergeTabs
    case windowGroupMiniaturize
}

/// ホバーカードの上部に載る Retina ベクターのループミニアニメーションビュー。
///
/// 外部 GIF ファイルを抱え込まず CoreGraphics で直接描くため Retina でも滲まず、
/// ライト／ダークにも自動追従する。パネルが表示されているあいだだけ 30fps タイマーを回し、
/// 閉じた瞬間に停止するので待機中の CPU 負荷はゼロ。
@MainActor
final class WorkspaceHoverMotionView: NSView {
    static let stageSize = NSSize(width: 228, height: 92)

    private var demo: WorkspaceHoverDemo?
    private var startedAt: TimeInterval = 0
    private var overrideElapsed: TimeInterval?
    private nonisolated(unsafe) var timer: Timer?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { Self.stageSize }

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(origin: frameRect.origin, size: Self.stageSize))
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stop()
        }
    }

    func start(demo: WorkspaceHoverDemo) {
        let changed = self.demo != demo
        self.demo = demo
        self.overrideElapsed = nil
        if changed || timer == nil {
            startedAt = ProcessInfo.processInfo.systemUptime
        }
        needsDisplay = true
        guard timer == nil else { return }
        let scheduled = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.needsDisplay = true
            }
        }
        RunLoop.main.add(scheduled, forMode: .common)
        timer = scheduled
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// テスト用：指定時刻の 1 フレームをオフスクリーン描画して返す。
    func renderSnapshotForTesting(
        demo: WorkspaceHoverDemo,
        elapsed: TimeInterval,
        appearance: NSAppearance? = nil
    ) -> NSBitmapImageRep? {
        stop()
        self.demo = demo
        self.overrideElapsed = elapsed
        self.appearance = appearance
        frame = NSRect(origin: .zero, size: Self.stageSize)
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep
    }

    // MARK: - 描画

    @MainActor
    private struct StagePalette {
        let isDark: Bool
        let bg: NSColor
        let win: NSColor
        let bar: NSColor
        let line: NSColor
        let text: NSColor
        let sub: NSColor
        let muted: NSColor
        let accent: NSColor

        static func resolve(isDark: Bool) -> StagePalette {
            if isDark {
                return StagePalette(
                    isDark: true,
                    bg: hex(0x14161B),
                    win: hex(0x20232B),
                    bar: hex(0x2A2E38),
                    line: NSColor.white.withAlphaComponent(0.13),
                    text: hex(0xE2E8F0),
                    sub: hex(0x94A3B8),
                    muted: NSColor.white.withAlphaComponent(0.15),
                    accent: hex(0x3B82F6)
                )
            }
            return StagePalette(
                isDark: false,
                bg: hex(0xF1F5F9),
                win: hex(0xFFFFFF),
                bar: hex(0xF4F6F9),
                line: NSColor.black.withAlphaComponent(0.10),
                text: hex(0x1E293B),
                sub: hex(0x64748B),
                muted: NSColor.black.withAlphaComponent(0.12),
                accent: hex(0x2563EB)
            )
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.isDark
        let p = StagePalette.resolve(isDark: isDark)
        layer?.borderColor = p.line.cgColor

        p.bg.setFill()
        bounds.fill()

        guard let demo else { return }
        let elapsed = overrideElapsed ?? max(0, ProcessInfo.processInfo.systemUptime - startedAt)
        let cycle = (elapsed.truncatingRemainder(dividingBy: 2.8)) / 2.8

        switch demo {
        case .viewList: drawViewList(cycle: cycle, p: p)
        case .viewColumn: drawViewColumn(cycle: cycle, p: p)
        case .viewGallery: drawViewGallery(cycle: cycle, p: p)
        case .viewMap: drawViewMap(cycle: cycle, p: p)
        case .group: drawGroup(cycle: cycle, p: p)
        case .folderColor: drawFolderColor(cycle: cycle, p: p)
        case .windowTint: drawWindowTint(cycle: cycle, p: p)
        case .copyCD: drawCopyCD(cycle: cycle, p: p)
        case .drawerToggle: drawDrawerToggle(cycle: cycle, p: p)
        case .drawerEdge: drawDrawerEdge(cycle: cycle, p: p)
        case .sessions: drawSessions(cycle: cycle, p: p)
        case .newSession: drawNewSession(cycle: cycle, p: p)
        case .handOff: drawHandOff(cycle: cycle, p: p)
        case .windowGroupFront: drawWindowGroupFront(cycle: cycle, p: p)
        case .windowGroupSpace: drawWindowGroupSpace(cycle: cycle, p: p)
        case .windowGroupTile: drawWindowGroupTile(cycle: cycle, p: p)
        case .windowGroupMergeTabs: drawWindowGroupMergeTabs(cycle: cycle, p: p)
        case .windowGroupMiniaturize: drawWindowGroupMiniaturize(cycle: cycle, p: p)
        }

        // 右上の小さな「DEMO」バッジ
        let badgeRect = NSRect(x: bounds.width - 37, y: 5, width: 31, height: 13)
        let badgeBg = isDark
            ? NSColor.black.withAlphaComponent(0.32)
            : NSColor.black.withAlphaComponent(0.08)
        badgeBg.setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 3.5, yRadius: 3.5).fill()
        drawText(
            "DEMO",
            at: NSPoint(x: badgeRect.minX + 4, y: badgeRect.minY + 1.5),
            font: .systemFont(ofSize: 8, weight: .bold),
            color: isDark ? NSColor.white.withAlphaComponent(0.75) : NSColor.black.withAlphaComponent(0.48)
        )
    }

    // MARK: - ヘルパー

    private static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    private func ease(_ t: Double) -> CGFloat {
        let c = min(max(t, 0), 1)
        return CGFloat(c < 0.5 ? 4 * c * c * c : 1 - pow(-2 * c + 2, 3) / 2)
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    private func fillRounded(_ rect: NSRect, radius: CGFloat, color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    private func strokeRounded(_ rect: NSRect, radius: CGFloat, color: NSColor, width: CGFloat = 1) {
        color.setStroke()
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        path.lineWidth = width
        path.stroke()
    }

    private func drawText(_ string: String, at point: NSPoint, font: NSFont, color: NSColor) {
        (string as NSString).draw(at: point, withAttributes: [
            .font: font,
            .foregroundColor: color
        ])
    }

    private func drawMiniFolder(in rect: NSRect, color: NSColor) {
        let tab = NSRect(x: rect.minX, y: rect.minY, width: rect.width * 0.46, height: rect.height * 0.34)
        fillRounded(tab, radius: 2, color: color)
        let body = NSRect(x: rect.minX, y: rect.minY + rect.height * 0.16, width: rect.width, height: rect.height * 0.84)
        fillRounded(body, radius: 3, color: color)
        let shine = NSRect(x: rect.minX + 1, y: rect.minY + rect.height * 0.25, width: rect.width - 2, height: rect.height * 0.22)
        fillRounded(shine, radius: 1.5, color: NSColor.white.withAlphaComponent(0.24))
    }

    private func drawMiniWindow(in rect: NSRect, accent: NSColor?, p: StagePalette, showBadge: Bool = false) {
        fillRounded(rect, radius: 6, color: p.win)
        // タイトルバー
        let tb = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 14)
        fillRounded(tb, radius: 5, color: p.bar)
        let dots: [UInt32] = [0xFF5F57, 0xFEBC2E, 0x28C840]
        for (i, d) in dots.enumerated() {
            Self.hex(d).setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.minX + 6 + CGFloat(i) * 6, y: rect.minY + 5, width: 3.8, height: 3.8)).fill()
        }
        if let accent {
            if showBadge {
                fillRounded(NSRect(x: rect.maxX - 30, y: rect.minY + 3.5, width: 25, height: 7), radius: 3.5, color: accent)
            }
            accent.setFill()
            NSRect(x: rect.minX, y: rect.minY + 13.5, width: rect.width, height: 2.5).fill()
            NSRect(x: rect.minX, y: rect.minY + 13.5, width: 2.5, height: rect.height - 13.5).fill()
        }
        strokeRounded(rect, radius: 6, color: p.line)
    }

    // MARK: - 各マイクロデモ

    private func drawViewMap(cycle: Double, p: StagePalette) {
        let raw = cycle < 0.55 ? cycle / 0.45 : (cycle > 0.85 ? 1 - (cycle - 0.85) / 0.15 : 1)
        let t = ease(raw)
        p.line.setFill()
        for gx in stride(from: 12.0, to: bounds.width, by: 16.0) {
            for gy in stride(from: 10.0, to: bounds.height, by: 16.0) {
                NSRect(x: gx, y: gy, width: 1.5, height: 1.5).fill()
            }
        }
        let islands: [(rect: NSRect, color: NSColor, title: String)] = [
            (NSRect(x: 12, y: 14, width: 92, height: 64), Self.hex(0x16A34A), "案件A"),
            (NSRect(x: 118, y: 18, width: 96, height: 58), Self.hex(0x7C3AED), "資料")
        ]
        for isl in islands {
            let alpha = 0.25 + 0.75 * t
            fillRounded(isl.rect, radius: 8, color: p.win.withAlphaComponent(alpha))
            strokeRounded(isl.rect, radius: 8, color: isl.color.withAlphaComponent(alpha), width: 1.6)
            fillRounded(NSRect(x: isl.rect.minX + 6, y: isl.rect.minY + 6, width: 6, height: 6), radius: 3, color: isl.color.withAlphaComponent(alpha))
            drawText(isl.title, at: NSPoint(x: isl.rect.minX + 15, y: isl.rect.minY + 3.5), font: .systemFont(ofSize: 8.5, weight: .semibold), color: p.text.withAlphaComponent(alpha))
        }
        let cards: [(CGFloat, CGFloat, CGFloat, CGFloat, UInt32)] = [
            (92, 6, 20, 34, 0x22C55E),
            (62, 68, 56, 44, 0x3B82F6),
            (172, 6, 128, 36, 0xA855F7),
            (142, 72, 166, 46, 0xF97316)
        ]
        for cd in cards {
            let x = lerp(cd.0, cd.2, t)
            let y = lerp(cd.1, cd.3, t)
            drawMiniFolder(in: NSRect(x: x, y: y, width: 18, height: 14), color: Self.hex(cd.4))
        }
    }

    private func drawViewColumn(cycle: Double, p: StagePalette) {
        let s1 = ease(cycle / 0.28)
        let s2 = ease((cycle - 0.30) / 0.28)
        let box = NSRect(x: 8, y: 8, width: bounds.width - 16, height: bounds.height - 16)
        fillRounded(box, radius: 6, color: p.win)
        strokeRounded(box, radius: 6, color: p.line)
        let cw: CGFloat = 68
        p.line.setFill()
        NSRect(x: box.minX + cw, y: box.minY, width: 1, height: box.height).fill()
        NSRect(x: box.minX + cw * 2, y: box.minY, width: 1, height: box.height).fill()

        for i in 0..<4 {
            let sel = i == 1 && s1 > 0.2
            let ry = box.minY + 8 + CGFloat(i) * 16
            if sel {
                fillRounded(NSRect(x: box.minX + 4, y: ry, width: cw - 8, height: 13), radius: 3, color: p.accent)
            }
            fillRounded(NSRect(x: box.minX + 8, y: ry + 4, width: 38, height: 4.5), radius: 2, color: sel ? .white : p.sub)
        }
        let dx1 = (1 - s1) * -7
        for i in 0..<3 {
            let sel = i == 0 && s2 > 0.2
            let ry = box.minY + 8 + CGFloat(i) * 16
            if sel {
                fillRounded(NSRect(x: box.minX + cw + 4 + dx1, y: ry, width: cw - 8, height: 13), radius: 3, color: p.accent.withAlphaComponent(s1))
            }
            fillRounded(NSRect(x: box.minX + cw + 8 + dx1, y: ry + 4, width: 34, height: 4.5), radius: 2, color: (sel ? NSColor.white : p.sub).withAlphaComponent(s1))
        }
        let dx2 = (1 - s2) * -7
        drawMiniFolder(in: NSRect(x: box.minX + cw * 2 + 22 + dx2, y: box.minY + 14, width: 24, height: 18), color: Self.hex(0x22C55E, alpha: s2))
        fillRounded(NSRect(x: box.minX + cw * 2 + 14 + dx2, y: box.minY + 40, width: 40, height: 4.5), radius: 2, color: p.sub.withAlphaComponent(s2))
        fillRounded(NSRect(x: box.minX + cw * 2 + 20 + dx2, y: box.minY + 49, width: 28, height: 4), radius: 2, color: p.muted.withAlphaComponent(s2))
    }

    private func drawViewGallery(cycle: Double, p: StagePalette) {
        let active = Int(cycle * 6) % 6
        let cols: [UInt32] = [0xEF4444, 0x3B82F6, 0x22C55E, 0xA855F7, 0xF97316, 0x06B6D4]
        for i in 0..<6 {
            let gx = 14 + CGFloat(i % 3) * 68
            let gy = 10 + CGFloat(i / 3) * 38
            let card = NSRect(x: gx, y: gy, width: 60, height: 32)
            let isSel = i == active
            fillRounded(card, radius: 6, color: p.win)
            strokeRounded(card, radius: 6, color: isSel ? p.accent : p.line, width: isSel ? 2 : 1)
            drawMiniFolder(in: NSRect(x: gx + 21, y: gy + 6, width: 18, height: 13), color: Self.hex(cols[i]))
            fillRounded(NSRect(x: gx + 14, y: gy + 23, width: 32, height: 3.5), radius: 1.5, color: isSel ? p.accent : p.muted)
        }
    }

    private func drawViewList(cycle: Double, p: StagePalette) {
        let open: CGFloat
        if cycle < 0.45 {
            open = 1
        } else if cycle < 0.62 {
            open = 1 - ease((cycle - 0.45) / 0.17)
        } else if cycle < 0.82 {
            open = 0
        } else {
            open = ease((cycle - 0.82) / 0.18)
        }
        let box = NSRect(x: 10, y: 8, width: bounds.width - 20, height: bounds.height - 16)
        fillRounded(box, radius: 6, color: p.win)
        strokeRounded(box, radius: 6, color: p.line)

        fillRounded(NSRect(x: 11, y: 9, width: bounds.width - 22, height: 16), radius: 4, color: Self.hex(0x16A34A, alpha: 0.16))
        fillRounded(NSRect(x: 14, y: 11, width: 3, height: 12), radius: 1.5, color: Self.hex(0x16A34A))
        drawText(open > 0.5 ? "▾ 進行中の案件" : "▸ 進行中の案件", at: NSPoint(x: 21, y: 11), font: .systemFont(ofSize: 8.5, weight: .semibold), color: p.text)

        if open > 0.05 {
            for i in 0..<2 {
                let ry = 28 + CGFloat(i) * 16 * open
                fillRounded(NSRect(x: 14, y: ry, width: 3, height: 12), radius: 1.5, color: Self.hex(0x16A34A, alpha: open))
                drawMiniFolder(in: NSRect(x: 22, y: ry + 1, width: 13, height: 10), color: Self.hex(i == 0 ? 0x22C55E : 0x3B82F6, alpha: open))
                fillRounded(NSRect(x: 40, y: ry + 4, width: 88 - CGFloat(i) * 18, height: 4.5), radius: 2, color: p.sub.withAlphaComponent(open))
            }
        }
        let g2y = 28 + 34 * open
        fillRounded(NSRect(x: 11, y: g2y, width: bounds.width - 22, height: 16), radius: 4, color: Self.hex(0x7C3AED, alpha: 0.16))
        fillRounded(NSRect(x: 14, y: g2y + 2, width: 3, height: 12), radius: 1.5, color: Self.hex(0x7C3AED))
        drawText("▾ デザイン資料", at: NSPoint(x: 21, y: g2y + 2), font: .systemFont(ofSize: 8.5, weight: .semibold), color: p.text)
    }

    private func drawGroup(cycle: Double, p: StagePalette) {
        let raw = cycle < 0.55 ? cycle / 0.42 : (cycle > 0.85 ? 1 - (cycle - 0.85) / 0.15 : 1)
        let t = ease(raw)
        fillRounded(NSRect(x: 12, y: 10, width: bounds.width - 24, height: 32), radius: 6, color: Self.hex(0x16A34A, alpha: 0.14 * t))
        fillRounded(NSRect(x: 12, y: 10, width: 4, height: 32), radius: 2, color: Self.hex(0x16A34A, alpha: t))
        fillRounded(NSRect(x: 12, y: 48, width: bounds.width - 24, height: 32), radius: 6, color: Self.hex(0x7C3AED, alpha: 0.14 * t))
        fillRounded(NSRect(x: 12, y: 48, width: 4, height: 32), radius: 2, color: Self.hex(0x7C3AED, alpha: t))

        let items: [(CGFloat, CGFloat, CGFloat, CGFloat, UInt32)] = [
            (22, 14, 24, 18, 0x22C55E),
            (136, 56, 62, 18, 0x22C55E),
            (88, 14, 24, 56, 0xA855F7),
            (172, 18, 62, 56, 0xA855F7)
        ]
        for it in items {
            let x = lerp(it.0, it.2, t)
            let y = lerp(it.1, it.3, t)
            drawMiniFolder(in: NSRect(x: x, y: y, width: 20, height: 15), color: Self.hex(it.4))
        }
        drawText("実体はそのまま", at: NSPoint(x: 122, y: 20), font: .systemFont(ofSize: 8.5, weight: .semibold), color: p.sub.withAlphaComponent(t))
        drawText("グループ整理", at: NSPoint(x: 122, y: 58), font: .systemFont(ofSize: 8.5, weight: .semibold), color: p.sub.withAlphaComponent(t))
    }

    private func drawFolderColor(cycle: Double, p: StagePalette) {
        let cols: [UInt32] = [0xEF4444, 0xF97316, 0xEAB308, 0x22C55E, 0x3B82F6, 0xA855F7]
        let idx = Int(cycle * Double(cols.count)) % cols.count
        let frac = (cycle * Double(cols.count)).truncatingRemainder(dividingBy: 1)
        let scale = 1.0 + CGFloat(sin(frac * .pi)) * 0.08
        let fw = 50 * scale
        let fh = 38 * scale
        drawMiniFolder(
            in: NSRect(x: (bounds.width - fw) * 0.5, y: 36 - fh * 0.5, width: fw, height: fh),
            color: Self.hex(cols[idx])
        )
        for (i, c) in cols.enumerated() {
            let cx = 62 + CGFloat(i) * 20
            let r: CGFloat = i == idx ? 5.2 : 3.4
            Self.hex(c).setFill()
            NSBezierPath(ovalIn: NSRect(x: cx - r, y: 74 - r, width: r * 2, height: r * 2)).fill()
            if i == idx {
                p.text.setStroke()
                let ring = NSBezierPath(ovalIn: NSRect(x: cx - 7.2, y: 74 - 7.2, width: 14.4, height: 14.4))
                ring.lineWidth = 1.3
                ring.stroke()
            }
        }
    }

    private func drawWindowTint(cycle: Double, p: StagePalette) {
        let colors: [UInt32] = [0x16A34A, 0x06B6D4, 0xE11D48, 0x7C3AED, 0xF59E0B, 0x2563EB]
        let c = Self.hex(colors[Int(cycle * Double(colors.count)) % colors.count])
        let win = NSRect(x: 26, y: 8, width: 176, height: 76)
        drawMiniWindow(in: win, accent: c, p: p, showBadge: true)
        // 半透明サイドバー＋淡い色ヴェール
        let side = NSRect(x: win.minX + 3, y: win.minY + 16, width: 44, height: win.height - 17)
        p.bar.setFill(); side.fill()
        c.withAlphaComponent(0.18).setFill(); side.fill()
        for i in 0..<4 {
            fillRounded(NSRect(x: win.minX + 56, y: win.minY + 26 + CGFloat(i) * 11, width: 92 - CGFloat(i) * 10, height: 4.5), radius: 2, color: p.muted)
        }
    }

    private func drawCopyCD(cycle: Double, p: StagePalette) {
        let fly = ease(cycle / 0.40)
        let typed = min(max((cycle - 0.42) / 0.42, 0), 1)
        let pathBox = NSRect(x: 14, y: 10, width: 200, height: 18)
        fillRounded(pathBox, radius: 4, color: p.win)
        strokeRounded(pathBox, radius: 4, color: p.line)
        drawText("~/dev/github/案件A", at: NSPoint(x: 20, y: 13), font: .monospacedSystemFont(ofSize: 8.5, weight: .medium), color: p.sub)

        if cycle < 0.45 {
            let fy = lerp(12, 46, fly)
            fillRounded(NSRect(x: 142, y: fy, width: 58, height: 14), radius: 4, color: p.accent)
            drawText("cd コピー", at: NSPoint(x: 149, y: fy + 2), font: .systemFont(ofSize: 8, weight: .bold), color: .white)
        }

        let term = NSRect(x: 14, y: 38, width: 200, height: 44)
        fillRounded(term, radius: 6, color: Self.hex(0x12141A))
        let full = "$ cd '~/dev/github/案件A'"
        let count = max(2, Int(Double(full.count) * typed))
        let shown = String(full.prefix(count))
        drawText(shown, at: NSPoint(x: 21, y: 46), font: .monospacedSystemFont(ofSize: 8.5, weight: .semibold), color: Self.hex(0x22C55E))
        if typed > 0.92 {
            drawText("✓ 移動完了", at: NSPoint(x: 21, y: 63), font: .monospacedSystemFont(ofSize: 8.5, weight: .semibold), color: Self.hex(0x60A5FA))
        }
    }

    private func drawDrawerToggle(cycle: Double, p: StagePalette) {
        let open: CGFloat = cycle < 0.45 ? ease(cycle / 0.35) : (cycle < 0.72 ? 1 : 1 - ease((cycle - 0.72) / 0.25))
        let win = NSRect(x: 26, y: 8, width: 176, height: 76)
        drawMiniWindow(in: win, accent: nil, p: p)
        for i in 0..<3 {
            fillRounded(NSRect(x: win.minX + 12, y: win.minY + 18 + CGFloat(i) * 10, width: 108, height: 4), radius: 2, color: p.muted)
        }
        let dh = 11 + 34 * open
        let drawer = NSRect(x: win.minX + 1, y: win.maxY - dh, width: win.width - 2, height: dh - 1)
        fillRounded(drawer, radius: 5, color: Self.hex(0x14171F))
        p.accent.setFill()
        NSRect(x: drawer.minX, y: drawer.minY, width: drawer.width, height: 2).fill()
        if open > 0.3 {
            drawText("$ claude", at: NSPoint(x: drawer.minX + 9, y: drawer.minY + 9), font: .monospacedSystemFont(ofSize: 8.5, weight: .semibold), color: Self.hex(0x22C55E, alpha: open))
        }
    }

    private func drawDrawerEdge(cycle: Double, p: StagePalette) {
        let rightPhase: CGFloat = cycle < 0.45 ? ease(cycle / 0.32) : (cycle < 0.72 ? 1 : 1 - ease((cycle - 0.72) / 0.25))
        let win = NSRect(x: 26, y: 8, width: 176, height: 76)
        drawMiniWindow(in: win, accent: nil, p: p)
        let tx = lerp(win.minX + 2, win.maxX - 68, rightPhase)
        let ty = lerp(win.maxY - 28, win.minY + 15, rightPhase)
        let tw = lerp(win.width - 4, 66, rightPhase)
        let th = lerp(26, win.height - 17, rightPhase)
        let pane = NSRect(x: tx, y: ty, width: tw, height: th)
        fillRounded(pane, radius: 5, color: Self.hex(0x14171F))
        strokeRounded(pane, radius: 5, color: p.accent, width: 1.4)
        drawText(">_", at: NSPoint(x: pane.minX + 7, y: pane.minY + 6), font: .monospacedSystemFont(ofSize: 8.5, weight: .bold), color: Self.hex(0x22C55E))
    }

    private func drawSessions(cycle: Double, p: StagePalette) {
        let active = Int(cycle * 3) % 3
        let rows: [(String, String, UInt32)] = [
            ("Claude · finder_AI", "表示中", 0x22C55E),
            ("Shell · 案件A", "tmux 実行中", 0x3B82F6),
            ("Codex · 実験ログ", "待機中", 0xA855F7)
        ]
        for (i, r) in rows.enumerated() {
            let ry = 10 + CGFloat(i) * 25
            let sel = i == active
            let rect = NSRect(x: 14, y: ry, width: bounds.width - 28, height: 21)
            fillRounded(rect, radius: 5, color: sel ? p.accent : p.win)
            strokeRounded(rect, radius: 5, color: sel ? p.accent : p.line)
            (sel ? NSColor.white : Self.hex(r.2)).setFill()
            NSBezierPath(ovalIn: NSRect(x: 21, y: ry + 7.5, width: 6, height: 6)).fill()
            drawText(r.0, at: NSPoint(x: 32, y: ry + 4.5), font: .systemFont(ofSize: 8.5, weight: .semibold), color: sel ? .white : p.text)
            drawText(r.1, at: NSPoint(x: 148, y: ry + 5), font: .systemFont(ofSize: 7.5, weight: .medium), color: sel ? NSColor.white.withAlphaComponent(0.85) : p.sub)
        }
    }

    private func drawNewSession(cycle: Double, p: StagePalette) {
        let items: [(String, UInt32)] = [
            ("＋ Shell", 0x64748B),
            ("＋ Claude", 0xD97706),
            ("＋ Codex", 0x2563EB),
            ("＋ AGY", 0x7C3AED)
        ]
        let active = Int(cycle * 4) % 4
        for (i, item) in items.enumerated() {
            let bx = 14 + CGFloat(i % 2) * 102
            let by = 14 + CGFloat(i / 2) * 34
            let on = i == active
            let rect = NSRect(x: bx, y: by, width: 96, height: 26)
            fillRounded(rect, radius: 6, color: on ? Self.hex(item.1) : p.win)
            strokeRounded(rect, radius: 6, color: on ? Self.hex(item.1) : p.line)
            drawText(item.0, at: NSPoint(x: bx + 11, y: by + 6.5), font: .systemFont(ofSize: 9.5, weight: .semibold), color: on ? .white : p.text)
        }
    }

    private func drawHandOff(cycle: Double, p: StagePalette) {
        let t = ease(cycle / 0.45)
        let left = NSRect(x: 12, y: 14, width: 90, height: 64)
        drawMiniWindow(in: left, accent: nil, p: p)
        fillRounded(NSRect(x: 16, y: 48, width: 82, height: 26), radius: 4, color: Self.hex(0x14171F))
        drawText("tmux", at: NSPoint(x: 22, y: 55), font: .monospacedSystemFont(ofSize: 8.5, weight: .semibold), color: Self.hex(0x22C55E))

        // 矢印
        p.accent.setStroke()
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: 106, y: 46))
        arrow.line(to: NSPoint(x: 124, y: 46))
        arrow.lineWidth = 1.8
        arrow.stroke()

        let ox = lerp(118, 130, t)
        let right = NSRect(x: ox, y: 16, width: 84, height: 60)
        fillRounded(right, radius: 6, color: Self.hex(0x111318, alpha: 0.25 + 0.75 * t))
        strokeRounded(right, radius: 6, color: p.accent.withAlphaComponent(0.25 + 0.75 * t), width: 1.4)
        drawText("Terminal.app", at: NSPoint(x: ox + 9, y: 22), font: .systemFont(ofSize: 8.5, weight: .semibold), color: Self.hex(0xE2E8F0, alpha: 0.25 + 0.75 * t))
        drawText("● 同期中", at: NSPoint(x: ox + 9, y: 42), font: .monospacedSystemFont(ofSize: 8.5, weight: .semibold), color: Self.hex(0x22C55E, alpha: 0.25 + 0.75 * t))
    }

    private func drawWindowGroupFront(cycle: Double, p: StagePalette) {
        let t = ease(cycle < 0.55 ? cycle / 0.40 : (cycle > 0.85 ? 1 - (cycle - 0.85) / 0.15 : 1))
        // 背景の別アプリ窓
        drawMiniWindow(in: NSRect(x: 56, y: 20, width: 116, height: 54), accent: nil, p: p)
        // 同グループ 2 枚が手前へ浮き上がる
        let c = Self.hex(0x16A34A)
        let yLift = lerp(12, 0, t)
        drawMiniWindow(in: NSRect(x: 18, y: 14 + yLift, width: 92, height: 56), accent: c, p: p, showBadge: true)
        drawMiniWindow(in: NSRect(x: 118, y: 18 + yLift, width: 92, height: 56), accent: c, p: p, showBadge: true)
    }

    private func drawWindowGroupSpace(cycle: Double, p: StagePalette) {
        let t = ease(cycle < 0.55 ? cycle / 0.45 : (cycle > 0.85 ? 1 - (cycle - 0.85) / 0.15 : 1))
        // 左: デスクトップ 1 / 右: デスクトップ 2（現在）
        let d1 = NSRect(x: 10, y: 12, width: 98, height: 68)
        let d2 = NSRect(x: 120, y: 12, width: 98, height: 68)
        fillRounded(d1, radius: 7, color: p.win.withAlphaComponent(0.55))
        strokeRounded(d1, radius: 7, color: p.line)
        fillRounded(d2, radius: 7, color: p.win)
        strokeRounded(d2, radius: 7, color: p.accent, width: 1.4)
        drawText("Desktop 1", at: NSPoint(x: 16, y: 15), font: .systemFont(ofSize: 7.5, weight: .semibold), color: p.sub)
        drawText("今のデスクトップ", at: NSPoint(x: 126, y: 15), font: .systemFont(ofSize: 7.5, weight: .semibold), color: p.accent)

        // 2 枚の同グループ窓がまとめて Desktop 1 → Desktop 2 へ滑る
        let c = Self.hex(0x16A34A)
        let dx = lerp(0, 110, t)
        drawMiniWindow(in: NSRect(x: 16 + dx, y: 30, width: 54, height: 34), accent: c, p: p)
        drawMiniWindow(in: NSRect(x: 42 + dx, y: 40, width: 54, height: 34), accent: c, p: p)
    }

    private func drawWindowGroupTile(cycle: Double, p: StagePalette) {
        let t = ease(cycle < 0.55 ? cycle / 0.42 : (cycle > 0.85 ? 1 - (cycle - 0.85) / 0.15 : 1))
        let c = Self.hex(0x06B6D4)
        let starts = [
            NSRect(x: 46, y: 14, width: 84, height: 52),
            NSRect(x: 68, y: 22, width: 84, height: 52),
            NSRect(x: 90, y: 30, width: 84, height: 52)
        ]
        let ends = [
            NSRect(x: 10, y: 12, width: 66, height: 68),
            NSRect(x: 81, y: 12, width: 66, height: 68),
            NSRect(x: 152, y: 12, width: 66, height: 68)
        ]
        for i in 0..<3 {
            let s = starts[i], e = ends[i]
            let r = NSRect(
                x: lerp(s.minX, e.minX, t),
                y: lerp(s.minY, e.minY, t),
                width: lerp(s.width, e.width, t),
                height: lerp(s.height, e.height, t)
            )
            drawMiniWindow(in: r, accent: c, p: p)
        }
    }

    private func drawWindowGroupMergeTabs(cycle: Double, p: StagePalette) {
        let t = ease(cycle < 0.55 ? cycle / 0.42 : (cycle > 0.85 ? 1 - (cycle - 0.85) / 0.15 : 1))
        let c = Self.hex(0x7C3AED)
        // 左・右の 2 枚が中央 1 枚へ合体してタブバーが出る
        let w1 = NSRect(x: lerp(14, 34, t), y: 12, width: lerp(94, 160, t), height: 68)
        let w2 = NSRect(x: lerp(120, 34, t), y: 12, width: lerp(94, 160, t), height: 68)
        drawMiniWindow(in: w2, accent: c, p: p)
        drawMiniWindow(in: w1, accent: c, p: p)
        if t > 0.45 {
            let tabAlpha = (t - 0.45) / 0.55
            fillRounded(NSRect(x: 40, y: 29, width: 72, height: 11), radius: 3, color: p.accent.withAlphaComponent(0.22 * tabAlpha))
            fillRounded(NSRect(x: 116, y: 29, width: 72, height: 11), radius: 3, color: p.muted.withAlphaComponent(tabAlpha))
            drawText("Tab 1", at: NSPoint(x: 62, y: 30), font: .systemFont(ofSize: 7.5, weight: .semibold), color: p.text.withAlphaComponent(tabAlpha))
            drawText("Tab 2", at: NSPoint(x: 138, y: 30), font: .systemFont(ofSize: 7.5, weight: .medium), color: p.sub.withAlphaComponent(tabAlpha))
        }
    }

    private func drawWindowGroupMiniaturize(cycle: Double, p: StagePalette) {
        let t = ease(cycle < 0.55 ? cycle / 0.42 : (cycle > 0.85 ? 1 - (cycle - 0.85) / 0.15 : 1))
        let c = Self.hex(0xF59E0B)
        // Dock バー
        fillRounded(NSRect(x: 44, y: 76, width: 140, height: 10), radius: 5, color: p.muted)
        let r1 = NSRect(
            x: lerp(24, 96, t),
            y: lerp(12, 74, t),
            width: lerp(84, 14, t),
            height: lerp(52, 10, t)
        )
        let r2 = NSRect(
            x: lerp(120, 116, t),
            y: lerp(16, 74, t),
            width: lerp(84, 14, t),
            height: lerp(52, 10, t)
        )
        drawMiniWindow(in: r1, accent: c, p: p)
        drawMiniWindow(in: r2, accent: c, p: p)
    }
}
