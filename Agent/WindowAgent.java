import java.io.IOException;
import java.lang.instrument.Instrumentation;
import java.lang.reflect.Method;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * MateMirror 的 JavaFX 窗口代理。
 *
 * 由 hnscrcpy 的 JVM 在启动时以 -javaagent 方式加载（通过 JAVA_TOOL_OPTIONS 环境变量），
 * 从请求文件读取窗口位置/尺寸/置顶，应用到 hnscrcpy 的投屏 Stage；
 * 并把窗口实际位置写回实际文件，供外壳 App 读取（“记住当前位置”）。
 *
 * 这样完全不需要 macOS 的“辅助功能”权限。
 */
public final class WindowAgent {

    private static String requestPath;
    private static Instrumentation instrumentation;
    private static ClassLoader appLoader;

    public static void premain(String args, Instrumentation inst) {
        log("premain start args=" + args);
        instrumentation = inst;
        String home = System.getProperty("user.home", "/tmp");
        requestPath = (args != null && !args.isEmpty())
                ? args
                : home + "/.matemirror/window.request";
        start("matemirror-poll", WindowAgent::pollLoop);
        start("matemirror-dump", WindowAgent::dumpLoop);
        start("matemirror-hover", WindowAgent::hoverLoop);
        log("threads started path=" + requestPath);
    }

    private static void start(String name, Runnable body) {
        Thread t = new Thread(body, name);
        t.setDaemon(true);
        t.start();
    }

    private static void pollLoop() {
        long applied = Long.MIN_VALUE;
        while (true) {
            try { Thread.sleep(350L); } catch (InterruptedException e) { return; }
            Map<String, String> req = read(requestPath);
            if (req == null) continue;
            lastRequest = req;
            long seq = parseLong(req.get("seq"), 0L);
            if (seq == applied) continue;
            final Map<String, String> r = req;
            if (runOnFx(() -> { apply(r); return null; })) {
                applied = seq;
            }
        }
    }

    private static void dumpLoop() {
        log("dump loop start");
        while (true) {
            try { Thread.sleep(400L); } catch (InterruptedException e) { return; }
            boolean queued = runOnFx(() -> { dump(); return null; });
            if (!queued) log("dump runOnFx false");
        }
    }

    private interface FxTask {
        Object run() throws Exception;
    }

    private static void log(String msg) {
        try {
            java.nio.file.Path p = java.nio.file.Paths.get("/tmp/matemirror-agent.log");
            java.nio.file.Files.write(p,
                (new java.util.Date() + " " + msg + "\n").getBytes("UTF-8"),
                java.nio.file.StandardOpenOption.CREATE, java.nio.file.StandardOpenOption.APPEND);
        } catch (Throwable ignored) { }
    }

    private static synchronized ClassLoader findAppLoader() {
        if (appLoader != null) return appLoader;
        if (instrumentation == null) return null;
        for (Class<?> c : instrumentation.getAllLoadedClasses()) {
            String n = c.getName();
            if (n.startsWith("javafx.") || n.startsWith("com.hnscrcpy")) {
                ClassLoader cl = c.getClassLoader();
                if (cl != null) { appLoader = cl; return cl; }
            }
        }
        return null;
    }

    private static Class<?> load(String name) {
        try {
            ClassLoader al = findAppLoader();
            if (al != null) return Class.forName(name, false, al);
        } catch (Throwable ignored) { }
        try { return Class.forName(name); } catch (Throwable ignored) { }
        try {
            ClassLoader cl = Thread.currentThread().getContextClassLoader();
            if (cl != null) return Class.forName(name, false, cl);
        } catch (Throwable ignored) { }
        try { return Class.forName(name, false, ClassLoader.getSystemClassLoader()); } catch (Throwable ignored) { }
        try {
            for (java.lang.ModuleLayer layer : java.lang.ModuleLayer.boot().parents()) { }
        } catch (Throwable ignored) { }
        try {
            java.util.Optional<java.lang.Module> m = java.lang.ModuleLayer.boot().findModule("javafx.graphics");
            if (m.isPresent()) return Class.forName(name, false, m.get().getClassLoader());
        } catch (Throwable ignored) { }
        return null;
    }

    private static boolean runOnFx(FxTask task) {
        try {
            Class<?> platform = load("javafx.application.Platform");
            if (platform == null) { log("Platform class not found"); return false; }
            Method runLater = platform.getMethod("runLater", Runnable.class);
            runLater.invoke(null, (Runnable) () -> {
                try { task.run(); } catch (Throwable t) { log("fx task error: " + t); }
            });
            return true;
        } catch (Throwable t) {
            log("runLater failed: " + t);
            return false;
        }
    }

