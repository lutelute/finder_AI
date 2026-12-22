import Darwin
import Foundation
@testable import FinderAICore
import SwiftTerm
import Testing

@Suite("子プロセスの出力を受けるパイプ")
struct ChildOutputPipeTests {
    @Test("起動の途中で端末が開いても、相手が終われば読み切れる")
    func terminalOpenedDuringLaunchDoesNotHoldTheReply() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/echo")
        process.arguments = ["届いた"]
        let output = Pipe.forChildOutput()
        process.standardOutput = output

        // パイプを作ってから起動し終えるまでのあいだに開いた、長生きの端末。
        var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        let terminal = try #require(PseudoTerminalHelpers.fork(
            andExec: "/bin/sleep", args: ["sleep", "20"], env: [], desiredWindowSize: &size
        ))
        var isReaped = false
        defer {
            if !isReaped {
                kill(terminal.pid, SIGKILL)
                waitpid(terminal.pid, nil, 0)
            }
            close(terminal.masterFd)
        }

        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        // 書き口が端末に残っていれば、読み切れるのは端末が終わった後になる。
        // 秒数ではなく、端末がまだ生きていることで見分ける。
        isReaped = waitpid(terminal.pid, nil, WNOHANG) == terminal.pid
        #expect(!isReaped)
        process.waitUntilExit()

        #expect(String(decoding: data, as: UTF8.self) == "届いた\n")
        #expect(process.terminationStatus == 0)
    }
}
