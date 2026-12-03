import AppKit
import FinderAICore
import Foundation
import Testing
@testable import FinderAIApp

@MainActor
@Suite("横目の窓（yokome）")
struct YokomeWindowTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// 選んでいるタブを差し替えるための入れ物。
    final class FocusBox {
        var focus: YokomeFocus?
    }

    /// `<一時>/yokome-window-…/sessions`。頼みはその隣の `requests` に置かれる。
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yokome-window-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// yokome が書く形の写し。
    private func write(
        id: String,
        cwd: String,
        tmux: String?,
        goal: String,
        minutesAgo: Double = 1,
        isEnded: Bool = false,
        isSummaryOn: Bool = true,
        accepts: Bool = true,
        diffSkill: String = "yokome:explain-me",
        phase: String = "working",
        term: String? = "FinderAI",
        to dir: URL
    ) throws {
        let changedAt = (now.timeIntervalSince1970 - minutesAgo * 60) * 1000
        let tmuxJSON = tmux.map { "\"\($0)\"" } ?? "null"
        // tmux の中では tmux が TERM_PROGRAM を書き換える。
        let termJSON = tmux != nil ? "\"tmux\"" : (term.map { "\"\($0)\"" } ?? "null")
        let json = """
        {"format": "yokome-window-1", "sessionId": "\(id)", "cwd": "\(cwd)",
         "tmuxSession": \(tmuxJSON), "termProgram": \(termJSON),
         "isEnded": \(isEnded), "changedAt": \(changedAt), "summaryUpdatedAt": \(changedAt - 120_000),
         "isModelSummaryOn": \(isSummaryOn), "diffSkill": "\(diffSkill)",
         "accepts": \(accepts ? "[\"isModelSummaryOn\"]" : "[]"),
         "summary": {"goal": ["\(goal)"], "plan": [], "decisions": [{"text": "勝手に決めた", "isAi": true}],
                     "now": ["返事を待つ"], "asks": [{"text": "このまま進めるか", "isRecommended": true}],
                     "flows": [["register.tsx", "window.ts"]]},
         "live": {"phase": "\(phase)", "narration": "テストを走らせます。",
                  "running": [{"id": "r", "label": "動かしている", "target": "npm test", "isAgent": false}],
                  "recent": [{"id": "x", "label": "書いた", "target": "a.ts", "isAgent": false, "isFailed": true}],
                  "tasks": [{"id": "1", "subject": "書く", "status": "in_progress", "activeForm": "書いている"}],
                  "asks": []},
         "files": [{"path": "\(cwd)/hooks/window.ts", "display": "hooks/window.ts", "added": 10, "deleted": 2, "isThisTurn": true}],
         "totalUsage": {"inputTokens": 1200, "outputTokens": 30, "cacheReadTokens": 0, "cacheCreationTokens": 0}}
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("\(id).json"))
    }

    private func makeController(directory: URL, focus: FocusBox) -> YokomeWindowController {
        let defaults = UserDefaults(suiteName: "yokome-window-tests-\(UUID().uuidString)")!
        let controller = YokomeWindowController(directory: directory, defaults: defaults)
        controller.focusProvider = { focus.focus }
        return controller
    }

    @Test("選んでいる Claude のタブの写しを出し、タブを替えると付いていく")
    func followsTheChosenTab() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: "finderai-claude-aaa", goal: "Aの目的", to: dir)
        try write(id: "b", cwd: "/repo/b", tmux: "finderai-claude-bbb", goal: "Bの目的", minutesAgo: 0.5, to: dir)

        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a", tmuxSessionName: "finderai-claude-aaa")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("Aの目的"))
        #expect(!controller.renderedTextForTesting.contains("Bの目的"))

        focus.focus = YokomeFocus(directoryPath: "/repo/b", tmuxSessionName: "finderai-claude-bbb")
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("Bの目的"))
    }

    @Test("タブの写しが無ければ、よそのセッションを出さずにそう言う")
    func saysSoWhenTheTabHasNone() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", to: dir)

        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/zzz")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("このタブ（zzz）の横目はまだありません"))
        #expect(!controller.renderedTextForTesting.contains("Aの目的"))

        // Claude のタブを選んでいなければ、新しいセッションを出す。
        focus.focus = nil
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("Aの目的"))
    }

    @Test("上の一覧で、選んでいるタブとは別のセッションを選べる")
    func popupPinsASession() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", minutesAgo: 1, to: dir)
        try write(id: "b", cwd: "/repo/b", tmux: nil, goal: "Bの目的", minutesAgo: 3, isEnded: true, to: dir)

        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.popupTitlesForTesting == [
            "自動：選んでいる Claude のタブ",
            "",
            "a — 1分前",
            "b — 3分前（終了）"
        ])

        controller.choosePopupItemForTesting(at: 3)
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("Bの目的"))
        #expect(controller.renderedTextForTesting.contains("終わったセッション"))

        // 「自動」に戻すとタブに付いていく。
        controller.choosePopupItemForTesting(at: 0)
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("Aの目的"))
    }

    @Test("中身: いま動いていること・決めること・判断・タスク・変えたファイル")
    func rendersTheSections() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", to: dir)
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)
        let text = controller.renderedTextForTesting
        for expected in [
            "● 動いている", "▸ テストを走らせます。", "● 動かしている  npm test", "✗ 書いた  a.ts",
            "目的・方針  前の返答までの要約 · 3分前", "目的  Aの目的", "⚑ 勝手に決めた", "いまの段階  （前の返答の時点）",
            "▶ 書いている", "register.tsx  →  window.ts", "+10 -2  hooks/window.ts", "差分の説明は、会話で /yokome:explain-me",
            "累計 入力 1,200"
        ] {
            #expect(text.contains(expected), "\(expected) が無い: \(text)")
        }
        // 動いている間は、前の返答の問いにはもう答えてある。
        #expect(!text.contains("決めること"))
    }

    @Test("人の番で止まっているときだけ、決めることを出す")
    func asksOnlyOnThePersonsTurn() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", phase: "idle", to: dir)
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)
        var text = controller.renderedTextForTesting
        for expected in ["○ 待っている", "決めること", "★ このまま進めるか", "目的・方針  要約 3分前", "いまの段階"] {
            #expect(text.contains(expected), "\(expected) が無い: \(text)")
        }
        #expect(!text.contains("前の返答まで"))
        #expect(!text.contains("前の返答の時点"))
        // 人の番では、済んだ道具の一覧は畳む。
        #expect(!text.contains("書いた  a.ts"))

        // 終わったセッションに決めることは無い。
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", isEnded: true, phase: "idle", to: dir)
        controller.reload()
        controller.renderForTesting(now: now)
        text = controller.renderedTextForTesting
        #expect(!text.contains("決めること"))
        #expect(text.contains("■ 終わったセッション"))
    }

    @Test("一覧は 6 件まで。残りは件数だけにして、縦に伸ばさない")
    func capsTheLists() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let tasks = (1...9).map { index in
            #"{"id": "\#(index)", "subject": "仕事\#(index)", "status": "\#(index <= 2 ? "completed" : "pending")"}"#
        }.joined(separator: ",")
        let files = (1...8).map { index in
            #"{"path": "/r/f\#(index).swift", "display": "f\#(index).swift", "added": \#(index), "deleted": 0, "isThisTurn": \#(index == 1)}"#
        }.joined(separator: ",")
        let json = """
        {"format": "yokome-window-1", "sessionId": "a", "cwd": "/r", "termProgram": "FinderAI",
         "changedAt": \((now.timeIntervalSince1970 - 60) * 1000),
         "live": {"phase": "idle", "tasks": [\(tasks)]}, "files": [\(files)]}
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("a.json"))
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/r")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)
        let text = controller.renderedTextForTesting
        // まだの 7 件のうち 6 件、残り 1 件は数だけ。済んだ 2 件は数だけ。
        #expect(text.contains("タスク  2/9"))
        #expect(text.contains("仕事8") && !text.contains("仕事9"))
        #expect(text.contains("ほか 1 件"))
        #expect(text.contains("ほかに済み 2 件"))
        // 直近で変えたものが先、次に変えた行の多い順。
        #expect(text.contains("変えたファイル  8"))
        #expect(text.contains("f1.swift") && text.contains("f8.swift") && text.contains("f4.swift"))
        #expect(!text.contains("f3.swift") && !text.contains("f2.swift"))
        #expect(text.contains("ほか 2 件"))
    }

    @Test("その場で上書きされても、読めない間は前の写しを出し続ける")
    func keepsTheLastGoodCopy() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", to: dir)
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        try Data("{\"format\": \"yokome".utf8).write(to: dir.appendingPathComponent("a.json"))
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("Aの目的"))
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの新しい目的", to: dir)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("Aの新しい目的"))
    }

    @Test("時間切れのあとで届いていたら「届きませんでした」を消す。別のセッションで押せば前の頼みを引っ込める")
    func lateArrivalAndAnotherSession() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", to: dir)
        try write(id: "b", cwd: "/repo/b", tmux: nil, goal: "Bの目的", minutesAgo: 2, to: dir)
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)

        controller.clickSummaryForTesting()
        controller.expirePendingSummaryForTesting()
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("要約の切り替えが届きませんでした"))
        // 引っ込める前に yokome が読んでいた。写しに出たら、注意は外れなので消す。
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", isSummaryOn: false, to: dir)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(!controller.renderedTextForTesting.contains("要約の切り替えが届きませんでした"))
        #expect(controller.summaryCheckboxForTesting.isOn == false)

        // a で押して、届く前に b に替えて押す。a の頼みは置いたままにしない。
        controller.clickSummaryForTesting()
        #expect(FileManager.default.fileExists(atPath: requestURL("a", sessions: dir).path))
        focus.focus = YokomeFocus(directoryPath: "/repo/b")
        controller.renderForTesting(now: now)
        controller.clickSummaryForTesting()
        #expect(!FileManager.default.fileExists(atPath: requestURL("a", sessions: dir).path))
        #expect(FileManager.default.fileExists(atPath: requestURL("b", sessions: dir).path))
    }

    @Test("同じフォルダでも、Terminal.app の会話をタブの分として出さない")
    func otherTerminalIsNotTheTab() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "t", cwd: "/repo/a", tmux: nil, goal: "Terminalの目的", term: "Apple_Terminal", to: dir)
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a", tmuxSessionName: "finderai-claude-aaa")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)
        let text = controller.renderedTextForTesting
        #expect(text.contains("このタブ（a）の横目はまだありません"))
        #expect(text.contains("/reload-plugins"))
        #expect(!text.contains("Terminalの目的"))
        // 上の一覧からは選べる。
        #expect(controller.popupTitlesForTesting.contains("a — 1分前"))
    }

    @Test("自動で出すのは、選んでいるタブに新しい写しが来たときだけ")
    func autoShowRules() {
        let fresh = YokomeSnapshot(sessionID: "s", cwd: "/r", changedAt: now.addingTimeInterval(-60))
        let stale = YokomeSnapshot(sessionID: "s", cwd: "/r", changedAt: now.addingTimeInterval(-3600))
        let ended = YokomeSnapshot(sessionID: "s", cwd: "/r", isEnded: true, changedAt: now)
        let focus = YokomeFocus(directoryPath: "/r")
        func decide(
            _ situation: YokomeWindowRenderer.Situation,
            focus: YokomeFocus? = focus,
            active: Bool = true,
            shown: Bool = false,
            closed: Bool = false,
            enabled: Bool = true
        ) -> Bool {
            YokomeWindowController.shouldAutoShow(
                situation, focus: focus, now: now, isAppActive: active,
                isShown: shown, closedByUser: closed, isEnabled: enabled
            )
        }
        #expect(decide(.snapshot(fresh, isPinned: false)))
        #expect(!decide(.snapshot(stale, isPinned: false)))
        #expect(!decide(.snapshot(ended, isPinned: false)))
        #expect(!decide(.snapshot(fresh, isPinned: true)))
        #expect(!decide(.snapshot(fresh, isPinned: false), focus: nil))
        #expect(!decide(.snapshot(fresh, isPinned: false), active: false))
        #expect(!decide(.snapshot(fresh, isPinned: false), shown: true))
        #expect(!decide(.snapshot(fresh, isPinned: false), closed: true))
        #expect(!decide(.snapshot(fresh, isPinned: false), enabled: false))
        #expect(!decide(.noFileForTab(folderName: "r")))
    }

    @Test("窓の右の外側に同じ高さで貼り付く。入らなければ窓を左へ寄せ、足りなければ狭める")
    func attachedLayout() {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 949)
        // 入る: 窓はそのまま。
        let fits = YokomeWindowController.attachedLayout(
            parent: NSRect(x: 100, y: 120, width: 900, height: 700), screen: screen,
            width: 340, parentFloorWidth: 600, makeRoom: true
        )
        #expect(fits.parent == NSRect(x: 100, y: 120, width: 900, height: 700))
        #expect(fits.side == NSRect(x: 1000, y: 120, width: 340, height: 700))

        // 内蔵画面で 1180 幅の窓: 左へ 116 寄せ、残り 8 を狭める。
        let laptop = YokomeWindowController.attachedLayout(
            parent: NSRect(x: 116, y: 134, width: 1180, height: 792), screen: screen,
            width: 340, parentFloorWidth: 600, makeRoom: true
        )
        #expect(laptop.parent == NSRect(x: 0, y: 134, width: 1172, height: 792))
        #expect(laptop.side == NSRect(x: 1172, y: 134, width: 340, height: 792))

        // 狭める下限まで来ても足りない: 小窓は画面の右端に収め、窓に少し重なる。
        let tight = YokomeWindowController.attachedLayout(
            parent: NSRect(x: 0, y: 0, width: 800, height: 500),
            screen: NSRect(x: 0, y: 0, width: 900, height: 600),
            width: 340, parentFloorWidth: 600, makeRoom: true
        )
        #expect(tight.parent.width == 600)
        #expect(tight.side.minX == 560)

        // 場所を作らない（窓の大きさを使う人が変えたあと）: 窓は動かさない。
        let keep = YokomeWindowController.attachedLayout(
            parent: NSRect(x: 116, y: 134, width: 1180, height: 792), screen: screen,
            width: 340, parentFloorWidth: 600, makeRoom: false
        )
        #expect(keep.parent == NSRect(x: 116, y: 134, width: 1180, height: 792))
        #expect(keep.side.minX == 1172)
    }

    @Test("貼り付くと窓の子になり、外すと借りた場所を返す。手前の窓が替われば付け替わる")
    func attachesAndGivesBack() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let focus = FocusBox()
        let controller = makeController(directory: dir, focus: focus)
        controller.screenFrameProvider = { _ in NSRect(x: 0, y: 0, width: 1512, height: 949) }

        func makeParent(_ frame: NSRect) -> NSWindow {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.setFrame(frame, display: false)
            return window
        }
        let first = makeParent(NSRect(x: 116, y: 134, width: 1180, height: 792))
        let second = makeParent(NSRect(x: 50, y: 100, width: 800, height: 600))

        controller.attach(to: first)
        #expect(controller.parentWindowForTesting === first)
        #expect(first.frame == NSRect(x: 0, y: 134, width: 1172, height: 792))
        #expect(controller.window?.frame == NSRect(x: 1172, y: 134, width: 340, height: 792))

        // 別の窓へ付け替えると、前の窓は元の場所と大きさに戻る。
        controller.attach(to: second)
        #expect(controller.parentWindowForTesting === second)
        #expect(first.frame == NSRect(x: 116, y: 134, width: 1180, height: 792))
        #expect(second.frame == NSRect(x: 50, y: 100, width: 800, height: 600))
        #expect(controller.window?.frame == NSRect(x: 850, y: 100, width: 340, height: 600))

        // 窓を広げると、小窓は付いていく（場所を作り直して狭め返しはしない）。
        second.setFrame(NSRect(x: 50, y: 100, width: 900, height: 650), display: false)
        #expect(controller.window?.frame == NSRect(x: 950, y: 100, width: 340, height: 650))

        // 明暗は貼り付いている窓に合わせる（システムと違っても）。
        second.appearance = NSAppearance(named: .darkAqua)
        #expect(controller.window?.appearance?.name == .darkAqua)
        second.appearance = NSAppearance(named: .aqua)
        #expect(controller.window?.appearance?.name == .aqua)

        // 使う人が動かした窓は、外しても戻さない。
        controller.attach(to: first)
        first.setFrame(NSRect(x: 10, y: 134, width: 1000, height: 792), display: false)
        controller.detachFromParent()
        #expect(controller.parentWindowForTesting == nil)
        #expect(first.frame == NSRect(x: 10, y: 134, width: 1000, height: 792))
    }

    // MARK: - モデルの要約のオン・オフ

    private func requestURL(_ id: String, sessions dir: URL) -> URL {
        dir.deletingLastPathComponent().appendingPathComponent("requests/\(id).json")
    }

    @Test("要約のチェックを外すと頼みを書き、yokome が写しに出すまでチェックは先に外れて見える")
    func summarySwitchWritesARequest() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", to: dir)
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.summaryCheckboxForTesting == (isEnabled: true, isOn: true))

        controller.clickSummaryForTesting()
        let request = requestURL("a", sessions: dir)
        let written = try String(contentsOf: request, encoding: .utf8)
        #expect(written.replacingOccurrences(of: " ", with: "") == #"{"isModelSummaryOn":false}"#)
        // まだ写しは「オン」のまま。チェックは頼んだ方を見せる。
        controller.renderForTesting(now: now)
        #expect(controller.summaryCheckboxForTesting.isOn == false)

        // yokome が読んで消し、写しを書き直した。
        try FileManager.default.removeItem(at: request)
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", isSummaryOn: false, to: dir)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.summaryCheckboxForTesting == (isEnabled: true, isOn: false))
        #expect(controller.renderedTextForTesting.contains("モデルの要約は止めてある（上の「要約」で戻せる）"))
        #expect(!controller.renderedTextForTesting.contains("Aの目的"))

        // 戻す。
        controller.clickSummaryForTesting()
        let again = try String(contentsOf: request, encoding: .utf8)
        #expect(again.replacingOccurrences(of: " ", with: "") == #"{"isModelSummaryOn":true}"#)
    }

    @Test("待っても届かなければ、頼みを引っ込めてチェックを戻し、そう言う")
    func summarySwitchGivesUp() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", to: dir)
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)

        controller.clickSummaryForTesting()
        let request = requestURL("a", sessions: dir)
        #expect(FileManager.default.fileExists(atPath: request.path))

        controller.expirePendingSummaryForTesting()
        controller.renderForTesting(now: now)
        #expect(!FileManager.default.fileExists(atPath: request.path))
        #expect(controller.summaryCheckboxForTesting == (isEnabled: true, isOn: true))
        #expect(controller.renderedTextForTesting.contains("要約の切り替えが届きませんでした"))
    }

    @Test("終わったセッションと、頼みを読まない古い yokome では切り替えない")
    func summarySwitchIsOffWhereItCannotLand() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a")
        let controller = makeController(directory: dir, focus: focus)

        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", isEnded: true, to: dir)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.summaryCheckboxForTesting.isEnabled == false)
        // 終わったセッションには、差分の説明の打ち方も添えない。
        #expect(!controller.renderedTextForTesting.contains("差分の説明は"))

        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", accepts: false, to: dir)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.summaryCheckboxForTesting.isEnabled == false)

        controller.clickSummaryForTesting()
        #expect(!FileManager.default.fileExists(atPath: requestURL("a", sessions: dir).path))

        // Claude のタブの写しが無いときも押せない。
        focus.focus = YokomeFocus(directoryPath: "/repo/zzz")
        controller.renderForTesting(now: now)
        #expect(controller.summaryCheckboxForTesting.isEnabled == false)
    }

    @Test("差分の説明の案内は、yokome の設定 diffSkill の名前で出す")
    func diffSkillHintUsesTheSetting() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try write(id: "a", cwd: "/repo/a", tmux: nil, goal: "Aの目的", diffSkill: "team:review-diff", to: dir)
        let focus = FocusBox()
        focus.focus = YokomeFocus(directoryPath: "/repo/a")
        let controller = makeController(directory: dir, focus: focus)
        controller.reload()
        controller.renderForTesting(now: now)
        #expect(controller.renderedTextForTesting.contains("差分の説明は、会話で /team:review-diff"))
    }
}
