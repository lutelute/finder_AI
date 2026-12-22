import Foundation
@testable import FinderAICore
import Testing

/// 画面の見本は、幅44桁のtmuxで実際に出たもの（claude 2.1.355・codex 0.179.0・
/// agy 1.6.2）から、判定に要る行だけを残した。
@Suite("Sending instructions to a terminal")
struct TerminalInstructionTests {
    private static let rule = String(repeating: "─", count: 44)

    private func pane(
        _ lines: [String],
        x: Int,
        y: Int,
        command: String = "claude",
        cursor: Bool = true,
        inMode: Bool = false,
        alternate: Bool = true
    ) -> TmuxPaneSnapshot {
        TmuxPaneSnapshot(
            command: command, cursorX: x, cursorY: y, isCursorVisible: cursor,
            isInMode: inMode, isAlternateScreen: alternate, lines: lines
        )
    }

    @Test("an empty input box is ready even while a suggestion is shown in it", arguments: [
        "❯ Try \"create a util logging.py that…\"", "❯ ファイルができたか確認して",
        "› Ask Codex to do anything", ">"
    ])
    func emptyInputBox(line: String) {
        let screen = pane(["会話", Self.rule, line, Self.rule], x: 2, y: 2)
        #expect(TerminalInstruction.readiness(of: screen, kind: .claude) == .ready)
    }

    @Test("a running AI is working, and still accepts an instruction", arguments: [
        "  ⏸ manual mode on · esc to interrupt", "esc to cancel     auto · Gemini Neon"
    ])
    func working(footer: String) {
        let screen = pane([Self.rule, "❯ ", Self.rule, footer], x: 2, y: 1)
        #expect(TerminalInstruction.readiness(of: screen, kind: .claude) == .working)
        #expect(TerminalInstruction.Readiness.working.acceptsInstruction)
    }

    @Test("a conversation that mentions the interrupt hint far above is not working")
    func interruptHintInConversation() {
        let screen = pane(
            ["esc to interrupt と出ます"] + Array(repeating: "", count: 12) + [Self.rule, "❯ ", Self.rule],
            x: 2, y: 14
        )
        #expect(TerminalInstruction.readiness(of: screen, kind: .claude) == .ready)
    }

    @Test("a permission dialog never accepts: Enter there would answer for the person")
    func permissionDialog() {
        let screen = pane(
            [Self.rule, " Do you want to proceed?", " ❯ 1. Yes", "   2. No", " tab to amend · esc to cancel"],
            x: 1, y: 2, cursor: false
        )
        #expect(TerminalInstruction.readiness(of: screen, kind: .claude) == .awaitingAnswer)
        #expect(!TerminalInstruction.Readiness.awaitingAnswer.acceptsInstruction)
    }

    @Test("a question with the cursor in its free-text answer never accepts")
    func questionFreeText() {
        let screen = pane([Self.rule, "  色は？", "    1. 赤", "  ❯ 3. 割り込み"], x: 15, y: 3)
        #expect(TerminalInstruction.readiness(of: screen, kind: .claude) == .awaitingAnswer)
        // 貼るあいだに質問へ変わっても、「出た」とは見なさずEnterを押さない。
        #expect(!TerminalInstruction.isPasted("割り込み", in: screen, kind: .claude))
    }

    @Test("a half-written input is left alone, also when it wraps")
    func drafting() {
        let one = pane([Self.rule, "❯ 書きかけ", Self.rule], x: 10, y: 1)
        #expect(TerminalInstruction.readiness(of: one, kind: .claude) == .drafting)
        let wrapped = pane([Self.rule, "› 長い書きかけの", "  続き", Self.rule], x: 6, y: 2)
        #expect(TerminalInstruction.readiness(of: wrapped, kind: .codex) == .drafting)
    }

    @Test("an unrecognised screen and a scrolled-back pane are not guessed at")
    func unknownAndScrolled() {
        let screen = pane(["Loading"], x: 7, y: 0)
        #expect(TerminalInstruction.readiness(of: screen, kind: .claude) == .unknown)
        let scrolled = pane([Self.rule, "❯ "], x: 2, y: 1, inMode: true)
        #expect(TerminalInstruction.readiness(of: scrolled, kind: .claude) == .scrolledBack)
    }

    @Test("a shell accepts only at an empty prompt")
    func shellPrompt() {
        func state(_ line: String, x: Int, command: String = "zsh") -> TerminalInstruction.Readiness {
            TerminalInstruction.readiness(
                of: pane([line], x: x, y: 0, command: command, alternate: false), kind: .shell
            )
        }
        // 右側に時刻を出すプロンプト。カーソルより右は見ない。
        #expect(state("~/work >                20:26:31", x: 9) == .ready)
        #expect(state("資料 % ", x: 7) == .ready)
        #expect(state("資料 % ls", x: 9) == .drafting)
        #expect(state("work > ", x: 7) == .ready)
        #expect(state("quote> ", x: 7) == .drafting)
        #expect(state("for heredoc> ", x: 13) == .drafting)
        #expect(state("> ", x: 2) == .drafting)
        #expect(state("", x: 0, command: "sleep") == .busy("sleep"))
        #expect(state("", x: 0, command: "-zsh") == .unknown)
    }

