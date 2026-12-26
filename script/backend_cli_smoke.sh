#!/usr/bin/env bash
set -euo pipefail
trap 'case $- in *e*) echo "backend CLI smoke failed at line $LINENO" >&2 ;; esac' ERR

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/build}"
SMOKE_BUILD_DIR="$BUILD_DIR/smoke/stage2_backend_cli"
PACKAGE_VERSION="$(sed -nE 's/^[[:space:]]*version[[:space:]]*=[[:space:]]*"([A-Za-z0-9._+-]+)"[[:space:]]*;[[:space:]]*$/\1/p' "$ROOT_DIR/package.jiang" | head -n 1)"
EXPECTED_COMPILER_VERSION="${EXPECTED_COMPILER_VERSION:-$PACKAGE_VERSION}"
HOST_OS="$(uname -s)"
HOST_ARCH="$(uname -m)"

source "$ROOT_DIR/script/llvm_env.sh"

assert_file_matches() {
  local path="$1"
  local pattern="$2"
  local output="$path.file"
  file "$path" >"$output"
  if grep -Eiq "$pattern" "$output"; then
    return
  fi
  cat "$output" >&2
  return 1
}

# 平台模块只能发布所选入口，不能同时带入其他 ABI 的入口符号。
assert_startup_entry() {
  local path="$1"
  local expected="$2"
  local entries
  # LLVM 允许用双引号包住外部链接名。按符号身份检查，同时拒绝额外入口。
  entries="$(sed -En 's/^define [^@]*@"?(main|__main_void|_start)"?\(.*/\1/p' "$path")"
  if [ "$entries" != "$expected" ]; then
    echo "unexpected startup entry in $path: expected '$expected', got '$entries'" >&2
    return 1
  fi
}

mkdir -p "$SMOKE_BUILD_DIR"
cd "$ROOT_DIR"

COMPILER_UNDER_TEST="${JIANGC:-}"
if [ -z "$COMPILER_UNDER_TEST" ]; then
  COMPILER_UNDER_TEST="$(command -v jiangc || true)"
  if [ -z "$COMPILER_UNDER_TEST" ] || [ ! -x "$COMPILER_UNDER_TEST" ]; then
    echo "missing compiler: set JIANGC or put jiangc on PATH" >&2
    echo "install Jiang $EXPECTED_COMPILER_VERSION so jiangc is on PATH" >&2
    exit 2
  fi
  COMPILER_VERSION="$("$COMPILER_UNDER_TEST" --version | sed -n '1p')"
  case "$COMPILER_VERSION" in
    "jiang $EXPECTED_COMPILER_VERSION") ;;
    *)
      echo "unsupported bootstrap compiler: $COMPILER_VERSION" >&2
      echo "install Jiang $EXPECTED_COMPILER_VERSION so jiangc is on PATH, or pass JIANGC=<compiler>" >&2
      exit 2
      ;;
  esac
elif [ ! -x "$COMPILER_UNDER_TEST" ]; then
  echo "missing compiler: $COMPILER_UNDER_TEST" >&2
  exit 2
fi
COMPILER_VERSION="$("$COMPILER_UNDER_TEST" --version | sed -n '1p')"

clang_bin="$LLVM_CLANG"
compiler_bin="$COMPILER_UNDER_TEST"

check_version() {
  local dir="$SMOKE_BUILD_DIR/version"
  mkdir -p "$dir/bin" "$dir/empty"
  cat > "$dir/bin/clang" <<'EOF'
#!/bin/sh
test "$1" = --version || exit 1
printf 'clang version 22.1.8\r\nTarget: x86_64-unknown-linux-gnu\r\n'
EOF
  chmod +x "$dir/bin/clang"
  PATH="$dir/bin" JIANG_HOST_TARGET=default-target "$compiler_bin" --version >"$dir/default"
  grep -Fxq "jiang $EXPECTED_COMPILER_VERSION" "$dir/default"
  grep -Fxq 'target: x86_64-unknown-linux-gnu' "$dir/default"
  grep -Fxq 'LLVM: clang version 22.1.8' "$dir/default"
  PATH="$dir/bin" JIANG_HOST_TARGET=wasm32-unknown-unknown "$compiler_bin" --version >"$dir/target"
  grep -Fxq 'target: wasm32-unknown-unknown' "$dir/target"
  PATH="$dir/empty" "$compiler_bin" --version >"$dir/missing"
  grep -Fxq 'LLVM: unavailable' "$dir/missing"
}
check_version
printf 'PASS version, target override and unavailable driver\n'

