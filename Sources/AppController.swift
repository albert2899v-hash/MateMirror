import Foundation
import AppKit
import SwiftUI

/// 应用主控：状态栏、连接流程、窗口定位、开机自启
final class AppController: NSObject, ObservableObject, NSMenuDelegate {

    let settings = SettingsStore()
    let engine = EngineManager()
    let bridge = WindowBridge()
    let launchAgent = LaunchAgentManager()

    @Published private(set) var statusText = "未连接"
    @Published private(set) var connected = false
    @Published private(set) var launchAtLogin = false
    @Published private(set) var devicesText = "尚未检测"

    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var placeTimer: Timer?
    /// 盯住窗口位置：用户自己把投屏窗口拖到别处后，自动记住这个位置
    private var followTimer: Timer?
    private var lastAppliedFrame: CGRect?
    private var lastSeenOrigin: CGPoint?
    private(set) var connecting = false
    /// 启动时的自动连接：失败不弹窗，只更新状态栏
    private var silentConnect = false
    /// 开机/启动时手机可能还没连上 Wi-Fi，失败后静默重试几次
    private var autoRetryTimer: Timer?
    private var autoRetryRemaining = 0

    private let didRunKey = "didRunBefore"

    private var agentJarPath: String {
        Bundle.main.resourceURL?.appendingPathComponent("WindowAgent.jar").path ?? ""
    }

    // MARK: 生命周期

    func start() {
        Log.write("start args=\(CommandLine.arguments)")
        buildStatusItem()
        launchAtLogin = launchAgent.isEnabled
        Log.write("engine=\(settings.enginePath) agent=\(agentJarPath)")

        if !UserDefaults.standard.bool(forKey: didRunKey) {
            UserDefaults.standard.set(true, forKey: didRunKey)
            openSettings()
        }
        if CommandLine.arguments.contains("--settings") { openSettings() }
        if CommandLine.arguments.contains("--connect") {
            connect()
        } else if settings.autoConnect {
            // 启动即自动连接：失败时只更新状态，不弹模态框（开机自启时人可能不在电脑前）
            connect(silent: true)
        }
    }

    func shutdown() {
        placeTimer?.invalidate()
        stopFollow()
        stopAutoRetry()
        bridge.stopWaiting()
        engine.stop()
    }

