import Foundation

/// 无界面自检：matemirror --doctor
enum Doctor {
    static func run() {
        print("== MateMirror doctor ==")
        let settings = SettingsStore()
        print("hnscrcpy 路径: \(settings.enginePath)")
        print("  exists      : \(FileManager.default.fileExists(atPath: settings.enginePath))")

        if let hdc = Hdc.resolve(enginePath: settings.enginePath) {
            print("hdc 路径     : \(hdc)")
            let targets = Hdc.listTargets(hdcPath: hdc)
            print("已连接设备   : \(targets.isEmpty ? "无" : targets.joined(separator: ", "))")
        } else {
            print("hdc 路径     : 未找到（先手动打开一次 hnscrcpy 即可解压）")
        }

        let windows = WindowManager()
        print("辅助功能授权 : \(windows.isTrusted ? "已授权" : "未授权")")
        print("登录项       : \(LaunchAgentManager().isEnabled ? "已开启" : "未开启")")
        print("启动路径     : \(Bundle.main.bundlePath)")
        print("连接目标     : 无线=\(settings.wireless) 串号=\(settings.deviceSerial.isEmpty ? "(自动)" : settings.deviceSerial) host=\(settings.host) port=\(settings.port)")
        print("窗口位置     : \(settings.corner.label) 边距=\(settings.margin) 自定义=\(settings.customFrame?.summary ?? "无")")
        print("自动连接     : \(settings.autoConnect)")
    }
}
