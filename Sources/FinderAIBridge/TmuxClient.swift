import FinderAICore
import Foundation

public struct TmuxResult: Equatable, Sendable {
    public var status: Int32
    public var output: String

    public init(status: Int32, output: String) {
        self.status = status
        self.output = output
    }
}

public protocol TmuxRunning {
    /// 起動できなければnil。
    func run(_ arguments: [String], input: String?) -> TmuxResult?
}

/// tmuxをそのまま呼ぶ。FinderAI本体と同じ、既定のサーバーを相手にする。
public struct ProcessTmuxRunner: TmuxRunning {
    private let executable: URL
    private let prefix: [String]

    public init(executable: URL, prefix: [String] = []) {
        self.executable = executable
        self.prefix = prefix
    }

    public func run(_ arguments: [String], input: String?) -> TmuxResult? {
        let process = Process()
        process.executableURL = executable
        process.arguments = prefix + arguments
        // 呼んだAIが別のtmuxの中に居ても、FinderAIのサーバーへ聞く。
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "TMUX")
        environment.removeValue(forKey: "TMUX_PANE")
        // ロケールが無いと、tmuxは日本語を`_`に置き換えて返す。
        if environment["LANG"] == nil, environment["LC_ALL"] == nil, environment["LC_CTYPE"] == nil {
            environment["LANG"] = "en_US.UTF-8"
        }
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice
        // `waitUntilExit`は、終わっているプロセスでも毎回60ミリ秒ほど待つ（実測）。
        // 窓の一覧はセッションの数だけ呼ぶので、終了の知らせで待つ。
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        if let stdin, let input {
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        return TmuxResult(
            status: process.terminationStatus,
            output: String(decoding: data, as: UTF8.self)
        )
    }
}

/// セッション1本への読み書き。名前は必ず完全一致（`=`）で指す。素の`-t`は
/// 前方一致で、似た名前の別のセッションに届く。
struct TmuxPane {
    let runner: any TmuxRunning
    let session: String

    private var target: String { "=\(session):" }

    /// カーソルの場所と画面を1回の呼び出しで取る。分けて取ると、あいだに画面が
    /// 動いたとき、別々の瞬間を突き合わせてしまう。
    func snapshot() -> TmuxPaneSnapshot? {
        guard let result = runner.run(
            ["display-message", "-p", "-t", target, TmuxPaneSnapshot.format,
             ";", "capture-pane", "-p", "-t", target],
            input: nil
        ), result.status == 0 else { return nil }
        let parts = result.output.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        return TmuxPaneSnapshot.parse(status: String(parts[0]), screen: String(parts[1]))
    }

    /// 見えている画面と、その上に残っている`history`行。
    func text(history: Int) -> String? {
        guard let result = runner.run(
            ["capture-pane", "-p", "-J", "-S", "-\(history)", "-t", target], input: nil
        ), result.status == 0 else { return nil }
        return result.output
    }

    /// 貼り付けとして渡す（`-p`）。改行が打鍵のEnterにならない。
    /// 文は標準入力から渡す。引数にすると、ほかのプロセスの一覧に出てしまう。
    func paste(_ text: String) -> Bool {
        let buffer = "finderai-\(UUID().uuidString)"
        guard runner.run(["load-buffer", "-b", buffer, "-"], input: text)?.status == 0 else {
            return false
        }
        return runner.run(
            ["paste-buffer", "-p", "-r", "-d", "-b", buffer, "-t", target], input: nil
        )?.status == 0
    }

    func pressEnter() -> Bool {
        runner.run(["send-keys", "-t", target, "Enter"], input: nil)?.status == 0
    }
}
