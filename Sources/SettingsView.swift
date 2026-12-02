import SwiftUI

struct SettingsView: View {
    @ObservedObject var controller: AppController
    @ObservedObject private var settings: SettingsStore

    init(controller: AppController) {
        self.controller = controller
        self.settings = controller.settings
    }

    private var launchBinding: Binding<Bool> {
        Binding(
            get: { controller.launchAtLogin },
            set: { _ in controller.toggleLaunchAtLogin() }
        )
    }

    var body: some View {
        Form {
            Section("连接") {
                Picker("连接方式", selection: $settings.wireless) {
                    Text("无线（同一 Wi-Fi）").tag(true)
                    Text("USB 线").tag(false)
                }
                .pickerStyle(.segmented)

                if settings.wireless {
                    HStack {
                        TextField("手机 IP", text: $settings.host)
                            .textFieldStyle(.roundedBorder)
                        TextField("端口", text: $settings.port)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                    }
                    Text("手机：设置 → 系统和更新 → 开发人员选项 → 无线调试，页面上会显示 IP:端口。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    TextField("设备序列号（留空则自动连接第一台）", text: $settings.deviceSerial)
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Button("刷新设备") { controller.refreshDevices() }
                    Spacer()
                    Text(controller.devicesText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Toggle("启动 MateMirror 时自动连接", isOn: $settings.autoConnect)
                    .onChange(of: settings.autoConnect) { _, on in
                        if !on { controller.stopAutoRetry() }
                    }
                Text("默认开启：打开 App（含登录自启）就自动连手机；启动时没连上会静默重试约 90 秒，不弹窗。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("画质") {
                Stepper("帧率：\(settings.fps) fps", value: $settings.fps, in: 15...120, step: 5)
                Stepper("码率：\(settings.bitrate) Mbps", value: $settings.bitrate, in: 5...100, step: 5)
                Text("USB 建议 60fps / 30Mbps；无线建议 30fps / 15Mbps。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("投屏窗口") {
                Picker("打开位置", selection: $settings.corner) {
                    ForEach(Corner.allCases, id: \.self) { c in
                        Text(c.label).tag(c)
                    }
                }
                .pickerStyle(.menu)

                Stepper("边距：\(settings.margin) pt", value: $settings.margin, in: 0...80, step: 4)

                Toggle("投屏窗口置顶（始终在最前）", isOn: $settings.alwaysOnTop)

                HStack {
                    Button("记住当前窗口位置") { controller.rememberPosition() }
                        .disabled(!controller.connected)
                    Button("立即移到预设位置") { controller.moveToPreset() }
                        .disabled(!controller.connected)
                }

                if let f = settings.customFrame {
                    Text("已记住：\(f.summary)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("还没有记住自定义位置。窗口会被放到预设角落，并记住大小。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("启动") {
                Toggle("登录时自动启动", isOn: launchBinding)
                Text("开启后会写入登录项（LaunchAgent），下次登录时自动打开 MateMirror 并按上方设置连接。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("引擎") {
                HStack {
                    Text("hnscrcpy")
                    Spacer()
                    Text(settings.enginePath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("选择…") { chooseEngine() }
                }
                Text("窗口定位由内置代理完成（启动时自动注入 hnscrcpy），不需要辅助功能等任何系统权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Text(controller.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    if controller.connected {
                        Button("断开连接") { controller.disconnect() }
                    } else {
                        Button("连接手机") { controller.connect() }
                            .disabled(controller.connecting)
                    }
                    Spacer()
                    Button("退出 MateMirror") { controller.quitAction() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, minHeight: 640)
    }

    private func chooseEngine() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.prompt = "选择 hnscrcpy.app"
        if panel.runModal() == .OK, let url = panel.url {
            settings.enginePath = url.path
        }
    }
}
