#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/build/MateMirror.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# 图标
if [ -f "$HERE/icon-1024.png" ]; then
    ISET="$HERE/icon.iconset"
    rm -rf "$ISET"
    mkdir -p "$ISET"
    for s in 16 32 128 256 512; do
        sips -z "$s" "$s" "$HERE/icon-1024.png" --out "$ISET/icon_${s}x${s}.png" >/dev/null
        sips -z "$((s * 2))" "$((s * 2))" "$HERE/icon-1024.png" --out "$ISET/icon_${s}x${s}@2x.png" >/dev/null
    done
    sips -z 1024 1024 "$HERE/icon-1024.png" --out "$ISET/icon_512x512@2x.png" >/dev/null
    iconutil -c icns "$ISET" -o "$APP/Contents/Resources/MateMirror.icns"
fi

# JavaFX 窗口代理：必须打进 App 的 Resources，Engine.swift 会从 Bundle 里找它
# 依次尝试：JDK_HOME → JAVA_HOME → java_home 探测 → 仓库同级 .tools/ → PATH 上的 javac
if [ -z "${JDK_HOME:-}" ]; then
    if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/javac" ]; then
        JDK_HOME="$JAVA_HOME"
    else
        for cand in /usr/libexec/java_home; do
            [ -x "$cand" ] || continue
            for v in 21 17; do
                probe="$("$cand" -v "$v" 2>/dev/null || true)"
                if [ -n "$probe" ] && [ -x "$probe/bin/javac" ]; then JDK_HOME="$probe"; break 2; fi
            done
        done
    fi
fi
if [ -z "${JDK_HOME:-}" ]; then
    for probe in "$HERE"/../.tools/jdk*/Contents/Home; do
        [ -x "$probe/bin/javac" ] && { JDK_HOME="$probe"; break; }
    done
fi
JAVAC=""
if [ -n "${JDK_HOME:-}" ] && [ -x "$JDK_HOME/bin/javac" ]; then
    JAVAC="$JDK_HOME/bin/javac"
elif command -v javac >/dev/null 2>&1 && javac -version >/dev/null 2>&1; then
    JAVAC="$(command -v javac)"
    JDK_HOME="$(dirname "$(dirname "$(readlink -f "$JAVAC" 2>/dev/null || echo "$JAVAC")")")"
fi
mkdir -p "$HERE/build/agent-classes"
if [ -n "$JAVAC" ]; then
    # hnscrcpy 内置的是 Java 17 运行时，agent 必须编译成 17 字节码（class 61.0），
    # 用本机 JDK 21 默认编译成 65.0 会直接 UnsupportedClassVersionError。
    "$JAVAC" --release 17 -d "$HERE/build/agent-classes" "$HERE/Agent/WindowAgent.java"
    printf 'Premain-Class: WindowAgent\n' > "$HERE/build/agent.mf"
    JAR_BIN="$(dirname "$JAVAC")/jar"
    "$JAR_BIN" cfm "$HERE/build/WindowAgent.jar" "$HERE/build/agent.mf" \
        -C "$HERE/build/agent-classes" .
else
    echo "警告：找不到 javac，使用已有的 build/WindowAgent.jar" >&2
fi
if [ -f "$HERE/build/WindowAgent.jar" ]; then
    cp "$HERE/build/WindowAgent.jar" "$APP/Contents/Resources/WindowAgent.jar"
else
    echo "错误：缺少 WindowAgent.jar，构建中止" >&2
    exit 1
fi

# Dock 图标抑制：JavaFX 会把 Info.plist 里的 LSUIElement 覆盖回 Regular，
# 只能由 JVM 内部经 JNI 调 AppKit 改激活策略。编译失败不致命，只是 Dock 图标还在。
if [ -n "$JAVAC" ] && [ -d "$JDK_HOME/include" ]; then
    if clang -dynamiclib -O2 -o "$APP/Contents/Resources/libDockPolicy.dylib" \
        "$HERE/Agent/DockPolicy.m" \
        -I"$JDK_HOME/include" -I"$JDK_HOME/include/darwin" -framework Cocoa 2>/dev/null; then
        echo "DockPolicy: built"
    else
        echo "警告：libDockPolicy.dylib 编译失败，Dock 图标将保留" >&2
    fi
fi

mkdir -p "$HERE/.modulecache"
export CLANG_MODULE_CACHE_PATH="$HERE/.modulecache"
swiftc -module-cache-path "$HERE/.modulecache" -parse-as-library -O "$HERE"/Sources/*.swift \
    -o "$APP/Contents/MacOS/MateMirror" \
    -framework AppKit \
    -framework SwiftUI \
    -framework ApplicationServices \
    -framework CoreGraphics

codesign --force --deep --sign - "$APP" 2>/dev/null || true

echo "Built: $APP"
echo "Run:   open \"$APP\""
echo "Check: \"$APP/Contents/MacOS/MateMirror\" --doctor"
