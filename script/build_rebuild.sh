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
# 编译器从安装目录读取核心声明，构建产物移到源码树外后仍可独立使用。
mkdir -p "$BUILD_DIR/src/compiler/core"
for resource in src/compiler/core.jiang src/compiler/core/{traits,primitives,value}.jiang; do
  if [[ ! "$resource" -ef "$BUILD_DIR/$resource" ]]; then
    cp "$resource" "$BUILD_DIR/$resource"
  fi
done
printf 'OK %s\n' "$BUILD_DIR/bin/jiangc"
