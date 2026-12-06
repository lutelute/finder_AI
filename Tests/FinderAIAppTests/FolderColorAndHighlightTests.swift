import AppKit
import FinderAICore
import Testing

@testable import FinderAIApp

@MainActor
@Suite("フォルダ色付けとハイライト視認性")
struct FolderColorAndHighlightTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("finderai-folder-color-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("WorkspaceFileService でフォルダの色を設定・変更・解除しても独自タグが残る")
    func fileServiceRoundTripsFolderColorWhilePreservingCustomTags() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("企画書", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

        let service = WorkspaceFileService()
        try service.setTags(["重要プロジェクト"], on: folder)
        #expect(service.folderColor(of: folder) == nil)

        try service.setFolderColor(.orange, on: folder, localizedFileLabels: NSWorkspace.shared.fileLabels)
        #expect(service.folderColor(of: folder) == .orange)
        #expect(service.tags(of: folder).contains("重要プロジェクト"))

        try service.setFolderColor(.green, on: folder, localizedFileLabels: NSWorkspace.shared.fileLabels)
        #expect(service.folderColor(of: folder) == .green)
        #expect(service.tags(of: folder).contains("重要プロジェクト"))
        // 古いオレンジの標準カラータグは残らない。
        #expect(!service.tags(of: folder).contains("オレンジ"))
        #expect(!service.tags(of: folder).contains("Orange"))

        try service.setFolderColor(nil, on: folder, localizedFileLabels: NSWorkspace.shared.fileLabels)
        #expect(service.folderColor(of: folder) == nil)
        #expect(service.tags(of: folder) == ["重要プロジェクト"])
    }

    @Test("色付きフォルダのアイコンは各色で鮮やかに描画され、パッケージは上書きしない")
    func coloredFolderIconsRenderVividlyAndRespectPackages() {
        func averageRGB(of image: NSImage) -> (r: Double, g: Double, b: Double, opaqueCount: Int) {
            let size = 32
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: size,
                pixelsHigh: size,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                return (0, 0, 0, 0)
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
            NSGraphicsContext.restoreGraphicsState()

            var r = 0.0
            var g = 0.0
            var b = 0.0
            var count = 0
            for y in 0..<size {
                for x in 0..<size {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.7 {
                        r += Double(c.redComponent)
                        g += Double(c.greenComponent)
                        b += Double(c.blueComponent)
                        count += 1
                    }
                }
            }
            let denom = Double(max(count, 1))
            return (r / denom, g / denom, b / denom, count)
        }

        let red = averageRGB(of: WorkspaceFolderColorPalette.folderIcon(for: .red))
        let green = averageRGB(of: WorkspaceFolderColorPalette.folderIcon(for: .green))
        let blue = averageRGB(of: WorkspaceFolderColorPalette.folderIcon(for: .blue))
        #expect(red.opaqueCount > 200)
        #expect(red.r > red.g && red.r > red.b)
        #expect(green.g > green.r && green.g > green.b)
        #expect(blue.b > blue.r && blue.b > blue.g)

        let coloredFolder = WorkspaceItem(
            url: URL(fileURLWithPath: "/tmp/colored", isDirectory: true),
            name: "colored",
            isDirectory: true,
            isHidden: false,
            fileSize: nil,
            modifiedAt: nil,
            typeDescription: "フォルダ",
            folderColor: .purple,
            isPackage: false
        )
        let provider = WorkspaceIconProvider()
        #expect(provider.quickIcon(for: coloredFolder) === WorkspaceFolderColorPalette.folderIcon(for: .purple))

        // パッケージ（.app 等）は色付きフォルダアイコンに置き換えない。
        let appPackage = WorkspaceItem(
            url: URL(fileURLWithPath: "/tmp/Demo.app", isDirectory: true),
            name: "Demo.app",
            isDirectory: true,
            isHidden: false,
            fileSize: nil,
            modifiedAt: nil,
            typeDescription: "アプリケーション",
            folderColor: .red,
            isPackage: true
        )
        #expect(provider.quickIcon(for: appPackage) !== WorkspaceFolderColorPalette.folderIcon(for: .red))
    }

    @Test("選択ハイライト（.emphasized）でテーブルセルの文字色が白へ切り替わる")
    func emphasizedTableCellSwitchesToReadableWhiteText() {
        let cell = ThemedTextTableCellView()
        let label = NSTextField(labelWithString: "2026/12/06")
        cell.textField = label
        cell.normalTextColor = IntegratedPanelTheme.secondaryText
        cell.emphasizedTextColor = IntegratedPanelTheme.emphasizedSecondaryText
        cell.applyStyle()

        #expect(label.textColor == IntegratedPanelTheme.secondaryText)

        cell.backgroundStyle = .emphasized
        #expect(label.textColor == IntegratedPanelTheme.emphasizedSecondaryText)

        cell.backgroundStyle = .normal
        #expect(label.textColor == IntegratedPanelTheme.secondaryText)
    }

    @Test("ブラウザのコンテキストメニューに「フォルダの色」があり、適用と Undo が動く")
    func contextMenuHasFolderColorAndSupportsUndo() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("資料", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

        let defaults = UserDefaults(suiteName: "folder-color-menu-\(UUID().uuidString)")!
        let browser = WorkspaceBrowserViewController(
            initialDirectory: root,
            preferences: WorkspacePreferences(defaults: defaults)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = browser
        browser.view.layoutSubtreeIfNeeded()

        let menu = try #require(browser.fileTableForTesting.menu)
        browser.menuWillOpen(menu)
        let colorItem = try #require(menu.item(withTitle: "フォルダの色"))
        #expect(colorItem.isEnabled)
        let submenu = try #require(colorItem.submenu)
        #expect(submenu.item(withTitle: "色なし") != nil)
        for color in WorkspaceFolderColor.allCases {
            #expect(submenu.item(withTitle: color.title) != nil)
        }

        let undoManager = try #require(window.undoManager)
        undoManager.groupsByEvent = false

        let service = WorkspaceFileService()
        undoManager.beginUndoGrouping()
        browser.applyFolderColors([(url: folder, color: .yellow)], actionName: "フォルダの色を「イエロー」に変更")
        undoManager.endUndoGrouping()
        #expect(service.folderColor(of: folder) == .yellow)
        #expect(undoManager.canUndo)

        undoManager.undo()
        #expect(service.folderColor(of: folder) == nil)
        #expect(undoManager.canRedo)

        undoManager.redo()
        #expect(service.folderColor(of: folder) == .yellow)
    }

    @Test("窓の色は明暗・既定（60%）でも高コントラストと高い色味を両立し、80%でも副文4.5以上を保つ")
    func upgradedWindowTintsKeepHighContrastAndDistinctHue() {
        func luminance(_ color: NSColor) -> Double {
            guard let c = color.usingColorSpace(.sRGB) else { return 0 }
            func ch(_ v: CGFloat) -> Double {
                let v = Double(v)
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * ch(c.redComponent) + 0.7152 * ch(c.greenComponent) + 0.0722 * ch(c.blueComponent)
        }
        func contrast(_ a: NSColor, _ b: NSColor) -> Double {
            let la = luminance(a), lb = luminance(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }

        for appearanceName: NSAppearance.Name in [.darkAqua, .aqua] {
            let isDark = appearanceName == .darkAqua
            NSAppearance(named: appearanceName)!.performAsCurrentDrawingAppearance {
                for tint in WorkspaceWindowTint.allCases {
                    let defaultPainted = ThemedLayerPainter.blend(
                        tint,
                        into: IntegratedPanelTheme.sidebar,
                        isDark: isDark,
                        strength: WorkspaceWindowTint.defaultStrength
                    ).usingColorSpace(.sRGB)!
                    let spread = (max(
                        defaultPainted.redComponent,
                        defaultPainted.greenComponent,
                        defaultPainted.blueComponent
                    ) - min(
                        defaultPainted.redComponent,
                        defaultPainted.greenComponent,
                        defaultPainted.blueComponent
                    )) * 255
                    let minimumSpread: CGFloat = isDark ? 30 : 24
                    #expect(spread >= minimumSpread, "\(tint.title) (\(appearanceName.rawValue)) の色味が \(spread)")
                    #expect(contrast(defaultPainted, IntegratedPanelTheme.secondaryText) >= 5.0)

                    let highPainted = ThemedLayerPainter.blend(
                        tint,
                        into: IntegratedPanelTheme.sidebar,
                        isDark: isDark,
                        strength: 0.80
                    )
                    let ratio = contrast(highPainted, IntegratedPanelTheme.secondaryText)
                    #expect(ratio >= 4.5, "\(tint.title) 80%濃さでの副文比が \(ratio)")
                }
            }
        }
    }

    @Test("グループ色がフォルダアイコンへ反映され、個別フォルダ色があればそちらが優先される")
    func groupColorFlowsToFolderIconWithIndividualPriority() {
        let provider = WorkspaceIconProvider()
        let uncoloredFolder = WorkspaceItem(
            url: URL(fileURLWithPath: "/tmp/in-group", isDirectory: true),
            name: "in-group",
            isDirectory: true,
            isHidden: false,
            fileSize: nil,
            modifiedAt: nil,
            typeDescription: "フォルダ",
            folderColor: nil,
            isPackage: false
        )
        #expect(
            provider.quickIcon(for: uncoloredFolder, fallbackFolderColor: .green)
                === WorkspaceFolderColorPalette.folderIcon(for: .green)
        )

        let individualRed = uncoloredFolder.withFolderColor(.red)
        #expect(
            provider.quickIcon(for: individualRed, fallbackFolderColor: .green)
                === WorkspaceFolderColorPalette.folderIcon(for: .red)
        )

        var groups = WorkspaceItemGroups()
        groups.createGroup(named: "優先", color: .orange)
        let palette = WorkspaceGroupPalette.colors(for: groups)
        #expect(palette["優先"] == WorkspaceFolderColorPalette.swatchColor(for: .orange))
    }

    @Test("ウインドウは親フォルダの色を自動継承し、手動上書きと一時解除ができる")
    func windowInheritsParentFolderColorWithManualOverride() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("案件A", isDirectory: true)
        let child = parent.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)

        let service = WorkspaceFileService()
        try service.setFolderColor(.green, on: parent)

        let defaults = UserDefaults(suiteName: "window-inherit-\(UUID().uuidString)")!
        let controller = WorkspaceWindowController(
            sessionManager: TerminalSessionManager(),
            initialDirectory: child,
            preferences: WorkspacePreferences(defaults: defaults),
            restoresFrame: false
        )

        // 親フォルダ「案件A」の緑が自動でウインドウの苔へ継承される
        #expect(controller.manualTint == nil)
        #expect(controller.tint == .moss)
        #expect(controller.inheritedFolderColor?.sourceName == "案件A")
        #expect(controller.titlebarTintBadgeTextForTesting == "案件A（自動）")

        // 手動で別色を選ぶとそちらが優先される
        controller.setTint(.azuki)
        #expect(controller.manualTint == .azuki)
        #expect(controller.tint == .azuki)
        #expect(controller.titlebarTintBadgeTextForTesting == WorkspaceWindowTint.azuki.title)

        // 手動指定を外すと再びフォルダ色からの継承へ戻る
        controller.setTint(nil)
        #expect(controller.manualTint == nil)
        #expect(controller.tint == .moss)
        #expect(controller.titlebarTintBadgeTextForTesting == "案件A（自動）")

        // この窓だけ継承を止めると色なしになりタイトルバーバッジも隠れる
        controller.setTintSuppressed()
        #expect(controller.tint == nil)
        #expect(controller.titlebarTintBadgeTextForTesting == nil)
    }

    @Test("ツールバーの「グループ」ボタンは未選択でも常に押せる")
    func groupToolbarButtonIsAlwaysEnabledAndLabeled() {
        let defaults = UserDefaults(suiteName: "group-btn-\(UUID().uuidString)")!
        let browser = WorkspaceBrowserViewController(
            initialDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            preferences: WorkspacePreferences(defaults: defaults)
        )
        browser.loadView()
        browser.view.layoutSubtreeIfNeeded()

        func allButtons(in view: NSView) -> [NSButton] {
            var found: [NSButton] = []
            for subview in view.subviews {
                if let button = subview as? NSButton { found.append(button) }
                found.append(contentsOf: allButtons(in: subview))
            }
            return found
        }

        let groupButton = allButtons(in: browser.view).first {
            $0.accessibilityLabel() == "グループ"
        }
        #expect(groupButton != nil)
        #expect(groupButton?.isHidden == false)
        #expect(groupButton?.isEnabled == true)
        #expect(groupButton?.title.hasPrefix("グループ") == true)

        // 3段階の明暗切替ボタンはツールバーから撤去されている
        let legacyAppearanceButton = allButtons(in: browser.view).first {
            $0.accessibilityLabel() == "ファイル一覧の明るさ"
        }
        #expect(legacyAppearanceButton == nil)
    }

    @Test("ネイティブ macOS 調の既定外観・すりガラスサイドバー・設定画面の外観切替")
    func nativeThemeUsesSystemDefaultFrostedSidebarAndSettingsAppearanceControls() {
        let defaults = UserDefaults(suiteName: "native-theme-\(UUID().uuidString)")!
        let preferences = WorkspacePreferences(defaults: defaults)

        // 既定はファイル一覧が macOS システム追従、ターミナルはダーク
        #expect(preferences.browserAppearance == .system)
        #expect(preferences.terminalAppearance == .dark)

        // サイドバーは NSVisualEffectView (.sidebar)
        let browser = WorkspaceBrowserViewController(
            initialDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            preferences: preferences
        )
        browser.loadView()
        #expect(browser.hasSidebarVisualEffectForTesting)

        // 設定ウインドウからファイル一覧・ターミナルそれぞれの外観を切り替えられる
        let settings = SettingsWindowController(
            sessionManager: TerminalSessionManager(),
            preferences: preferences
        )
        let browserControl = settings.browserAppearanceControlForTesting
        let terminalControl = settings.terminalAppearanceControlForTesting
        #expect(browserControl.selectedSegment == 0)
        #expect(terminalControl.selectedSegment == 2)

        browserControl.selectedSegment = 1 // ライト
        _ = browserControl.sendAction(browserControl.action, to: browserControl.target)
        #expect(preferences.browserAppearance == .light)

        terminalControl.selectedSegment = 1 // ライト
        _ = terminalControl.sendAction(terminalControl.action, to: terminalControl.target)
        #expect(preferences.terminalAppearance == .light)
    }

    @Test("ホバー時の即時ヒント・表示モード別ヒント・クリック可能なタイトルバーピル・行末クイック操作が動く")
    func hoverAffordancesAndFolderQuickActionsWork() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("案件フォルダ", isDirectory: true)
        let file = root.appendingPathComponent("メモ.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("hello".utf8).write(to: file)
        try WorkspaceFileService().setFolderColor(.green, on: folder)

        let defaults = UserDefaults(suiteName: "hover-affordance-\(UUID().uuidString)")!
        let controller = WorkspaceWindowController(
            sessionManager: TerminalSessionManager(),
            initialDirectory: root,
            preferences: WorkspacePreferences(defaults: defaults),
            restoresFrame: false
        )
        let browser = controller.activePaneForTesting
        browser.view.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        browser.view.layoutSubtreeIfNeeded()

        // 1. タイトルバーの色ピルはクリック可能で、ホバーヒントに色と継承状態が出る
        controller.setTint(.teal)
        let pill = controller.titlebarTintBadgeButtonForTesting
        #expect(pill.action != nil)
        #expect(pill.resolvedHoverHint()?.title.contains(WorkspaceWindowTint.teal.title) == true)
        pill.setHovered(true, animated: false)
        #expect(pill.isHoveredForTesting)
        pill.setHovered(false, animated: false)
        #expect(!pill.isHoveredForTesting)

        // 2. 表示モード切替は 4 セグメントそれぞれに固有のショートカット付きヒントを持つ
        let modeControl = browser.viewModeControlForTesting
        modeControl.frame = NSRect(x: 0, y: 0, width: 100, height: 24)
        let titles = (0..<4).compactMap { modeControl.segmentHintProvider?($0)?.title }
        let shortcuts = (0..<4).compactMap { modeControl.segmentHintProvider?($0)?.shortcut }
        #expect(titles == ["リスト表示", "カラム表示", "ギャラリー表示", "マップ表示"])
        #expect(shortcuts == ["⌘2", "⌘3", "⌘4", "⌘5"])
        #expect(modeControl.segmentIndex(at: NSPoint(x: 12, y: 12)) == 0)
        #expect(modeControl.segmentIndex(at: NSPoint(x: 88, y: 12)) == 3)

        // 3. ファイル一覧のホバーで、フォルダ行には色＋グループ、ファイル行にはグループだけが出る
        for _ in 0..<40 where browser.displayedItemsForTesting.count < 2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        let folderRow = try #require(browser.rowForTesting(named: "案件フォルダ"))
        let fileRow = try #require(browser.rowForTesting(named: "メモ.txt"))

        // セルを生成させたうえでホバー前は非表示
        let beforeFolder = try #require(browser.quickActionButtonsForTesting(atRow: folderRow))
        #expect(!beforeFolder.visible)

        browser.simulateHoverFileRowForTesting(folderRow)
        let hoveredFolder = try #require(browser.quickActionButtonsForTesting(atRow: folderRow))
        #expect(hoveredFolder.visible)
        #expect(!hoveredFolder.color.isHidden)
        #expect(!hoveredFolder.group.isHidden)
        #expect(hoveredFolder.color.resolvedHoverHint()?.title == "フォルダの色")

        // ファイル行へホバーが移ると、フォルダ行は消え、ファイル行はグループボタンだけが出る
        _ = browser.quickActionButtonsForTesting(atRow: fileRow)
        browser.simulateHoverFileRowForTesting(fileRow)
        let afterFolder = try #require(browser.quickActionButtonsForTesting(atRow: folderRow))
        let hoveredFile = try #require(browser.quickActionButtonsForTesting(atRow: fileRow))
        #expect(!afterFolder.visible)
        #expect(hoveredFile.visible)
        #expect(hoveredFile.color.isHidden)
        #expect(!hoveredFile.group.isHidden)

        // ホバーが外れるとすべて隠れる
        browser.simulateHoverFileRowForTesting(-1)
        let afterExit = try #require(browser.quickActionButtonsForTesting(atRow: fileRow))
        #expect(!afterExit.visible)
    }

    @Test("ウインドウグループ名を設定するとタイトルバーバッジに反映され、一覧パネルで見出し表示される")
    func windowGroupShowsInTitlebarBadgeAndWindowsPanel() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: "win-group-\(UUID().uuidString)")!
        let controller = WorkspaceWindowController(
            sessionManager: TerminalSessionManager(),
            initialDirectory: root,
            preferences: WorkspacePreferences(defaults: defaults),
            restoresFrame: false
        )

        #expect(controller.windowGroupName == nil)
        #expect(controller.windowGroupKey == .ungrouped)
        #expect(controller.titlebarTintBadgeTextForTesting == nil)

        // 色なしでもグループ名を付けるとタイトルバーバッジに表示される
        controller.setWindowGroupName("  査読  ")
        #expect(controller.windowGroupName == "査読")
        #expect(controller.windowGroupKey == .named("査読"))
        #expect(controller.titlebarTintBadgeTextForTesting == "査読")

        // 色を追加してもバッジはグループ名を維持し、グループを外すと色名へ戻る
        controller.setTint(.wisteria)
        #expect(controller.titlebarTintBadgeTextForTesting == "査読")

        controller.setWindowGroupName(nil)
        #expect(controller.windowGroupName == nil)
        #expect(controller.windowGroupKey == .tinted(.wisteria))
        #expect(controller.titlebarTintBadgeTextForTesting == WorkspaceWindowTint.wisteria.title)

        // ウインドウ一覧パネル（⌃⌘W）は別の仮想デスクトップでも今のデスクトップに開く
        let panel = WorkspaceWindowsPanelController()
        #expect(panel.window?.collectionBehavior.contains(.moveToActiveSpace) == true)

        // グループ見出しに「今のデスクトップへ移動」ボタンがあり、押すと対象キーが渡る
        var movedKey: WorkspaceWindowGroupKey?
        let header = WorkspaceWindowGroupHeaderView(
            key: .named("査読"),
            count: 2,
            accentTint: .moss,
            onDark: false,
            actions: WorkspaceWindowGroupActions(
                onMoveGroupToActiveSpace: { movedKey = $0 }
            )
        )
        func allButtons(in view: NSView) -> [NSButton] {
            view.subviews.flatMap { sub -> [NSButton] in
                (sub as? NSButton).map { [$0] } ?? [] + allButtons(in: sub)
            }
        }
        let moveBtn = try #require(allButtons(in: header).first {
            $0.accessibilityLabel() == "今のデスクトップへ移動"
        })
        _ = moveBtn.sendAction(moveBtn.action, to: moveBtn.target)
        #expect(movedKey == .named("査読"))
    }

    @Test("ホバーカードの GIF 風アニメーションが全 18 種で描画・変化し、主要ボタンへ紐づいている")
    func hoverMotionDemosAnimateAndBindToControls() async throws {
        // 1. 全 18 種のデモがライト／ダーク双方で描画され、時間経過でフレームが変化する
        let motionView = WorkspaceHoverMotionView()
        let light = NSAppearance(named: .aqua)
        let dark = NSAppearance(named: .darkAqua)
        for demo in WorkspaceHoverDemo.allCases {
            let lightT0 = try #require(
                motionView.renderSnapshotForTesting(demo: demo, elapsed: 0.0, appearance: light)?.tiffRepresentation
            )
            let lightT1 = try #require(
                motionView.renderSnapshotForTesting(demo: demo, elapsed: 1.8, appearance: light)?.tiffRepresentation
            )
            let darkT1 = try #require(
                motionView.renderSnapshotForTesting(demo: demo, elapsed: 1.8, appearance: dark)?.tiffRepresentation
            )
            #expect(!lightT0.isEmpty)
            #expect(lightT0 != lightT1, "demo \(demo.rawValue) should animate between t=0.0 and t=1.8")
            #expect(lightT1 != darkT1, "demo \(demo.rawValue) should adapt between light and dark")
        }

        // 2. ブラウザ・タイトルバー・ファイル行の各ボタンに期待するデモが紐づく
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("案件フォルダ", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let defaults = UserDefaults(suiteName: "hover-motion-\(UUID().uuidString)")!
        let controller = WorkspaceWindowController(
            sessionManager: TerminalSessionManager(),
            initialDirectory: root,
            preferences: WorkspacePreferences(defaults: defaults),
            restoresFrame: false
        )
        let browser = controller.activePaneForTesting
        browser.view.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        browser.view.layoutSubtreeIfNeeded()

        let modeDemos = (0..<4).compactMap { browser.viewModeControlForTesting.segmentHintProvider?($0)?.demo }
        #expect(modeDemos == [.viewList, .viewColumn, .viewGallery, .viewMap])

        controller.setTint(.moss)
        #expect(controller.titlebarTintBadgeButtonForTesting.resolvedHoverHint()?.demo == .windowTint)
        controller.setWindowGroupName("査読")
        #expect(controller.titlebarTintBadgeButtonForTesting.resolvedHoverHint()?.demo == .windowGroupFront)

        for _ in 0..<40 where browser.displayedItemsForTesting.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        let folderRow = try #require(browser.rowForTesting(named: "案件フォルダ"))
        browser.simulateHoverFileRowForTesting(folderRow)
        let quick = try #require(browser.quickActionButtonsForTesting(atRow: folderRow))
        #expect(quick.color.resolvedHoverHint()?.demo == .folderColor)
        #expect(quick.group.resolvedHoverHint()?.demo == .group)

        // 基本ナビゲーションボタンは文字だけの簡潔なヒントのまま
        func hoverButtons(in view: NSView) -> [HoverActionButton] {
            view.subviews.flatMap { sub -> [HoverActionButton] in
                let selfMatch = (sub as? HoverActionButton).map { [$0] } ?? []
                return selfMatch + hoverButtons(in: sub)
            }
        }
        let browserHoverButtons = hoverButtons(in: browser.view)
        let backBtn = try #require(browserHoverButtons.first { $0.resolvedHoverHint()?.title == "戻る" })
        #expect(backBtn.resolvedHoverHint()?.demo == nil)
        let cdBtn = try #require(browserHoverButtons.first { $0.resolvedHoverHint()?.title == "“cd” コマンドをコピー" })
        #expect(cdBtn.resolvedHoverHint()?.demo == .copyCD)

        // 3. ウインドウグループ見出しの 5 ボタンにも各デモが紐づき、非アクティブパネル上でもホバー追跡する
        let header = WorkspaceWindowGroupHeaderView(
            key: .named("査読"),
            count: 2,
            accentTint: .moss,
            onDark: false,
            actions: WorkspaceWindowGroupActions()
        )
        let groupButtons = hoverButtons(in: header)
        let groupDemos = groupButtons.compactMap { $0.resolvedHoverHint()?.demo }
        #expect(groupDemos == [
            .windowGroupFront,
            .windowGroupSpace,
            .windowGroupTile,
            .windowGroupMergeTabs,
            .windowGroupMiniaturize
        ])
        #expect(groupButtons.allSatisfy { $0.tracksOutsideKeyWindow })
    }
}
