import AppKit
import FinderAICore
import SwiftTerm
import Testing

@testable import FinderAIApp

/// SwiftTermがOSC 10/11（前景・背景色の照会）へ返す内部RGBは、
/// `nativeForegroundColor`/`nativeBackgroundColor`を代入した瞬間に固定される。
/// ここがビューへ掛けた外観とずれると、claudeのようなTUIが逆の明るさの
/// 配色を選び、文字が見えなくなる。外観どおりに解決されることを確かめる。
@MainActor
struct TerminalThemeColorReportingTests {
    /// `IntegratedPanelTheme`の灰レベル（0〜255）を、SwiftTermが
    /// `getTerminalColor()`で作る16bit成分と同じ式で写す。
    private func component(_ level: CGFloat) -> UInt16 {
        UInt16(level / 255.0 * 65535.0)
    }

    private func makeView(appearance: NSAppearance.Name) -> LoggingTerminalView {
        let view = LoggingTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.appearance = NSAppearance(named: appearance)
        view.resolveThemeColors()
        return view
    }

    @Test func darkAppearanceReportsDarkColors() {
        let view = makeView(appearance: .darkAqua)
        #expect(view.terminal.backgroundColor.red == component(18))
        #expect(view.terminal.foregroundColor.red == component(215))
    }

    @Test func lightAppearanceReportsLightColors() {
        let view = makeView(appearance: .aqua)
        #expect(view.terminal.backgroundColor.red == component(252))
        #expect(view.terminal.foregroundColor.red == component(30))
    }

    /// 明るさを切り替えたら、照会への答えも新しい外観で解き直される。
    @Test func appearanceChangeReResolvesReportedColors() {
        let view = makeView(appearance: .aqua)
        view.appearance = NSAppearance(named: .darkAqua)
        #expect(view.terminal.backgroundColor.red == component(18))
        #expect(view.terminal.foregroundColor.red == component(215))
    }

    /// 明暗それぞれに合わせた ANSI 16 色パレットが入り、白背景でも白・黄・シアンが読める。
    @Test func lightAndDarkInstallReadableAnsiPalettes() {
        let darkView = makeView(appearance: .darkAqua)
        let lightView = makeView(appearance: .aqua)

        #expect(darkView.installedAnsiPaletteForTesting.count == 16)
        #expect(lightView.installedAnsiPaletteForTesting.count == 16)

        // ダークモードの青（index 4）は暗すぎる旧既定値ではなく視認可能な明るさ
        #expect(darkView.installedAnsiPaletteForTesting[4].blue > 40000)
        #expect(darkView.installedAnsiPaletteForTesting[15].red > 55000)

        // ライトモードの明黄（index 11）・明シアン（index 14）・明白（index 15）は白背景上で沈まない濃い色
        #expect(lightView.installedAnsiPaletteForTesting[11].green < 35000)
        #expect(lightView.installedAnsiPaletteForTesting[14].red < 10000)
        #expect(lightView.installedAnsiPaletteForTesting[15].red < 10000)
    }

    /// ターミナルの文字サイズは 9〜24pt で永続化・クランプされ、通知で開いている端末へ即時反映される。
    @Test func terminalFontSizePersistsClampsAndAppliesLive() {
        let defaults = UserDefaults(suiteName: "terminal-font-size-\(UUID().uuidString)")!
        let prefs = WorkspacePreferences(defaults: defaults)
        #expect(prefs.terminalFontSize == WorkspacePreferences.defaultTerminalFontSize)

        prefs.terminalFontSize = 6
        #expect(prefs.terminalFontSize == WorkspacePreferences.terminalFontSizeRange.lowerBound)
        prefs.terminalFontSize = 40
        #expect(prefs.terminalFontSize == WorkspacePreferences.terminalFontSizeRange.upperBound)
        prefs.terminalFontSize = 10
        #expect(prefs.terminalFontSize == 10)

        let view = LoggingTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        NotificationCenter.default.post(
            name: .terminalFontSizeDidChange,
            object: nil,
            userInfo: ["fontSize": 10.0]
        )
        #expect(view.font.pointSize == 10)

        let settings = SettingsWindowController(
            sessionManager: TerminalSessionManager(),
            preferences: prefs
        )
        let slider = settings.terminalFontSizeSliderForTesting
        #expect(slider.doubleValue == 10)
        slider.doubleValue = 11
        _ = slider.sendAction(slider.action, to: slider.target)
        #expect(prefs.terminalFontSize == 11)
        #expect(view.font.pointSize == 11)
    }
}