    private static Object pickWindow() throws Exception {
        Class<?> windowCls = load("javafx.stage.Window");
        Class<?> stageCls = load("javafx.stage.Stage");
        if (windowCls == null) throw new ClassNotFoundException("javafx.stage.Window");
        Object listObj = windowCls.getMethod("getWindows").invoke(null);
        if (!(listObj instanceof List)) return null;
        List<?> list = (List<?>) listObj;
        Object fallback = null;
        Object best = null;
        double bestArea = 0;
        for (Object w : list) {
            if (fallback == null) fallback = w;
            if (stageCls == null || !stageCls.isInstance(w)) continue;
            String title = String.valueOf(stageCls.getMethod("getTitle").invoke(w));
            if (title != null && title.startsWith("hnscrcpy") && title.contains("(")) {
                return w; // 投屏窗口标题带设备串号
            }
            double area = numeric(windowCls.getMethod("getWidth").invoke(w)) * numeric(windowCls.getMethod("getHeight").invoke(w));
            if (area > bestArea) { bestArea = area; best = w; }
        }
        return best != null ? best : fallback;
    }

    private static void apply(Map<String, String> req) throws Exception {
        Object w = pickWindow();
        if (w == null) return;
        Class<?> cls = w.getClass();

        if (req.containsKey("x")) cls.getMethod("setX", double.class).invoke(w, parseDouble(req.get("x"), 0));
        if (req.containsKey("y")) cls.getMethod("setY", double.class).invoke(w, parseDouble(req.get("y"), 0));
        if (req.containsKey("w")) {
            double v = parseDouble(req.get("w"), 0);
            if (v > 100) cls.getMethod("setWidth", double.class).invoke(w, v);
        }
        if (req.containsKey("h")) {
            double v = parseDouble(req.get("h"), 0);
            if (v > 100) cls.getMethod("setHeight", double.class).invoke(w, v);
        }
        if (req.containsKey("onTop")) {
            boolean on = "1".equals(req.get("onTop"));
            try {
                Class<?> stageCls = load("javafx.stage.Stage");
                if (stageCls != null && stageCls.isInstance(w)) {
                    stageCls.getMethod("setAlwaysOnTop", boolean.class).invoke(w, on);
                }
            } catch (Throwable ignore) { }
        }
        dump();
    }

    private static void dump() {
        // 投屏窗口一旦出现，就把 hnscrcpy 的主窗口（设备列表）和统计浮层藏掉，
        // 只留画面。失败不影响投屏，所以整段都吞异常。
        hideAuxiliaryWindows();
        try {
            Object w = pickWindow();
            if (w == null) return;
            Class<?> cls = w.getClass();
            // 画面比例一到就把窗口宽度调准，否则两侧留黑边
            autoFitWidth(w, cls);
            // 再把它推到场景原点，抹掉引擎自己留的 4pt / 2.5pt 偏心
            snapImageToOrigin();
            Map<String, String> out = new LinkedHashMap<>();
            out.put("pid", String.valueOf(ProcessHandle.current().pid()));
            String title = "";
            try {
                Class<?> stageCls = load("javafx.stage.Stage");
                if (stageCls != null && stageCls.isInstance(w)) {
                    title = String.valueOf(stageCls.getMethod("getTitle").invoke(w));
                }
            } catch (Throwable ignore) { }
            out.put("title", title);
            out.put("x", String.valueOf(Math.round(parseDouble(String.valueOf(cls.getMethod("getX").invoke(w)), 0))));
            out.put("y", String.valueOf(Math.round(parseDouble(String.valueOf(cls.getMethod("getY").invoke(w)), 0))));
            out.put("w", String.valueOf(Math.round(parseDouble(String.valueOf(cls.getMethod("getWidth").invoke(w)), 0))));
            out.put("h", String.valueOf(Math.round(parseDouble(String.valueOf(cls.getMethod("getHeight").invoke(w)), 0))));
            // 画面宽高比：外壳据此把窗口宽度调成和画面一致，消除左右黑边
            out.put("aspect", String.format(java.util.Locale.US, "%.5f", mirrorAspect(w)));
            write(requestPath.replaceFirst("window\\.request$", "window.actual"), out);
            String sc = sceneSize(w);
            if (!sc.equals(lastSceneSig)) {
                lastSceneSig = sc;
                log("scene size " + sc);
            }
            String sig = out.get("x") + "," + out.get("y") + " " + out.get("w") + "x" + out.get("h");
            if (!sig.equals(lastDumpSig)) {
                lastDumpSig = sig;
                log("dump " + sig + " scene=" + sceneSize(w));
            }
        } catch (Throwable t) { log("dump error: " + t); }
    }

    /** 打印 JavaFX 场景尺寸，用来判断画面有没有铺满整个窗口 */
    private static String sceneSize(Object window) {
        try {
            Class<?> stageCls = load("javafx.stage.Stage");
            Class<?> sceneCls = load("javafx.scene.Scene");
            if (stageCls == null || sceneCls == null) return "?";
            Object scene = stageCls.getMethod("getScene").invoke(window);
            if (scene == null) return "null";
            double w = numeric(sceneCls.getMethod("getWidth").invoke(scene));
            double h = numeric(sceneCls.getMethod("getHeight").invoke(scene));
            return Math.round(w) + "x" + Math.round(h);
        } catch (Throwable t) { return "err:" + t; }
    }

