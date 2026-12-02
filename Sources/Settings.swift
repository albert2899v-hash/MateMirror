import Foundation
import CoreGraphics

/// 投屏窗口在屏幕上的预设位置
enum Corner: String, CaseIterable, Codable {
    case topLeft, topRight, bottomLeft, bottomRight, center, custom

    var label: String {
        switch self {
        case .topLeft: return "左上角"
        case .topRight: return "右上角"
        case .bottomLeft: return "左下角"
        case .bottomRight: return "右下角"
        case .center: return "居中"
        case .custom: return "自定义（记住上次位置）"
        }
    }
}

/// 可序列化的窗口坐标（AX 全局坐标：主屏左上角为原点，y 向下）
struct FrameValue: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: CGRect) {
        self.init(x: Double(rect.origin.x), y: Double(rect.origin.y),
                  width: Double(rect.width), height: Double(rect.height))
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    var summary: String {
        String(format: "(%.0f, %.0f)  %.0f×%.0f", x, y, width, height)
    }
}

/// 所有可持久化设置，UserDefaults 逐项保存
final class SettingsStore: ObservableObject {

    @Published var enginePath: String { didSet { persist() } }
    @Published var wireless: Bool { didSet { persist() } }
    @Published var deviceSerial: String { didSet { persist() } }
    @Published var host: String { didSet { persist() } }
    @Published var port: String { didSet { persist() } }
    @Published var fps: Int { didSet { persist() } }
    @Published var bitrate: Int { didSet { persist() } }
    @Published var corner: Corner { didSet { persist() } }
    @Published var margin: Int { didSet { persist() } }
    @Published var customFrame: FrameValue? { didSet { persist() } }
    @Published var autoConnect: Bool { didSet { persist() } }
    @Published var alwaysOnTop: Bool { didSet { persist() } }
    /// 上次实测到的画面宽高比（宽/高）。引擎要等首帧解码后才报得出来，
    /// 先用这个把窗口开成正确宽度，连接瞬间就没有黑边。
    @Published var lastAspect: Double { didSet { persist() } }

    private let d = UserDefaults.standard

    init() {
        SettingsStore.migrateLegacyDefaults()
        let defaults = UserDefaults.standard
        enginePath = defaults.string(forKey: "enginePath") ?? SettingsStore.detectEnginePath()
        wireless = defaults.bool(forKey: "wireless")
        deviceSerial = defaults.string(forKey: "deviceSerial") ?? ""
        host = defaults.string(forKey: "host") ?? ""
        port = defaults.string(forKey: "port") ?? ""
        fps = defaults.object(forKey: "fps") as? Int ?? 60
        bitrate = defaults.object(forKey: "bitrate") as? Int ?? 30
        corner = Corner(rawValue: defaults.string(forKey: "corner") ?? "") ?? .topRight
        margin = defaults.object(forKey: "margin") as? Int ?? 16
        if let data = defaults.data(forKey: "customFrame"),
           let f = try? JSONDecoder().decode(FrameValue.self, from: data) {
            customFrame = f
        } else {
            customFrame = nil
        }
        // 默认开启：启动 App 就自动连接，不用每次手点（可在菜单/设置里关掉）
        autoConnect = defaults.object(forKey: "autoConnect") as? Bool ?? true
        alwaysOnTop = defaults.bool(forKey: "alwaysOnTop")
        lastAspect = defaults.double(forKey: "lastAspect")

        // 首次运行时，沿用 hnscrcpy 自己的“上次连接”记录
        if deviceSerial.isEmpty, let last = SettingsStore.lastHnscrcpyTarget() {
            if last.contains(":") {
                wireless = true
                let parts = last.split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2 { host = parts[0]; port = parts[1] }
                deviceSerial = last
            } else {
                deviceSerial = last
            }
        }
    }

    /// 旧版叫 HonorMirror（bundle id local.honormirror）。改名成 MateMirror 后
    /// UserDefaults 域会变空，这里把旧域里的设置搬过来，用户不用重填 IP:端口。
    /// 只搬新域还没有的键，搬过一次就记标记，不再覆盖。
    static func migrateLegacyDefaults() {
        let d = UserDefaults.standard
        guard d.object(forKey: "migratedFromHonorMirror") == nil else { return }
        defer { d.set(true, forKey: "migratedFromHonorMirror") }
        guard let legacy = UserDefaults(suiteName: "local.honormirror") else { return }

        let keys = ["enginePath", "wireless", "deviceSerial", "host", "port",
                    "fps", "bitrate", "corner", "margin", "customFrame",
                    "autoConnect", "alwaysOnTop", "didRunBefore",
                    "NSWindow Frame HonorMirrorSettings"]
        for k in keys {
            guard d.object(forKey: k) == nil, let v = legacy.object(forKey: k) else { continue }
            d.set(v, forKey: k)
        }
        // 窗口位置记录换个键名继续用
        if let frame = legacy.object(forKey: "NSWindow Frame HonorMirrorSettings"),
           d.object(forKey: "NSWindow Frame MateMirrorSettings") == nil {
            d.set(frame, forKey: "NSWindow Frame MateMirrorSettings")
        }
    }

    /// 读取 ~/.hnscrcpy/config.properties 里的 lastWirelessAddr / lastSerial
    static func lastHnscrcpyTarget() -> String? {
        let path = NSHomeDirectory() + "/.hnscrcpy/config.properties"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var lastSerial: String?
        var lastWireless: String?
        for line in text.split(separator: "\n") {
            let pair = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { continue }
            let key = pair[0].trimmingCharacters(in: .whitespaces)
            let value = pair[1]
                .trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "\\:", with: ":")
                .replacingOccurrences(of: "\\ ", with: " ")
            if key == "lastSerial" { lastSerial = value }
            if key == "lastWirelessAddr" { lastWireless = value }
        }
        if let w = lastWireless, !w.isEmpty { return w }
        return lastSerial
    }

    private func persist() {
        d.set(enginePath, forKey: "enginePath")
        d.set(wireless, forKey: "wireless")
        d.set(deviceSerial, forKey: "deviceSerial")
        d.set(host, forKey: "host")
        d.set(port, forKey: "port")
        d.set(fps, forKey: "fps")
        d.set(bitrate, forKey: "bitrate")
        d.set(corner.rawValue, forKey: "corner")
        d.set(margin, forKey: "margin")
        d.set(autoConnect, forKey: "autoConnect")
        d.set(alwaysOnTop, forKey: "alwaysOnTop")
        d.set(lastAspect, forKey: "lastAspect")
        if let f = customFrame, let data = try? JSONEncoder().encode(f) {
            d.set(data, forKey: "customFrame")
        } else {
            d.removeObject(forKey: "customFrame")
        }
    }

    /// 当前应连接的串号：无线优先读 host:port，否则用序列号
    var targetSerial: String {
        let s = deviceSerial.trimmingCharacters(in: .whitespaces)
        if wireless, !host.trimmingCharacters(in: .whitespaces).isEmpty,
           !port.trimmingCharacters(in: .whitespaces).isEmpty {
            return "\(host.trimmingCharacters(in: .whitespaces)):\(port.trimmingCharacters(in: .whitespaces))"
        }
        return s
    }

    static func detectEnginePath() -> String {
        let candidates = [
            "/Applications/hnscrcpy.app",
            NSHomeDirectory() + "/Applications/hnscrcpy.app"
        ]
        for c in candidates where FileManager.default.fileExists(atPath: c) { return c }
        return "/Applications/hnscrcpy.app"
    }
}
