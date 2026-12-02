import Foundation

/// 外部命令执行结果
struct ShellResult {
    var code: Int32
    var out: String
    var err: String
    var timedOut: Bool

    var ok: Bool { code == 0 && !timedOut }
    var combined: String { [out, err].filter { !$0.isEmpty }.joined(separator: "\n") }
}

/// 带超时的同步命令执行（hdc 偶尔会挂住，必须能掐断）
enum Shell {

    @discardableResult
    static func run(_ path: String, _ args: [String] = [], timeout: TimeInterval = 5,
                    env: [String: String]? = nil) -> ShellResult {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return ShellResult(code: -1, out: "", err: "命令不可执行：\(path)", timedOut: false)
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let env = env {
            var merged = ProcessInfo.processInfo.environment
            merged.merge(env) { _, new in new }
            p.environment = merged
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        var outData = Data()
        var errData = Data()
        let lock = NSLock()
        outPipe.fileHandleForReading.readabilityHandler = { fh in
            let d = fh.availableData
            if !d.isEmpty { lock.lock(); outData.append(d); lock.unlock() }
        }
        errPipe.fileHandleForReading.readabilityHandler = { fh in
            let d = fh.availableData
            if !d.isEmpty { lock.lock(); errData.append(d); lock.unlock() }
        }

        do {
            try p.run()
        } catch {
            return ShellResult(code: -1, out: "", err: "启动失败：\(error.localizedDescription)", timedOut: false)
        }

        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            p.waitUntilExit()
            sem.signal()
        }
        let timedOut = sem.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        lock.lock()
        outData.append(outPipe.fileHandleForReading.readDataToEndOfFile())
        errData.append(errPipe.fileHandleForReading.readDataToEndOfFile())
        lock.unlock()

        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        let code: Int32 = timedOut ? -9 : p.terminationStatus
        return ShellResult(code: code, out: out, err: err, timedOut: timedOut)
    }
}
