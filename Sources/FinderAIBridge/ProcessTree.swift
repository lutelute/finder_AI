import Darwin
import Foundation

enum ProcessTree {
    /// 自分から親へ辿ったpid。権限の境目（rootのloginなど）で止まる。
    static func ancestors(of pid: pid_t = getpid()) -> [pid_t] {
        var result: [pid_t] = []
        var current = pid
        while current > 1, result.count < 64 {
            result.append(current)
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            current = pid_t(info.pbi_ppid)
        }
        return result
    }

    /// そのpidがいまもFinderAIか。落ちたあとの写しと、使い回されたpidを見分ける。
    static func isFinderAI(_ pid: pid_t) -> Bool {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return false }
        let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return URL(fileURLWithPath: path).lastPathComponent == "FinderAI"
    }
}
