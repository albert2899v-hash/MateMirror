#import <Cocoa/Cocoa.h>
#import <jni.h>

/*
 * 把承载投屏窗口的进程从 Dock / ⌘Tab 里摘掉，只留窗口本身。
 *
 * 为什么需要它：hnscrcpy 是 jpackage 打的 JavaFX 应用，JavaFX 启动时会把
 * NSApplicationActivationPolicy 强行设成 Regular，所以光在 Info.plist 里
 * 写 LSUIElement 是无效的（实测 lsappinfo 仍显示 type="Foreground"）。
 * 只能在 JVM 内部通过 JNI 调回 AppKit，把策略改成 Accessory。
 *
 * Accessory 应用：没有 Dock 图标、没有菜单栏，但窗口照常显示、可聚焦、可交互。
 */

static void mm_apply(void) {
    @autoreleasepool {
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    }
}

JNIEXPORT void JNICALL Java_WindowAgent_setAccessoryPolicy(JNIEnv *env, jclass cls) {
    (void)env;
    (void)cls;
    if ([NSThread isMainThread]) {
        mm_apply();
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            mm_apply();
        });
    }
}

/* ------------------------------------------------------------------ */
/* 标题栏处理：去掉标题文字和灰色底，画面铺满；红黄绿按钮悬停才浮现      */
/* ------------------------------------------------------------------ */

static NSTimer *mm_hoverTimer = nil;

static NSWindow *mm_find_mirror_window(void) {
    // 投屏窗口标题形如 "hnscrcpy — HUAWEI Mate 70 Air  (192.168.x.x:端口)"
    for (NSWindow *w in [NSApp windows]) {
        NSString *t = [w title];
        if (t.length > 0 && [t containsString:@"("]) return w;
    }
    return nil;
}

static void mm_log(NSString *msg) {
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
    FILE *f = fopen("/tmp/matemirror-native.log", "a");
    if (f != NULL) {
        fputs([line UTF8String], f);
        fclose(f);
    }
}

/*
 * 红黄绿按钮：保留，但整组挪到标题栏右上角，平时淡、鼠标进顶部 28pt 才变实。
 *
 * 原来的问题是它们停在左上角，正好压住画面里手机的图标，绿色（放大）按钮又
 * 盖住了标题栏拖动区。挪到右上角：左上角还给手机，按钮照样能用；
 * 顶部那一条（除按钮本身）全部可以拖动窗口。
 */
static NSArray<NSNumber *> *mm_button_kinds(void) {
    return @[@(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton)];
}

/*
 * 红黄绿回到左上角（系统默认位）。
 * 之前挪到右上角是为了躲开手机图标，现在标题栏的 App 图标已经隐掉，左边是空的。
 */
static void mm_relayout_traffic_lights(NSWindow *w) {
    NSButton *close = [w standardWindowButton:NSWindowCloseButton];
    NSButton *mini = [w standardWindowButton:NSWindowMiniaturizeButton];
    NSButton *zoom = [w standardWindowButton:NSWindowZoomButton];
    if (close == nil || mini == nil || zoom == nil) return;

    CGFloat y = close.frame.origin.y;
    CGFloat x0 = 8.0;                                  // 系统默认左边距
    [close setFrameOrigin:NSMakePoint(x0, y)];
    [mini setFrameOrigin:NSMakePoint(x0 + 20.0, y)];
    [zoom setFrameOrigin:NSMakePoint(x0 + 40.0, y)];
}

/*
 * 标题栏左上角那个蓝色小方块，是窗口的「App / 文档图标」（proxy icon）。
 * 标题栏透明 + 隐藏标题之后，标题栏只剩它还浮在画面之上，看着像屏幕上多出一个小图标。
 * 这里把标题栏里位于左上角、不是按钮的图标视图全部隐掉，画面就是干净一块手机屏。
 */
static BOOL mm_view_dumped = NO;

static void mm_dump_views(NSView *v, int depth) {
    if (depth > 5) return;
    for (NSView *s in [v subviews]) {
        mm_log([NSString stringWithFormat:@"view %*s%@ frame=%@ hidden=%d",
                depth * 2, "", NSStringFromClass([s class]),
                NSStringFromRect(s.frame), (int)s.isHidden]);
        mm_dump_views(s, depth + 1);
    }
}

