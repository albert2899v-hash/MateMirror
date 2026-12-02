import AppKit

@main
enum MateMirrorMain {
    static var delegateKeeper: AppDelegate?

    static func main() {
        let args = CommandLine.arguments

        if args.contains("--doctor") {
            Doctor.run()
            exit(0)
        }

        // 诊断：本进程的签名与授权对象信息
        if args.contains("--axdiag") {
            AxDiag.run()
            exit(0)
        }

        // 调试：列出某个进程的辅助功能窗口
        if let i = args.firstIndex(of: "--frames"), args.count > i + 1, let pid = pid_t(args[i + 1]) {
            let wm = WindowManager()
            print("trusted: \(wm.isTrusted)")
            for w in wm.windows(for: pid) {
                print("title=\(wm.title(of: w)) frame=\(String(describing: wm.frame(of: w)))")
            }
            exit(0)
        }

        // 调试：把某个进程的投屏窗口放到指定角落
        if let i = args.firstIndex(of: "--place"), args.count > i + 1, let pid = pid_t(args[i + 1]) {
            let corner = args.count > i + 2 ? (Corner(rawValue: args[i + 2]) ?? .topRight) : .topRight
            let wm = WindowManager()
            print("trusted: \(wm.isTrusted)")
            let ok = wm.place(pid: pid, corner: corner, margin: 16, custom: nil)
            print("placed: \(ok)")
            exit(0)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        delegateKeeper = delegate
        app.delegate = delegate
        app.run()
    }
}