host_clang_link_args=()
sample="$SMOKE_BUILD_DIR/minimal.jiang"
sample_ll="$SMOKE_BUILD_DIR/minimal.ll"
sample_obj="$SMOKE_BUILD_DIR/minimal.o"
sample_from_ll="$SMOKE_BUILD_DIR/minimal_from_ll"
sample_from_obj="$SMOKE_BUILD_DIR/minimal_from_obj"
sample_with_link_arg="$SMOKE_BUILD_DIR/minimal_with_link_arg"
sample_release_obj="$SMOKE_BUILD_DIR/minimal_release.o"
sample_from_release_obj="$SMOKE_BUILD_DIR/minimal_from_release_obj"
sample_release_bin="$SMOKE_BUILD_DIR/minimal_release"
system_env_bin="$SMOKE_BUILD_DIR/system_env"
package_release_bin="$SMOKE_BUILD_DIR/package_release"
field_sample="$SMOKE_BUILD_DIR/field_projection.jiang"
field_ll="$SMOKE_BUILD_DIR/field_projection.ll"
field_bin="$SMOKE_BUILD_DIR/field_projection"
system_fs_sample="$ROOT_DIR/test/compiler/fixture/system_fs_target.jiang"
system_fs_linux_ll="$SMOKE_BUILD_DIR/system_fs_linux.ll"
system_fs_linux_no_libc_ll="$SMOKE_BUILD_DIR/system_fs_linux_no_libc.ll"
alloc_sample="$SMOKE_BUILD_DIR/no_libc_alloc.jiang"
alloc_no_libc_ll="$SMOKE_BUILD_DIR/no_libc_alloc.ll"
alloc_no_libc_obj="$SMOKE_BUILD_DIR/no_libc_alloc.o"
alloc_no_libc_nm="$SMOKE_BUILD_DIR/no_libc_alloc.nm"
alloc_no_libc_undefined_nm="$SMOKE_BUILD_DIR/no_libc_alloc.undefined.nm"
alloc_linux_no_libc_ll="$SMOKE_BUILD_DIR/no_libc_alloc_linux.ll"
alloc_linux_no_libc_obj="$SMOKE_BUILD_DIR/no_libc_alloc_linux.o"
alloc_linux_no_libc_nm="$SMOKE_BUILD_DIR/no_libc_alloc_linux.nm"
alloc_linux_no_libc_undefined_nm="$SMOKE_BUILD_DIR/no_libc_alloc_linux.undefined.nm"
alloc_wasm_ll="$SMOKE_BUILD_DIR/no_libc_alloc_wasm.ll"
macos_target_ll="$SMOKE_BUILD_DIR/minimal_macos.ll"
macos_target_obj="$SMOKE_BUILD_DIR/minimal_macos.o"
macos_target_bin="$SMOKE_BUILD_DIR/minimal_macos"
linux_target_ll="$SMOKE_BUILD_DIR/minimal_linux.ll"
linux_target_obj="$SMOKE_BUILD_DIR/minimal_linux.o"
linux_aarch64_target_ll="$SMOKE_BUILD_DIR/minimal_linux_aarch64.ll"
linux_aarch64_target_obj="$SMOKE_BUILD_DIR/minimal_linux_aarch64.o"
linux_aarch64_no_libc_exe_log="$SMOKE_BUILD_DIR/linux_aarch64_no_libc_executable.log"
windows_target_ll="$SMOKE_BUILD_DIR/minimal_windows.ll"
windows_target_obj="$SMOKE_BUILD_DIR/minimal_windows.obj"
wasm_target_ll="$SMOKE_BUILD_DIR/minimal_wasm.ll"
wasm_target_obj="$SMOKE_BUILD_DIR/minimal_wasm.o"
wasi_target_ll="$SMOKE_BUILD_DIR/minimal_wasi.ll"
wasi_target_obj="$SMOKE_BUILD_DIR/minimal_wasi.o"
wasi_target_bin="$SMOKE_BUILD_DIR/minimal_wasi.wasm"
wasi_provider_sample="$ROOT_DIR/test/compiler/fixture/wasi_provider.jiang"
wasi_provider_bin="$SMOKE_BUILD_DIR/wasi_provider.wasm"
wasi_provider_stdout="$SMOKE_BUILD_DIR/wasi_provider.stdout"
wasi_provider_stderr="$SMOKE_BUILD_DIR/wasi_provider.stderr"
wasi_provider_sandbox="$SMOKE_BUILD_DIR/wasi_sandbox"
linux_no_libc_exe_log="$SMOKE_BUILD_DIR/linux_no_libc_executable.log"
windows_exe_log="$SMOKE_BUILD_DIR/windows_executable.log"
wasm_exe_log="$SMOKE_BUILD_DIR/wasm_executable.log"
wasi_exe_log="$SMOKE_BUILD_DIR/wasi_executable.log"
unsupported_target_log="$SMOKE_BUILD_DIR/unsupported_target.log"

case "$HOST_OS" in
  Darwin) host_clang_link_args+=(-Wl,-dead_strip) ;;
  Linux) host_clang_link_args+=(-no-pie) ;;
esac

printf 'Int main() { 0 }\n' >"$sample"
printf 'struct Pair { Int left; Int right; }\nInt get_left(Pair p) { p.left }\nInt main() { 0 }\n' >"$field_sample"
cat >"$alloc_sample" <<'EOF'
Int main() {
    unsafe {
        Int*! values = Int$.alloc(2);
        values[0] = 1;
        values$.dealloc();
    }
    0
}
EOF
printf '== backend cli smoke: test %s (%s) ==\n' "$compiler_bin" "$COMPILER_VERSION"

