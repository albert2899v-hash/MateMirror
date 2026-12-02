import Foundation
import AppKit

struct ActualWindow {
    var pid: pid_t
    var title: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    /// 手机画面宽高比（宽/高）。0 表示引擎还没给出
    var aspect: Double = 0

    var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// 与 hnscrcpy 进程内的 WindowAgent 通过两个小文件通信：
/// - window.request：外壳写，agent 读（seq 变化才应用）
/// - window.actual ：agent 写，外壳读（当前窗口位置/尺寸）
/// 这样移动窗口完全不需要 macOS「辅助功能」权限。
final class WindowBridge {

    let dir: String
    var requestPath: String { dir + "/window.request" }
    var actualPath: String { dir + "/window.actual" }

    private var seq: Int = 0
    private var waitTimer: Timer?

    init() {
        // 必须是**不含空格**的路径：该路径会作为 -javaagent 参数塞进 JAVA_TOOL_OPTIONS，
        // JVM 按空白切分环境变量，带空格会把它拆成两个非法选项导致引擎起不来。
        dir = NSHomeDirectory() + "/.matemirror"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let text = try? String(contentsOfFile: requestPath, encoding: .utf8) {
            for line in text.split(separator: "\n") where line.hasPrefix("seq=") {
                seq = Int(line.dropFirst(4)) ?? 0
            }
        }
    }

    // MARK: 读实际窗口

    func readActual() -> ActualWindow? {
        guard let text = try? String(contentsOfFile: actualPath, encoding: .utf8) else { return nil }
        var map: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { map[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        guard let pid = map["pid"].flatMap({ pid_t($0) }),
              let x = map["x"].flatMap(Double.init),
              let y = map["y"].flatMap(Double.init),
              let w = map["w"].flatMap(Double.init),
              let h = map["h"].flatMap(Double.init),
              w > 50, h > 50 else { return nil }
        return ActualWindow(pid: pid, title: map["title"] ?? "", x: x, y: y, width: w, height: h,
                            aspect: map["aspect"].flatMap(Double.init) ?? 0)
    }

    /// 等待指定 pid 的**投屏窗口**出现并被 agent 记录。
    /// hnscrcpy 主窗口（设备列表）也叫 hnscrcpy，必须排除：
    /// 投屏窗口标题带"(串号)"，且高度明显更大。
    func waitForWindow(pid: pid_t, timeout: TimeInterval,
                       onFound: @escaping (ActualWindow) -> Void,
                       onTimeout: (() -> Void)? = nil) {
        waitTimer?.invalidate()
        let start = Date()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            if let actual = self.readActual(), actual.pid == pid,
               actual.title.contains("(") || actual.height >= 600 {
                t.invalidate()
                onFound(actual)
                return
            }
            if Date().timeIntervalSince(start) > timeout {
                t.invalidate()
                onTimeout?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        waitTimer = timer
    }

    func stopWaiting() { waitTimer?.invalidate() }

    // MARK: 写请求

    @discardableResult
    func apply(x: Double? = nil, y: Double? = nil, width: Double? = nil, height: Double? = nil, onTop: Bool? = nil) -> Bool {
        if x == nil && y == nil && width == nil && height == nil && onTop == nil { return false }
        seq += 1
        var lines = ["seq=\(seq)"]
        if let x = x, let y = y {
            lines.append("x=\(Int(x.rounded()))")
            lines.append("y=\(Int(y.rounded()))")
        }
        if let w = width, let h = height {
            lines.append("w=\(Int(w.rounded()))")
            lines.append("h=\(Int(h.rounded()))")
        }
        if let onTop = onTop {
            lines.append("onTop=\(onTop ? 1 : 0)")
        }
        let content = lines.joined(separator: "\n") + "\n"
        do {
            try content.write(toFile: requestPath + ".tmp", atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: requestPath)
            try FileManager.default.moveItem(atPath: requestPath + ".tmp", toPath: requestPath)
            Log.write("bridge.apply \(lines.joined(separator: " "))")
            return true
        } catch {
            Log.write("bridge.apply 失败 \(error)")
            return false
        }
    }

    // MARK: 屏幕坐标与预设

    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// 当前鼠标所在屏幕的可用区域（AX/JavaFX 坐标：主屏左上角原点）
    func targetArea() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGRect(x: vf.origin.x, y: primaryHeight - vf.maxY, width: vf.width, height: vf.height)
    }

    /// 把窗口夹回可视区域。自定义位置可能被拖/存到屏幕外——
    /// 之前存的 (1276,57) 配 520 宽，在 1728 宽的屏上右边溢出 68pt，
    /// 正好把右侧工具栏切掉，用户就“找不到菜单”了。
    func clamped(_ rect: CGRect) -> CGRect {
        let area = targetArea()
        var r = rect
        if r.width > area.width { r.size.width = area.width }
        if r.height > area.height { r.size.height = area.height }
        r.origin.x = min(max(r.minX, area.minX), area.maxX - r.width)
        r.origin.y = min(max(r.minY, area.minY), area.maxY - r.height)
        return r
    }

    func frame(for corner: Corner, margin: CGFloat, size: CGSize) -> CGRect {
        let area = targetArea()
        let m = margin
        var origin = CGPoint.zero
        switch corner {
        case .topLeft:      origin = CGPoint(x: area.minX + m, y: area.minY + m)
        case .topRight:     origin = CGPoint(x: area.maxX - size.width - m, y: area.minY + m)
        case .bottomLeft:   origin = CGPoint(x: area.minX + m, y: area.maxY - size.height - m)
        case .bottomRight:  origin = CGPoint(x: area.maxX - size.width - m, y: area.maxY - size.height - m)
        case .center:       origin = CGPoint(x: area.minX + (area.width - size.width) / 2,
                                             y: area.minY + (area.height - size.height) / 2)
        case .custom:       origin = CGPoint(x: area.minX + m, y: area.minY + m)
        }
        return CGRect(origin: origin, size: size)
    }
}
