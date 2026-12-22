import Foundation

/// tmuxのペイン1枚の様子。画面の文字と、カーソルの場所。
public struct TmuxPaneSnapshot: Equatable, Sendable {
    /// 前面で動いているコマンドの名前。
    public var command: String
    public var cursorX: Int
    public var cursorY: Int
    public var isCursorVisible: Bool
    /// コピーモード（人が巻き戻して読んでいる）か。
    public var isInMode: Bool
    public var isAlternateScreen: Bool
    /// 見えている画面の行。上から。
    public var lines: [String]

    public init(
        command: String,
        cursorX: Int,
        cursorY: Int,
        isCursorVisible: Bool = true,
        isInMode: Bool = false,
        isAlternateScreen: Bool = false,
        lines: [String]
    ) {
        self.command = command
        self.cursorX = cursorX
        self.cursorY = cursorY
        self.isCursorVisible = isCursorVisible
        self.isInMode = isInMode
        self.isAlternateScreen = isAlternateScreen
        self.lines = lines
    }

    /// `display-message -p`に渡す書式。`parse`と対。
    public static let format = [
        "#{cursor_x}", "#{cursor_y}", "#{cursor_flag}",
        "#{pane_in_mode}", "#{alternate_on}", "#{pane_current_command}"
    ].joined(separator: "\t")

    public static func parse(status: String, screen: String) -> TmuxPaneSnapshot? {
        let fields = status
            .trimmingCharacters(in: .newlines)
            .split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false)
        guard fields.count == 6, let x = Int(fields[0]), let y = Int(fields[1]) else { return nil }
        return TmuxPaneSnapshot(
            command: String(fields[5]),
            cursorX: x,
            cursorY: y,
            isCursorVisible: fields[2] != "0",
            isInMode: fields[3] != "0" && !fields[3].isEmpty,
            isAlternateScreen: fields[4] == "1",
            lines: screen.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        )
    }

    var cursorLine: String {
        lines.indices.contains(cursorY) ? lines[cursorY] : ""
    }

    /// 画面の頭からカーソルまで。空白と改行は落とす——画面の幅で折り返した文と、
    /// 送った文を比べるため。
    var condensedTextUpToCursor: String {
        let above = lines.prefix(max(0, cursorY)).joined()
        return TerminalInstruction.condensed(above + TerminalText.prefix(of: cursorLine, columns: cursorX))
    }
}

/// 端末の桁の数え方。tmuxのカーソル位置は桁で返るので、全角を2として数える。
enum TerminalText {
    static func prefix(of line: String, columns: Int) -> String {
        var used = 0
        var result = ""
        for character in line {
            let width = columnWidth(of: character)
            guard used + width <= columns else { break }
            used += width
            result.append(character)
        }
        return result
    }

    static func columnWidth(of character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 0 }
        if character.unicodeScalars.contains(where: { $0.value == 0xFE0F }) { return 2 }
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF,
             0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x1F300...0x1F64F, 0x1F680...0x1F6FF, 0x1F900...0x1F9FF, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }
}

/// 端末へ指示を送ってよいかの判定と、送る文の形。
///
/// 端末に文字を送ると、そのとき画面が待っているものに渡る。許可を求める画面で
/// Enterを送れば、人の代わりに「はい」と答えてしまう。書きかけの入力欄に貼れば、
/// 人の書きかけごと送ってしまう。そこで「空の入力欄で待っている」と画面から
/// 読み取れたときだけ送り、読み取れなければ送らない。
public enum TerminalInstruction {
    /// 誰が受け取るか。
    public enum Receiver: Equatable, Sendable {
        case ai
        case shell
        /// シェルの中で別の何かが動いている。名前はそのコマンド。
        case otherProgram(String)
        /// サーバーへのssh。
        case remote
    }