# 链接器可能在报错前写入输出，也可能在成功返回前遇到依赖变化。
check_output_delivery() {
  local dir="$SMOKE_BUILD_DIR/output delivery"
  local target="$dir/program" input="$dir/main.jiang" dependency="$dir/value.jiang"
  mkdir -p "$dir"
  printf 'import "value.jiang"; Int main() { value.read() }\n' >"$input"
  printf 'public Int read() { 42 }\n' >"$dependency"
  printf 'previous\n' >"$dir/expected"
  printf 'previous\n' >"$target"
  cat >"$dir/linker" <<'EOF'
#!/bin/sh
set -eu
while [ "$#" -gt 1 ]; do
  if [ "$1" = -o ]; then
    printf partial >"$2"
    if [ -n "${CANCEL_LINK:-}" ]; then
      kill -TERM "$$"
    fi
    if [ -n "${CHANGE_INPUT:-}" ]; then
      printf 'public Int read() { 43 }\n' >"$CHANGE_INPUT"
      exit 0
    fi
    exit 1
  fi
  shift
done
exit 2
EOF
  chmod +x "$dir/linker"
  if "$compiler_bin" --linker "$dir/linker" -o "$target" "$input" >"$dir/failure.log" 2>&1; then
    return 1
  fi
  grep -Fq 'link failed' "$dir/failure.log"
  cmp "$dir/expected" "$target"
  if "$compiler_bin" --emit-obj --linker "$dir/linker" -o "$target" "$input" >"$dir/object.log" 2>&1; then
    return 1
  fi
  grep -Fq 'object emission failed' "$dir/object.log"
  cmp "$dir/expected" "$target"
  if "$compiler_bin" --emit-obj --emit-llvm -o "$target" "$input" >"$dir/mixed.log" 2>&1; then
    return 1
  fi
  grep -Fq 'conflicting output options' "$dir/mixed.log"
  cmp "$dir/expected" "$target"
  if CANCEL_LINK=1 "$compiler_bin" --linker "$dir/linker" -o "$target" "$input" >"$dir/cancel.log" 2>&1; then
    return 1
  fi
  grep -Fq 'link failed' "$dir/cancel.log"
  cmp "$dir/expected" "$target"
  if "$compiler_bin" --emit-llvm -o "$dependency" "$input" >"$dir/conflict.log" 2>&1; then
    return 1
  fi
  grep -Fq 'input and output paths must differ' "$dir/conflict.log"
  grep -Fxq 'public Int read() { 42 }' "$dependency"
  printf 'Int main() { missing() }\n' >"$dir/broken.jiang"
  if "$compiler_bin" --emit-llvm -o "$target" "$dir/broken.jiang" >"$dir/broken.log" 2>&1; then
    return 1
  fi
  grep -Fq 'unknown_function' "$dir/broken.log"
  cmp "$dir/expected" "$target"
  # 在暂存目录内占住目标名，让真实写入失败。旧文件必须仍能读取。
  local temp_bin
  temp_bin="$(command -v mktemp)"
  cat >"$dir/mktemp" <<'EOF'
#!/bin/sh
set -eu
stage=$("$TEMP_BIN" "$@")
mkdir "$stage/program"
printf '%s\n' "$stage"
EOF
  chmod +x "$dir/mktemp"
  if PATH="$dir:$PATH" TEMP_BIN="$temp_bin" "$compiler_bin" --emit-llvm -o "$target" "$input" \
      >"$dir/write.log" 2>&1; then
    return 1
  fi
  grep -Fq 'cannot write output' "$dir/write.log"
  cmp "$dir/expected" "$target"
  if CHANGE_INPUT="$dependency" "$compiler_bin" --linker "$dir/linker" -o "$target" "$input" \
      >"$dir/changed.log" 2>&1; then
    return 1
  fi
  grep -Fq 'input changed during compilation' "$dir/changed.log"
  cmp "$dir/expected" "$target"
  "$compiler_bin" --emit-llvm -o "$target" "$input"
  grep -q 'define ' "$target"
  "$compiler_bin" --linker "$clang_bin" -o "$target" "$input"
  local rc=0
  "$target" || rc=$?
  test "$rc" -eq 43
  test -z "$(find "$dir" -name '.jiang.*' -print -quit)"
}
check_output_delivery
printf 'PASS output delivery\n'

# mktemp 的输出必须是完整的一行。截掉没有换行的最后一个字节会误用另一个目录。
check_temporary_paths() {
  local dir="$SMOKE_BUILD_DIR/temporary paths"
  local mode
  mkdir -p "$dir/bin"
  dir="$(cd "$dir" && pwd -P)"
  mkdir -p "$dir/.jiang.12345678"
  printf untouched >"$dir/.jiang.12345678/keep"
  printf previous >"$dir/old"
  cat >"$dir/bin/mktemp" <<'EOF'
#!/bin/sh
case "$REPLY_MODE" in
  empty) exit 0 ;;
  missing) printf '%sX' "$GUARD_DIR" ;;
  extra) printf '%s\nwrong\n' "$GUARD_DIR" ;;
  invalid) printf '%s!\n' "${GUARD_DIR%?}" ;;
  failed) printf '%s\n' "$GUARD_DIR"; exit 1 ;;