    private static String lastDumpSig = "";
    private static String lastSceneSig = "";

    private static final java.util.Set<Object> hiddenAux =
            java.util.Collections.newSetFromMap(new java.util.IdentityHashMap<>());
    private static boolean implicitExitConfigured = false;
    private static boolean dockPolicyApplied = false;

    /** 由 DockPolicy.dylib 实现：把进程激活策略改成 Accessory，去掉 Dock 图标 */
    public static native void setAccessoryPolicy();

    /** 由 DockPolicy.dylib 实现：隐藏标题文字，画面铺满，红黄绿按钮改成悬停浮现 */
    public static native void makeTitlebarTransparent();

    /** 由 DockPolicy.dylib 实现：让 JavaFX 重新量一次内容区，消掉标题栏留下的黑边 */
    public static native void nudgeResize();

    /** 由 DockPolicy.dylib 实现：鼠标离窗口右边缘多少点（不在窗口内返回 9999） */
    public static native int rightEdgeDist();

    private static boolean titlebarDone = false;

    private static boolean applyTitlebar(Object mirror) {
        // 这条 native 方法在同一个 dylib 里，dylib 没加载成功就不能调
        if (titlebarDone || !dockPolicyApplied) return false;
        try {
            makeTitlebarTransparent();
            // 改完 styleMask 再抖一下尺寸，否则 JavaFX 场景还是旧高度，顶部留黑边
            nudgeResize();
            titlebarDone = true;
            log("titlebar transparent applied");
            installDragFilter(mirror);
            return true;
        } catch (Throwable t) {
            log("titlebar failed: " + t);
            return false;
        }
    }

    // ---- 按住 ⌥ 拖画面 = 移动整个窗口 ----

    /*
     * 画面本身要把鼠标事件转发给手机（点哪摸哪），所以不能整块当拖动区；
     * 而且窗口改成 FullSizeContentView 之后，原生标题栏被画面盖住，拖不动。
     * 这里在 Scene 上挂一层事件过滤器：按住 ⌥ 时拦下鼠标事件自己挪 Stage，
     * 不按 ⌥ 就原样放过去，触摸映射完全不受影响。
     * 另外顶部 26pt 有一条隐形拖动条（DockPolicy 装的），拖那里也能移动。
     */
    private static boolean dragInstalled = false;
    private static volatile boolean dragging = false;
    private static double dragStageX, dragStageY, dragMouseX, dragMouseY;

    private static void installDragFilter(Object stage) {
        if (dragInstalled) return;
        try {
            Class<?> sceneCls = load("javafx.scene.Scene");
            Class<?> stageCls = load("javafx.stage.Stage");
            Class<?> meCls = load("javafx.scene.input.MouseEvent");
            Class<?> ehCls = load("javafx.event.EventHandler");
            Class<?> etCls = load("javafx.event.EventType");
            if (sceneCls == null || stageCls == null || meCls == null || ehCls == null || etCls == null) return;
            Object scene = stageCls.getMethod("getScene").invoke(stage);
            if (scene == null) return;

            Object handler = java.lang.reflect.Proxy.newProxyInstance(
                    ehCls.getClassLoader(),
                    new Class<?>[]{ehCls},
                    (proxy, method, args) -> {
                        if ("handle".equals(method.getName()) && args != null && args.length == 1) {
                            onDragEvent(stage, meCls, args[0]);
                        }
                        return null;
                    });
            Method add = sceneCls.getMethod("addEventFilter", etCls, ehCls);
            for (String name : new String[]{"MOUSE_PRESSED", "MOUSE_DRAGGED", "MOUSE_RELEASED"}) {
                add.invoke(scene, meCls.getField(name).get(null), handler);
            }
            dragInstalled = true;
            log("alt-drag filter installed");
        } catch (Throwable t) { log("installDragFilter failed: " + t); }
    }