    @Test("the receiver is what runs in the pane, not what the tab was opened as")
    func receivers() {
        #expect(TerminalInstruction.receiver(kind: .shell, command: "codex") == .ai)
        #expect(TerminalInstruction.receiver(kind: .shell, command: "2.1.355") == .ai)
        #expect(TerminalInstruction.receiver(kind: .shell, command: "vim") == .otherProgram("vim"))
        #expect(TerminalInstruction.receiver(kind: .claude, command: "bash") == .ai)
        #expect(TerminalInstruction.receiver(kind: .ssh, command: "ssh") == .remote)
    }

    @Test("pasted text is recognised across wrapping, and when it is folded into a label")
    func pasted() {
        let text = "これは貼り付けの試験です。長い一行が折り返したときに\n二行目です。"
        let shown = pane(
            [Self.rule, "❯ これは貼り付けの試験です。長い一行が折", "  り返したときに", "  二行目です。"],
            x: 14, y: 3
        )
        #expect(TerminalInstruction.isPasted(text, in: shown, kind: .claude))
        #expect(!TerminalInstruction.isPasted("別の文です", in: shown, kind: .claude))
        let folded = pane([Self.rule, "❯ [Pasted text #1 +29 lines]"], x: 28, y: 1)
        #expect(TerminalInstruction.isPasted("長い文", in: folded, kind: .claude))
    }

    @Test("control characters are stripped so text cannot end the paste early")
    func controlCharacters() throws {
        #expect(try TerminalInstruction.prepared("a\u{1B}[201~\u{03}b\r\nc", for: .ai) == "a[201~b\nc")
    }

    @Test("empty, oversized and multi-line shell text is refused")
    func refusedText() {
        #expect(throws: TerminalInstruction.TextProblem.empty) {
            try TerminalInstruction.prepared(" \n", for: .ai)
        }
        #expect(throws: TerminalInstruction.TextProblem.multipleLinesToShell) {
            try TerminalInstruction.prepared("ls\nrm x", for: .shell)
        }
        #expect(throws: TerminalInstruction.TextProblem.tooLong(limit: 8000)) {
            try TerminalInstruction.prepared(String(repeating: "あ", count: 8001), for: .ai)
        }
    }

    @Test("the pane status line parses back, and garbage does not")
    func parsing() {
        let parsed = TmuxPaneSnapshot.parse(status: "2\t1\t0\t\t1\tclaude\n", screen: "a\nb\n")
        #expect(parsed?.cursorX == 2)
        #expect(parsed?.isCursorVisible == false)
        #expect(parsed?.isInMode == false)
        #expect(parsed?.isAlternateScreen == true)
        #expect(parsed?.lines.prefix(2) == ["a", "b"])
        #expect(TmuxPaneSnapshot.parse(status: "can't find pane", screen: "") == nil)
    }
}

@Suite("Live state file")
struct LiveStateTests {
    private func makeState() -> FinderAILiveState {
        FinderAILiveState(
            processID: 42, appVersion: "1.46.0", allowsSessionControl: true,
            windows: [
                .init(number: 3, folder: "/tmp/資料", isFrontmost: true, selection: ["/tmp/資料/a b.txt"],
                      shownSessionID: "finderai-claude-1", folderSessionIDs: ["finderai-shell-1", "finderai-claude-1"])
            ],
            sessions: [.init(id: "finderai-claude-1", kind: .claude, folder: "/tmp/資料", tmuxSession: "finderai-claude-1")]
        )
    }

    @Test("it round-trips, is private to the user, and leaves no temporary file")
    func roundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("finderai-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("state.json")
        try FinderAILiveStateStore.write(makeState(), to: file)
        try FinderAILiveStateStore.write(makeState(), to: file)
        #expect(FinderAILiveStateStore.read(from: file) == makeState())
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["state.json"])
        FinderAILiveStateStore.remove(at: file)
        #expect(FinderAILiveStateStore.read(from: file) == nil)
    }

    @Test("a file of another format is not read")
    func otherFormat() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var state = makeState()
        state.format = "finderai-state-99"
        try FinderAILiveStateStore.write(state, to: file)
        #expect(FinderAILiveStateStore.read(from: file) == nil)
    }

    @Test("the session on screen leads a window's linked sessions, without repeats")
    func linkedSessions() {
        #expect(makeState().windows[0].linkedSessionIDs == ["finderai-claude-1", "finderai-shell-1"])
        #expect(makeState().windows(linkedTo: "finderai-shell-1").map(\.number) == [3])
    }
}