esac
EOF
  chmod +x "$dir/bin/mktemp"
  for mode in empty missing extra invalid failed; do
    if PATH="$dir/bin:$PATH" GUARD_DIR="$dir/.jiang.12345678" REPLY_MODE="$mode" \
        "$compiler_bin" --emit-llvm -o "$dir/old" "$sample" >"$dir/$mode.log" 2>&1; then
      echo "accepted invalid mktemp output: $mode" >&2
      return 1
    fi
    grep -Fxq previous "$dir/old"
    grep -Fxq untouched "$dir/.jiang.12345678/keep"
  done
  mkdir -p "$dir/work dir"
  TMPDIR="$dir/work dir" "$compiler_bin" --emit-obj --linker "$clang_bin" -o "$dir/out.o" "$sample"
  test -s "$dir/out.o"
  if TMPDIR="$dir/work dir" "$compiler_bin" --linker "$dir/missing" -o "$dir/old" "$sample" >"$dir/link.log" 2>&1; then
    return 1
  fi
  grep -Fxq previous "$dir/old"
  test -z "$(find "$dir/work dir" -name '.jiang.*' -print -quit)"
}
check_temporary_paths
printf 'PASS temporary paths and cleanup\n'

check_language_temporary_paths() {
  local dir="$SMOKE_BUILD_DIR/language cleanup" mode
  mkdir -p "$dir/bin" "$dir/work dir"
  dir="$(cd "$dir" && pwd -P)"
  cat > "$dir/bin/clang" <<'EOF'
#!/bin/sh
prev=
for arg in "$@"; do
  if [ "$prev" = "-o" ]; then
    case "$arg" in
      */language)
        printf '%s\n' "$arg" > "$DESTINATION"
        case "$LIBRARY_MODE" in
          compile) exit 1 ;;
          invalid) printf 'invalid library' > "$arg"; exit 0 ;;
        esac
        ;;
    esac
  fi
  prev="$arg"
done
exec "$REAL_CLANG" "$@"
EOF
  chmod +x "$dir/bin/clang"
  for mode in valid compile invalid; do
    if TMPDIR="$dir/work dir" PATH="$dir/bin:$PATH" REAL_CLANG="$clang_bin" LIBRARY_MODE="$mode" \
        DESTINATION="$dir/$mode.path" "$compiler_bin" --check test/rebuild/run/language_calc \
        >"$dir/$mode.log" 2>&1; then
      test "$mode" = valid
    else
      test "$mode" != valid
      if [ "$mode" = compile ]; then
        grep -Fq lang_syntax_build_failed "$dir/$mode.log"
      else
        grep -Fq lang_syntax_load_failed "$dir/$mode.log"
      fi
    fi
    test -s "$dir/$mode.path"
    test ! -e "$(cat "$dir/$mode.path")"
    test -z "$(find "$dir/work dir" -name '.jiang.*' -print -quit)"
  done
}
check_language_temporary_paths
printf 'PASS language library cleanup\n'

# 记录实际交给 clang 的参数并继续执行。目标文件不消费链接选项，最终链接保留输入顺序。
check_target_arguments() {
  local dir="$SMOKE_BUILD_DIR/target arguments"
  mkdir -p "$dir"
  cat >"$dir/clang" <<'EOF'
#!/bin/sh
set -eu
printf '%s\n' "$@" >"$ARGUMENT_LOG"
exec "$REAL_CLANG" "$@"
EOF
  chmod +x "$dir/clang"
  REAL_CLANG="$clang_bin" ARGUMENT_LOG="$dir/object.args" "$compiler_bin" \
    --target wasm32-unknown-unknown --emit-obj --mode release --linker "$dir/clang" \
    --link-arg "link only" -o "$dir/result.o" "$sample"
  assert_file_matches "$dir/result.o" "WebAssembly"
  grep -Fxq -- '-c' "$dir/object.args"
  grep -Fxq -- '-O2' "$dir/object.args"
  awk '$0 == "-target" { getline; if ($0 == "wasm32-unknown-unknown") found++ } END { exit found != 1 }' \
    "$dir/object.args"
  if grep -Fq 'link only' "$dir/object.args"; then return 1; fi
  REAL_CLANG="$clang_bin" ARGUMENT_LOG="$dir/link.args" "$compiler_bin" \
    --target x86_64-unknown-linux-gnu --no-link-libc --linker "$dir/clang" \
    --link-arg "-Wl,--gc-sections" --link-arg "-Wl,--no-gc-sections" -o "$dir/program" "$sample"
  assert_file_matches "$dir/program" "ELF 64-bit.*x86-64"
  grep -Fxq -- '-nostdlib' "$dir/link.args"
  grep -Fxq -- '-static' "$dir/link.args"
  printf '%s\n' '-Wl,--gc-sections' '-Wl,--no-gc-sections' >"$dir/expected"
  tail -n 2 "$dir/link.args" | cmp "$dir/expected" -
}
check_target_arguments
printf 'PASS target arguments\n'