    private static void onDragEvent(Object stage, Class<?> meCls, Object ev) {
        try {
            Class<?> stageCls = load("javafx.stage.Stage");
            Class<?> eventCls = load("javafx.event.Event");
            if (stageCls == null || eventCls == null || !stageCls.isInstance(stage)) return;
            Object type = meCls.getMethod("getEventType").invoke(ev);
            boolean pressed = type == meCls.getField("MOUSE_PRESSED").get(null);
            boolean dragged = type == meCls.getField("MOUSE_DRAGGED").get(null);
            boolean released = type == meCls.getField("MOUSE_RELEASED").get(null);
            if (!pressed && !dragged && !released) return;

            if (pressed) {
                boolean alt = Boolean.TRUE.equals(meCls.getMethod("isAltDown").invoke(ev));
                if (!alt) return;
                dragging = true;
                dragStageX = numeric(stageCls.getMethod("getX").invoke(stage));
                dragStageY = numeric(stageCls.getMethod("getY").invoke(stage));
                dragMouseX = numeric(meCls.getMethod("getScreenX").invoke(ev));
                dragMouseY = numeric(meCls.getMethod("getScreenY").invoke(ev));
                eventCls.getMethod("consume").invoke(ev);
                return;
            }
            if (!dragging) return;
            if (dragged) {
                double sx = numeric(meCls.getMethod("getScreenX").invoke(ev));
                double sy = numeric(meCls.getMethod("getScreenY").invoke(ev));
                stageCls.getMethod("setX", double.class).invoke(stage, dragStageX + (sx - dragMouseX));
                stageCls.getMethod("setY", double.class).invoke(stage, dragStageY + (sy - dragMouseY));
                eventCls.getMethod("consume").invoke(ev);
                return;
            }
            dragging = false;
            eventCls.getMethod("consume").invoke(ev);
            log("window moved by alt-drag: " + Math.round(numeric(stageCls.getMethod("getX").invoke(stage)))
                    + "," + Math.round(numeric(stageCls.getMethod("getY").invoke(stage))));
        } catch (Throwable t) { log("onDragEvent error: " + t); }
    }

    private static volatile Map<String, String> lastRequest;

    // ---- 侧边工具栏：默认藏起来，鼠标靠近右边缘才浮现 ----

    private static Object sideToolbar;    // com.hnscrcpy.ui.SideToolbar
    private static Object toolbarBox;     // 它的外层 StackPane（右侧 64pt 那一列）
    private static Object toolbarSlot;    // 再上一层，HBox
    private static boolean toolbarReady = false;
    private static boolean toolbarShown = false;
    private static volatile long peekUntil = 0;
    private static volatile long minVisibleUntil = 0;

    private static Object findNodeByClass(Object node, String className) throws Exception {
        Class<?> nodeCls = load("javafx.scene.Node");
        Class<?> parentCls = load("javafx.scene.Parent");
        if (nodeCls == null || parentCls == null) return null;
        if (nodeCls.isInstance(node) && className.equals(node.getClass().getName())) return node;
        if (parentCls.isInstance(node)) {
            Object kids = parentCls.getMethod("getChildrenUnmodifiable").invoke(node);
            if (kids instanceof List) {
                for (Object k : (List<?>) kids) {
                    Object r = findNodeByClass(k, className);
                    if (r != null) return r;
                }
            }
        }
        return null;
    }

    /**
     * 找到右侧工具栏那一列，让它脱离布局：画面从此占满整宽，
     * 工具栏改成浮在画面右边缘、鼠标靠近才出现。
     */
    private static void setupToolbar(Object mirror) {
        if (toolbarReady) return;
        try {
            Class<?> stageCls = load("javafx.stage.Stage");
            Class<?> sceneCls = load("javafx.scene.Scene");
            Class<?> nodeCls = load("javafx.scene.Node");
            if (stageCls == null || sceneCls == null || nodeCls == null) return;
            Object scene = stageCls.getMethod("getScene").invoke(mirror);
            if (scene == null) return;
            Object root = sceneCls.getMethod("getRoot").invoke(scene);
            Object tb = findNodeByClass(root, "com.hnscrcpy.ui.SideToolbar");
            if (tb == null) return;
            Object box = nodeCls.getMethod("getParent").invoke(tb);
            if (box == null) return;
            Object slot = nodeCls.getMethod("getParent").invoke(box);
            if (slot == null) return;

            nodeCls.getMethod("setManaged", boolean.class).invoke(box, false);
            nodeCls.getMethod("setVisible", boolean.class).invoke(box, false);
            sideToolbar = tb;
            toolbarBox = box;
            toolbarSlot = slot;
            toolbarReady = true;
            // 刚连上先露 1.5 秒，让人知道菜单在右边；鼠标靠近也会浮现
            peekUntil = System.currentTimeMillis() + 1500;
            log("toolbar detached from layout");
        } catch (Throwable t) { log("setupToolbar error: " + t); }
    }

    /** 把工具栏贴到画面右边缘、垂直居中 */
    private static void positionToolbar() {
        try {
            if (!toolbarReady) return;
            Class<?> nodeCls = load("javafx.scene.Node");
            Class<?> regionCls = load("javafx.scene.layout.Region");
            Class<?> boundsCls = load("javafx.geometry.Bounds");
            if (nodeCls == null || regionCls == null || boundsCls == null) return;

            double hostW = numeric(regionCls.getMethod("getWidth").invoke(toolbarSlot));
            double hostH = numeric(regionCls.getMethod("getHeight").invoke(toolbarSlot));
            Object b = nodeCls.getMethod("getLayoutBounds").invoke(toolbarBox);
            double bw = numeric(boundsCls.getMethod("getWidth").invoke(b));
            double bh = numeric(boundsCls.getMethod("getHeight").invoke(b));
            if (hostW <= 0 || bw <= 0) return;

            double x = hostW - bw - 6;
            double y = Math.max(0, (hostH - bh) / 2);
            nodeCls.getMethod("relocate", double.class, double.class).invoke(toolbarBox, x, y);
            nodeCls.getMethod("toFront").invoke(toolbarBox);
        } catch (Throwable t) { log("positionToolbar error: " + t); }
    }

