import Darwin
import Foundation
@preconcurrency import SwiftTerm
import Testing

@Test func ptyStartsDirectlyInHostileDirectoryWithoutShellInterpolation() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("finder-ai-pty-\(UUID().uuidString)", isDirectory: true)
    let hostileName = "- 日本語 quote'\" $(touch finder-ai-pwned) line\nbreak"
    let directory = root.appendingPathComponent(hostileName, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    // 答えは端末ではなくファイルに書かせる。すぐ終わる子の出力は、親の読み始めが
    // 1秒ほど遅れるとmacOSが捨てるので、混んだCIでは届かないことがある。
    let answer = root.appendingPathComponent("answer")
    let capture = PTYCapture()
    let process = LocalProcess(delegate: capture, dispatchQueue: capture.callbackQueue)
    let result = await withCheckedContinuation { continuation in
        capture.begin(continuation)
        capture.start(
            process,
            executable: "/bin/sh",
            args: ["-c", "exec /bin/pwd > \"$ANSWER\""],
            environment: ["ANSWER=\(answer.path)"],
            currentDirectory: directory.path
        )
    }

    let output = try String(contentsOf: answer, encoding: .utf8).dropLast()
    let canonicalDirectory = directory.path.withCString { pathPointer -> String in
        guard let resolved = realpath(pathPointer, nil) else { return directory.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
    #expect(String(output) == canonicalDirectory)
    #expect(result.exitCode == 0)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("finder-ai-pwned").path))
}

@Test func ptyAcceptsInputResizeAndContinuesWhileHostIsIdle() async throws {
    let capture = PTYCapture()
    let process = LocalProcess(delegate: capture, dispatchQueue: capture.callbackQueue)
    let result = await withCheckedContinuation { continuation in
        capture.begin(continuation)
        capture.start(
            process,
            executable: "/bin/zsh",
            args: ["-f"],
            environment: ["TERM=xterm-256color"],
            currentDirectory: "/tmp"
        )

        var resized = winsize(
            ws_row: 42,
            ws_col: 123,
            ws_xpixel: 1230,
            ws_ypixel: 840
        )
        #expect(PseudoTerminalHelpers.setWinSize(
            masterPtyDescriptor: process.childfd,
            windowSize: &resized
        ) == 0)

        let script = """
        value='日本語 quote'
        printf 'INPUT_RESULT=<%s>\\n' "$value"
        stty size
        sleep 0.2
        printf 'CONTINUED_%s\\n' 'AFTER_IDLE_7C31'
        """ + "\n"
        // 最後の行が届いてから終わらせる。先に終わると、読み切れていない出力が消える。
        capture.whenOutputContains("CONTINUED_AFTER_IDLE_7C31") {
            process.send(data: Array("exit 0\n".utf8)[...])
        }
        process.send(data: Array(script.utf8)[...])
    }

    let output = String(decoding: result.data, as: UTF8.self)
        .replacingOccurrences(of: "\r", with: "")
    #expect(output.contains("INPUT_RESULT=<日本語 quote>"))
    #expect(output.contains("42 123"))
    #expect(output.contains("CONTINUED_AFTER_IDLE_7C31"))
    #expect(result.exitCode == 0)
}

private final class PTYCapture: @unchecked Sendable, LocalProcessDelegate {
    struct Result: Sendable {
        let data: Data
        let exitCode: Int32?
    }

    let callbackQueue = DispatchQueue(label: "com.shigenoburyuto.finderai.tests.pty")
    private let lock = NSLock()
    private var bytes: [UInt8] = []
    private var continuation: CheckedContinuation<Result, Never>?
    private var awaited: (marker: Data, action: () -> Void)?

    func begin(_ continuation: CheckedContinuation<Result, Never>) {
        lock.withLock {
            self.continuation = continuation
        }
    }

    /// `marker`が出力に現れたら1度だけ呼ぶ。送る前に決めておくこと。
    func whenOutputContains(_ marker: String, _ action: @escaping () -> Void) {
        lock.withLock { awaited = (Data(marker.utf8), action) }
    }

    /// 必ず`callbackQueue`の上で起動する。SwiftTerm 1.14.0は、子の終了の見張りを
    /// 動かしてから受け手を付けるので、別のスレッドから起動すると終了の知らせが
    /// 消えることがある（負荷をかけて16,405回中101回。出力は届き、子も終わっている）。
    /// 消えると試験が永久に終わらず、CIが30分で打ち切られていた。キューの上で起動
    /// すれば同じ負荷で0回。アプリ本体はメインキューの上で起動するので影響しない。
    func start(
        _ process: LocalProcess,
        executable: String,
        args: [String],
        environment: [String]?,
        currentDirectory: String
    ) {
        callbackQueue.sync {
            process.startProcess(
                executable: executable,
                args: args,
                environment: environment,
                currentDirectory: currentDirectory
            )
        }
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        lock.withLock {
            continuation?.resume(returning: Result(data: Data(bytes), exitCode: exitCode))
            continuation = nil
        }
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        let action: (() -> Void)? = lock.withLock {
            bytes.append(contentsOf: slice)
            guard let awaited, Data(bytes).range(of: awaited.marker) != nil else { return nil }
            self.awaited = nil
            return awaited.action
        }
        action?()
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
    }
}
