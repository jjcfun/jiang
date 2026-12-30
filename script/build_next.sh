#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/build}"
BUILD_BIN_DIR="${BUILD_BIN_DIR:-$BUILD_DIR/bin}"
NEXT_BIN="${NEXT_BIN:-$BUILD_BIN_DIR/jiangc.next}"
JIANGC_BIN="${JIANGC_BIN:-$BUILD_BIN_DIR/jiangc}"
VERIFY="${VERIFY:-full}"
BOOTSTRAP_DEPTH="${BOOTSTRAP_DEPTH:-next}"
COMPILER_BUILD_MODE="${COMPILER_BUILD_MODE:-debug}"
PACKAGE_VERSION="$(sed -nE 's/^[[:space:]]*version[[:space:]]*=[[:space:]]*"([A-Za-z0-9._+-]+)"[[:space:]]*;[[:space:]]*$/\1/p' "$ROOT_DIR/package.jiang" | head -n 1)"
JIANG_VERSION="$PACKAGE_VERSION"
NEXT_ARTIFACT_CACHE_DIR="${NEXT_ARTIFACT_CACHE_DIR:-$BUILD_DIR/artifact-cache/next/$JIANG_VERSION}"
# 版本由当前分支固定。调用方仅可确认预期版本，不能改写自举链。
readonly REQUIRED_BOOTSTRAP_VERSION="${PACKAGE_VERSION}-bootstrap"
if [ "${BOOTSTRAP_RELEASE_VERSION-$REQUIRED_BOOTSTRAP_VERSION}" != "$REQUIRED_BOOTSTRAP_VERSION" ]; then
  echo "BOOTSTRAP_RELEASE_VERSION must be $REQUIRED_BOOTSTRAP_VERSION for this checkout" >&2
  exit 2