    private static void updateToolbar(boolean hot) {
        if (!toolbarReady) return;
        try {
            boolean menuOpen = false;
            try {
                Object r = sideToolbar.getClass().getMethod("isMenuShowing").invoke(sideToolbar);
                menuOpen = Boolean.TRUE.equals(r);
            } catch (Throwable ignore) { }
            boolean want = hot || menuOpen;
            Class<?> nodeCls = load("javafx.scene.Node");
            if (nodeCls == null) return;
            if (want) positionToolbar();
            if (want != toolbarShown) {
                nodeCls.getMethod("setVisible", boolean.class).invoke(toolbarBox, want);
                toolbarShown = want;
                log("toolbar " + (want ? "shown" : "hidden"));
            }
        } catch (Throwable t) { log("updateToolbar error: " + t); }
    }

    /**
     * 每 150ms 量一次鼠标到右边缘的距离。带滞后：进 130pt 才浮现，退到 200pt 以外才收起，
     * 否则鼠标停在边界上会来回闪。
     */
    private static void hoverLoop() {
        while (true) {
            try { Thread.sleep(150L); } catch (InterruptedException e) { return; }
            if (!toolbarReady || !dockPolicyApplied) continue;
            int dist;
            try { dist = rightEdgeDist(); } catch (Throwable t) { continue; }
            long now = System.currentTimeMillis();
            boolean want = now < peekUntil || dist <= (toolbarShown ? 200 : 130);
            if (!want && now < minVisibleUntil) want = true;   // 最少显示 0.4s，防抖
            if (want && !toolbarShown) {
                minVisibleUntil = now + 400;
                runOnFx(() -> { updateToolbar(true); return null; });
            } else if (!want && toolbarShown) {
                runOnFx(() -> { updateToolbar(false); return null; });
            }
        }
    }

    private static boolean applyDockPolicy() {
        if (dockPolicyApplied) return false;
        try {
            String jar = WindowAgent.class.getProtectionDomain().getCodeSource().getLocation().getPath();
            java.io.File here = new java.io.File(java.net.URLDecoder.decode(jar, "UTF-8")).getParentFile();
            java.io.File dylib = new java.io.File(here, "libDockPolicy.dylib");
            if (!dylib.isFile()) { log("dock policy: dylib missing at " + dylib); return false; }
            System.load(dylib.getAbsolutePath());
            setAccessoryPolicy();
            dockPolicyApplied = true;
            log("dock policy applied (Accessory)");
            return true;
        } catch (Throwable t) {
            log("dock policy failed: " + t);
            return false;
        }
    }

    /**
     * 隐藏投屏窗口以外的 JavaFX 窗口（hnscrcpy 的设备列表主窗口、FPS 统计浮层等）。
     * 判定条件：必须已经存在标题带设备串号 "(" 的投屏窗口，否则不动——
     * 连接失败时主窗口要留着给用户手动操作。
     */
    private static void hideAuxiliaryWindows() {
        try {
            Class<?> windowCls = load("javafx.stage.Window");
            Class<?> stageCls = load("javafx.stage.Stage");
            if (windowCls == null || stageCls == null) return;

            // 主窗口藏起来后如果没有其它可见窗口，JavaFX 会自作主张退出，先关掉这个行为
            if (!implicitExitConfigured) {
                try {
                    Class<?> platform = load("javafx.application.Platform");
                    if (platform != null) {
                        platform.getMethod("setImplicitExit", boolean.class).invoke(null, false);
                        implicitExitConfigured = true;
                        log("Platform.setImplicitExit(false)");
                    }
                } catch (Throwable ignore) { }
            }

            Object listObj = windowCls.getMethod("getWindows").invoke(null);
            if (!(listObj instanceof List)) return;
            List<?> list = (List<?>) listObj;

            Method getTitle = stageCls.getMethod("getTitle");
            Method isShowing = stageCls.getMethod("isShowing");
            Method hide = stageCls.getMethod("hide");

            Object mirror = null;
            for (Object w : list) {
                if (!stageCls.isInstance(w)) continue;
                String t = String.valueOf(getTitle.invoke(w));
                if (t != null && t.contains("(") && Boolean.TRUE.equals(isShowing.invoke(w))) {
                    mirror = w;
                    break;
                }
            }
            if (mirror == null) return;

            // 投屏画面已经出来了，这时才摘 Dock 图标，避免连接失败时用户连界面都找不到
            boolean policyChanged = applyDockPolicy();

            // 标题栏透明化：必须在投屏窗口存在后再做，否则找不到目标窗口
            boolean titlebarChanged = applyTitlebar(mirror);

            // 画面里的 "FPS x | 解码 y | 丢帧 z" 状态条也一并藏掉
            hideStatusHud(mirror);

            // 右侧工具栏脱离布局，改成鼠标靠近才浮现
            setupToolbar(mirror);
            if (toolbarShown) updateToolbar(true);

            for (Object w : list) {
                if (!stageCls.isInstance(w)) continue;
                String t = String.valueOf(getTitle.invoke(w));
                if (t != null && t.contains("(")) continue;      // 投屏窗口本身
                if (hiddenAux.contains(w)) continue;             // 处理过就不再动
                boolean showing = Boolean.TRUE.equals(isShowing.invoke(w));
                hide.invoke(w);
                // 双保险：JavaFX 的 hide() 在本引擎上只会标记不可见，NSWindow 仍留在屏幕上，
                // 所以同时把窗口挪出可视区域，确保用户一点都看不到。
                stageCls.getMethod("setX", double.class).invoke(w, -20000.0);
                stageCls.getMethod("setY", double.class).invoke(w, -20000.0);
                hiddenAux.add(w);
                log("aux window hidden: " + t + " wasShowing=" + showing);
            }

            // 切换激活策略 / 改标题栏样式都会让系统顺手重摆窗口（实测 1192,49 → 1276,57），
            // 所以改完按最近一次请求把投屏窗口摆回去。
            if ((policyChanged || titlebarChanged) && lastRequest != null) {
                Map<String, String> r = lastRequest;
                if (r.containsKey("x")) stageCls.getMethod("setX", double.class).invoke(mirror, parseDouble(r.get("x"), 0));
                if (r.containsKey("y")) stageCls.getMethod("setY", double.class).invoke(mirror, parseDouble(r.get("y"), 0));
                if (r.containsKey("w")) {
                    double v = parseDouble(r.get("w"), 0);
                    if (v > 100) stageCls.getMethod("setWidth", double.class).invoke(mirror, v);
                }
                if (r.containsKey("h")) {
                    double v = parseDouble(r.get("h"), 0);
                    if (v > 100) stageCls.getMethod("setHeight", double.class).invoke(mirror, v);
                }
                log("reapply after policy: " + r.get("x") + "," + r.get("y"));
            }
        } catch (Throwable t) { log("hideAux error: " + t); }
    }

