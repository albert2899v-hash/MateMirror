# MateMirror — 鸿蒙投屏的“专属精简外壳”

给 hnscrcpy 套的一层 SwiftUI 菜单栏外壳，只做三件事：

1. **固定投屏窗口位置**：左上 / 右上 / 左下 / 右下 / 居中 / 记住自定义位置
2. **连接记忆**：记住上次的设备（无线 IP:端口 或 USB 序列号），可设置启动即自动连接
3. **开机自启动**：登录时自动拉起，并按设置连接、把窗口放到指定角落

投屏画面、鼠标点按/拖拽/滚轮、键盘输入这些底层能力全部沿用 **hnscrcpy**，没有重写视频管线。

## 组成

```
MateMirror.app            ← 本外壳（菜单栏常驻，无 Dock 图标）
  └─ orchestrates
       /Applications/hnscrcpy.app     ← 真正的投屏引擎（hdc + hosScrcpy）
       ~/.hnscrcpy/tools/mac-arm64/hdc ← 无线调试 tconn 用的 hdc
```

外壳用 `-javaagent` 把 `WindowAgent.jar` 注入引擎的 JVM，直接操作它的 JavaFX 窗口：
设置位置/尺寸/置顶，并把实际位置回写给外壳。**不需要辅助功能权限。**

投屏窗口出现后，代理会顺手做六件事，让用户只看到画面：

1. **隐藏引擎自己的窗口**：`hnscrcpy — 鸿蒙 NEXT 投屏` 设备列表窗口 `hide()` 并挪到屏幕外
2. **隐藏画面里的状态条**：`MirrorWindow` 的私有 `statusBar`（`FPS x | 解码 y | 丢帧 z`）设为不可见，每 2 秒复查一次，防它被引擎重新显示
3. **标题栏透明化 + 真正铺满**：`TitleHidden` + `titlebarAppearsTransparent` + `FullSizeContentView`；
   光改 styleMask 不够——窗口内容区已经是 948pt，JavaFX 场景却还按 920pt 在画，
   顶部就留出 28pt 黑边。所以改完再人为来一次 1pt 的尺寸抖动（`nudgeResize`），
   逼 JavaFX 重新量内容区（日志里能看到 `scene size 520x920 → 520x948`），画面才真铺满
4. **窗口宽度按画面比例对齐**：引擎用 `preserveRatio` + `fitWidth/fitHeight` 绑定画面，
   窗口比例和手机比例不一致就会留黑边（520×948 的窗口配 1320×2760 的手机，左右各空 33pt）。
   代理从 ImageView 读出原始宽高比，把窗口宽度改成 `高度 × 比例`（实测 520 → 453），
   外壳把这个比例记进 `lastAspect`，下次连接一开始就是正确宽度，不用等
5. **画面精确铺满（带 1pt 过扫）**：引擎把 ImageView 摆在 `(4, 2.0)`，左上会露出场景底色
   （27,27,31，看着就是细黑边）。代理用「缩放 + translate」把画面推到 `(-1,-1)`、尺寸放大到
   场景 +2pt，四周各多盖 1pt，亚像素缝隙就永远露不出来。
   > 2026-12-01 修的一处抖动：旧版每 400ms 用 `boundsInParent` 反推 `translate`，而 `boundsInParent`
   > 本身含 `translate`，于是自己和自己打架——解码出的帧宽高在两个值之间跳（0.47775 / 0.47831），
   > 反推目标就在 -2.0 / -2.5 之间反复写，顶部边缘每 400ms 抖 0.5pt。现在公式里不含 `translate`，
   > 且只在尺寸真变化时重算（日志 `fit image` 每次连接只出现一次），加上过扫兜底，边缘彻底静止。
6. **红黄绿回到左边 + 顶部整条可拖 + ⌥ 拖动**：三个系统按钮留在标题栏左上角（系统默认位，
   平时 alpha 0.55、鼠标进顶部 28pt 变实），同时：
   - 应用层 `NSEvent` 本地监听 `LeftMouseDown`：落在窗口顶部 28pt 且不在三个按钮上时，
     直接 `performWindowDragWithEvent:` 并把事件吞掉（JavaFX 收不到，不会误触成手机点击）。
     用本地监听而不是往内容视图上盖透明 NSView，是因为 JavaFX 的 `GlassView` 会吞掉命中测试；
   - 按住 **⌥ 拖画面任意位置**也能移动（JavaFX `Scene` 事件过滤器拦截，不按 ⌥ 时完全放行，
     触摸映射不受影响）；
   - 移动后外壳检测到位置变化，自动记成「自定义位置」，下次连接直接回原位。
