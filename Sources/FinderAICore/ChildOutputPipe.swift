import Darwin
import Foundation

extension Pipe {
    /// 子プロセスの出力を受けるパイプ。端末のタブに受け継がれない。
    ///
    /// 端末は`forkpty`で開くので、その時に開いている記述子をそのまま受け継ぐ。
    /// 素の`Pipe()`を作ってから`Process.run()`が書き口を閉じるまでのあいだに
    /// 端末が開くと、書き口がその端末にも残り、頼んだ相手が終わっても、端末を
    /// 閉じるまで`readDataToEndOfFile`が戻らない。
    ///
    /// `Process`は子に渡す側を`dup2`で置くので、この印を付けても出力は届く。
    public static func forChildOutput() -> Pipe {
        let pipe = Pipe()
        for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
            _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
        }
        return pipe
    }
}
