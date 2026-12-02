import Foundation

/// hdc（HarmonyOS Device Connector）封装
///
/// 关键坑：hdc 的 `tconn` 是**异步**的，手机根本不在网上时也会打印
/// "Connect OK" / "Target is connected, repeat operation" 并返回 0。
/// 因此判断无线是否真的连上，唯一可靠依据是 `list targets` 里出现了设备。
enum Hdc {

    /// 找 hdc：优先 hnscrcpy 解压到用户目录的工具，其次 DevEco / PATH
    static func resolve(enginePath: String) -> String? {
        let home = NSHomeDirectory()
        var candidates = [
            home + "/.hnscrcpy/tools/mac-arm64/hdc",
            home + "/.hnscrcpy/tools/mac-x64/hdc",
            home + "/Library/Huawei/Sdk/toolchains/default/hdc",
            "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"
        ]
        // 兼容引擎自带 tools 目录的情况
        candidates.append(enginePath + "/Contents/tools/mac-arm64/hdc")
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) { return c }
        if let p = findInPath("hdc") { return p }
        return nil
    }

    private static func findInPath(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for dir in path.split(separator: ":") {
            let p = String(dir) + "/" + name
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// 当前真正被 hdc 识别的设备（connect key 列表）
    static func listTargets(hdcPath: String) -> [String] {
        let r = Shell.run(hdcPath, ["list", "targets"], timeout: 6)
        var out: [String] = []
        let text = r.out.isEmpty ? r.err : r.out
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line == "[Empty]" { continue }
            // hdc 有时输出 [Info] / [Fail] 提示行
            if line.hasPrefix("[") && line.hasSuffix("]") { continue }
            let token = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                .first.map(String.init) ?? line
            if !token.isEmpty, !out.contains(token) { out.append(token) }
        }
        return out
    }

    /// 发起无线连接（结果**不能**作为成功依据，必须再查 listTargets）
    @discardableResult
    static func tconn(hdcPath: String, address: String) -> ShellResult {
        Shell.run(hdcPath, ["tconn", address], timeout: 8)
    }

    /// 移除一条（可能是假的）无线连接记录
    @discardableResult
    static func disconnect(hdcPath: String, address: String) -> ShellResult {
        Shell.run(hdcPath, ["tconn", address, "-remove"], timeout: 6)
    }

    /// 重启 hdc server，清掉缓存里的"假连接"记录。
    /// 鸿蒙无线调试端口每次重开都会变，旧端口会一直被缓存成"已连接"。
    @discardableResult
    static func restartServer(hdcPath: String) -> ShellResult {
        Shell.run(hdcPath, ["kill", "-r"], timeout: 8)
    }

    /// 完整的无线连接流程：清缓存 → 等 server 就绪 → tconn → 复核 → 失败重试一次。
    /// 返回最终 `list targets`。
    ///
    /// 为什么必须等：`hdc kill -r` 是异步重启，紧接着 tconn 会打到还没起来的 server 上，
    /// 表现为 tconn 挂死超时 + targets 为空（2026-12-01 实测踩过）。
    static func connectWireless(hdcPath: String, address: String) -> [String] {
        restartServer(hdcPath: hdcPath)
        Thread.sleep(forTimeInterval: 1.5)
        if hasTarget(listTargets(hdcPath: hdcPath), address: address) {
            return listTargets(hdcPath: hdcPath)
        }
        _ = tconn(hdcPath: hdcPath, address: address)
        var targets = waitForTarget(hdcPath: hdcPath, address: address, timeout: 8)
        if hasTarget(targets, address: address) { return targets }

        // 二次尝试：先移除可能残留的假连接，再连一次
        _ = disconnect(hdcPath: hdcPath, address: address)
        Thread.sleep(forTimeInterval: 0.5)
        _ = tconn(hdcPath: hdcPath, address: address)
        targets = waitForTarget(hdcPath: hdcPath, address: address, timeout: 8)
        return targets
    }

    /// tconn 之后轮询等待设备真的出现（hdc 是异步建连，通常 1–3 秒）
    static func waitForTarget(hdcPath: String, address: String,
                              timeout: TimeInterval = 8) -> [String] {
        let deadline = Date().addingTimeInterval(timeout)
        var last: [String] = []
        while Date() < deadline {
            last = listTargets(hdcPath: hdcPath)
            if last.contains(address) { return last }
            // 有些版本把无线设备显示成 IP 或 IP:端口之外的形式，宽松匹配 IP
            let ip = address.split(separator: ":").first.map(String.init) ?? address
            if last.contains(where: { $0 == ip || $0.hasPrefix(ip + ":") }) { return last }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return last
    }

    /// 是否在 listTargets 中（含 IP 宽松匹配）
    static func hasTarget(_ targets: [String], address: String) -> Bool {
        if targets.contains(address) { return true }
        let ip = address.split(separator: ":").first.map(String.init) ?? address
        return targets.contains { $0 == ip || $0.hasPrefix(ip + ":") }
    }
}