    private static boolean hudHidden = false;
    private static long lastHudScan = 0;
    private static double cachedAspect = 0;
    private static Object lastImageView = null;

    /** 四周各多铺 1pt，把亚像素缝隙（0.5pt 黑线）盖掉 */
    private static final double OVERSCAN = 1.0;

    private static double snapSceneW = -1, snapSceneH = -1;
    private static double snapImgW = -1, snapImgH = -1;

    /**
     * 让画面精确铺满场景，并把四周各自多铺 1pt（OVERSCAN）。
     *
     * 旧版每 400ms 用 boundsInParent 反推 translate，而 boundsInParent 又包含 translate，
     * 于是自己和自己打架：引擎解码出的帧宽高在两个值之间来回跳（0.47775 / 0.47831），
     * 反推出的目标值就在 -2.0 和 -2.5 之间反复写，画面顶部每 400ms 抖 0.5pt，
     * 看起来就是“顶部边缘微微跳动”。现在改成：
     *   1. 用 layoutBounds + layoutX/Y 算，公式里不含 translate，不会自我反馈；
     *   2. 再叠 1pt 过扫，就算尺寸有 0.5pt 级抖动也永远盖满，不会露黑线；
     *   3. 只有尺寸真的变了才重新算，稳定后一次都不写。
     */
    private static void snapImageToOrigin() {
        Object iv = lastImageView;
        if (iv == null) return;
        try {
            Class<?> nodeCls = load("javafx.scene.Node");
            Class<?> sceneCls = load("javafx.scene.Scene");
            Class<?> boundsCls = load("javafx.geometry.Bounds");
            if (nodeCls == null || sceneCls == null || boundsCls == null) return;

            Object scene = nodeCls.getMethod("getScene").invoke(iv);
            if (scene == null) return;
            double sw = numeric(sceneCls.getMethod("getWidth").invoke(scene));
            double sh = numeric(sceneCls.getMethod("getHeight").invoke(scene));
            if (sw < 50 || sh < 50) return;

            Object lb = nodeCls.getMethod("getLayoutBounds").invoke(iv);
            double bw = numeric(boundsCls.getMethod("getWidth").invoke(lb));
            double bh = numeric(boundsCls.getMethod("getHeight").invoke(lb));
            double minX = numeric(boundsCls.getMethod("getMinX").invoke(lb));
            double minY = numeric(boundsCls.getMethod("getMinY").invoke(lb));
            if (bw < 10 || bh < 10) return;

            boolean sizeChanged = Math.abs(sw - snapSceneW) > 0.5 || Math.abs(sh - snapSceneH) > 0.5;
            boolean imageChanged = snapImgW <= 0
                    || Math.abs(bw - snapImgW) > snapImgW * 0.02
                    || Math.abs(bh - snapImgH) > snapImgH * 0.02;
            if (!sizeChanged && !imageChanged) return;

            double sx = (sw + 2 * OVERSCAN) / bw;
            double sy = (sh + 2 * OVERSCAN) / bh;
            double lx = numeric(nodeCls.getMethod("getLayoutX").invoke(iv));
            double ly = numeric(nodeCls.getMethod("getLayoutY").invoke(iv));
            // 缩放以 layoutBounds 中心为轴，所以要把轴心偏移补回去
            double pivotX = minX + bw / 2;
            double pivotY = minY + bh / 2;
            double tx = -OVERSCAN - lx - minX * sx - pivotX * (1 - sx);
            double ty = -OVERSCAN - ly - minY * sy - pivotY * (1 - sy);

            nodeCls.getMethod("setScaleX", double.class).invoke(iv, sx);
            nodeCls.getMethod("setScaleY", double.class).invoke(iv, sy);
            nodeCls.getMethod("setTranslateX", double.class).invoke(iv, tx);
            nodeCls.getMethod("setTranslateY", double.class).invoke(iv, ty);
            snapSceneW = sw;
            snapSceneH = sh;
            snapImgW = bw;
            snapImgH = bh;
            log("fit image: scene " + Math.round(sw) + "x" + Math.round(sh)
                    + " image " + round1(bw) + "x" + round1(bh)
                    + " scale " + String.format(java.util.Locale.US, "%.5f", sx)
                    + " translate " + round1(tx) + "," + round1(ty));
        } catch (Throwable t) { log("snap error: " + t); }
    }