# 工具链资源缺失没有用户源码位置。隔离工作目录，保留真实核心声明和用户输入。
check_missing_resources() {
  local compiler dir resource
  compiler="$(jiang_absolute_path "$compiler_bin")"
  dir="$(mktemp -d "$SMOKE_BUILD_DIR/resources.XXXXXXXX")"
  mkdir -p "$dir/src/compiler/core"
  ln -s "$ROOT_DIR/src/compiler/core.jiang" "$dir/src/compiler/core.jiang"
  printf 'struct Token: Sendable {}\nInt main() { 0 }\n' >"$dir/traits.jiang"
  printf 'Int read(DomainKind kind) { 0 }\nInt main() { 0 }\n' >"$dir/executor.jiang"
  printf 'Int read(String s) { 0 }\nInt main() { 0 }\n' >"$dir/prelude.jiang"
  for resource in traits executor prelude; do
    local rc=0
    (cd "$dir" && "$compiler" --check "$resource.jiang") >"$dir/$resource.log" 2>&1 || rc=$?
    test "$rc" -eq 1
    test "$(head -n 1 "$dir/$resource.log")" = import_not_found
    if [ "$resource" = traits ]; then
      ln -s "$ROOT_DIR/src/compiler/core/traits.jiang" "$dir/src/compiler/core/traits.jiang"
      ln -s "$ROOT_DIR/src/compiler/core/primitives.jiang" "$dir/src/compiler/core/primitives.jiang"
    fi
    "$compiler" --check "$dir/$resource.jiang"
  done
}
check_missing_resources
printf 'PASS missing resources and recovery\n'

# smoke 必须从当前源码重新生成目标产物，不能复用上一次运行留下的 source artifact。
rm -rf "$BUILD_DIR/cache"

"$compiler_bin" --artifact-cache-dir "$SMOKE_BUILD_DIR/jiang-package-cache" \
  --check "$ROOT_DIR/src/compiler/jiang"

"$compiler_bin" --emit-llvm -o "$sample_ll" "$sample"
test -s "$sample_ll"
"$clang_bin" "${host_clang_link_args[@]}" "$sample_ll" -o "$sample_from_ll" \
  $("$LLVM_CONFIG" --link-static --ldflags) \
  $("$LLVM_CONFIG" --link-static --libs all) \
  $("$LLVM_CONFIG" --link-static --system-libs) \
  $(jiang_macos_sdkroot_link_args) \
  $(jiang_llvm_cxx_runtime_link_args)
"$sample_from_ll"