    public enum Readiness: Equatable, Sendable {
        case ready
        /// AIが動いている。入力欄は空いているので、送れば順番待ちに入る。
        case working
        /// 許可・質問・設定などの画面で、人の答えを待っている。
        case awaitingAnswer
        /// 入力欄に書きかけがある。
        case drafting
        /// 人が画面を巻き戻して読んでいる。
        case scrolledBack
        case busy(String)
        case remote
        /// 入力待ちかどうかを画面から読み取れない。
        case unknown

        public var acceptsInstruction: Bool {
            self == .ready || self == .working
        }

        public var label: String {
            switch self {
            case .ready: "入力待ち"
            case .working: "動作中"
            case .awaitingAnswer: "人の答え待ち"
            case .drafting: "入力欄に書きかけあり"
            case .scrolledBack: "画面を巻き戻し中"
            case let .busy(command): "\(command)を実行中"
            case .remote: "サーバーへのssh"
            case .unknown: "様子を読み取れない"
            }
        }
    }

    private static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh"]
    private static let aiCommands: Set<String> = ["claude", "codex", "agy"]
    /// 入力欄の頭の印。claudeは❯、codexは›、agyは>（claude 2.1.355・
    /// codex 0.179.0・agy 1.6.2で確認）。
    private static let inputMarks: Set<Character> = ["❯", "›", ">"]
    private static let promptEnds: Set<Character> = ["%", "$", "#", ">", "❯", "➜", "»", "✗", "λ"]

    public static func receiver(kind: TerminalSessionKind, command: String) -> Receiver {
        switch kind {
        case .claude, .codex, .agy:
            return .ai
        case .ssh:
            return .remote
        case .shell:
            // ログインシェルは「-zsh」と名乗る。
            let name = command.hasPrefix("-") ? String(command.dropFirst()) : command
            if shells.contains(name) { return .shell }
            // シェルの中で人が起こしたAI。claudeは版の番号（2.1.355）を名乗ることがある。
            if aiCommands.contains(name) || name.wholeMatch(of: /\d+\.\d+\.\d+/) != nil { return .ai }
            return .otherProgram(name)
        }
    }

    public static func readiness(of pane: TmuxPaneSnapshot, kind: TerminalSessionKind) -> Readiness {
        if pane.isInMode { return .scrolledBack }
        switch receiver(kind: kind, command: pane.command) {
        case .remote:
            return .remote
        case let .otherProgram(name):
            return .busy(name)
        case .ai:
            return aiReadiness(of: pane)
        case .shell:
            return shellReadiness(of: pane)
        }
    }

    private static func aiReadiness(of pane: TmuxPaneSnapshot) -> Readiness {
        // 選ばせる画面ではカーソルを隠す（claude・agyで確認）。
        guard pane.isCursorVisible else { return .awaitingAnswer }
        // 番号の付いた選択肢の上に居る。
        if pane.cursorLine.prefixMatch(of: /\s*[❯›>]\s*\d+\.\s/) != nil { return .awaitingAnswer }
        let isInputBox = pane.cursorLine.first.map(inputMarks.contains) == true
        // 印の次の桁に居れば空。薄い字の案内や次の一言の候補が出ていても、
        // カーソルは動かない。
        if isInputBox, pane.cursorX == 2 {
            return isWorking(pane) ? .working : .ready
        }
        // 折り返した書きかけでは、カーソルは印の行より下に居る。
        let above = pane.lines.prefix(pane.cursorY + 1).reversed()
            .prefix { !isRule($0) }
        if above.contains(where: { $0.first.map(inputMarks.contains) == true }) {
            return .drafting
        }
        return .unknown
    }

    /// 動いているあいだだけ、入力欄の下か上に「esc to interrupt」（agyは
    /// 「esc to cancel」）が出る。会話の本文にも同じ語は出うるので、カーソルの
    /// 近くだけを見る。選ばせる画面の「esc to cancel」は、ここへ来る前に
    /// カーソルの有無で分かれている。
    private static func isWorking(_ pane: TmuxPaneSnapshot) -> Bool {
        let near = max(0, pane.cursorY - 8)..<min(pane.lines.count, pane.cursorY + 6)
        return pane.lines[near].contains {
            $0.firstMatch(of: /esc to (interrupt|cancel)/.ignoresCase()) != nil
        }
    }

