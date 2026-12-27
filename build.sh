#!/bin/sh
# 一键编译《C++创作中国人民飞》窗口版（macOS 原生窗口，无第三方依赖）
# 说明：macOS 自带的 c++/clang++ 默认按 C++98 编译，必须显式指定 -std=c++11 或更高，
#       否则会报一堆 "'auto' type specifier is a C++11 extension" 之类的错误。
set -e
cd "$(dirname "$0")"

SRC=renminfei.mm
OUT=renminfei

for CXX in "${CXX:-}" clang++ c++; do
    [ -z "$CXX" ] && continue
    command -v "$CXX" >/dev/null 2>&1 || continue
    for STD in c++17 c++14 c++11; do
        if "$CXX" -std=$STD -O2 -fobjc-arc -Wall -Wextra \
                 -framework Cocoa -framework ImageIO -framework AVFoundation "$SRC" -o "$OUT" 2>/dev/null; then
            echo "编译成功: ${OUT}  (编译器 ${CXX} / 标准 ${STD})"
            echo "运行: ./${OUT}"
            exit 0
        fi
    done
done

echo "编译失败。请确认已安装 Xcode 命令行工具：xcode-select --install" >&2
exit 1