    private static String round1(double v) {
        return String.valueOf(Math.round(v * 10) / 10.0);
    }

    /**
     * 投屏画面的原始宽高比（手机分辨率决定的）。
     *
     * hnscrcpy 的 ImageView 是 preserveRatio=true，fitWidth/fitHeight 绑在 StackPane 上：
     * 窗口比例一旦和手机比例不一致，多出来的部分就会被留成黑边（宽度多 → 左右黑边）。
     * 把 aspect 报给外壳，外壳按它反推窗口宽度，就能做到画面正好铺满。
     */
    private static double mirrorAspect(Object stage) {
        try {
            Class<?> stageCls = load("javafx.stage.Stage");
            Class<?> sceneCls = load("javafx.scene.Scene");
            Class<?> nodeCls = load("javafx.scene.Node");
            Class<?> parentCls = load("javafx.scene.Parent");
            Class<?> ivCls = load("javafx.scene.image.ImageView");
            Class<?> imgCls = load("javafx.scene.image.Image");
            if (stageCls == null || sceneCls == null || nodeCls == null
                    || parentCls == null || ivCls == null || imgCls == null) return 0;
            Object scene = stageCls.getMethod("getScene").invoke(stage);
            if (scene == null) return 0;
            Object root = sceneCls.getMethod("getRoot").invoke(scene);
            if (root == null) return 0;
            double[] found = new double[]{0};
            findImageAspect(root, parentCls, ivCls, imgCls, found);
            if (found[0] > 0 && Math.abs(found[0] - cachedAspect) > 0.0001) {
                cachedAspect = found[0];
                log("mirror aspect " + String.format(java.util.Locale.US, "%.5f", found[0]));
            }
            return cachedAspect;
        } catch (Throwable t) { log("aspect error: " + t); return 0; }
    }

    private static void findImageAspect(Object node, Class<?> parentCls, Class<?> ivCls,
                                        Class<?> imgCls, double[] found) throws Exception {
        if (found[0] > 0) return;
        if (ivCls.isInstance(node)) {
            Object img = ivCls.getMethod("getImage").invoke(node);
            if (img != null) {
                lastImageView = node;
                double iw = ((Number) imgCls.getMethod("getWidth").invoke(img)).doubleValue();
                double ih = ((Number) imgCls.getMethod("getHeight").invoke(img)).doubleValue();
                if (iw > 0 && ih > 0) { found[0] = iw / ih; return; }
            } else if (!aspectProbeLogged) {
                aspectProbeLogged = true;
                Object fw = ivCls.getMethod("getFitWidth").invoke(node);
                Object fh = ivCls.getMethod("getFitHeight").invoke(node);
                log("imageview found but image null, fit=" + fw + "x" + fh);
            }
        }
        if (parentCls.isInstance(node)) {
            Object kids = parentCls.getMethod("getChildrenUnmodifiable").invoke(node);
            if (kids instanceof List) {
                for (Object k : (List<?>) kids) findImageAspect(k, parentCls, ivCls, imgCls, found);
            }
        }
    }

    private static boolean aspectProbeLogged = false;
    private static double lastFitWidth = 0;