7. **右侧工具栏悬停浮现**：`SideToolbar` 外层 `setManaged(false)` 脱离布局（画面因此占满整宽），
   鼠标进右边缘 130pt 才浮现

另外还会摘掉 Dock 图标：JavaFX 启动时会把激活策略强制设回 Regular（写 `LSUIElement` 无效），
所以由 `libDockPolicy.dylib`（JNI 桥）在进程内改回 `Accessory` —— Dock 和 ⌘Tab 里都不再出现引擎。

连接失败时不会隐藏主窗口，留着给人手动选设备。

## 构建与安装

**前置条件**

| 依赖 | 说明 |
|---|---|
| macOS 13+ | 用到了 SwiftUI `MenuBarExtra`、`NSWindowStyleMaskFullSizeContentView` |
| Xcode Command Line Tools | 提供 `swiftc`、`clang`、`sips`、`iconutil`（`xcode-select --install`） |
| JDK 17 或更高 | 只在构建时用：编译注入用的 `WindowAgent.jar`（`--release 17`）和 JNI 桥 `libDockPolicy.dylib`（需要 JDK 的 `include/` 头文件）。**运行时不需要 JDK**，引擎自带 Java 17 运行时 |
| **hnscrcpy.app** | 投屏引擎本体，需自行获取并安装到 `/Applications`。本仓库**不包含**它的源码与二进制 |

`build.sh` 会按 `JDK_HOME` → `JAVA_HOME` → `/usr/libexec/java_home` → 仓库同级 `.tools/jdk*` → `PATH` 的顺序自动找 JDK，找不到时回退到已有的 `build/WindowAgent.jar`。

```bash
cd MateMirror
./build.sh                          # 产出 build/MateMirror.app
cp -R build/MateMirror.app /Applications/
open /Applications/MateMirror.app
```

建议放在 `/Applications`：辅助功能授权和登录项都以 App 路径为锚点，换路径需要重新授权。

## 首次使用

1. 打开 App（菜单栏出现手机图标；首次启动会自动弹出设置窗口）
2. 设置 →「连接」：无线填 **手机 IP + 端口**（手机：设置 → 系统和更新 → 开发人员选项 → 无线调试）
   或切到「USB 线」填序列号；留空则自动选第一台已连接设备
3. **启动即自动连接**：默认已开启，打开 App 就会按上面的设置直接连，不用再点「连接手机」。
   启动时手机还没上线的话会静默重试 4 次（约 1 分钟），不弹窗。
   想关掉：菜单栏「启动时自动连接」取消勾选，或设置里关掉同名开关（手动「连接手机」始终保留）
4. 第一次如果窗口没归位，点菜单「窗口位置 → 移到预设位置」

> 手机端前提：开发者模式 + USB 调试（或无线调试）已打开；投屏期间手机需保持解锁。

## 日常使用

- **移动窗口**：拖窗口最上面那一条（约 20pt 高，看不见但能拖），或按住 **⌥ 拖画面任意位置**。
  拖动结束后位置会自动记住，下次连接直接回到这里
- 菜单栏图标 → 连接 / 断开
- 窗口位置：预设角落，或在投屏窗口里把窗口拖到想要的位置，点「记住当前窗口位置」
  （存下来的位置如果在屏幕外，连接时会自动夹回可视区域，并把修正值写回设置）
- 右侧工具栏：**默认不占位**，鼠标移到窗口右边缘才浮现（旋转、截图、音量、文本输入等都在里面）；
  刚连上会自己露 1.5 秒提示位置
- 窗口置顶：菜单「切换窗口置顶（⌘T）」，等价于在投屏窗口按 ⌘T（需要先点一下投屏窗口让它获得焦点）
- 开机自启：菜单「开机自动启动」或设置里的「登录时自动启动」
  （「启动时自动连接」默认已开，所以打开自启就等于开机即投屏，不用再点什么）

## 自检与排错

```bash
/Applications/MateMirror.app/Contents/MacOS/MateMirror --doctor
```