"$compiler_bin" --emit-obj -o "$sample_obj" "$sample"
test -s "$sample_obj"
(
  driver="$(command -v "$compiler_bin")"
  case "$driver" in /*) ;; *) driver="$PWD/$driver" ;; esac
  cd "$SMOKE_BUILD_DIR"
  "$driver" --emit-obj minimal.jiang
  test -s a.o
)
"$clang_bin" "${host_clang_link_args[@]}" "$sample_obj" -o "$sample_from_obj" \
  $("$LLVM_CONFIG" --link-static --ldflags) \
  $("$LLVM_CONFIG" --link-static --libs all) \
  $("$LLVM_CONFIG" --link-static --system-libs) \
  $(jiang_macos_sdkroot_link_args) \
  $(jiang_llvm_cxx_runtime_link_args)
"$sample_from_obj"

"$compiler_bin" --no-link-libc --emit-llvm -o "$alloc_no_libc_ll" "$alloc_sample"
test -s "$alloc_no_libc_ll"
grep -q "__jiang_malloc" "$alloc_no_libc_ll"
grep -q "__jiang_free" "$alloc_no_libc_ll"
if grep -Eq '@"?malloc"?\(' "$alloc_no_libc_ll"; then
  echo "unexpected malloc reference in --no-link-libc LLVM output" >&2
  exit 1
fi
if grep -Eq '@"?free"?\(' "$alloc_no_libc_ll"; then
  echo "unexpected free reference in --no-link-libc LLVM output" >&2
  exit 1
fi
"$compiler_bin" --no-link-libc --emit-obj -o "$alloc_no_libc_obj" "$alloc_sample"
test -s "$alloc_no_libc_obj"
nm "$alloc_no_libc_obj" >"$alloc_no_libc_nm"
nm -u "$alloc_no_libc_obj" >"$alloc_no_libc_undefined_nm"
case "$HOST_OS" in
  Darwin)
    grep -q "___jiang_malloc" "$alloc_no_libc_undefined_nm"
    grep -q "___jiang_free" "$alloc_no_libc_undefined_nm"
    if grep -Eq "^_(malloc|free)$" "$alloc_no_libc_undefined_nm"; then
      echo "unexpected libc allocation reference in --no-link-libc object output" >&2
      exit 1
    fi
    ;;
  Linux)
    grep -q " T __jiang_malloc" "$alloc_no_libc_nm"
    grep -q " T __jiang_free" "$alloc_no_libc_nm"
    if grep -Eq " (malloc|free)$" "$alloc_no_libc_undefined_nm"; then
      echo "unexpected libc allocation reference in --no-link-libc object output" >&2
      exit 1
    fi
    ;;
esac

"$compiler_bin" --target x86_64-unknown-linux-gnu --no-link-libc \
  --emit-llvm -o "$alloc_linux_no_libc_ll" "$alloc_sample"
test -s "$alloc_linux_no_libc_ll"
grep -q "__jiang_malloc" "$alloc_linux_no_libc_ll"
grep -q "__jiang_free" "$alloc_linux_no_libc_ll"
if grep -Eq '@"?malloc"?\(' "$alloc_linux_no_libc_ll"; then
  echo "unexpected malloc reference in linux --no-link-libc LLVM output" >&2
  exit 1
fi
if grep -Eq '@"?free"?\(' "$alloc_linux_no_libc_ll"; then
  echo "unexpected free reference in linux --no-link-libc LLVM output" >&2
  exit 1
fi
"$compiler_bin" --target x86_64-unknown-linux-gnu --no-link-libc \
  --emit-obj -o "$alloc_linux_no_libc_obj" "$alloc_sample"
test -s "$alloc_linux_no_libc_obj"
nm "$alloc_linux_no_libc_obj" >"$alloc_linux_no_libc_nm"
nm -u "$alloc_linux_no_libc_obj" >"$alloc_linux_no_libc_undefined_nm"
grep -q " T __jiang_malloc" "$alloc_linux_no_libc_nm"
grep -q " T __jiang_free" "$alloc_linux_no_libc_nm"
if grep -q " malloc$" "$alloc_linux_no_libc_undefined_nm"; then
  echo "unexpected malloc reference in linux --no-link-libc object output" >&2
  exit 1
fi
if grep -q " free$" "$alloc_linux_no_libc_undefined_nm"; then
  echo "unexpected free reference in linux --no-link-libc object output" >&2
  exit 1
fi

"$compiler_bin" --target wasm32-unknown-unknown --emit-llvm -o "$alloc_wasm_ll" "$alloc_sample"
test -s "$alloc_wasm_ll"
grep -q "__jiang_malloc" "$alloc_wasm_ll"
grep -q "__jiang_free" "$alloc_wasm_ll"
if grep -Eq '@"?malloc"?\(' "$alloc_wasm_ll"; then
  echo "unexpected malloc reference in wasm LLVM output" >&2
  exit 1
fi
if grep -Eq '@"?free"?\(' "$alloc_wasm_ll"; then
  echo "unexpected free reference in wasm LLVM output" >&2
  exit 1
fi

"$compiler_bin" --target arm64-apple-macosx --emit-llvm -o "$macos_target_ll" "$sample"
test -s "$macos_target_ll"
assert_startup_entry "$macos_target_ll" main
grep -q 'target triple = "arm64-apple-macosx11.0.0"' "$macos_target_ll"
grep -q 'target datalayout = ' "$macos_target_ll"
"$compiler_bin" --target arm64-apple-macosx --emit-obj -o "$macos_target_obj" "$sample"
test -s "$macos_target_obj"
assert_file_matches "$macos_target_obj" "Mach-O 64-bit (object arm64|arm64 object)"
if [ "$HOST_OS:$HOST_ARCH" = "Darwin:arm64" ]; then
  "$compiler_bin" --target arm64-apple-macosx -o "$macos_target_bin" "$sample"
  "$macos_target_bin"
fi

"$compiler_bin" --target x86_64-unknown-linux-gnu --emit-llvm -o "$linux_target_ll" "$sample"
test -s "$linux_target_ll"
assert_startup_entry "$linux_target_ll" main
grep -q 'target triple = "x86_64-unknown-linux-gnu"' "$linux_target_ll"
grep -q 'target datalayout = ' "$linux_target_ll"
"$compiler_bin" --target x86_64-unknown-linux-gnu --emit-obj -o "$linux_target_obj" "$sample"
test -s "$linux_target_obj"
assert_file_matches "$linux_target_obj" "ELF 64-bit.*x86-64"

"$compiler_bin" --target aarch64-unknown-linux-gnu --emit-llvm -o "$linux_aarch64_target_ll" "$sample"
test -s "$linux_aarch64_target_ll"
assert_startup_entry "$linux_aarch64_target_ll" main
grep -q 'target triple = "aarch64-unknown-linux-gnu"' "$linux_aarch64_target_ll"
grep -q 'target datalayout = ' "$linux_aarch64_target_ll"
"$compiler_bin" --target aarch64-unknown-linux-gnu --emit-obj -o "$linux_aarch64_target_obj" "$sample"
test -s "$linux_aarch64_target_obj"
assert_file_matches "$linux_aarch64_target_obj" "ELF 64-bit.*ARM aarch64"

"$compiler_bin" --target x86_64-unknown-linux-gnu --emit-llvm -o "$system_fs_linux_ll" "$system_fs_sample"
test -s "$system_fs_linux_ll"
grep -q 'target triple = "x86_64-unknown-linux-gnu"' "$system_fs_linux_ll"

"$compiler_bin" --target x86_64-unknown-linux-gnu --no-link-libc \
  --emit-llvm -o "$system_fs_linux_no_libc_ll" "$system_fs_sample"
test -s "$system_fs_linux_no_libc_ll"
assert_startup_entry "$system_fs_linux_no_libc_ll" _start
grep -q 'target triple = "x86_64-unknown-linux-gnu"' "$system_fs_linux_no_libc_ll"
if grep -Eq '^declare [^@]*@"?(getenv|posix_spawn|opendir|memcpy|memset)"?\(' "$system_fs_linux_no_libc_ll"; then
  echo "unexpected hosted/libc symbol in linux no-libc system provider LLVM output" >&2
  exit 1
fi

"$compiler_bin" --target x86_64-pc-windows-msvc --emit-llvm -o "$windows_target_ll" "$sample"
test -s "$windows_target_ll"
assert_startup_entry "$windows_target_ll" main
grep -q 'target triple = "x86_64-pc-windows-msvc"' "$windows_target_ll"
grep -q 'target datalayout = ' "$windows_target_ll"
"$compiler_bin" --target x86_64-pc-windows-msvc --emit-obj -o "$windows_target_obj" "$sample"
test -s "$windows_target_obj"
assert_file_matches "$windows_target_obj" "COFF"

"$compiler_bin" --target wasm32-unknown-unknown --emit-llvm -o "$wasm_target_ll" "$sample"
test -s "$wasm_target_ll"
assert_startup_entry "$wasm_target_ll" ""
grep -q 'target triple = "wasm32-unknown-unknown"' "$wasm_target_ll"
grep -q 'target datalayout = ' "$wasm_target_ll"
"$compiler_bin" --target wasm32-unknown-unknown --emit-obj -o "$wasm_target_obj" "$sample"
test -s "$wasm_target_obj"
assert_file_matches "$wasm_target_obj" "WebAssembly"

# 无 libc 的切片、断言和重定位必须可以独立链接。安装 Wasmtime 时也执行这些对象。
for case_name in literal_global sentinel_variant_aligned direct_ir_enum_life_slice variant_slice_alignment \
    static_ref_sum static_ref_sum_packed static_ref_sum_aligned; do
  prefix="$SMOKE_BUILD_DIR/wasm_$case_name"
  "$compiler_bin" --emit-llvm -o "$prefix.host.ll" "$ROOT_DIR/test/rebuild/run/$case_name.jiang"
  "$LLVM_BINDIR/llvm-as" "$prefix.host.ll" -o "$prefix.host.bc"
  "$compiler_bin" --target wasm32-unknown-unknown --emit-llvm -o "$prefix.ll" "$ROOT_DIR/test/rebuild/run/$case_name.jiang"
  "$LLVM_BINDIR/llvm-as" "$prefix.ll" -o "$prefix.bc"
  "$compiler_bin" --target wasm32-unknown-unknown --linker "$clang_bin" --emit-obj \
    -o "$prefix.o" "$ROOT_DIR/test/rebuild/run/$case_name.jiang"
  "$LLVM_BINDIR/wasm-ld" --no-entry --export=__jiang_main "$prefix.o" -o "$prefix.wasm"
  if command -v wasmtime >/dev/null 2>&1; then
    wasmtime -C cache=n --invoke __jiang_main "$prefix.wasm" >"$prefix.result"
    test "$(cat "$prefix.result")" = 42
    printf 'PASS wasm32 %s\n' "$case_name"
  fi
done

"$compiler_bin" --target wasm32-wasi --emit-llvm -o "$wasi_target_ll" "$sample"
test -s "$wasi_target_ll"
assert_startup_entry "$wasi_target_ll" __main_void
grep -q 'target triple = "wasm32-wasip1"' "$wasi_target_ll"
grep -q 'target datalayout = ' "$wasi_target_ll"
"$compiler_bin" --target wasm32-wasi --emit-obj -o "$wasi_target_obj" "$sample"
test -s "$wasi_target_obj"
assert_file_matches "$wasi_target_obj" "WebAssembly"

set +e
"$compiler_bin" --target wasm32-wasi -o "$wasi_target_bin" "$sample" >"$wasi_exe_log" 2>&1
wasi_exe_status=$?
set -e
if [ "$wasi_exe_status" -eq 0 ]; then
  test -s "$wasi_target_bin"
  assert_file_matches "$wasi_target_bin" "WebAssembly"
  if grep -q "function signature mismatch" "$wasi_exe_log"; then
    echo "unexpected WASI linker signature mismatch" >&2
    exit 1
  fi
  if command -v wasmtime >/dev/null 2>&1; then
    wasmtime -C cache=n "$wasi_target_bin"
    mkdir -p "$wasi_provider_sandbox"
    rm -f "$wasi_provider_sandbox/wasi-file.txt"
    "$compiler_bin" --target wasm32-wasi -o "$wasi_provider_bin" "$wasi_provider_sample"
    wasmtime -C cache=n --env JIANG_WASI_ENV=wasiok --dir "$wasi_provider_sandbox::/sandbox" \
      "$wasi_provider_bin" a b >"$wasi_provider_stdout" 2>"$wasi_provider_stderr"
    grep -q "fs-ok" "$wasi_provider_sandbox/wasi-file.txt"
    grep -q "stdout-ok" "$wasi_provider_stdout"
    grep -q "stderr-ok" "$wasi_provider_stderr"
  fi
else
  grep -q "wasi_sdk_missing" "$wasi_exe_log"
fi

"$compiler_bin" --target x86_64-unknown-linux-gnu --no-link-libc \
  -o "$SMOKE_BUILD_DIR/minimal_linux_no_libc_exe" "$sample" \
  >"$linux_no_libc_exe_log" 2>&1
test -s "$SMOKE_BUILD_DIR/minimal_linux_no_libc_exe"
assert_file_matches "$SMOKE_BUILD_DIR/minimal_linux_no_libc_exe" "ELF 64-bit.*x86-64"
# lld 在找不到入口时也可能成功返回，核对 ELF 头中的实际入口。
linux_exe="$SMOKE_BUILD_DIR/minimal_linux_no_libc_exe"
entry="$("$LLVM_BINDIR/llvm-readelf" -h "$linux_exe" | awk '/Entry point address:/ {print $NF}')"
start="$("$LLVM_BINDIR/llvm-nm" "$linux_exe" | awk '$3 == "_start" {print $1}')"
test -n "$entry"
test -n "$start"
test "$((entry))" -ne 0
test "$((entry))" -eq "$((16#$start))"

set +e
"$compiler_bin" --target aarch64-unknown-linux-gnu --no-link-libc \
  -o "$SMOKE_BUILD_DIR/minimal_linux_aarch64_no_libc_exe" "$sample" \
  >"$linux_aarch64_no_libc_exe_log" 2>&1
linux_aarch64_no_libc_exe_status=$?
set -e
test "$linux_aarch64_no_libc_exe_status" -ne 0
grep -q "target_executable_requires_runtime" "$linux_aarch64_no_libc_exe_log"

set +e
"$compiler_bin" --target x86_64-pc-windows-msvc \
  -o "$SMOKE_BUILD_DIR/minimal_windows_exe" "$sample" >"$windows_exe_log" 2>&1
windows_exe_status=$?
set -e
test "$windows_exe_status" -ne 0
grep -q "target_executable_runtime_unsupported" "$windows_exe_log"

set +e
"$compiler_bin" --target wasm32-unknown-unknown -o "$SMOKE_BUILD_DIR/minimal_wasm_exe" "$sample" >"$wasm_exe_log" 2>&1
wasm_exe_status=$?
set -e
test "$wasm_exe_status" -ne 0
grep -q "target_executable_runtime_unsupported" "$wasm_exe_log"

set +e
"$compiler_bin" --target x86_64-unknown-freebsd --emit-llvm \
  -o "$SMOKE_BUILD_DIR/minimal_freebsd.ll" "$sample" >"$unsupported_target_log" 2>&1
unsupported_target_status=$?
set -e
test "$unsupported_target_status" -ne 0
grep -q "unsupported target triple: x86_64-unknown-freebsd" "$unsupported_target_log"

host_dead_strip_arg="-Wl,--gc-sections"
if [ "$HOST_OS" = "Darwin" ]; then
  host_dead_strip_arg="-Wl,-dead_strip"
fi
"$compiler_bin" --link-arg "$host_dead_strip_arg" -o "$sample_with_link_arg" "$sample"
"$sample_with_link_arg"

"$compiler_bin" -o "$system_env_bin" test/compiler/system/run/env_get.jiang
"$system_env_bin"

"$compiler_bin" --mode release --emit-obj -o "$sample_release_obj" "$sample"
test -s "$sample_release_obj"
"$clang_bin" "${host_clang_link_args[@]}" "$sample_release_obj" -o "$sample_from_release_obj" \
  $("$LLVM_CONFIG" --link-static --ldflags) \
  $("$LLVM_CONFIG" --link-static --libs all) \
  $("$LLVM_CONFIG" --link-static --system-libs) \
  $(jiang_macos_sdkroot_link_args) \
  $(jiang_llvm_cxx_runtime_link_args)
"$sample_from_release_obj"

"$compiler_bin" --mode release -o "$sample_release_bin" "$sample"
"$sample_release_bin"

"$compiler_bin" --mode release -o "$package_release_bin" test/lang/package/run/source_dependency_app
set +e
"$package_release_bin"
package_status=$?
set -e
test "$package_status" -eq 52

"$compiler_bin" --emit-llvm -o "$field_ll" "$field_sample"
test -s "$field_ll"
"$clang_bin" "${host_clang_link_args[@]}" "$field_ll" -o "$field_bin" \
  $("$LLVM_CONFIG" --link-static --ldflags) \
  $("$LLVM_CONFIG" --link-static --libs all) \
  $("$LLVM_CONFIG" --link-static --system-libs) \
  $(jiang_macos_sdkroot_link_args) \
  $(jiang_llvm_cxx_runtime_link_args)
"$field_bin"

echo "OK"