static void mm_hide_icon_in(NSView *host, int depth) {
    if (depth > 5) return;
    CGFloat hostH = host.bounds.size.height;
    for (NSView *s in [host subviews]) {
        if ([s isKindOfClass:[NSButton class]]) continue;      // 红黄绿留着
        NSRect f = s.frame;
        NSString *cls = NSStringFromClass([s class]);
        BOOL looksLikeIcon = [s isKindOfClass:[NSImageView class]] ||
                             [cls.lowercaseString containsString:@"icon"];
        BOOL atTopLeft = (NSMinX(f) < 60.0 && NSMaxY(f) > hostH - 60.0 &&
                          f.size.width > 0 && f.size.width <= 60.0 &&
                          f.size.height > 0 && f.size.height <= 60.0);
        if (looksLikeIcon && atTopLeft && !s.isHidden) {
            s.hidden = YES;
            mm_log([NSString stringWithFormat:@"titlebar icon hidden: %@ %@", cls, NSStringFromRect(f)]);
        }
        mm_hide_icon_in(s, depth + 1);
    }
}

static void mm_hide_titlebar_icon(NSWindow *w) {
    // 有明确语义的两个入口，先关掉（有些实现靠它们才会画图标）
    if (w.representedURL != nil) w.representedURL = nil;
    if (w.representedFilename.length > 0) [w setRepresentedFilename:@""];

    NSView *frame = [[w contentView] superview];
    if (frame == nil) return;
    if (!mm_view_dumped) {
        mm_view_dumped = YES;
        mm_log(@"--- titlebar view tree ---");
        mm_dump_views(frame, 0);
        mm_log(@"--- end ---");
    }
    mm_hide_icon_in(frame, 0);
}

static void mm_update_traffic_lights(void) {
    NSWindow *w = mm_find_mirror_window();
    if (w == nil) return;

    mm_relayout_traffic_lights(w);
    mm_hide_titlebar_icon(w);

    // 鼠标在窗口顶部 28pt 以内 → 按钮变实，否则淡淡的
    NSPoint mouse = [NSEvent mouseLocation];      // 屏幕坐标，y 向上
    NSRect f = [w frame];
    BOOL inTopStrip = (mouse.x >= NSMinX(f) && mouse.x <= NSMaxX(f) &&
                       mouse.y <= NSMaxY(f) && mouse.y >= NSMaxY(f) - 28.0);
    CGFloat target = inTopStrip ? 1.0 : 0.55;

    for (NSNumber *k in mm_button_kinds()) {
        NSButton *b = [w standardWindowButton:(NSWindowButton)[k integerValue]];
        if (b == nil) continue;
        b.hidden = NO;
        b.enabled = YES;
        if (fabs(b.alphaValue - target) < 0.02) continue;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = 0.16;
            b.animator.alphaValue = target;
        } completionHandler:nil];
    }
}

/* ------------------------------------------------------------------ */
/* 顶部拖动区：用本地事件监听，不依赖 NSView                              */
/* ------------------------------------------------------------------ */

/*
 * 之前在内容视图上盖了一个透明 NSView 当抓手，结果完全收不到鼠标事件
 * （JavaFX 的 GlassView 把命中测试吞了，脚本模拟拖动验证过：窗口纹丝不动）。
 * 改成在应用层监听 LeftMouseDown：事件先过这里，落在顶部 28pt 且不在红黄绿按钮上
 * 就直接交给系统拖窗，并把事件吞掉，JavaFX 收不到——不会误触成手机点击。
 */
static const CGFloat kMMBandHeight = 28.0;
static id mm_drag_monitor = nil;

static void mm_install_drag_monitor(void) {
    if (mm_drag_monitor != nil) return;
    mm_drag_monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown
                                                           handler:^NSEvent *(NSEvent *e) {
        NSWindow *w = e.window;
        if (w == nil) return e;
        NSWindow *mirror = mm_find_mirror_window();
        if (mirror == nil || w != mirror) return e;

        NSPoint p = [e locationInWindow];             // 窗口坐标，y 向上
        NSRect f = [w frame];
        if (p.y < f.size.height - kMMBandHeight) return e;   // 不在顶部条

        // 点在红黄绿上就放行，交给系统按钮
        for (NSNumber *k in mm_button_kinds()) {
            NSButton *b = [w standardWindowButton:(NSWindowButton)[k integerValue]];
            if (b == nil) continue;
            NSRect r = [b convertRect:b.bounds toView:nil];   // → 窗口坐标
            if (NSPointInRect(p, r)) return e;
        }

        [w performWindowDragWithEvent:e];
        return nil;                                    // 吞掉，JavaFX 不再收到
    }];
    mm_log(@"drag monitor installed");
}

