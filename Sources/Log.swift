import Foundation

/// 简单文件日志，便于用 `tail -f /tmp/matemirror.log` 排错
enum Log {
    static func write(_ message: String) {
        let line = ISO8601DateFormatter().string(from: Date()) + " " + message + "\n"
        let url = URL(fileURLWithPath: "/tmp/matemirror.log")
        if let fh = try? FileHandle(forWritingTo: url) {
            fh.seekToEndOfFile()
            fh.write(line.data(using: .utf8)!)
            try? fh.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