    private static func isRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= 8 && trimmed.allSatisfy { $0 == "─" || $0 == "━" }
    }

    private static func shellReadiness(of pane: TmuxPaneSnapshot) -> Readiness {
        guard !pane.isAlternateScreen else { return .unknown }
        let typed = TerminalText.prefix(of: pane.cursorLine, columns: pane.cursorX)
            .trimmingCharacters(in: .whitespaces)
        guard let last = typed.last else { return .unknown }
        if isContinuationPrompt(typed) { return .drafting }
        return promptEnds.contains(last) ? .ready : .drafting
    }

    /// `quote>`や`for heredoc>`は、前の行の続きを待っている（zshの`PS2`）。
    /// bashは`>`だけ。
    private static func isContinuationPrompt(_ typed: String) -> Bool {
        guard typed.last == ">" else { return false }
        return typed.dropLast().split(separator: " ").allSatisfy { continuations.contains(String($0)) }
    }

    /// zshの`%_`が名乗る、書きかけの構文の名前（zshmisc「PROMPT EXPANSION」）。
    private static let continuations: Set<String> = [
        "quote", "dquote", "bquote", "dollarquote", "heredoc", "heredocd", "cmdsubst", "mathsubst",
        "braceparam", "subsh", "cursh", "array", "math", "pipe", "errpipe", "cmdand", "cmdor",
        "for", "while", "until", "repeat", "select", "case", "if", "then", "else", "elif",
        "elif-then", "function", "foreach", "always", "cond"
    ]

    // MARK: - 送る文

    public enum TextProblem: Error, Equatable, Sendable {
        case empty
        case tooLong(limit: Int)
        /// シェルへは1行だけ。改行のたびに実行されるので、確かめてから送れない。
        case multipleLinesToShell
    }

    public static let characterLimit = 8000

    /// 制御文字を落とす。ESCを残すと、貼り付けの終わりの印を文の中に作れて、
    /// 残りが打鍵として扱われる。
    public static func prepared(_ text: String, for receiver: Receiver) throws(TextProblem) -> String {
        let unified = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let cleaned = String(String.UnicodeScalarView(unified.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw .empty }
        guard cleaned.count <= characterLimit else { throw .tooLong(limit: characterLimit) }
        if receiver == .shell, cleaned.contains("\n") { throw .multipleLinesToShell }
        return cleaned
    }

    /// AIへ送る文の頭に、人が打ったものではないと書く。受け取ったAIには
    /// 人の発言と見分けが付かず、人が許したことだと受け取られてしまうため。
    public static func addressed(_ text: String, sender: String) -> String {
        "[FinderAI経由・\(sender)からの指示。人が直接打ったものではありません]\n\(text)"
    }

    /// 貼った文が、入力欄のカーソルの手前に出ているか。長い文は1行の札に畳まれる。
    ///
    /// 貼るあいだに質問の画面へ変わると、文は「その他」の答えとして入る。そこで
    /// Enterを押せば人の代わりに答えてしまうので、入力欄に居ることも確かめる。
    public static func isPasted(
        _ text: String,
        in pane: TmuxPaneSnapshot,
        kind: TerminalSessionKind
    ) -> Bool {
        guard readiness(of: pane, kind: kind) == .drafting else { return false }
        let shown = pane.condensedTextUpToCursor
        if shown.hasSuffix(String(condensed(text).suffix(24))) { return true }
        return shown.firstMatch(of: /\[Pasted(?:text|Content)[^\]]*\]$/.ignoresCase()) != nil
    }

    static func condensed(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace })
    }
}
