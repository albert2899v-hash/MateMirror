import Foundation
import AppKit
import ApplicationServices

/// 通过辅助功能（Accessibility）API 找到并移动 hnscrcpy 的投屏窗口
final class WindowManager {

    // MARK: 权限

    var isTrusted: Bool { AXIsProcessTrusted() }

    func promptForTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as NSString
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: 查找窗口

    func windows(for pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        guard err == .success, let list = value as? [AXUIElement] else { return [] }
        return list
    }

    func title(of window: AXUIElement) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success,
              let s = value as? String else { return "" }
        return s
    }

    /// 找投屏窗口：优先标题带 “hnscrcpy —”，否则取最高的窗口
    func mirrorWindow(for pid: pid_t) -> AXUIElement? {
        let wins = windows(for: pid)
        guard !wins.isEmpty else { return nil }
        var best: AXUIElement?
        var bestHeight: CGFloat = 0
        for w in wins {
            guard let f = frame(of: w), f.width > 200, f.height > 300 else { continue }
            let t = title(of: w)
            if t.contains("hnscrcpy") && (t.contains("—") || t.contains("-")) {
                return w
            }
            if f.height > bestHeight {
                bestHeight = f.height
                best = w
            }
        }
        return best
    }

    func frame(of window: AXUIElement) -> CGRect? {
        var posValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let pv = posValue, CFGetTypeID(pv) == AXValueGetTypeID(),
              let sv = sizeValue, CFGetTypeID(sv) == AXValueGetTypeID(),
              AXValueGetValue(pv as! AXValue, .cgPoint, &point),
              AXValueGetValue(sv as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    @discardableResult
    func setFrame(_ window: AXUIElement, _ rect: CGRect) -> Bool {
        var point = rect.origin
        var size = rect.size
        let pv = AXValueCreate(.cgPoint, &point)!
        let sv = AXValueCreate(.cgSize, &size)!
        let a = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pv)
        let b = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sv)
        Log.write("setFrame target=\(rect) posErr=\(a.rawValue) sizeErr=\(b.rawValue)")
        return a == .success && b == .success
    }

    // MARK: 屏幕坐标换算
    //
    // NSScreen 用左下角原点；AX / CGWindow 用主屏左上角原点、y 向下。

    private var primaryHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    private func axRect(_ nsRect: CGRect) -> CGRect {
        CGRect(x: nsRect.origin.x,
               y: primaryHeight - nsRect.maxY,
               width: nsRect.width,
               height: nsRect.height)
    }

    func screenUnderMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    func targetVisibleFrame() -> CGRect {
        let screen = screenUnderMouse()
        let visible = screen?.visibleFrame ?? (NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900))
        return axRect(visible)
    }

    /// 按预设位置摆放给定窗口
    @discardableResult
    func place(window: AXUIElement, corner: Corner, margin: CGFloat, custom: FrameValue?) -> Bool {
        let current = frame(of: window)
        let size = current?.size ?? CGSize(width: 520, height: 948)
        let area = targetVisibleFrame()
        let m = margin

        var origin = CGPoint.zero
        switch corner {
        case .topLeft:
            origin = CGPoint(x: area.minX + m, y: area.minY + m)
        case .topRight:
            origin = CGPoint(x: area.maxX - size.width - m, y: area.minY + m)
        case .bottomLeft:
            origin = CGPoint(x: area.minX + m, y: area.maxY - size.height - m)
        case .bottomRight:
            origin = CGPoint(x: area.maxX - size.width - m, y: area.maxY - size.height - m)
        case .center:
            origin = CGPoint(x: area.minX + (area.width - size.width) / 2,
                             y: area.minY + (area.height - size.height) / 2)
        case .custom:
            if let c = custom {
                return setFrame(window, c.cgRect)
            }
            origin = CGPoint(x: area.minX + m, y: area.minY + m)
        }
        return setFrame(window, CGRect(origin: origin, size: size))
    }

    @discardableResult
    func place(pid: pid_t, corner: Corner, margin: CGFloat, custom: FrameValue?) -> Bool {
        guard let window = mirrorWindow(for: pid) else { return false }
        return place(window: window, corner: corner, margin: margin, custom: custom)
    }

    func currentMirrorFrame(pid: pid_t) -> FrameValue? {
        guard let w = mirrorWindow(for: pid), let f = frame(of: w) else { return nil }
        return FrameValue(f)
    }

    // MARK: 快捷键转发（置顶 ⌘T 等）

    func sendCommandT(to pid: pid_t) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 17, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 17, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
