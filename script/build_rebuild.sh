#!/usr/bin/env bash
# 用固定种子构建独立编译入口。稳定自举仍使用 build_next.sh。
set -euo pipefail
cd "$(dirname "$0")/.."
BOOTSTRAP_RELEASE_VERSION="${BOOTSTRAP_RELEASE_VERSION:-0.6.1}"
BOOTSTRAP_BIN="${BOOTSTRAP_BIN:-$HOME/.jiang/versions/$BOOTSTRAP_RELEASE_VERSION/bin/jiangc}"
BUILD_DIR="${BUILD_DIR:-$PWD/build/rebuild-0.7/dev}"
source script/llvm_env.sh
version="$("$BOOTSTRAP_BIN" --version)"
if [ "$(printf '%s\n' "$version" | head -1)" != "jiang $BOOTSTRAP_RELEASE_VERSION" ]; then
  echo "unexpected bootstrap: $version" >&2
  exit 1
fi
mkdir -p "$BUILD_DIR/bin"
"$BOOTSTRAP_BIN" --mode "${COMPILER_BUILD_MODE:-release}" --artifact-cache-dir "$BUILD_DIR/seed-cache" \
  --linker "$LLVM_CLANG" -o "$BUILD_DIR/bin/jiangc" src/compiler/rebuild.jiang
# 内建模块按原目录布局安装，保留 std 和 core 的相对导入。
if [[ ! "$BUILD_DIR" -ef "$PWD" ]]; then
  tar -cf - src/std src/compiler/{core.jiang,core,system,runtime,support} | tar -xf - -C "$BUILD_DIR"
fi
printf 'OK %s\n' "$BUILD_DIR/bin/jiangc"
