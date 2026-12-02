import AppKit
import SwiftUI

@main
enum UITestMain {
    static func main() {
        _ = NSApplication.shared
        let controller = AppController()
        let view = SettingsView(controller: controller)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 760)
        host.layoutSubtreeIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            print("no rep")
            exit(1)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            print("no png")
            exit(1)
        }
        let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/settings.png"
        try? png.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
        exit(0)
    }
}