JNIEXPORT void JNICALL Java_WindowAgent_makeTitlebarTransparent(JNIEnv *env, jclass cls) {
    (void)env;
    (void)cls;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *w = mm_find_mirror_window();
        if (w == nil) return;

        // 标题文字隐藏 + 标题栏透明 + 内容延伸到标题栏区域，画面就铺满了
        [w setTitleVisibility:NSWindowTitleHidden];
        [w setTitlebarAppearsTransparent:YES];
        [w setStyleMask:([w styleMask] | NSWindowStyleMaskFullSizeContentView)];
        [w setAcceptsMouseMovedEvents:YES];
        [w setMovableByWindowBackground:YES];

        mm_update_traffic_lights();
        mm_install_drag_monitor();

        if (mm_hoverTimer == nil) {
            // 缩放窗口 / 切前台时系统会把按钮摆回左上角，定期补一次
            mm_hoverTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                            repeats:YES
                                                              block:^(NSTimer *t) {
                mm_update_traffic_lights();
            }];
        }
    });
}

/* ------------------------------------------------------------------ */
/* 内容区贴合：把 JavaFX 场景重新量一遍，消掉标题栏留下的黑边           */
/* ------------------------------------------------------------------ */

static NSString *mm_metrics(void) {
    NSWindow *w = mm_find_mirror_window();
    if (w == nil) return @"no window";
    return [NSString stringWithFormat:@"frame=%@ contentView=%@ layoutRect=%@ style=0x%lx",
            NSStringFromRect([w frame]),
            NSStringFromRect([[w contentView] frame]),
            NSStringFromRect([w contentLayoutRect]),
            (unsigned long)[w styleMask]];
}

/*
 * 只加 NSWindowStyleMaskFullSizeContentView 是不够的：
 * 窗口的内容视图已经变成整窗大小，但 JavaFX 的场景还是按原来的 920pt 高在画，
 * 顶部 28pt 就露出窗口底色（黑）。改完 styleMask 后人为来一次 1pt 的尺寸抖动，
 * 让 JavaFX 收到 resize 通知、按新的内容区重新给场景定尺寸，画面才真正铺满。
 */
JNIEXPORT void JNICALL Java_WindowAgent_nudgeResize(JNIEnv *env, jclass cls) {
    (void)env;
    (void)cls;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *w = mm_find_mirror_window();
        if (w == nil) { mm_log(@"nudge: no window"); return; }
        NSRect f = [w frame];
        mm_log([NSString stringWithFormat:@"metrics before nudge %@", mm_metrics()]);
        [w setFrame:NSMakeRect(f.origin.x, f.origin.y, f.size.width, f.size.height - 1.0) display:YES];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [w setFrame:f display:YES];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                mm_log([NSString stringWithFormat:@"metrics after nudge %@", mm_metrics()]);
            });
        });
    });
}

/* ------------------------------------------------------------------ */
/* 鼠标是否停在投屏窗口右边缘（给 Java 侧决定工具栏要不要浮现）          */
/* ------------------------------------------------------------------ */

JNIEXPORT jint JNICALL Java_WindowAgent_rightEdgeDist(JNIEnv *env, jclass cls) {
    (void)env;
    (void)cls;
    __block jint dist = 9999;
    void (^work)(void) = ^{
        NSWindow *w = mm_find_mirror_window();
        if (w == nil || ![w isVisible]) return;
        NSPoint m = [NSEvent mouseLocation];
        NSRect f = [w frame];
        if (!NSPointInRect(m, f)) return;
        dist = (jint)lround(NSMaxX(f) - m.x);
    };
    if ([NSThread isMainThread]) work();
    else dispatch_sync(dispatch_get_main_queue(), work);
    return dist;
}