输出 hnscrcpy/hdc 路径、已连接设备、辅助功能授权、登录项、当前设置。
运行日志：`/tmp/matemirror.log`

## 已知限制

- **红黄绿按钮压在手机左上角**：三个系统按钮在标题栏左上角（约 50×22pt），会吃掉这一小块区域
  的触摸（手机状态栏的时间/电量那一带）。要操作那里，把窗口整体挪一下即可
- **顶部 28pt 是拖动区**：手机的下拉通知栏手势要在这一条下面开始；不想牺牲这一条，
  就用「⌥ + 拖画面」移动窗口
- **标题栏 App 图标已隐掉**：窗口标题栏最左边那个蓝色小方块是 macOS 画的 proxy icon，
  已用 `representedURL = nil` 去掉，画面是干净一块手机屏
- 锁屏时投屏黑屏（HarmonyOS 安全设计，所有同类工具都一样），解锁即恢复
- 不支持音频转发（hnscrcpy 本身没有音频通道）
- 窗口置顶是转发 hnscrcpy 的 ⌘T，投屏窗口需先获得焦点
- 连接过程中会“接管”已在运行的 hnscrcpy 窗口；点「断开连接」会把它一并关闭
- 修改「位置/画质」只对下一次连接生效；位置可以随时点「移到预设位置」
- 引擎主窗口（设备列表）连上后会自动藏起来且挪到屏幕外，所以**换设备要在外壳里断开再重连**，
  不能在引擎窗口里双击换机。想临时找回引擎界面，直接重启一次连接即可

## 无线连不上时先看这三条（2026-12-01 修复经验）

1. **端口每次都变**：鸿蒙「无线调试」页面显示的端口，每次重新打开/断开 Wi-Fi 都会换。
   旧端口填在设置里必然连不上。手机上进 设置 → 系统和更新 → 开发人员选项 → 无线调试，
   看当前显示的 IP:端口，填新的。
2. **hdc 的 "Connect OK" 是假成功**：`hdc tconn` 是异步的，手机根本不在线它也返回
   "Connect OK"。真正可靠的判断只有 `hdc list targets` 里出现设备。App 已内置复核。
   手动排查时也用这条：`~/.hnscrcpy/tools/mac-arm64/hdc list targets`
3. **假连接会缓存**：连过的旧地址会被 hdc server 缓存成“已连接”，之后 tconn 一直报
   "Target is connected, repeat operation"。App 现在连接前会自动 `hdc kill -r` 清缓存；
   手动清：`~/.hnscrcpy/tools/mac-arm64/hdc kill -r`


## 代码结构

| 文件 | 作用 |
|---|---|
| `Sources/AppController.swift` | 菜单栏、连接流程、状态、设置窗口 |
| `Sources/Settings.swift` | 设置持久化、旧版设置迁移、hnscrcpy 上次连接记录读取 |
| `Sources/Engine.swift` | hdc 封装、hnscrcpy 进程启动/接管/停止 |
| `Sources/Hdc.swift`、`Sources/Shell.swift` | hdc 命令封装（tconn 复核、清缓存）、子进程执行 |
| `Sources/WindowBridge.swift` | 与 Java 窗口代理的请求/回写文件协议 |
| `Agent/WindowAgent.java` | 注入 JVM 的代理：归位、置顶、隐藏引擎主窗口与状态条、画面铺满（过扫）、⌥ 拖动、工具栏悬停浮现 |
| `Agent/DockPolicy.m` | JNI 桥：Accessory 策略、标题栏透明化、红黄绿归位、隐藏 proxy icon、顶部落手拖动、场景重排（消黑边）、鼠标右边缘检测 |
| `Sources/WindowManager.swift` | 辅助功能 API、屏幕坐标换算、窗口归位、⌘T 转发 |
| `Sources/LaunchAtLogin.swift` | LaunchAgent 登录项 |
| `Sources/SettingsView.swift` | SwiftUI 设置面板 |
| `Scripts/make_icon.swift` | 生成 App 图标 |
| `Scripts/UITest.swift` | 离屏渲染设置面板，用于检查布局 |

## 许可

本仓库代码采用 [MIT License](LICENSE)。

它只是 hnscrcpy 的一层外壳，**不包含** hnscrcpy 的源码与二进制，与其作者无隶属关系；
使用前请自行获取 hnscrcpy 并遵守其自身许可。
