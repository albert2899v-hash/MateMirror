import AppKit
import ApplicationServices
import Security

/// 诊断：本进程的签名身份与“授权对象”是否一致
enum AxDiag {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        print("bundle id   : \(Bundle.main.bundleIdentifier ?? "nil")")
        print("bundle path : \(Bundle.main.bundlePath)")
        print("exec path   : \(Bundle.main.executablePath ?? "nil")")
        print("pid         : \(getpid()) ppid=\(getppid())")
        print("AX trusted  : \(AXIsProcessTrusted())")

        // 签名身份：SecCodeCopySigningInformation 只接受 SecStaticCode，
        // 直接用可执行文件路径建静态码对象即可。
        if let exe = Bundle.main.executablePath {
            var staticCode: SecStaticCode?
            let url = URL(fileURLWithPath: exe) as CFURL
            if SecStaticCodeCreateWithPath(url, [], &staticCode) == errSecSuccess,
               let sc = staticCode {
                var info: CFDictionary?
                if SecCodeCopySigningInformation(sc, [], &info) == errSecSuccess,
                   let d = info as? [String: Any] {
                    print("signed id   : \(d[kSecCodeInfoIdentifier as String] ?? "nil")")
                    if let flags = d[kSecCodeInfoStatus as String] as? Int {
                        print("sign flags  : \(String(flags, radix: 16))")
                    }
                }
            }
        }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["procinfo", String(getpid())]
        let pipe = Pipe(); task.standardOutput = pipe
        try? task.run(); task.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        for line in out.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("program") || l.hasPrefix("responsible") || l.hasPrefix("path") {
                print("launchctl   : \(l)")
            }
        }
    }
}