    /**
     * 把窗口宽度调成画面比例，消除左右黑边。
     *
     * 宽度一改，JavaFX 会让 ImageView 重新按 preserveRatio 布局，画面正好铺满。
     * 右边的边保持不动（x 同步左移），避免窗口缩窄后跟屏幕边缘之间空出一条。
     * 因为画面首帧到达前 ImageView 的 image 还是 null，所以这里每次都试，能算出来才调。
     */
    private static void autoFitWidth(Object stage, Class<?> cls) {
        try {
            double aspect = mirrorAspect(stage);
            if (aspect <= 0.2 || aspect >= 3.0) return;
            double w = ((Number) cls.getMethod("getWidth").invoke(stage)).doubleValue();
            double h = ((Number) cls.getMethod("getHeight").invoke(stage)).doubleValue();
            double x = ((Number) cls.getMethod("getX").invoke(stage)).doubleValue();
            if (w <= 0 || h <= 0) return;
            double want = Math.round(h * aspect);
            if (Math.abs(want - w) < 2) return;
            cls.getMethod("setWidth", double.class).invoke(stage, want);
            cls.getMethod("setX", double.class).invoke(stage, x + (w - want));
            if (Math.abs(lastFitWidth - want) >= 1) {
                lastFitWidth = want;
                log("auto-fit width " + Math.round(w) + " -> " + Math.round(want) + " (aspect " + aspect + ")");
            }
        } catch (Throwable t) { log("autoFit error: " + t); }
    }

    /**
     * 隐藏投屏画面里的状态条。它是 MirrorWindow 的私有 statusBar（Label），
     * 文本形如 "FPS 30 | 解码 1200 | 丢帧 3"，叠在画面下方。
     * statusBar 是 private 字段、模块也没 opens，所以不去碰字段，直接遍历场景找这个 Label。
     *
     * 每 2 秒复查一次：引擎在会话状态变化时可能会把它重新显示出来。
     */
    private static void hideStatusHud(Object stage) {
        long now = System.currentTimeMillis();
        if (now - lastHudScan < 2000) return;
        lastHudScan = now;
        try {
            Class<?> stageCls = load("javafx.stage.Stage");
            Class<?> sceneCls = load("javafx.scene.Scene");
            Class<?> nodeCls = load("javafx.scene.Node");
            Class<?> parentCls = load("javafx.scene.Parent");
            Class<?> labelCls = load("javafx.scene.control.Label");
            if (stageCls == null || sceneCls == null || nodeCls == null
                    || parentCls == null || labelCls == null) return;

            Object scene = stageCls.getMethod("getScene").invoke(stage);
            if (scene == null) return;
            Object root = sceneCls.getMethod("getRoot").invoke(scene);
            if (root == null) return;

            int n = scanForHud(root, nodeCls, parentCls, labelCls);
            if (n > 0 && !hudHidden) {
                hudHidden = true;
                log("status hud hidden, nodes=" + n);
            }
        } catch (Throwable t) { log("hideStatusHud error: " + t); }
    }

    private static int scanForHud(Object node, Class<?> nodeCls, Class<?> parentCls, Class<?> labelCls) throws Exception {
        int found = 0;
        if (labelCls.isInstance(node)) {
            Object text = labelCls.getMethod("getText").invoke(node);
            if (text != null && text.toString().trim().startsWith("FPS")) {
                nodeCls.getMethod("setVisible", boolean.class).invoke(node, false);
                nodeCls.getMethod("setManaged", boolean.class).invoke(node, false);
                found++;
            }
        }
        if (parentCls.isInstance(node)) {
            Object kids = parentCls.getMethod("getChildrenUnmodifiable").invoke(node);
            if (kids instanceof List) {
                for (Object k : (List<?>) kids) found += scanForHud(k, nodeCls, parentCls, labelCls);
            }
        }
        return found;
    }

    private static Map<String, String> read(String path) {
        try {
            Path p = Paths.get(path);
            if (!Files.isRegularFile(p)) return null;
            Map<String, String> map = new LinkedHashMap<>();
            for (String line : Files.readAllLines(p)) {
                int idx = line.indexOf('=');
                if (idx > 0) map.put(line.substring(0, idx).trim(), line.substring(idx + 1).trim());
            }
            return map;
        } catch (IOException e) {
            return null;
        }
    }

    private static void write(String path, Map<String, String> map) {
        try {
            Path p = Paths.get(path);
            Path dir = p.getParent();
            if (dir != null) Files.createDirectories(dir);
            StringBuilder sb = new StringBuilder();
            for (Map.Entry<String, String> e : map.entrySet()) {
                sb.append(e.getKey()).append('=').append(e.getValue()).append('\n');
            }
            Path tmp = Paths.get(path + ".tmp");
            Files.write(tmp, sb.toString().getBytes("UTF-8"));
            Files.move(tmp, p, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } catch (Throwable ignored) { }
    }

    private static double numeric(Object o) {
        if (o instanceof Number) return ((Number) o).doubleValue();
        return 0;
    }

    private static long parseLong(String s, long dft) {
        try { return Long.parseLong(s.trim()); } catch (Exception e) { return dft; }
    }

    private static double parseDouble(String s, double dft) {
        try { return Double.parseDouble(s.trim()); } catch (Exception e) { return dft; }
    }
}