fi
DEFAULT_BOOTSTRAP_BIN="$ROOT_DIR/build/rebuild-${PACKAGE_VERSION%.*}/bootstrap/bin/jiangc.next"
BOOTSTRAP_BIN="${BOOTSTRAP_BIN:-$DEFAULT_BOOTSTRAP_BIN}"
case "$BOOTSTRAP_BIN" in
  /*) ;;
  *) BOOTSTRAP_BIN="$ROOT_DIR/$BOOTSTRAP_BIN" ;;
esac

canonical_cache_dir() {
  mkdir -p "$1"
  (cd "$1" && pwd -P)
}

validate_cache_layout() {
  local bootstrap_cache
  local next_cache
  bootstrap_cache="$(canonical_cache_dir "$BOOTSTRAP_ARTIFACT_CACHE_DIR")"
  next_cache="$(canonical_cache_dir "$NEXT_ARTIFACT_CACHE_DIR")"
  case "$next_cache/" in
    "$bootstrap_cache/"*)
      echo "NEXT_ARTIFACT_CACHE_DIR must not be inside $BOOTSTRAP_ARTIFACT_CACHE_DIR" >&2
      exit 2
      ;;
  esac
  case "$bootstrap_cache/" in
    "$next_cache/"*)
      echo "NEXT_ARTIFACT_CACHE_DIR must not contain $BOOTSTRAP_ARTIFACT_CACHE_DIR" >&2
      exit 2
      ;;
  esac
}

if [ ! -x "$BOOTSTRAP_BIN" ]; then
  echo "missing Jiang $REQUIRED_BOOTSTRAP_VERSION compiler: $BOOTSTRAP_BIN" >&2
  exit 2
fi
BOOTSTRAP_VERSION="$("$BOOTSTRAP_BIN" --version | sed -n '1p')"
if [ "$BOOTSTRAP_VERSION" != "jiang $REQUIRED_BOOTSTRAP_VERSION" ]; then
  echo "expected jiang $REQUIRED_BOOTSTRAP_VERSION, got $BOOTSTRAP_VERSION ($BOOTSTRAP_BIN)" >&2
  exit 2
fi
if [[ "$BOOTSTRAP_BIN" -ef "$NEXT_BIN" || "$BOOTSTRAP_BIN" -ef "$JIANGC_BIN" ]]; then
  echo "bootstrap compiler must be separate from build outputs" >&2
  exit 2
fi

source "$ROOT_DIR/script/llvm_env.sh"
CLANG_BIN="$LLVM_CLANG"

case "$VERIFY" in
  none|smoke|full) ;;
  *)
    echo "invalid VERIFY=$VERIFY; expected none, smoke, or full" >&2
    exit 2
    ;;
esac

case "$BOOTSTRAP_DEPTH" in
  next|stable) ;;
  *)
    echo "invalid BOOTSTRAP_DEPTH=$BOOTSTRAP_DEPTH; expected next or stable" >&2
    exit 2
    ;;
esac

case "$COMPILER_BUILD_MODE" in
  debug|release) ;;
  *)
    echo "invalid COMPILER_BUILD_MODE=$COMPILER_BUILD_MODE; expected debug or release" >&2
    exit 2
    ;;
esac

case "$JIANG_VERSION" in
  (*[!A-Za-z0-9._+-]*|'')
    echo "invalid JIANG_VERSION=$JIANG_VERSION; expected [A-Za-z0-9._+-]+" >&2
    exit 2
    ;;
esac

write_compiler_build_id() {
  local compiler_bin="$1"
  local build_id
  if command -v shasum >/dev/null 2>&1; then
    build_id="$(shasum -a 256 "$compiler_bin" | awk '{print $1}')"
  elif command -v sha256sum >/dev/null 2>&1; then
    build_id="$(sha256sum "$compiler_bin" | awk '{print $1}')"
  else
    echo "missing shasum or sha256sum for compiler build id" >&2
    exit 2
  fi
  printf '%s\n' "$build_id" >"$compiler_bin.build-id"
}

emit_compiler() {
  local source_bin="$1"
  local output_bin="$2"
  local cache_dir="$3"
  test -x "$source_bin"
  printf '== build next: compile executable with %s ==\n' "$source_bin"
  "$source_bin" \
    --mode "$COMPILER_BUILD_MODE" \
    --artifact-cache-dir "$cache_dir" \
    --linker "$CLANG_BIN" \
    -o "$output_bin" \
    src/compiler/jiangc.jiang
  test -x "$output_bin"
  local actual_version
  actual_version="$("$output_bin" --version | sed -n '1p')"
  if [ "$actual_version" != "jiang $JIANG_VERSION" ]; then
    echo "expected jiang $JIANG_VERSION, got $actual_version ($output_bin)" >&2
    exit 1
  fi
  write_compiler_build_id "$output_bin"
  printf 'OK %s\n' "$output_bin"
}

mkdir -p "$BUILD_DIR" "$BUILD_BIN_DIR"
BOOTSTRAP_ARTIFACT_CACHE_DIR="$(mktemp -d "$(canonical_cache_dir "$BUILD_DIR")/seed-cache.XXXXXXXX")"
trap 'rm -rf "$BOOTSTRAP_ARTIFACT_CACHE_DIR"' EXIT
validate_cache_layout
printf '== build next: %s -> next ==\n' "$BOOTSTRAP_VERSION"
printf '== stable compiler build mode: %s ==\n' "$COMPILER_BUILD_MODE"
printf '== bootstrap cache: %s ==\n' "$BOOTSTRAP_ARTIFACT_CACHE_DIR"
printf '== current cache: %s ==\n' "$NEXT_ARTIFACT_CACHE_DIR"
emit_compiler "$BOOTSTRAP_BIN" "$NEXT_BIN" "$BOOTSTRAP_ARTIFACT_CACHE_DIR"
# 编译器在仓库外按可执行文件位置查找内建源码。
if [[ ! "$BUILD_DIR" -ef "$ROOT_DIR" ]]; then
  tar -cf - src/std src/compiler/{core.jiang,core,system,runtime,support} | tar -xf - -C "$BUILD_DIR"
fi

VERIFY_BIN="$NEXT_BIN"
if [ "$BOOTSTRAP_DEPTH" = "stable" ]; then
  printf '\n== build stable: next -> jiangc ==\n'
  emit_compiler "$NEXT_BIN" "$JIANGC_BIN" "$NEXT_ARTIFACT_CACHE_DIR"
  VERIFY_BIN="$JIANGC_BIN"
fi

if [ "$VERIFY" != "none" ]; then
  if [ "$VERIFY" = "full" ]; then
    printf '\n== next verify: compiler tests with %s ==\n' "$VERIFY_BIN"
    TEST_ROOT=test/compiler \
    JIANGC="$VERIFY_BIN" \
    bash "$ROOT_DIR/script/test.sh"
  else
    printf '\n== next verify: smoke with %s ==\n' "$VERIFY_BIN"
    BUILD_DIR="$BUILD_DIR" \
    JIANGC="$VERIFY_BIN" \
    bash "$ROOT_DIR/script/smoke.sh"
  fi

  printf '\n== next verify: backend cli smoke ==\n'
  BUILD_DIR="$BUILD_DIR" \
  JIANGC="$VERIFY_BIN" \
  bash "$ROOT_DIR/script/backend_cli_smoke.sh"
fi

if [ "$VERIFY" = "full" ]; then
  printf '\n== next verify: language tests with %s ==\n' "$VERIFY_BIN"
  JIANGC="$VERIFY_BIN" \
  bash "$ROOT_DIR/script/test.sh"
fi

chmod +x "$VERIFY_BIN"

printf '\nOK compiler: %s\n' "$VERIFY_BIN"
if [ "$BOOTSTRAP_DEPTH" = "next" ]; then
  printf 'stable compiler not rebuilt; run BOOTSTRAP_DEPTH=stable for release verification.\n'
else
  printf 'bootstrap candidate: %s\n' "$NEXT_BIN"
fi
