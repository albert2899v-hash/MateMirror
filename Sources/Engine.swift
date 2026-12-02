import Foundation
import AppKit

/// hnscrcpy 引擎进程管理：用 Process 直接启动，并注入窗口代理（JAVA_TOOL_OPTIONS）
final class EngineManager {

    private(set) var process: Process?
    private(set) var logHandle: FileHandle?

    var isRunning: Bool { process?.isRunning ?? false }
    var pid: pid_t? { process?.processIdentifier }

    func launch(enginePath: String, serial: String, fps: Int, bitrate: Int,
                agentJar: String, requestPath: String,
                completion: @escaping (Result<pid_t, Error>) -> Void) {
        let exe = enginePath + "/Contents/MacOS/hnscrcpy"
        guard FileManager.default.isExecutableFile(atPath: exe) else {
            completion(.failure(NSError(domain: "MateMirror", code: 1,
                                        userInfo: [NSLocalizedDescriptionKey: "找不到引擎：\(exe)"])))
            return
        }
        guard FileManager.default.fileExists(atPath: agentJar) else {
            completion(.failure(NSError(domain: "MateMirror", code: 2,
                                        userInfo: [NSLocalizedDescriptionKey: "缺少窗口代理 WindowAgent.jar"])))
            return
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["--serial", serial, "--fps", String(fps), "--bit-rate", String(bitrate)]

        var env = ProcessInfo.processInfo.environment
        // JVM 按空白切分 JAVA_TOOL_OPTIONS，jar 路径 / 请求文件路径都不能带空格
        guard !agentJar.contains(" "), !requestPath.contains(" ") else {
            completion(.failure(NSError(domain: "MateMirror", code: 3,
                                        userInfo: [NSLocalizedDescriptionKey: "窗口代理路径含空格，JVM 无法解析 JAVA_TOOL_OPTIONS"])))
            return
        }
        let agentOption = "-javaagent:\(agentJar)=\(requestPath)"
        if let existing = env["JAVA_TOOL_OPTIONS"], !existing.isEmpty {
            env["JAVA_TOOL_OPTIONS"] = existing + " " + agentOption
        } else {
            env["JAVA_TOOL_OPTIONS"] = agentOption
        }
        p.environment = env

        let logPath = "/tmp/matemirror-engine.log"
        FileManager.default.createFile(atPath: logPath, contents: nil)
        if let fh = FileHandle(forWritingAtPath: logPath) {
            fh.truncateFile(atOffset: 0)
            p.standardOutput = fh
            p.standardError = fh
            logHandle = fh
        }

        do {
            try p.run()
        } catch {
            completion(.failure(error))
            return
        }
        process = p
        Log.write("engine 启动 pid=\(p.processIdentifier) serial=\(serial)")
        completion(.success(p.processIdentifier))
    }

    /// 关掉当前引擎
    func stop() {
        guard let p = process else { return }
        if p.isRunning {
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }
        Log.write("engine 停止 pid=\(p.processIdentifier)")
        process = nil
    }

    /// 清掉不是我们启动的残留 hnscrcpy 进程
    func terminateStrayEngines() {
        let bundleID = "com.hnscrcpy"
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        for app in apps {
            if let pid = process?.processIdentifier, app.processIdentifier == pid { continue }
            Log.write("清理残留 hnscrcpy pid=\(app.processIdentifier)")
            app.terminate()
        }
        // 有些直接从命令行启动的实例不在 LaunchServices 里，用 ps 精确匹配可执行文件兜底。
        // 绝不能用 `pkill -f`：它按整条命令行文本匹配，会误杀任何命令行里
        // 恰好包含 "MacOS/hnscrcpy" 的无关进程（终端、脚本、编辑器都可能中招）。
        // 这里必须同步执行，否则会在新引擎启动后才跑到，把刚拉起的进程杀掉。
        let r = Shell.run("/bin/ps", ["-axo", "pid=,comm="], timeout: 5)
        let me = getpid()
        var killed = 0
        for line in r.out.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, let pid = pid_t(parts[0]), pid != me else { continue }
            let comm = String(parts[1])
            guard comm.hasSuffix("/MacOS/hnscrcpy") || comm == "hnscrcpy" else { continue }
            kill(pid, SIGTERM)
            killed += 1
            Log.write("清理残留引擎 pid=\(pid) comm=\(comm)")
        }
        Log.write("terminateStrayEngines killed=\(killed)")
    }
}