    // MARK: 状态栏

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "iphone.gen3", accessibilityDescription: "MateMirror") {
                img.isTemplate = true
                button.image = img
            } else if let img = NSImage(systemSymbolName: "iphone", accessibilityDescription: "MateMirror") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "投"
            }
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if connected && !engine.isRunning {
            engine.stop()
            setStatus("投屏已结束", connected: false)
        }

        let status = NSMenuItem(title: connected ? "已连接" : statusText.split(separator: "\n").first.map(String.init) ?? statusText,
                               action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)

        if connected {
            menu.addItem(NSMenuItem(title: "断开连接", action: #selector(disconnectAction), keyEquivalent: ""))
        } else {
            let item = NSMenuItem(title: connecting ? "正在连接…" : "连接手机", action: #selector(connectAction), keyEquivalent: "")
            item.isEnabled = !connecting
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let posMenu = NSMenu(title: "窗口位置")
        for corner in Corner.allCases {
            let it = NSMenuItem(title: corner.label, action: #selector(setCorner(_:)), keyEquivalent: "")
            it.representedObject = corner.rawValue
            it.state = settings.corner == corner ? .on : .off
            it.target = self
            posMenu.addItem(it)
        }
        posMenu.addItem(.separator())
        let remember = NSMenuItem(title: "记住当前窗口位置", action: #selector(rememberPosition), keyEquivalent: "")
        remember.target = self
        posMenu.addItem(remember)
        let moveNow = NSMenuItem(title: "移到预设位置", action: #selector(moveToPreset), keyEquivalent: "")
        moveNow.target = self
        posMenu.addItem(moveNow)
        let posItem = NSMenuItem(title: "窗口位置", action: nil, keyEquivalent: "")
        posItem.submenu = posMenu
        posItem.isEnabled = connected
        menu.addItem(posItem)

        let top = NSMenuItem(title: "窗口置顶", action: #selector(toggleAlwaysOnTop), keyEquivalent: "")
        top.state = settings.alwaysOnTop ? .on : .off
        top.target = self
        top.isEnabled = connected
        menu.addItem(top)

        menu.addItem(.separator())

        let auto = NSMenuItem(title: "开机自动启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        auto.state = launchAtLogin ? .on : .off
        auto.target = self
        menu.addItem(auto)

        let autoConn = NSMenuItem(title: "启动时自动连接", action: #selector(toggleAutoConnect), keyEquivalent: "")
        autoConn.state = settings.autoConnect ? .on : .off
        autoConn.target = self
        menu.addItem(autoConn)

        let prefs = NSMenuItem(title: "设置…", action: #selector(openSettingsAction), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 MateMirror", action: #selector(quitAction), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: 连接流程

    @objc func connectAction() { connect() }

    func connect(silent: Bool = false) {
        if connected {
            moveToPreset()
            return
        }
        guard !connecting else { Log.write("connect 忽略：进行中"); return }
        silentConnect = silent
        connecting = true
        setStatus("正在连接…", connected: false)

        let s = settings
        Log.write("connect: wireless=\(s.wireless) target=\(s.targetSerial)")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let hdc = Hdc.resolve(enginePath: s.enginePath)
            var serial = s.targetSerial

            if serial.isEmpty, let hdc = hdc {
                let targets = Hdc.listTargets(hdcPath: hdc)
                serial = targets.first ?? ""
                Log.write("connect: 自动发现 \(targets)")
            }
            guard !serial.isEmpty else {
                self.finishConnect(error: "没有找到可用设备。请在手机上打开「开发者模式 + USB 调试」并插线，或填写无线调试页显示的 IP:端口。")
                return
            }

            // 只有形如 IP:端口 的目标才走 tconn。
            // 旧逻辑用 settings.wireless 判断，会出现"无线开关开着但没填 IP"时
            // 把 USB 序列号当成网络地址去连，必然失败。
            let isWireless = serial.contains(":")

            // 清掉旧实例，保证窗口是我们注入过代理的，也避免旧进程占着 hdc 会话
            self.engine.terminateStrayEngines()
            usleep(700_000)

            if isWireless {
                guard let hdc = hdc else {
                    self.finishConnect(error: "找不到 hdc 工具。请先手动打开一次 hnscrcpy，让它解压出 hdc 后再试。")
                    return
                }
                // 鸿蒙「无线调试」端口每次开关都会变，hdc 会把旧端口缓存成"已连接"，
                // tconn 即使手机不在线也返回 "Connect OK"。connectWireless 内部会：
                // 重启 server 清缓存 → 等 server 就绪 → tconn → 轮询 list targets 复核 → 失败重试一次
                let targets = Hdc.connectWireless(hdcPath: hdc, address: serial)
                Log.write("connect: 无线校验 targets=\(targets)")
                if !Hdc.hasTarget(targets, address: serial) {
                    if let fallback = targets.first(where: { !$0.contains(":") }) {
                        Log.write("connect: 无线地址失效，回退到 USB 设备 \(fallback)")
                        serial = fallback
                        DispatchQueue.main.async {
                            self.settings.wireless = false
                            self.settings.deviceSerial = fallback
                        }
                    } else {
                        self.finishConnect(error: "无线没连上（hdc 的 \"Connect OK\" 不代表成功，已用设备列表复核）。请依次确认：\n1. 手机和 Mac 在同一 Wi-Fi，手机已解锁；\n2. 手机「设置 → 系统和更新 → 开发人员选项 → 无线调试」处于打开状态；\n3. 重新打开一次无线调试，把页面上**新显示的 IP:端口**填进设置（端口每次都会变，当前填的是 \(serial)）；\n4. 若公司 Wi-Fi 隔离了客户端，改用 USB 线最稳。")
                        return
                    }
                }
            }

            self.engine.launch(enginePath: s.enginePath, serial: serial, fps: s.fps, bitrate: s.bitrate,
                               agentJar: self.agentJarPath, requestPath: self.bridge.requestPath) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let pid):
                        Log.write("engine pid=\(pid) 等待投屏窗口")
                        self.setStatus("正在等待投屏窗口…", connected: false)
                        self.waitForWindow(pid: pid)
                    case .failure(let err):
                        self.finishConnect(error: "启动投屏引擎失败：\(err.localizedDescription)")
                    }
                }
            }
        }
    }

    private func waitForWindow(pid: pid_t) {
        bridge.waitForWindow(pid: pid, timeout: 45, onFound: { [weak self] actual in
            guard let self = self else { return }
            Log.write("窗口就绪 \(actual.title) \(actual.frame) aspect=\(actual.aspect)")
            self.connecting = false
            self.stopAutoRetry()
            self.setStatus("已连接", connected: true)
            self.place(actual: actual, corner: self.settings.corner)
            // 画面首帧出来之前引擎还报不出宽高比，这时窗口宽度是引擎默认值，
            // 两侧会有黑边。等首帧到了再按真实比例重排一次。
            self.scheduleRefit()
            self.startFollow()
        }, onTimeout: { [weak self] in
            guard let self = self else { return }
            self.connecting = false
            self.finishConnect(error: "投屏窗口 45 秒内没出现。手机可能已锁屏（锁屏拿不到画面），或无线调试端口失效。解锁手机后重试，或在设置里更新端口。")
        })
    }

    /// 首帧到达后按画面比例重排窗口（消除左右/上下黑边）
    private func scheduleRefit() {
        for delay in [10.0, 20.0, 30.0, 45.0] {
            let timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                guard let self = self else { return }
                guard let actual = self.bridge.readActual() else { return }
                if actual.aspect > 0.2, actual.aspect < 3.0,
                   abs(actual.aspect - self.settings.lastAspect) > 0.001 {
                    self.settings.lastAspect = actual.aspect
                    Log.write("记下画面比例 \(actual.aspect)")
                }
                guard actual.aspect > 0.2, actual.aspect < 3.0 else {
                    Log.write("refit tick +\(delay)s: 还没有宽高比")
                    return
                }
                let want = (actual.height * actual.aspect).rounded()
                guard abs(want - actual.width) >= 2 else {
                    Log.write("refit tick +\(delay)s: 宽度已匹配 \(Int(actual.width))")
                    return
                }
                Log.write("refit: \(Int(actual.width)) → \(Int(want)) (aspect=\(actual.aspect))")
                self.place(actual: actual, corner: self.settings.corner)
            }
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func finishConnect(error: String) {
        Log.write("connect 失败：\(error)")
        let silent = silentConnect
        DispatchQueue.main.async {
            self.connecting = false
            self.setStatus(error, connected: false)
            // 自动连接失败不打扰用户：状态栏/菜单里能看到原因，手点连接才弹窗
            if !silent { self.alert(title: "连接失败", message: error) }
            if silent { self.scheduleAutoRetry() }
        }
    }

    /// 静默重试：每 15 秒一次，最多 4 次，连上或手动断开即停
    private func scheduleAutoRetry() {
        guard settings.autoConnect, !connected else { return }
        guard autoRetryTimer == nil else { return }
        autoRetryRemaining = 4
        let timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            guard self.settings.autoConnect, !self.connected else { self.stopAutoRetry(); return }
            guard !self.connecting else { return }
            if self.autoRetryRemaining <= 0 { self.stopAutoRetry(); return }
            self.autoRetryRemaining -= 1
            Log.write("autoRetry 剩余 \(self.autoRetryRemaining) 次")
            self.connect(silent: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        autoRetryTimer = timer
        Log.write("autoRetry 已安排：15s 间隔，共 4 次")
    }

    func stopAutoRetry() {
        guard autoRetryTimer != nil else { return }
        autoRetryTimer?.invalidate()
        autoRetryTimer = nil
        autoRetryRemaining = 0
        Log.write("autoRetry 停止")
    }

    /// 窗口宽度必须和手机画面比例一致，否则多出来的部分就是黑边。
    /// 引擎用 preserveRatio + fitWidth/fitHeight 绑定画面，窗口比画面宽 → 左右黑边，更高 → 上下黑边。
    /// 这里以高度为准反推宽度（高度已受屏幕限制，宽度可以小一点）。
    private func fittedSize(actual: ActualWindow) -> CGSize {
        var s = CGSize(width: actual.width, height: actual.height)
        // 引擎刚连上时报不出宽高比（要等首帧），这时用上次记下的比例，
        // 省去前几十秒的左右黑边；引擎一旦报出真实值就以它为准。
        let a = (actual.aspect > 0.2 && actual.aspect < 3.0) ? actual.aspect : settings.lastAspect
        guard a > 0.2, a < 3.0 else { return s }
        if actual.aspect > 0.2, actual.aspect < 3.0, abs(actual.aspect - settings.lastAspect) > 0.001 {
            settings.lastAspect = actual.aspect
        }
        let want = (s.height * a).rounded()
        if abs(want - s.width) >= 1 { s.width = want }
        return s
    }

    private func place(actual: ActualWindow, corner: Corner) {
        let size = fittedSize(actual: actual)
        if corner == .custom, let saved = settings.customFrame {
            let area = bridge.targetArea()
            var originX = saved.x
            // 原来就贴着右边缘的，窗口变窄后继续贴右，否则会在右侧空出一条缝
            if saved.x + saved.width >= area.maxX - 2 { originX = area.maxX - size.width }
            // 存下来的位置可能已经在屏幕外（比如换了分辨率/外接屏），先夹回来
            let target = bridge.clamped(CGRect(x: originX, y: saved.y,
                                               width: size.width, height: size.height))
            bridge.apply(x: target.minX, y: target.minY, width: target.width, height: target.height,
                         onTop: settings.alwaysOnTop)
            lastAppliedFrame = target
            lastSeenOrigin = target.origin
            if target.origin != CGPoint(x: saved.x, y: saved.y) || Int(target.width) != Int(saved.width) {
                settings.customFrame = FrameValue(target)
                Log.write("自定义位置已修正为 \(target)")
            }
            setStatus("已连接 · 已回到记住的位置", connected: connected)
            return
        }
        let frame = bridge.clamped(bridge.frame(for: corner, margin: CGFloat(settings.margin), size: size))
        bridge.apply(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height,
                     onTop: settings.alwaysOnTop)
        lastAppliedFrame = frame
        lastSeenOrigin = frame.origin
        setStatus("已连接 · 窗口在\(corner.label)", connected: connected)
    }

    // MARK: 跟随窗口位置

    /// 用户把投屏窗口拖走后（顶部那一条隐形标题栏，或按住 ⌥ 拖画面），
    /// 自动把位置记为「自定义位置」，下次启动直接回到这里。
    private func startFollow() {
        stopFollow()
        lastSeenOrigin = bridge.readActual().map { CGPoint(x: $0.x, y: $0.y) }
        var settle = 0
        var savedOrigin = lastSeenOrigin
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, self.connected else { return }
            guard let actual = self.bridge.readActual() else { return }
            let origin = CGPoint(x: actual.x, y: actual.y)
            if let previous = self.lastSeenOrigin,
               abs(previous.x - origin.x) > 0.5 || abs(previous.y - origin.y) > 0.5 {
                // 还在动（拖动中），等它停稳再记
                self.lastSeenOrigin = origin
                settle = 0
                return
            }
            self.lastSeenOrigin = origin
            settle += 1
            guard settle == 2 else { return }         // 停稳约 1 秒
            if let previous = savedOrigin,
               abs(previous.x - origin.x) < 1, abs(previous.y - origin.y) < 1 { return }
            // 刚由我们自己摆放的，不当作“用户拖动”
            if let applied = self.lastAppliedFrame,
               abs(applied.minX - origin.x) < 3, abs(applied.minY - origin.y) < 3 {
                savedOrigin = origin
                return
            }
            let frame = self.bridge.clamped(CGRect(x: actual.x, y: actual.y,
                                                   width: actual.width, height: actual.height))
            self.settings.customFrame = FrameValue(frame)
            self.settings.corner = .custom
            savedOrigin = origin
            Log.write("窗口被拖动，已记住位置 \(frame)")
        }
        RunLoop.main.add(timer, forMode: .common)
        followTimer = timer
    }

    private func stopFollow() {
        followTimer?.invalidate()
        followTimer = nil
    }

    @objc func disconnectAction() { disconnect() }

    func disconnect() {
        placeTimer?.invalidate()
        stopFollow()
        bridge.stopWaiting()
        stopAutoRetry()
        engine.stop()
        connecting = false
        setStatus("未连接", connected: false)
    }

    // MARK: 窗口位置

    @objc func setCorner(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let corner = Corner(rawValue: raw) else { return }
        settings.corner = corner
        if connected { moveToPreset() }
    }

    @objc func rememberPosition() {
        guard let actual = bridge.readActual(), actual.title.contains("hnscrcpy") else {
            alert(title: "没有可记录的窗口", message: "请先连接手机，让投屏窗口出现。")
            return
        }
        settings.customFrame = FrameValue(x: actual.x, y: actual.y, width: actual.width, height: actual.height)
        settings.corner = .custom
        bridge.apply(x: actual.x, y: actual.y, width: actual.width, height: actual.height)
        setStatus("已记住窗口位置", connected: connected)
    }

    @objc func moveToPreset() {
        guard connected else { return }
        guard let actual = bridge.readActual() else {
            alert(title: "还没找到投屏窗口", message: "投屏窗口出现后再试一次。")
            return
        }
        place(actual: actual, corner: settings.corner)
    }

    @objc func toggleAlwaysOnTop() {
        settings.alwaysOnTop.toggle()
        if connected {
            bridge.apply(onTop: settings.alwaysOnTop)
        }
    }

    // MARK: 开机自启

    @objc func toggleLaunchAtLogin() {
        if launchAgent.isEnabled {
            launchAgent.disable()
        } else {
            do { try launchAgent.enable(appPath: Bundle.main.bundlePath) }
            catch { alert(title: "设置失败", message: error.localizedDescription) }
        }
        launchAtLogin = launchAgent.isEnabled
    }

    @objc func toggleAutoConnect() {
        settings.autoConnect.toggle()
        if settings.autoConnect {
            // 打开开关后如果当前没连上，立刻试一次
            if !connected { connect(silent: true) }
        } else {
            stopAutoRetry()
        }
    }

    // MARK: 设备列表

    func refreshDevices() {
        devicesText = "检测中…"
        let enginePath = settings.enginePath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            guard let hdc = Hdc.resolve(enginePath: enginePath) else {
                DispatchQueue.main.async { self.devicesText = "未找到 hdc（先手动打开一次 hnscrcpy）" }
                return
            }
            let targets = Hdc.listTargets(hdcPath: hdc)
            let text = targets.isEmpty ? "没有已连接的设备" : targets.joined(separator: "\n")
            DispatchQueue.main.async { self.devicesText = text }
        }
    }

    // MARK: 设置窗口

    @objc func openSettingsAction() { openSettings() }

    func openSettings() {
        Log.write("openSettings")
        if settingsWindow == nil {
            let view = SettingsView(controller: self)
            let hosting = NSHostingView(rootView: view)
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 620),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            win.title = "MateMirror 设置"
            win.contentView = hosting
            win.isReleasedWhenClosed = false
            win.setFrameAutosaveName("MateMirrorSettings")
            if UserDefaults.standard.string(forKey: "NSWindow Frame MateMirrorSettings") == nil {
                win.center()
            }
            settingsWindow = win
        }
        launchAtLogin = launchAgent.isEnabled
        refreshDevices()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func quitAction() {
        shutdown()
        NSApp.terminate(nil)
    }

    // MARK: 小工具

    func setStatus(_ text: String, connected: Bool) {
        statusText = text
        self.connected = connected
    }

    private func alert(title: String, message: String) {
        DispatchQueue.main.async {
            let a = NSAlert()
            a.messageText = title
            a.informativeText = message
            a.alertStyle = .informational
            a.addButton(withTitle: "好")
            a.runModal()
        }
    }
}
