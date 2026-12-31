#!/usr/bin/env bash
set -euo pipefail

# 持久 object cache 的聚焦回归矩阵。
#
# 这里只验证 P3 的跨进程恢复、失效、原子发布和链接闭包，不代替发布阶段的
# 完整 bootstrap、slow smoke 或 full language test。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JIANGC="${JIANGC:-$ROOT_DIR/build/bin/jiangc.next}"
CC_BIN="${CC_BIN:-cc}"
KEEP_ARTIFACT_CACHE_SMOKE="${KEEP_ARTIFACT_CACHE_SMOKE:-0}"
ARTIFACT_CACHE_SMOKE_FILTER="${ARTIFACT_CACHE_SMOKE_FILTER:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/jiang-artifact-cache.XXXXXX")"
SUCCESS=0

cleanup() {
  if [ "$SUCCESS" = "1" ] && [ "$KEEP_ARTIFACT_CACHE_SMOKE" != "1" ]; then
    rm -rf "$WORK_DIR"
    return
  fi
  printf 'artifact cache smoke files: %s\n' "$WORK_DIR" >&2
}

trap cleanup EXIT

fail() {
  printf 'artifact cache smoke failed: %s\n' "$*" >&2
  exit 1
}

stat_value() {
  local log="$1"
  local key="$2"
  local value
  value="$(sed -n "s/.*${key}=\\([0-9][0-9]*\\).*/\\1/p" "$log" | tail -n 1)"
  [ -n "$value" ] || fail "missing ${key} in $log"
  printf '%s\n' "$value"
}

require_stat_eq() {
  local log="$1"
  local key="$2"
  local expected="$3"
  local actual
  actual="$(stat_value "$log" "$key")"
  [ "$actual" = "$expected" ] || fail "${key}: expected ${expected}, got ${actual} in $log"
}

require_stat_ge() {
  local log="$1"
  local key="$2"
  local expected="$3"
  local actual
  actual="$(stat_value "$log" "$key")"
  [ "$actual" -ge "$expected" ] || fail "${key}: expected >= ${expected}, got ${actual} in $log"
}

compare_object_caches() {
  local first="$1"
  local second="$2"
  local first_files="$WORK_DIR/first-object-files"
  local second_files="$WORK_DIR/second-object-files"
  find "$first" -type f -name '*.o' -print | sed "s#^${first}/##" | sort >"$first_files"
  find "$second" -type f -name '*.o' -print | sed "s#^${second}/##" | sort >"$second_files"
  cmp "$first_files" "$second_files"
  while IFS= read -r relative; do
    cmp "$first/$relative" "$second/$relative"
  done <"$first_files"
}

compile_executable() {
  local compiler="$1"
  local cache="$2"
  local log="$3"
  local output="$4"
  local input="$5"
  local mode="${6:-debug}"
  local args=(--artifact-cache-dir "$cache" --artifact-stats)
  if [ "$mode" = "release" ]; then
    args+=(--mode release)
  fi
  "$compiler" "${args[@]}" -o "$output" "$input" >"$log" 2>&1
}

compile_object() {
  local cache="$1"
  local log="$2"
  local output="$3"
  local input="$4"
  shift 4
  "$JIANGC" --artifact-cache-dir "$cache" --artifact-stats "$@" \
    --emit-obj -o "$output" "$input" >"$log" 2>&1
}

check_only() {
  local cache="$1"
  local log="$2"
  local input="$3"
  "$JIANGC" --artifact-cache-dir "$cache" --artifact-stats --check "$input" >"$log" 2>&1
}

expect_exit() {
  local executable="$1"
  local expected="$2"
  local actual
  set +e
  "$executable"
  actual=$?
  set -e
  [ "$actual" = "$expected" ] || fail "$executable exited ${actual}, expected ${expected}"
}

normalized_symbols() {
  local artifact="$1"
  local output="$2"
  nm -g "$artifact" | awk '{ print $(NF - 1), $NF }' | sort >"$output"
}

require_no_temporary_files() {
  local cache="$1"
  local temporary
  temporary="$(find "$cache" \( -name '.jiang.????????' -o -name '*.object.tmp.*' -o -name '*.link.tmp.*' \) -print -quit)"
  [ -z "$temporary" ] || fail "temporary cache file remains: $temporary"
}

write_object_fixture() {
  local path="$1"
  printf '%s\n' \
    'T identity<T>(T value) {' \
    '    value' \
    '}' \
    '' \
    'Int main() {' \
    '    identity<Int>(3) - 3' \
    '}' >"$path"
}

# 已验证的 Apple 工具链允许直接返回、仅链接、或生成新对象后按内容省略链接。
check_output_reuse() (
  [ "$(uname -s)" = Darwin ] || return 0
  local dir="$WORK_DIR/output reuse" log cache output saved
  mkdir -p "$dir"
  cache="$dir/cache"
  output="$dir/program"
  log="$dir/compile.log"
  printf 'extern [C] Int value(); Int main() { unsafe { value() } }\n' >"$dir/app.jiang"
  archive() {
    printf 'long value(void) {return %s;}\n' "$1" | clang -x c -c -o "$dir/value.o" -
    ar rcs "$dir/$2.a" "$dir/value.o"
  }
  compile() {
    "$JIANGC" --artifact-cache-dir "$cache" --artifact-stats -o "$output" "$dir/app.jiang" \
      --link-arg "$dir/$1.a" --link-arg "$dir/$2.a" "${@:3}" >"$log" 2>&1
  }
  only_link() {
    require_stat_eq "$log" artifact_frontend_count 0
    require_stat_eq "$log" artifact_parsed_sources 0
    require_stat_eq "$log" artifact_parsed_bodies 0
    require_stat_eq "$log" artifact_module_writes 0
    require_stat_eq "$log" artifact_emitted_units 0
    require_stat_eq "$log" artifact_reused_units 1
    require_stat_eq "$log" artifact_object_miss 0
    require_stat_eq "$log" artifact_link_count 1
    require_stat_eq "$log" artifact_output_hit 0
  }
  archive 41 a
  archive 42 b
  compile a b
  expect_exit "$output" 41
  saved="$(ls -i "$output")"
  compile a b
  require_output_hit "$log"
  [ "$saved" = "$(ls -i "$output")" ] || fail "full hit replaced output"
  compile b a
  only_link
  expect_exit "$output" 42
  archive 43 b
  compile b a
  only_link
  expect_exit "$output" 43
  compile b a --link-arg -Wl,-dead_strip
  only_link
  compile b a --link-arg -Wl,-dead_strip
  require_output_hit "$log"
  chmod -x "$output"
  compile b a --link-arg -Wl,-dead_strip
  only_link
  expect_exit "$output" 43
  printf 'modified' >"$output"
  compile b a
  only_link
  expect_exit "$output" 43
  mv "$output" "$dir/saved"
  compile b a
  only_link
  cmp "$output" "$dir/saved"
  # 相同的链接依赖和产物，改注释并强制重新生成对象，按内容摘要保留最终产物。
  printf broken >"$(find "$cache" -type f -name '*.o')"
  echo '// unchanged machine code' >>"$dir/app.jiang"
  compile b a
  require_stat_eq "$log" artifact_frontend_count 1
  require_stat_eq "$log" artifact_object_miss 1
  require_stat_eq "$log" artifact_object_stale 1
  require_stat_eq "$log" artifact_link_count 0
  require_stat_eq "$log" artifact_output_hit 0
  compile b a
  require_output_hit "$log"
  # 不可完整枚举的搜索参数每次都要链接。
  compile b a --link-arg -lm
  only_link
  compile b a --link-arg -lm
  only_link
  cp "$output" "$dir/saved"
  if compile b a --link-arg -ljiang_missing_123; then fail "missing library accepted"; fi
  grep -q 'link failed' "$log"
  cmp "$output" "$dir/saved"
  # 已证明的程序不依赖对象缓存仍然存在。需要重新链接时必须拒绝坏对象。
  compile b a
  printf broken >"$(find "$cache" -type f -name '*.o')"
  compile b a
  require_output_hit "$log"
  output="$dir/other"
  compile b a
  require_stat_eq "$log" artifact_object_stale 1
  require_stat_eq "$log" artifact_link_count 1
  expect_exit "$output" 43
  # 改写源码后必须回到正常检查。
  printf 'Int main() { unknown() }\n' >"$dir/app.jiang"
  if compile b a; then fail "stale program hid a semantic error"; fi
  expect_exit "$output" 43
  printf '@link_symbol("exported") public Int exported() { 42 } Int main() { 0 }\n' >"$dir/app.jiang"
  output="$dir/first.dylib"
  compile b a --emit-dylib
  compile b a --emit-dylib
  require_output_hit "$log"
  output="$dir/second.dylib"
  compile b a --emit-dylib
  only_link
  otool -D "$output" | grep -Fxq '@rpath/second.dylib'
  printf 'alias dep = import "./sub/data.jiang"; Int main() { dep.answer() }\n' >"$dir/app.jiang"
  mkdir "$dir/sub"
  printf 'public Int answer() { 11 }\n' >"$dir/sub/first.jiang"
  printf 'public Int answer() { 12 }\n' >"$dir/sub/second.jiang"
  ln -s first.jiang "$dir/sub/data.jiang"
  output="$dir/probe"
  compile b a
  expect_exit "$output" 11
  compile b a
  require_output_hit "$log"
  ln -sfn second.jiang "$dir/sub/data.jiang"
  compile b a
  require_stat_eq "$log" artifact_frontend_count 1
  expect_exit "$output" 12
  printf '#package { root="second.jiang"; }\n' >"$dir/sub/package.jiang"
  if compile b a; then fail "cached result ignored new package boundary"; fi
  grep -q 'cross_package_file_import' "$log"
  expect_exit "$output" 12
  echo 'PASS full output, ordered libraries, relink, repair, identical objects and dynamic install name'
)

require_output_hit() {
  local key
  for key in frontend_count emitted_units reused_units object_hit object_miss link_count; do
    require_stat_eq "$1" "artifact_$key" 0
  done
  require_stat_eq "$1" artifact_output_hit 1
}

check_cold_hot_and_profiles() {
  local input="$ROOT_DIR/test/lang/package/run/source_dependency_app"
  local cache="$WORK_DIR/profile-cache"
  local cold="$WORK_DIR/cold"
  local hot="$WORK_DIR/hot"
  local release="$WORK_DIR/release"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/cold.log" "$cold" "$input"
  require_stat_ge "$WORK_DIR/cold.log" artifact_object_miss 1
  require_stat_ge "$WORK_DIR/cold.log" artifact_emitted_units 1
  expect_exit "$cold" 52

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/hot.log" "$hot" "$input"
  require_stat_eq "$WORK_DIR/hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/hot.log" artifact_object_stale 0
  require_stat_eq "$WORK_DIR/hot.log" artifact_emitted_units 0
  require_stat_ge "$WORK_DIR/hot.log" artifact_object_hit 1
  require_stat_eq "$WORK_DIR/hot.log" artifact_frontend_count 0
  require_stat_eq "$WORK_DIR/hot.log" artifact_link_count 1
  require_stat_ge "$WORK_DIR/hot.log" artifact_reused_units 1
  expect_exit "$hot" 52

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/hot-noop.log" "$hot" "$input"
  require_output_hit "$WORK_DIR/hot-noop.log"

  normalized_symbols "$cold" "$WORK_DIR/cold.symbols"
  normalized_symbols "$hot" "$WORK_DIR/hot.symbols"
  cmp "$WORK_DIR/cold.symbols" "$WORK_DIR/hot.symbols"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/release.log" "$release" "$input" release
  require_stat_ge "$WORK_DIR/release.log" artifact_object_miss 1
  require_stat_ge "$WORK_DIR/release.log" artifact_emitted_units 1
  expect_exit "$release" 52

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/release-hot.log" "$release" "$input" release
  require_stat_eq "$WORK_DIR/release-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/release-hot.log" artifact_emitted_units 0
  require_output_hit "$WORK_DIR/release-hot.log"
  expect_exit "$release" 52
}

check_dependency_invalidation() (
  local dir="$WORK_DIR/dependency-fixture" mode cache log
  local input="$dir/package/run/source_dependency_app"
  local dependency="$dir/package/check/source_dependency_util/util.jiang"
  mkdir -p "$dir"
  cp -R "$ROOT_DIR/test/lang/package" "$dir/package"
  perl -0pe 's/public Int answer\(\) \{\n    40\n\}/public Int answer(Int offset = 0) {\n    40 + offset\n}/' \
    "$dependency" >"$dir/base"

  edit() {
    local expected="$2" emitted="$3" symbols="$4" object kind fresh="$dir/$mode-$1"
    log="$fresh.log"
    compile_executable "$JIANGC" "$cache" "$log" "$dir/app" "$input" "$mode"
    require_stat_eq "$log" artifact_parsed_sources 1
    require_stat_eq "$log" artifact_restored_sources 4
    require_stat_eq "$log" artifact_module_writes 1
    require_stat_ge "$log" artifact_interface_hit 1
    # 所有可达定义都经过正式引用队列，只有变化的定义重新扫描。
    require_stat_eq "$log" artifact_reference_hit 9
    if [ "$1" = private-change ]; then require_stat_eq "$log" artifact_parsed_bodies 5; fi
    require_stat_eq "$log" artifact_reference_scan "$emitted"
    require_stat_eq "$log" artifact_emitted_units "$emitted"
    require_stat_eq "$log" artifact_reused_units "$((4 - emitted))"
    require_stat_eq "$log" artifact_object_hit "$((4 - emitted))"
    require_stat_eq "$log" artifact_object_miss "$emitted"
    require_stat_eq "$log" artifact_prediction_mismatch 0
    require_stat_eq "$log" artifact_link_count "$emitted"
    compile_executable "$JIANGC" "$fresh" "$dir/cold.log" "$dir/cold" "$input" "$mode"
    for object in "$fresh"/*.o; do cmp "$object" "$cache/${object##*/}"; done
    for kind in app cold; do
      expect_exit "$dir/$kind" "$expected"
      nm "$dir/$kind" | awk '/\.jiang\.f/ {print $NF}' | LC_ALL=C sort >"$fresh.$kind"
    done
    cmp "$fresh.app" "$fresh.cold"
    [ "$(wc -l <"$fresh.app")" -eq "$symbols" ] || fail "unexpected function set in $fresh.app"
  }
  for mode in debug release; do
    cache="$dir/cache-$mode"
    cp "$dir/base" "$dependency"
    compile_executable "$JIANGC" "$cache" "$dir/base.log" "$dir/app" "$input" "$mode"
    expect_exit "$dir/app" 52
    # 不可达私有实现不进入单元。新增公开根与默认值的提供方分别只影响一个单元。
    sed '/^Int hidden()/,$s/99/98/' "$dir/base" >"$dependency"
    edit private-change 52 0 9
    printf '%s\n' 'public Int unused_public() { 1 }' >>"$dependency"
    edit unused-public 52 1 10
    perl -0pi -e 's/answer\(Int offset = 0\)/answer(Int offset = 1)/' "$dependency"
    edit public-change 53 1 10
  done
  printf 'PASS private edit, independent public root and default value provider\n'
)

# 强制重入前端，避免整组命中掩盖阶段复核。每次从相同源码另做一次空缓存构建。
check_pass_references() (
  local dir="$WORK_DIR/pass-references" log main dep
  mkdir -p "$dir"
  main="$dir/main.jiang"
  dep="$dir/dep.jiang"
  export REAL_DRIVER
  REAL_DRIVER="$(command -v "${LLVM_CLANG:-clang}")"
  printf '%s\n' '#!/bin/sh' 'exec "$REAL_DRIVER" "$@"' >"$dir/driver"
  chmod +x "$dir/driver"
  replay() {
    local label="$1" code="$2" kind cache
    for kind in hot cold; do
      cache="$dir/active"
      if [ "$kind" = cold ]; then cache="$dir/empty-$label"; fi
      "$JIANGC" --linker "$dir/driver" --artifact-cache-dir "$cache" --artifact-stats \
        -o "$dir/$kind" "$main" >"$dir/$label-$kind.log" 2>&1
      expect_exit "$dir/$kind" "$code"
      nm "$dir/$kind" | awk '/\.jiang\.[fg]/ {print $NF}' | LC_ALL=C sort >"$dir/$kind.symbols"
    done
    cmp "$dir/hot.symbols" "$dir/cold.symbols"
    log="$dir/$label-hot.log"
    require_stat_eq "$log" artifact_frontend_count 1
    require_stat_eq "$log" artifact_prediction_mismatch 0
    require_stat_eq "$dir/$label-cold.log" artifact_reference_hit 0
    [ "$(( $(stat_value "$log" artifact_reference_hit) + $(stat_value "$log" artifact_reference_scan) ))" \
        = "$(stat_value "$dir/$label-cold.log" artifact_reference_scan)" ] || fail "closure differs for $label"
  }
  printf '%s\n' 'public Int answer() { 42 } public Int bonus() { 3 }' >"$dep"
  printf '%s\n' 'alias dep = import "dep.jiang"; Int main() { dep.answer() }' >"$main"
  replay first 42
  require_stat_eq "$log" artifact_core_hit 0
  replay unchanged 42
  require_stat_eq "$log" artifact_core_hit 2
  require_stat_eq "$log" artifact_reference_hit 2
  require_stat_eq "$log" artifact_reference_scan 0
  require_stat_eq "$log" artifact_llvm_verified 2
  require_stat_eq "$log" artifact_emission_same 1
  printf '%s\n' 'alias dep = import "dep.jiang"; Int main() { dep.answer() + dep.bonus() }' >"$main"
  replay first_call 45
  require_stat_eq "$log" artifact_reference_hit 1
  require_stat_eq "$log" artifact_reference_scan 2
  printf '%s\n' 'alias dep = import "dep.jiang"; Int main() { RawFn<Int> f = dep.bonus; f() }' >"$main"
  replay address 3
  require_stat_eq "$log" artifact_reference_hit 1
  replay address_warm 3
  require_stat_eq "$log" artifact_reference_scan 0
  printf '%s\n' 'Int main() { 4 }' >"$main"
  replay last_use 4
  require_stat_eq "$log" artifact_reference_scan 1
  require_stat_eq "$log" artifact_reference_hit 0
  cat >"$main" <<'JIANG'
Int bump() { 2 }
Int value! = 40;
struct Resource: Movable {
    Int*! drops;
    deinit(self) { unsafe { self.drops$.set(self.drops$.get() + bump()); } }
}
Void consume(Int&! drops) { Resource owned = Resource(drops = unsafe { drops$.mut_ptr() }); }
T identity<T>(T x) { x }
Int left() { identity<Int>(value) }
Int right() {
    Int drops! = 0;
    consume(drops$.mut_ref());
    identity<Int>(drops)
}
Int main() { left() + right() }
JIANG
  replay shared 42
  replay shared_warm 42
  require_stat_ge "$log" artifact_reference_hit 7
  require_stat_eq "$log" artifact_reference_scan 0
  require_stat_eq "$log" artifact_emission_same 1
  perl -0pi -e 's/value! = 40/value! = 39/; s/\{ 2 \}/\{ 4 \}/' "$main"
  replay changed 43
  require_stat_ge "$log" artifact_reference_hit 3
  require_stat_ge "$log" artifact_reference_scan 2
  printf '\n# revision\n' >>"$dir/driver"
  replay tool_change 43
  require_stat_eq "$log" artifact_core_hit 0
  require_stat_eq "$log" artifact_reference_hit 0
  printf 'PASS per-stage evidence, first and last use, address, shared instance, static data and cleanup\n'
)

# 公开命名空间决定库根。校验动态符号，避免仅检查对象数而遗漏同文件的重载和方法。
check_library_references() (
  local dir="$WORK_DIR/public-library" log
  mkdir -p "$dir"
  printf '%s\n' '#package { root = "root.jiang"; }' >"$dir/package.jiang"
  cat >"$dir/dep.jiang" <<'JIANG'
public Int answer() { 42 }
public Int both() { 1 }
public Int both(Int x) { x }
public struct Box { public Int run(self) { 4 } }
public T identity<T>(T value) { value }
Int hidden() { 12 }
JIANG
  library() {
    local label="$1" count="$2" kind cache
    printf '%s\n' "$3" 'public Int here() { 1 }' >"$dir/root.jiang"
    for kind in hot cold; do
      cache="$dir/active"
      if [ "$kind" = cold ]; then cache="$dir/empty-$label"; fi
      "$JIANGC" --artifact-cache-dir "$cache" --artifact-stats --emit-dylib \
        -o "$dir/lib-$kind.so" "$dir" >"$dir/$label-$kind.log" 2>&1
      if [ "$(uname -s)" = Darwin ]; then
        nm -gU "$dir/lib-$kind.so"
      else
        nm -D --defined-only "$dir/lib-$kind.so"
      fi | awk '/\.jiang\.f/ {print $NF}' | LC_ALL=C sort >"$dir/$kind.symbols"
      [ "$(awk 'END {print NR}' "$dir/$kind.symbols")" = "$count" ] || fail "wrong library exports for $label"
    done
    cmp "$dir/hot.symbols" "$dir/cold.symbols"
    log="$dir/$label-hot.log"
  }
  library private 1 'import dep = "dep.jiang";'
  library named 2 'import dep = "dep.jiang"; public alias use = dep.answer;'
  # 原有根仍使用已验证的引用位置，只有新增的公开函数需要扫描。
  require_stat_eq "$log" artifact_reference_scan 1
  require_stat_eq "$log" artifact_emitted_units 1
  library overload 3 'import dep = "dep.jiang"; public alias use = dep.both;'
  library module 5 'public import dep = "dep.jiang";'
  library repeat 5 'public import dep = "dep.jiang"; public alias use = dep.both;'
  require_stat_eq "$log" artifact_reference_hit 5
  require_stat_eq "$log" artifact_reference_scan 0
  library removed 1 'import dep = "dep.jiang";'
  printf 'PASS library re-exports, overloaded functions, public methods and private declarations\n'
)

# 以跨进程正常发射对照空缓存。分开统计计划变化与只改变实现的对象变化。
check_coroutine_plans() (
  local dir="$WORK_DIR/plan" mode main dep log
  mkdir -p "$dir"
  main="$dir/main.jiang"
  dep="$dir/dep.jiang"
  export REAL_DRIVER
  REAL_DRIVER="$(command -v "${LLVM_CLANG:-clang}")"
  printf '%s\n' '#!/bin/sh' 'exec "$REAL_DRIVER" "$@"' >"$dir/driver"
  chmod +x "$dir/driver"
  check_plan() {
    local label="$1" code="$2" variant cache object
    for variant in active empty; do
      cache="$dir/$mode"
      if [ "$variant" = empty ]; then cache="$dir/$mode-$label"; fi
      log="$dir/$mode-$label-$variant.log"
      "$JIANGC" --mode "$mode" --linker "$dir/driver" --artifact-cache-dir "$cache" --artifact-stats \
        -o "$dir/$variant" "$main" >"$log" 2>&1
      expect_exit "$dir/$variant" "$code"
      nm "$dir/$variant" | awk '/\.jiang\.[fg]/ {print $NF}' | LC_ALL=C sort >"$dir/$variant.symbols"
    done
    [ -s "$dir/empty.symbols" ] || fail "missing coroutine symbols"
    cmp "$dir/active.symbols" "$dir/empty.symbols"
    # 逐对象比较冷、热路径的实际结果，覆盖帧布局、恢复入口和清理函数。
    for object in "$cache"/*.o; do cmp "$object" "$dir/$mode/${object##*/}"; done
    require_stat_eq "$log" artifact_plan_verified 0
    log="$dir/$mode-$label-active.log"
    require_stat_eq "$log" artifact_manifest_published 1
    require_stat_eq "$log" artifact_frontend_count 1
    require_stat_eq "$log" artifact_prediction_mismatch 0
  }
  for mode in debug release; do
    cat >"$main" <<'JIANG'
alias dep = import "dep.jiang";
async Int parent() { dep.value() + 2 }
Int main() { coroutine.sync(main_domain) { parent() } }
JIANG
    printf 'public async Int value() { 40 }\n' >"$dep"
    check_plan first 42
    printf 'public async Int value() { 41 }\n' >"$dep"
    check_plan constant 43
    require_stat_eq "$log" artifact_plan_changed 0
    require_stat_ge "$log" artifact_plan_verified 2
    require_stat_eq "$log" artifact_object_miss 1
    cat >"$dep" <<'JIANG'
public async Int value() {
    Int x = coroutine.suspend({ continuation => continuation.resume(41); });
    x
}
JIANG
    check_plan suspend 43
    require_stat_ge "$log" artifact_plan_changed 2
    require_stat_ge "$log" artifact_object_miss 2
    check_plan unchanged 43
    require_stat_eq "$log" artifact_plan_changed 0
    require_stat_eq "$log" artifact_object_miss 0
    require_stat_eq "$log" artifact_emission_same 1
    cat >"$main" <<'JIANG'
alias dep = import "dep.jiang";
Int drops! = 0;
struct Guard: Movable { deinit(self) { drops += 1; } }
async [main_domain] Int middle(Int n) {
    Guard guard_value = Guard();
    if (n == 0) { dep.value() } else { middle(n - 1) + 1 }
}
async [main_domain] Int parent() { middle(2) }
Int main() {
    Int x = coroutine.sync(main_domain) { parent() };
    assert(drops == 3);
    x
}
JIANG
    printf 'public async [main_domain] Int value() { 41 }\n' >"$dep"
    check_plan recursive 43
    printf 'public async [global_domain] Int value() { 41 }\n' >"$dep"
    check_plan handoff 43
    require_stat_ge "$log" artifact_plan_changed 1
    check_plan stable 43
    require_stat_eq "$log" artifact_plan_changed 0
    require_stat_ge "$log" artifact_plan_verified 3
    require_stat_eq "$log" artifact_object_miss 0
  done
  printf 'PASS coroutine decisions, nested frames, recursive calls, domain handoff and drops\n'
)

# 同一静态域经两个文件调用。同类型、同配置的独立声明必须创建第二个执行器。
check_static_domains() (
  local dir="$WORK_DIR/domain identity" mode cache log
  domain_symbols() {
    nm "$1" | awk '/\.jiang\.type\./ {print $NF}' | LC_ALL=C sort
  }
  mkdir -p "$dir"
  cat >"$dir/domains" <<'JIANG'
Int created! = 0;
Int order! = 0;
public struct ProbeExecutor: !Movable, Executor {
    Int id;
    public Void enqueue(Self& self, ExecutorJob job) {
        order = 10 * order + self.id;
        job.run();
    }
}
public struct ProbeDomain: Domain<kind = .serial> {
    associated ExecutorType = ProbeExecutor;
    public ProbeExecutor make_executor(Self& self) {
        created += 1;
        ProbeExecutor(id = created)
    }
}
public const ProbeDomain left = ProbeDomain();
public const ProbeDomain right = ProbeDomain();
public Bool valid() { created == 2 && order == 112 }
JIANG
  cat >"$dir/worker.jiang" <<'JIANG'
alias domains = import "domains.jiang";
public Int same() { coroutine.sync(domains.left) { 10 } }
public Int other() { coroutine.sync(domains.right) { 20 } }
JIANG
  cat >"$dir/entry" <<'JIANG'
alias domains = import "domains.jiang";
alias worker = import "worker.jiang";
Int main() {
    Int initial = coroutine.sync(domains.left) { 12 };
    Int total = initial + worker.same() + worker.other();
    assert(domains.valid());
    total
}
JIANG
  for mode in debug release; do
    cache="$dir/cache-$mode"
    log="$dir/$mode-first.log"
    cp "$dir/domains" "$dir/domains.jiang"
    cp "$dir/entry" "$dir/main.jiang"
    compile_executable "$JIANGC" "$cache" "$log" "$dir/app" "$dir/main.jiang" "$mode"
    expect_exit "$dir/app" 42
    domain_symbols "$dir/app" >"$dir/original"
    { printf 'Int unrelated() { 99 }\n'; cat "$dir/domains"; } >"$dir/domains.jiang"
    sed 's/{ 12 }/{ 13 }/' "$dir/entry" >"$dir/main.jiang"
    log="$dir/$mode-edited.log"
    compile_executable "$JIANGC" "$cache" "$log" "$dir/app" "$dir/main.jiang" "$mode"
    expect_exit "$dir/app" 43
    require_stat_eq "$log" artifact_object_miss 1
    require_stat_ge "$log" artifact_object_hit 2
    domain_symbols "$dir/app" >"$dir/edited"
    cmp "$dir/original" "$dir/edited"
    [ "$(wc -l <"$dir/edited")" -ge 2 ] || fail "missing static domain markers"
    compile_executable "$JIANGC" "$dir/cold-$mode" "$dir/$mode-clean.log" "$dir/cold" "$dir/main.jiang" "$mode"
    expect_exit "$dir/cold" 43
    domain_symbols "$dir/cold" >"$dir/clean"
    cmp "$dir/clean" "$dir/edited"
    for object in "$dir/cold-$mode"/*.o; do cmp "$object" "$cache/${object##*/}"; done
  done
  # 跨文件混合新旧对象后再次验证互斥，另一个同类型域必须可以同时运行。
  "$CC_BIN" -c "$ROOT_DIR/test/lang/coroutine/run/serial_domain_isolation.c" -o "$dir/probe.o"
  cat >"$dir/serial" <<'JIANG'
public struct Serial: Domain<kind = .serial> {
    associated ExecutorType = SerialExecutor;
    public SerialExecutor make_executor(Self& self) { SerialExecutor() }
}
public const Serial left = Serial();
public const Serial right = Serial();
JIANG
  cat >"$dir/worker.jiang" <<'JIANG'
alias domains = import "domains.jiang";
extern unsafe Int enter_same_domain_probe();
extern unsafe Int enter_distinct_domain_probe();
public async [domains.left] Int same() { unsafe { enter_same_domain_probe() } }
public async [domains.right] Int other() { unsafe { enter_distinct_domain_probe() } }
JIANG
  cat >"$dir/parallel" <<'JIANG'
alias domains = import "domains.jiang";
alias worker = import "worker.jiang";
extern unsafe Int enter_same_domain_probe();
extern unsafe Int enter_distinct_domain_probe();
Int main() {
    coroutine.sync(main_domain) {
        Task<Int> a = Task(domain = domains.left) { unsafe { enter_same_domain_probe() } };
        Task<Int> b = Task(domain = domains.left) { worker.same() };
        Int same = a.await() + b.await();
        Task<Int> c = Task(domain = domains.left) { unsafe { enter_distinct_domain_probe() } };
        Task<Int> d = Task(domain = domains.right) { worker.other() };
        same + c.await() + d.await() + 10
    }
}
JIANG
  for mode in debug release; do
    cache="$dir/serial-$mode"
    cp "$dir/serial" "$dir/domains.jiang"
    cp "$dir/parallel" "$dir/main.jiang"
    for code in 14 15; do
      log="$dir/serial-$mode-$code.log"
      if [ "$code" = 15 ]; then
        { printf 'Int unrelated() { 7 }\n'; cat "$dir/serial"; } >"$dir/domains.jiang"
        sed 's/+ 10$/+ 11/' "$dir/parallel" >"$dir/main.jiang"
      fi
      "$JIANGC" --mode "$mode" --link-arg "$dir/probe.o" --artifact-cache-dir "$cache" --artifact-stats \
        -o "$dir/app" "$dir/main.jiang" >"$log" 2>&1
      expect_exit "$dir/app" "$code"
    done
    require_stat_eq "$log" artifact_object_miss 1
  done
  printf 'PASS cross-file static domain identity after unrelated declarations\n'
)

# 强制重入前端，区分 Core 复用、正式引用命中和跳过 LLVM，逐一对照冷构建对象。
check_early_units() (
  local dir="$WORK_DIR/early units" mode cache log source object
  mkdir -p "$dir"
  source="$dir/main.jiang"
  build_step() {
    local step="$1" expected="$2" emitted="$3" reused="$4" misses="$5"
    log="$dir/$mode-$step.log"
    compile_executable "$JIANGC" "$cache" "$log" "$dir/app" "$source" "$mode"
    expect_exit "$dir/app" "$expected"
    require_stat_eq "$log" artifact_emitted_units "$emitted"
    require_stat_eq "$log" artifact_reused_units "$reused"
    require_stat_eq "$log" artifact_object_miss "$misses"
    require_stat_eq "$log" artifact_prediction_mismatch 0
    compile_executable "$JIANGC" "$dir/cold-$mode-$step" "$dir/cold.log" "$dir/cold" "$source" "$mode"
    expect_exit "$dir/cold" "$expected"
    for object in "$dir/cold-$mode-$step"/*.o; do cmp "$object" "$cache/${object##*/}"; done
  }
  reject_signature() {
    local kind root action args
    for action in check build; do
      args=(--check)
      if [ "$action" = build ]; then args=(-o "$dir/app"); fi
      for kind in cached clean; do
        root="$cache"
        if [ "$kind" = clean ]; then root="$dir/$mode-$1-$action"; fi
        if "$JIANGC" --artifact-cache-dir "$root" --mode "$mode" "${args[@]}" "$source" >"$dir/$kind" 2>&1; then
          fail "missed changed signature in $1 ($action)"
        fi
      done
      grep -q "$2" "$dir/cached"
      cmp "$dir/cached" "$dir/clean"
    done
  }
  for mode in debug release; do
    cache="$dir/cache-$mode"
    cat >"$dir/library" <<'JIANG'
Int hidden() { 40 }
public Int answer() { hidden() }
public Int extra() { 2 }
JIANG
    cp "$dir/library" "$dir/lib.jiang"
    printf 'alias lib = import "lib.jiang"; Int main() { lib.answer() }\n' >"$source"
    build_step first 40 2 0 2
    sed 's/40/41/' "$dir/library" >"$dir/lib.jiang"
    build_step local 41 1 1 1
    require_stat_eq "$log" artifact_parsed_bodies 1
    require_stat_eq "$log" artifact_reference_scan 1
    printf '// unrelated\n' >>"$dir/lib.jiang"
    build_step comment 41 0 2 0
    require_stat_eq "$log" artifact_parsed_bodies 1
    # answer 和 hidden 都由入口请求。未引用的 public extra 只复核检查。
    require_stat_eq "$log" artifact_body_materialized 2
    require_stat_eq "$log" artifact_core_hit 3
    require_stat_eq "$log" artifact_reference_scan 0
    require_stat_eq "$log" artifact_emission_same 1
    require_stat_eq "$log" artifact_link_count 0
    require_stat_eq "$log" artifact_llvm_verified 0
    printf 'alias lib = import "lib.jiang"; Int main() { lib.answer() + lib.extra() }\n' >"$source"
    build_step first_use 43 2 0 2
    # 可达成员相同，首次进入库内定义的顺序改变也要重新生成对象。
    printf 'alias lib = import "lib.jiang"; Int main() { lib.extra() + lib.answer() }\n' >"$source"
    build_step reorder 43 2 0 2
    require_stat_eq "$log" artifact_parsed_bodies 3
    printf 'alias lib = import "lib.jiang"; Int main() { lib.answer() }\n' >"$source"
    build_step last_use 41 2 0 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    # 破坏上一轮确实选中的一个对象，即使输入完全相同也只能拿回另一个。
    for object in "$dir/cold-$mode-last_use"/*.o; do printf 'broken' >"$cache/${object##*/}"; break; done
    printf '// retry\n' >>"$source"
    build_step damaged 41 1 1 1
    require_stat_eq "$log" artifact_object_stale 1
    require_stat_eq "$log" artifact_link_count 0
    compile_executable "$JIANGC" "$cache" "$log" "$dir/app" "$source" "$mode"
    require_output_hit "$log"
    # 入口改变，库内成员和顺序不变。重复调用不能把相同定义装入两次。
    printf 'alias lib = import "lib.jiang"; Int main() { lib.answer() + lib.answer() }\n' >"$source"
    build_step repeated 82 1 1 1
    require_stat_eq "$log" artifact_parsed_bodies 2
    # 首次使用库内另一个定义，未改的入口仍可复用对象。
    sed 's/40/41/;s/{ hidden() }/{ hidden() + extra() }/' "$dir/library" >"$dir/lib.jiang"
    build_step indirect 86 1 1 1
    require_stat_eq "$log" artifact_parsed_bodies 1
    printf '// unchanged\n' >>"$source"
    build_step stable 86 0 2 0
    require_stat_eq "$log" artifact_body_materialized 3
    require_stat_eq "$log" artifact_emission_same 1
    # 接口改变使入口的查找或签名失效。失败不得替换已有输出。
    sed 's/public Int answer() { hidden() }/public Bool answer() { true }/' "$dir/library" >"$dir/lib.jiang"
    reject_signature invalid numeric_operand_required
    expect_exit "$dir/app" 86

    # 单独 --check 能先更新 .jiangmodule。两个目标的签名不变时，也不能把新证明接到旧调用边上。
    printf 'alias lib = import "lib.jiang"; Int main() { lib.answer() }\n' >"$source"
    printf '%s\n' 'public Int first() { 17 } public Int second() { 19 }' 'public alias answer = first;' >"$dir/base"
    cp "$dir/base" "$dir/lib.jiang"
    build_step alias_first 17 2 0 2
    sed 's/= first;/= second;/' "$dir/base" >"$dir/lib.jiang"
    "$JIANGC" --mode "$mode" --check --artifact-cache-dir "$cache" "$source"
    build_step alias_second 19 2 0 2
    require_stat_eq "$log" artifact_restored_sources 2
    # 同一目标由直调改为取址，入口必须重编。再次命中时要按取址重放，保持发射摘要不变。
    printf 'alias lib = import "lib.jiang"; Int main() { RawFn<Int> f = lib.answer; f() }\n' >"$source"
    build_step address 19 1 1 1
    printf '// address\n' >>"$dir/lib.jiang"
    build_step address_warm 19 0 2 0
    require_stat_eq "$log" artifact_body_materialized 1
    require_stat_eq "$log" artifact_parsed_bodies 1
    require_stat_eq "$log" artifact_emission_same 1
    require_stat_eq "$log" artifact_link_count 0
    # 未改入口，取址目标改了正文。旧入口对象仍可链接到新实现。
    sed 's/19/23/;s/= first;/= second;/' "$dir/base" >"$dir/lib.jiang"
    build_step address_impl 23 1 1 1
    require_stat_eq "$log" artifact_parsed_bodies 1
    # 仅取址引入另一个定义，且同一目标既取址又直调。撤回后库的旧对象可以按内容命中。
    printf '%s\n' 'alias lib = import "lib.jiang";' \
      'Int main() { RawFn<Int> f = lib.first; RawFn<Int> g = lib.answer; f() + g() + lib.answer() }' >"$source"
    build_step address_first 63 2 0 2
    printf '// mixed\n' >>"$source"
    build_step address_mixed 63 0 2 0
    require_stat_eq "$log" artifact_emission_same 1
    printf 'alias lib = import "lib.jiang"; Int main() { RawFn<Int> f = lib.answer; f() }\n' >"$source"
    build_step address_last 23 2 0 0
    cp "$dir/base" "$dir/lib.jiang"
    "$JIANGC" --mode "$mode" --check --artifact-cache-dir "$cache" "$source"
    build_step address_rebound 17 2 0 1
    # 控制流汇合不改变调用约定。两个候选都必须可达，热构建可以重放两条取址边。
    cat >"$source" <<'JIANG'
alias lib = import "lib.jiang";
Int choose(Bool a) {
    RawFn<Int> f = if a { lib.first } else { lib.second };
    f()
}
Int main() { choose(true) + choose(false) }
JIANG
    build_step address_merge 36 2 0 2
    printf '// merged\n' >>"$source"
    build_step address_merge_warm 36 0 2 0
    require_stat_eq "$log" artifact_emission_same 1
    # 函数指针跨文件作为参数和结果传递。调用约定依赖嵌套签名，目标仍来自实际取址。
    cat >"$dir/callback" <<'JIANG'
Int first(Int x) { x + 2 }
Int second(Int x) { x + 3 }
public RawFn<Int, Int> choose(Bool a) { if a { first } else { second } }
public Int apply(RawFn<Int, Int> f, Int x) { f(x) }
JIANG
    cp "$dir/callback" "$dir/lib.jiang"
    cat >"$source" <<'JIANG'
alias lib = import "lib.jiang";
RawFn<Int, Int> pick(RawFn<RawFn<Int, Int>, Bool> factory) { factory(true) }
Int main() { lib.apply(pick(lib.choose), 20) + lib.choose(false)(17) }
JIANG
    build_step callback 42 2 0 2
    printf '// callback\n' >>"$source"
    build_step callback_warm 42 0 2 0
    require_stat_eq "$log" artifact_reference_hit 6
    require_stat_eq "$log" artifact_check_hit 0
    require_stat_eq "$log" artifact_body_materialized 5
    require_stat_eq "$log" artifact_parsed_bodies 4
    require_stat_eq "$log" artifact_emission_same 1
    sed 's/x + 3/x + 5/' "$dir/callback" >"$dir/lib.jiang"
    build_step callback_changed 44 1 1 1
    require_stat_eq "$log" artifact_parsed_bodies 2
    sed 's/RawFn<Int, Int> f/RawFn<Int, Bool> f/;s/f(x)/f(true)/' "$dir/callback" >"$dir/lib.jiang"
    reject_signature callback_invalid call_arg_type_mismatch
    expect_exit "$dir/app" 44

    # 调用约定相同，借用来源不同。单独改调用方契约、被取址的声明或实现都要重新检查。
    cache="$dir/contracts-$mode"
    cat >"$dir/life" <<'JIANG'
@life(return: first)
public Int& choose(Int& first, Int& second) { first }
@life(callback.result: callback.first, return: first)
public Int& apply(RawFn<Int& result, Int& first, Int& second> callback, Int& first, Int& second) {
    callback(first, second)
}
JIANG
    cat >"$dir/borrow" <<'JIANG'
alias lib = import "lib.jiang";
Int main() {
    Int a = 42;
    Int b = 43;
    lib.apply(lib.choose, a$.ref(), b$.ref())$.get()
}
JIANG
    cp "$dir/life" "$dir/lib.jiang"
    cp "$dir/borrow" "$source"
    build_step contract 42 2 0 2
    printf '// borrowed\n' >>"$source"
    build_step contract_warm 42 0 2 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    require_stat_eq "$log" artifact_emission_same 1
    sed '1s/return: first/return: second/;2s/{ first }/{ second }/' "$dir/life" >"$dir/lib.jiang"
    reject_signature target_contract call_arg_type_mismatch
    sed '3s/first/second/g' "$dir/life" >"$dir/lib.jiang"
    reject_signature caller_contract call_arg_type_mismatch
    sed '2s/{ first }/{ second }/' "$dir/life" >"$dir/lib.jiang"
    reject_signature invalid_source return_lifetime_source_not_allowed
    sed '3s/callback[.]first/callback.missing/' "$dir/life" >"$dir/lib.jiang"
    reject_signature invalid_field invalid_lifetime_name
    expect_exit "$dir/app" 42
    sed '1s/first/second/;2s/{ first }/{ second }/;3s/first/second/g' "$dir/life" >"$dir/lib.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$source"
    build_step contract_rebound 43 2 0 1
    sed 's/= 43/= 44/' "$dir/borrow" >"$source"
    build_step contract_local 44 1 1 1
    require_stat_eq "$log" artifact_parsed_bodies 2

    cat >"$dir/mutable" <<'JIANG'
public Void update(Int&! n) { n$.set(n$.get() + 2); }
public Void apply(RawFn<Void, Int&!> f, Int&! n) { f(n); }
JIANG
    cp "$dir/mutable" "$dir/lib.jiang"
    printf '%s\n' 'alias lib = import "lib.jiang";' \
      'Int main() { Int x! = 40; lib.apply(lib.update, x$.mut_ref()); x }' >"$source"
    build_step mutate 42 2 0 2
    printf '// write\n' >>"$source"
    build_step mutate_warm 42 0 2 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    sed 's/Int&!> f/Int\&> f/' "$dir/mutable" >"$dir/lib.jiang"
    reject_signature mutable_contract call_arg_type_mismatch

    cat >"$dir/restricted" <<'JIANG'
public unsafe Int sample(Int x) { x + 2 }
public Int apply(RawFn<unsafe Int, Int> f, Int x) { unsafe { f(x) } }
JIANG
    cp "$dir/restricted" "$dir/lib.jiang"
    printf 'alias lib = import "lib.jiang"; Int main() { lib.apply(lib.sample, 40) }\n' >"$source"
    build_step restricted 42 2 0 2
    printf '// permission\n' >>"$source"
    build_step restricted_warm 42 0 2 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    sed 's/unsafe { f(x) }/f(x)/' "$dir/restricted" >"$dir/lib.jiang"
    reject_signature restricted_body unsafe_call_requires_unsafe_context
    sed 's/RawFn<unsafe /RawFn</' "$dir/restricted" >"$dir/lib.jiang"
    reject_signature restricted_signature call_arg_type_mismatch
    expect_exit "$dir/app" 42
    sed 's/x + 2/x + 3/' "$dir/restricted" >"$dir/lib.jiang"
    build_step restricted_impl 43 1 1 1
    require_stat_eq "$log" artifact_parsed_bodies 1

    # 捕获入口和清理函数由创建者共同发布，按实际调用和取址决定提供方。
    cache="$dir/closure-$mode"
    cat >"$dir/closure" <<'JIANG'
public Int apply(Fn<Int, Int> f, Int x) { f(x) }
public Int add(Int x) { x + 2 }
public Int sub(Int x) { x - 3 }
JIANG
    cat >"$dir/create" <<'JIANG'
alias lib = import "lib.jiang";
Int main() {
    Int a = 1;
    lib.apply({ [a] x => lib.add(x) + a }, 39)
}
JIANG
    cp "$dir/closure" "$dir/lib.jiang"
    cp "$dir/create" "$source"
    build_step closure 42 2 0 2
    printf '// create\n' >>"$source"
    build_step closure_warm 42 0 2 0
    require_stat_eq "$log" artifact_check_hit 1
    require_stat_eq "$log" artifact_body_materialized 2
    require_stat_eq "$log" artifact_parsed_bodies 2
    require_stat_eq "$log" artifact_core_hit 4
    require_stat_eq "$log" artifact_reference_hit 5
    require_stat_eq "$log" artifact_reference_scan 0
    require_stat_eq "$log" artifact_emission_same 1
    # 只有创建者所在的对象损坏。入口和清理函数必须随创建者一起重建。
    for object in "$dir/cold-$mode-closure"/*.o; do
      if nm "$object" | grep -Eq ' [Tt] _?main$'; then printf 'broken' >"$cache/${object##*/}"; fi
    done
    printf '// repair\n' >>"$dir/lib.jiang"
    build_step closure_repair 42 1 1 1
    require_stat_eq "$log" artifact_body_materialized 2
    require_stat_eq "$log" artifact_reference_hit 5
    require_stat_eq "$log" artifact_object_stale 1
    require_stat_eq "$log" artifact_link_count 0
    sed 's/x + 2/x + 3/' "$dir/closure" >"$dir/lib.jiang"
    build_step callee 43 1 1 1
    require_stat_eq "$log" artifact_parsed_bodies 1
    sed 's/a = 1/a = 2/' "$dir/create" >"$source"
    build_step capture 44 1 1 1
    require_stat_eq "$log" artifact_reference_scan 1
    sed 's/add(x)/sub(x)/' "$dir/create" >"$source"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$source"
    build_step retarget 37 2 0 2
    printf '// same targets\n' >>"$dir/lib.jiang"
    build_step rebound 37 0 2 0
    require_stat_eq "$log" artifact_parsed_bodies 1
    sed 's/Fn<Int, Int> f, Int/Fn<Int, Bool> f, Bool/' "$dir/closure" >"$dir/lib.jiang"
    reject_signature closure_invalid call_arg_type_mismatch
    expect_exit "$dir/app" 37
    sed 's/Fn</FnOnce</' "$dir/closure" >"$dir/lib.jiang"
    build_step once 37 2 0 2
    printf '// once\n' >>"$source"
    build_step once_warm 37 0 2 0
    require_stat_eq "$log" artifact_reference_scan 0

    # 多层闭包共享创建者的一份检查证明。内部调用目标仍由各自的有序引用决定。
    cache="$dir/nested-$mode"
    cp "$dir/closure" "$dir/lib.jiang"
    cat >"$source" <<'JIANG'
alias lib = import "lib.jiang";
Int main() {
    Int a = 1;
    lib.apply({ [a] x => lib.apply({ [x] y => lib.add(y) + x }, a) }, 39)
}
JIANG
    build_step nested 42 2 0 2
    printf '// nested\n' >>"$dir/lib.jiang"
    build_step nested_warm 42 0 2 0
    require_stat_eq "$log" artifact_reference_hit 7
    require_stat_eq "$log" artifact_check_hit 1
    require_stat_eq "$log" artifact_body_materialized 2
    require_stat_eq "$log" artifact_parsed_bodies 1
    require_stat_eq "$log" artifact_emission_same 1
    sed 's/x + 2/x + 3/' "$dir/closure" >"$dir/lib.jiang"
    build_step nested_impl 43 1 1 1
    require_stat_eq "$log" artifact_parsed_bodies 1
    sed 's/Int add(Int/Int add(Bool/;s/x + 2/1/' "$dir/closure" >"$dir/lib.jiang"
    reject_signature nested_invalid call_arg_type_mismatch
    expect_exit "$dir/app" 43

    # 只改第三个文件中的字段宽度。读取方的指针和函数名不变，字段偏移却已改变。
    printf 'public struct Box { public UInt8 first; public Bool second; public Int value; }\n' >"$dir/model"
    cp "$dir/model" "$dir/model.jiang"
    printf 'alias model = import "model.jiang"; public Int read(model.Box& b) { b.value }\n' >"$dir/lib.jiang"
    cat >"$source" <<'JIANG'
alias model = import "model.jiang";
alias lib = import "lib.jiang";
Int main() {
    model.Box b = model.Box(first = 1, second = false, value = 42);
    lib.read(b$.ref())
}
JIANG
    build_step record 42 2 0 2
    printf '// record\n' >>"$source"
    build_step record_warm 42 0 2 0
    require_stat_eq "$log" artifact_body_materialized 1
    require_stat_eq "$log" artifact_reference_hit 2
    # 再次只改模型文件，构造者和读取者仍可复用对象。
    printf '// repeated\n' >>"$dir/model.jiang"
    build_step record_repeat 42 0 2 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    sed 's/UInt8/UInt64/' "$dir/model" >"$dir/model.jiang"
    build_step layout 42 2 0 2
    require_stat_eq "$log" artifact_reference_hit 1
    printf '// layout\n' >>"$dir/model.jiang"
    build_step layout_warm 42 0 2 0
    require_stat_eq "$log" artifact_reference_scan 0
    sed 's/42/43/' "$source" >"$dir/value"
    cp "$dir/value" "$source"
    build_step record_value 43 1 1 1
    sed 's/b.value/b.value + 1/' "$dir/lib.jiang" >"$dir/read"
    cp "$dir/read" "$dir/lib.jiang"
    build_step record_reader 44 1 1 1

    # 只有推断出的局部变量使用 Box。签名里没有 Box，热检查仍须复核字段名字和写权限。
    cache="$dir/local-$mode"
    cp "$dir/model" "$dir/model.jiang"
    sed '/^alias lib/d; s/model.Box b/_ b/; s/lib.read(b\$.ref())/b.value/' "$dir/value" >"$source"
    build_step local_box 43 1 0 1
    printf '// local\n' >>"$dir/model.jiang"
    build_step local_box_warm 43 0 1 0
    require_stat_eq "$log" artifact_parsed_bodies 1
    sed 's/Int value/Int renamed/' "$dir/model" >"$dir/model.jiang"
    reject_signature local_renamed unknown_field_initializer
    sed 's/public Int value/Int value/' "$dir/model" >"$dir/model.jiang"
    reject_signature local_private private_set
    # 声明和扩展都能取代隐式字段构造，字段布局保持不变。
    local init='public init(self) { self.first = 1; self.second = false; self.value = 1; }'
    sed "s/ }/ $init }/" "$dir/model" >"$dir/model.jiang"
    reject_signature local_init unknown_named_argument
    cp "$dir/model" "$dir/model.jiang"
    printf 'public extend Box { %s }\n' "$init" >>"$dir/model.jiang"
    reject_signature local_extension_init unknown_named_argument
    expect_exit "$dir/app" 43

    # 按值传递嵌套记录的函数指针。无关记录不影响单元，内层布局和复制能力分别影响发射与检查。
    cache="$dir/aggregate-$mode"
    cat >"$dir/types" <<'JIANG'
public struct Pair: Copyable { public UInt8 pad; public Int value; }
public struct Box: Copyable { public Pair inner; }
public struct Other { public Int value; }
JIANG
    cp "$dir/types" "$dir/model.jiang"
    printf 'alias model = import "model.jiang"; public Int read(model.Box b) { b.inner.value }\n' >"$dir/lib.jiang"
    cat >"$source" <<'JIANG'
alias model = import "model.jiang";
alias lib = import "lib.jiang";
Int main() {
    _ b = model.Box(inner = model.Pair(pad = 1, value = 21));
    RawFn<Int, model.Box> reader = lib.read;
    reader(b) + reader(b)
}
JIANG
    build_step record_callback 42 2 0 2
    sed 's/Other { public Int/Other { public UInt64/' "$dir/types" >"$dir/model.jiang"
    build_step record_unrelated 42 0 2 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    require_stat_eq "$log" artifact_emission_same 1
    sed 's/UInt8/UInt64/' "$dir/types" >"$dir/model.jiang"
    build_step record_inner 42 2 0 2
    sed 's/Box: Copyable/Box/' "$dir/types" >"$dir/model.jiang"
    reject_signature record_moved use_after_move
    expect_exit "$dir/app" 42

    # 拥有环境的闭包由不同单元分配和释放。程序移除最后一次分配后不再依赖分配器。
    cache="$dir/owner-$mode"
    cat >"$dir/factory" <<'JIANG'
@life()
public Fn<Int>^ make(Int value) { return new { [value] => add(value) }; }
Int add(Int x) { x + 2 }
JIANG
    cat >"$dir/consume" <<'JIANG'
alias lib = import "lib.jiang";
Int main() {
    Fn<Int>^ answer = lib.make(40);
    return answer();
}
JIANG
    cp "$dir/factory" "$dir/lib.jiang"
    cp "$dir/consume" "$source"
    build_step owner 42 2 0 2
    printf '// owned\n' >>"$source"
    build_step owner_warm 42 0 2 0
    require_stat_eq "$log" artifact_emission_same 1
    require_stat_eq "$log" artifact_parsed_bodies 2
    nm -u "$dir/app" >"$dir/allocations"
    grep -Eq '(^| )_?malloc$' "$dir/allocations"
    grep -Eq '(^| )_?free$' "$dir/allocations"
    sed 's/x + 2/x + 3/' "$dir/factory" >"$dir/lib.jiang"
    build_step owner_impl 43 1 1 1
    sed 's/40/41/' "$dir/consume" >"$source"
    build_step owner_capture 44 1 1 1
    sed 's/return answer();/Fn<Int>^ moved = answer; return answer() + moved();/' "$dir/consume" >"$source"
    reject_signature owner_move use_after_move
    expect_exit "$dir/app" 44
    sed 's/Fn</FnOnce</' "$dir/factory" >"$dir/lib.jiang"
    sed 's/Fn</FnOnce</' "$dir/consume" >"$source"
    build_step owner_once 42 2 0 2
    printf '// once\n' >>"$dir/lib.jiang"
    build_step owner_once_warm 42 0 2 0
    require_stat_eq "$log" artifact_body_materialized 2
    printf 'public Int make(Int x) { x + 4 }\n' >"$dir/lib.jiang"
    printf 'alias lib = import "lib.jiang"; Int main() { lib.make(40) }\n' >"$source"
    build_step owner_removed 44 2 0 2
    nm -u "$dir/app" >"$dir/allocations"
    if grep -Eq '(^| )_?(malloc|free)$' "$dir/allocations"; then fail "unexpected allocator reference"; fi
    cp "$dir/factory" "$dir/lib.jiang"
    cp "$dir/consume" "$source"
    build_step owner_again 42 2 0 0
    printf '// owner\n' >>"$dir/lib.jiang"
    build_step owner_again_warm 42 0 2 0

    # 枚举构造与匹配通过正式规则提前复用。扩大未选分支也会改变跨文件传值的布局。
    cache="$dir/variant-$mode"
    printf 'public enum Choice { public data(Int), public spare(UInt8), public empty }\n' >"$dir/model"
    cp "$dir/model" "$dir/model.jiang"
    cat >"$dir/lib.jiang" <<'JIANG'
alias model = import "model.jiang";
public Int read(model.Choice item) {
    if item is .data(n) { return n; }
    0
}
JIANG
    cat >"$source" <<'JIANG'
alias model = import "model.jiang";
alias lib = import "lib.jiang";
Int main() { model.Choice item = .data(42); lib.read(item) }
JIANG
    build_step variant 42 2 0 2
    printf '// unchanged variant\n' >>"$source"
    build_step variant_warm 42 0 2 0
    require_stat_eq "$log" artifact_llvm_verified 0
    sed 's/spare(UInt8)/spare(Int[4])/' "$dir/model" >"$dir/model.jiang"
    build_step variant_layout 42 2 0 2
    printf '// unchanged layout\n' >>"$dir/model.jiang"
    build_step variant_layout_warm 42 0 2 0
  done
  printf 'PASS early objects, calls, addresses, callback contracts, closures, layouts, changed reachability and damaged unit\n'
)

# 同一公开接口分别作为动态库和应用的独立库依赖。定义和使用位置都要核对链接可见性。
check_linked_roots() (
  local dir="$WORK_DIR/linked-roots" mode cache log source
  mkdir -p "$dir"
  source="$dir/main.jiang"
  cat >"$dir/main" <<'JIANG'
alias lib = import "lib.jiang";
@link_symbol("jiang_first")
Int first() { lib.one() }
Int main() { RawFn<Int> fn = lib.answer; fn() + lib.answer() }
JIANG
  cat >"$dir/lib" <<'JIANG'
public Int one() { 11 }
@link_symbol("jiang_second")
Int second() { 10 }
@link_symbol("jiang_answer")
public Int answer() { 21 }
JIANG
  step() {
    local label="$1" emitted="$2" symbols="$3" kind root object
    for kind in cached cold; do
      root="$cache"
      if [ "$kind" = cold ]; then root="$dir/$mode-$label"; fi
      log="$dir/$mode-$label-$kind.log"
      if [ "${4:-}" = library ]; then
        "$JIANGC" --artifact-cache-dir "$root" --artifact-stats --mode "$mode" --emit-dylib \
          -o "$dir/$kind" "$source" >"$log" 2>&1
      else
        compile_executable "$JIANGC" "$root" "$log" "$dir/$kind" "$source" "$mode"
        expect_exit "$dir/$kind" "${4:-42}"
      fi
      if [ "$(uname -s)" = Darwin ]; then
        nm -gU "$dir/$kind"
      else
        nm -g --defined-only "$dir/$kind"
      fi | awk '{print $NF}' | sed 's/^_//' | grep '^jiang_' | LC_ALL=C sort >"$dir/$kind.symbols"
    done
    cmp "$dir/cached.symbols" "$dir/cold.symbols"
    [ "$(xargs <"$dir/cold.symbols")" = "$symbols" ] || fail "unexpected link symbols for $label"
    for object in "$root"/*.o; do cmp "$object" "$cache/${object##*/}"; done
    log="$dir/$mode-$label-cached.log"
    require_stat_eq "$log" artifact_emitted_units "$emitted"
    require_stat_eq "$log" artifact_reused_units "$((2 - emitted))"
    require_stat_eq "$log" artifact_prediction_mismatch 0
  }
  reject() {
    local label="$1" kind root
    for kind in cached cold; do
      root="$cache"
      if [ "$kind" = cold ]; then root="$dir/$mode-$label"; fi
      log="$dir/$kind.err"
      if compile_executable "$JIANGC" "$root" "$log" "$dir/$kind" "$source" "$mode"; then
        fail "missed link conflict in $label"
      fi
      grep -q "${2:-conflicting_link_symbol}" "$log"
      expect_exit "$dir/$kind" 42
    done
    cmp "$dir/cached.err" "$dir/cold.err"
  }
  for mode in debug release; do
    cache="$dir/cache-$mode"
    cp "$dir/main" "$source"
    cp "$dir/lib" "$dir/lib.jiang"
    step first 2 'jiang_answer jiang_first jiang_second'
    printf '// comment\n' >>"$source"
    step warm 0 'jiang_answer jiang_first jiang_second'
    require_stat_eq "$log" artifact_parsed_bodies 3
    require_stat_eq "$log" artifact_body_materialized 1
    require_stat_eq "$log" artifact_emission_same 1
    require_stat_eq "$log" artifact_link_count 0
    # 首个链接根在命中单元内。重建后面的定义不能抢先入队。
    sed 's/10/12/' "$dir/lib" >"$dir/lib.jiang"
    step mixed 1 'jiang_answer jiang_first jiang_second'
    # 仅新增标量局部读写，不影响另一个文件的复核。
    sed 's/10/12/;s/{ 21 }/{ Int n! = 20; n += 1; n }/' "$dir/lib" >"$dir/lib.jiang"
    step local 1 'jiang_answer jiang_first jiang_second'
    require_stat_eq "$log" artifact_parsed_bodies 2
    # 字面量只影响使用它的文件。同一正文再次出现时复用所有定义。
    sed 's/10/12/;s/{ 21 }/{ UInt8[]\& text = "a"; if text.length == 1 { 21 } else { 20 } }/' "$dir/lib" >"$dir/lib.jiang"
    step bytes 1 'jiang_answer jiang_first jiang_second'
    printf '// bytes\n' >>"$source"
    step bytes_repeat 0 'jiang_answer jiang_first jiang_second'
    require_stat_eq "$log" artifact_emission_same 1
    # 断言位置仍需本轮源码。先取回后面的链接定义也要保持发射顺序。
    sed 's/10/12/;s/{ 21 }/{ assert(one() == 11); 21 }/' "$dir/lib" >"$dir/lib.jiang"
    step fallback 1 'jiang_answer jiang_first jiang_second'
    # 正文语义不变，只移动断言。发射器仍要取得这次的诊断位置。
    { printf '\n'; cat "$dir/lib.jiang"; } >"$dir/moved"
    cp "$dir/moved" "$dir/lib.jiang"
    step moved_assertion 1 'jiang_answer jiang_first jiang_second'
    cp "$dir/lib" "$dir/lib.jiang"
    step plain 1 'jiang_answer jiang_first jiang_second'
    # 仅改变链接名。即使单独检查已更新文件接口，旧发射记录也不能继续指向旧名。
    sed 's/jiang_answer/jiang_value/' "$dir/lib" >"$dir/lib.jiang"
    "$JIANGC" --check --artifact-cache-dir "$cache" "$source" >"$dir/check.log" 2>&1
    step rename 2 'jiang_first jiang_second jiang_value'
    # 删除最后一个指向 one 的链接根，两边都要移除成员。
    sed '/jiang_first/d' "$dir/main" >"$source"
    step remove 2 'jiang_second jiang_value'
    cp "$dir/main" "$source"
    step restore 2 'jiang_first jiang_second jiang_value'
    printf '@link_symbol("jiang_first") Int other() { 0 }\n' >>"$source"
    reject duplicate
    cp "$dir/main" "$source"
    printf '@link_symbol("jiang_first") extern Int other(Int x);\n' >>"$source"
    reject incompatible
    sed 's/jiang_first/llvm.invalid/' "$dir/main" >"$source"
    reject reserved invalid_link_symbol
    cp "$dir/main" "$source"
    printf '@link_symbol("jiang_first") extern Int other();\n' >>"$source"
    step shared 0 'jiang_first jiang_second jiang_value'
    # 声明先于实现。直调和取址各自保留源码签名，两个外部声明都不计作发射成员。
    cat >"$dir/aliases" <<'JIANG'
alias lib = import "lib.jiang";
extern Int jiang_value();
@link_symbol("jiang_value")
extern Int imported();
Int main() { RawFn<Int> fn = jiang_value; fn() + imported() }
JIANG
    cp "$dir/aliases" "$source"
    step aliases 2 'jiang_second jiang_value'
    printf '// comment\n' >>"$source"
    step aliases_warm 0 'jiang_second jiang_value'
    require_stat_eq "$log" artifact_parsed_bodies 2
    require_stat_eq "$log" artifact_emission_same 1
    require_stat_eq "$log" artifact_link_count 0
    sed -n '2h;2d;4G;p' "$dir/aliases" >"$source"
    step swap 0 'jiang_second jiang_value'
    require_stat_eq "$log" artifact_emission_same 1
    sed 's/extern Int imported/extern [C] Int imported/' "$dir/aliases" >"$source"
    reject permission unsafe_call_requires_unsafe_context
    sed 's/extern Int imported()/extern Int imported(Int x)/' "$dir/aliases" >"$source"
    reject changed_abi
    sed 's/jiang_value")/jiang_second")/' "$dir/aliases" >"$source"
    "$JIANGC" --check --artifact-cache-dir "$cache" "$source" >"$dir/check.log" 2>&1
    step rebind 1 'jiang_second jiang_value' 31
    sed 's/10/11/' "$dir/lib.jiang" >"$dir/revised"
    cp "$dir/revised" "$dir/lib.jiang"
    step implementation 1 'jiang_second jiang_value' 32
    # 提供方换到入口文件，被调声明未变。两个文件的成员都要重新计算。
    sed '/jiang_second/d;/Int second/d' "$dir/revised" >"$dir/lib.jiang"
    printf '@link_symbol("jiang_second") Int moved() { 11 }\n' >>"$source"
    step moved 2 'jiang_second jiang_value' 32
    printf '// moved\n' >>"$source"
    step moved_warm 0 'jiang_second jiang_value' 32
    sed 's/jiang_answer/jiang_value/' "$dir/lib" >"$dir/lib.jiang"
    # 没有本地定义时仍须保留外部声明。第二个别名的 ABI 与第一个相同，但调用权限不同。
    cat >"$source" <<'JIANG'
alias lib = import "lib.jiang";
extern Int labs(Int x);
@link_symbol("labs")
extern [C] Int host(Int y);
Int main() { unsafe { labs(20) + host(22) } }
JIANG
    step host 2 'jiang_second jiang_value'
    printf '// host\n' >>"$source"
    step host_warm 0 'jiang_second jiang_value'
    require_stat_eq "$log" artifact_emission_same 1
    # 动态库无需进程入口。链接根与公开根重叠时每个实现仍只交付一次。
    cache="$dir/library-$mode"
    sed -e '/Int main/d' -e 's/Int first/public Int first/' "$dir/main" >"$source"
    step library 2 'jiang_first jiang_second jiang_value' library
    printf '// library\n' >>"$source"
    step library_warm 0 'jiang_first jiang_second jiang_value' library
    require_stat_eq "$log" artifact_emission_same 1
  done
)

check_demand_roots() (
  local dir="$WORK_DIR/demand-roots" mode cache log
  # 使用隔离的工具链源码目录，让 import std 沿正常的按需导入路径发现这些定义。
  mkdir -p "$dir/src/compiler" "$dir/src/std"
  cp "$ROOT_DIR/src/compiler/core.jiang" "$dir/src/compiler/core.jiang"
  cd "$dir"
  cat >base <<'JIANG'
public Int first() { helper() }
Int helper() { 42 }
public Int second() { unused() }
JIANG
  cat >main <<'JIANG'
import std;
Int extra() { std.first() }
Int main() { 0 }
JIANG
  step() {
    local label="$1" code="$2" emitted="$3" kind root object
    for kind in cached cold; do
      root="$cache"
      if [ "$kind" = cold ]; then root="$dir/$mode-$label"; fi
      log="$dir/$mode-$label-$kind.log"
      compile_executable "$JIANGC" "$root" "$log" "$dir/$kind" main.jiang "$mode"
      expect_exit "$dir/$kind" "$code"
    done
    for object in "$root"/*.o; do cmp "$object" "$cache/${object##*/}"; done
    normalized_symbols "$dir/cached" "$dir/cached.symbols"
    normalized_symbols "$dir/cold" "$dir/cold.symbols"
    cmp "$dir/cached.symbols" "$dir/cold.symbols"
    log="$dir/$mode-$label-cached.log"
    require_stat_eq "$log" artifact_emitted_units "$emitted"
    require_stat_eq "$log" artifact_prediction_mismatch 0
  }
  reject() {
    local action kind root
    for action in check build; do
      for kind in cached cold; do
        root="$cache"
        if [ "$kind" = cold ]; then root="$dir/$mode-$1-$action"; fi
        log="$dir/$kind.err"
        if [ "$action" = check ]; then
          if "$JIANGC" --mode "$mode" --artifact-cache-dir "$root" --check main.jiang >"$log" 2>&1; then
            fail "missed demanded check in $1"
          fi
        elif compile_executable "$JIANGC" "$root" "$log" "$dir/$kind" main.jiang "$mode"; then
          fail "missed demanded implementation in $1"
        fi
        grep -q "${3:-unknown_function}" "$log"
        expect_exit "$dir/$kind" "$2"
      done
      cmp cached.err cold.err
    done
  }
  # 即使冷热同错也能发现多发射、漏发射和成员次序不符。
  linked_order() {
    local kind
    for kind in cached cold; do
      if [ "$(uname -s)" = Darwin ]; then
        nm -ngU "$kind"
      else
        nm -ng --defined-only "$kind"
      fi | awk '$NF ~ /^_?jiang_lazy_/ {sub(/^_/, "", $NF); print $NF}' >"$kind.order"
      [ "$(xargs <"$kind.order")" = "$1" ] || fail "unexpected link order in $log ($kind)"
    done
  }
  # 模板本身是按需库定义。检查队列沿实际调用进入私有实现，发射队列只从当前入口出发。
  generic_roots() {
    local cache="$dir/generic-$mode" object index=0
    cat >generic_lib <<'JIANG'
public Int read<N: const Int>() { bump(N) }
Int bump(Int x) { x + 30 }
public Int unused() { missing() }
JIANG
    cat >generic_main <<'JIANG'
import std;
Int extra() { std.read<12>() }
Int main() { extra() }
JIANG
    generic_hot() {
      printf '// unrelated\n' >>main.jiang
      step "$1" "$2" 0
      require_stat_eq "$log" artifact_reference_hit "$3"
      require_stat_eq "$log" artifact_reference_scan 0
      require_stat_eq "$log" artifact_emission_same 1
    }
    cp generic_main main.jiang
    cp generic_lib src/std/std.jiang
    step generic_first 42 2
    generic_hot generic_hot 42 4
    require_stat_eq "$log" artifact_template_hit 1
    require_stat_eq "$log" artifact_instance_hit 1
    for object in "$dir/$mode-generic_first"/*.o; do
      printf broken >"$cache/$(basename "$object")"
      printf '// repair\n' >>main.jiang
      step "generic_repair$index" 42 1
      index=$((index + 1))
    done
    generic_hot generic_repaired 42 4
    sed 's/x + 30/x + 31/' generic_lib >src/std/std.jiang
    step generic_impl 43 1
    require_stat_eq "$log" artifact_parsed_bodies 2
    sed 's/<12>/<13>/' generic_main >main.jiang
    step generic_new 44 2
    require_stat_eq "$log" artifact_template_loaded 1
    generic_hot generic_new_hot 44 4
    sed 's/<12>/<14>/' generic_main >main.jiang
    "$JIANGC" --mode "$mode" --artifact-cache-dir "$cache" --check main.jiang
    step generic_checked 45 2
    generic_hot generic_checked_hot 45 4
    sed 's/{ extra() }/{ 0 }/' generic_main >main.jiang
    step generic_dead 0 1
    generic_hot generic_dead_hot 0 1
    sed 's/x + 30/absent()/' generic_lib >src/std/std.jiang
    reject generic_hidden 0
    sed 's/std.read<12>()/42/;s/{ extra() }/{ 0 }/' generic_main >main.jiang
    step generic_last 0 0
    sed 's/{ extra() }/{ 0 }/' generic_main >main.jiang
    reject generic_restore 0

    # 内层变更使外层的旧检查边失效。撤下私有依赖后，其错误不能继续阻止构建。
    cache="$dir/generic-chain-$mode"
    cp generic_main main.jiang
    sed 's/bump(N)/nested<N>()/' generic_lib >chain
    printf '%s\n' 'Int nested<N: const Int>() { bump(N) }' >>chain
    cp chain src/std/std.jiang
    step chain_first 42 2
    generic_hot chain_hot 42 5
    require_stat_eq "$log" artifact_template_hit 2
    require_stat_eq "$log" artifact_instance_hit 2
    sed 's/x + 30/absent()/;s/bump(N)/N + 32/' chain >src/std/std.jiang
    step chain_removed 44 1
    generic_hot chain_removed_hot 44 4
    sed 's/x + 30/absent()/' chain >src/std/std.jiang
    reject chain_restore 44

    # 按值传递由具体签名补齐清理。形参在两层模板间转发，库中未选中的函数始终有错误。
    cache="$dir/generic-drop-$mode"
    cat >generic_drop <<'JIANG'
public Void finish<T: Movable>(T value) { inner<T>(value) }
Void inner<T: Movable>(T value) {}
public struct Resource: Movable {
    public Int*! drops;
    deinit(self) { unsafe { self.drops$.set(bump()); } }
}
Int bump() { 42 }
Int unused() { missing() }
JIANG
    cat >main.jiang <<'JIANG'
import std;
Void consume(Int&! drops) { std.finish<std.Resource>(std.Resource(drops = unsafe { drops$.mut_ptr() })); }
Int main() { Int drops! = 0; consume(drops$.mut_ref()); drops }
JIANG
    sed '/deinit/d' generic_drop >src/std/std.jiang
    step generic_plain 0 2
    generic_hot generic_plain_hot 0 4
    cp generic_drop src/std/std.jiang
    step generic_drop 42 1
    generic_hot generic_drop_hot 42 6
    sed 's/{ 42 }/{ absent() }/' generic_drop >src/std/std.jiang
    reject generic_drop_bad 42
    sed '/deinit/d;s/{ 42 }/{ absent() }/' generic_drop >src/std/std.jiang
    step generic_no_drop 0 1
    generic_hot generic_no_drop_hot 0 4

    # 只借用或只绑定类型时，不得触发该类型的析构器。
    cache="$dir/generic-borrow-$mode"
    cat >src/std/std.jiang <<'JIANG'
public struct Resource: Movable { public Int v; deinit(self) { missing(); } }
public Int read<T>() { 42 }
public Int borrow<T>(T& v) { 0 }
JIANG
    cat >main.jiang <<'JIANG'
import std;
Int extra(std.Resource& x) { std.borrow<std.Resource>(x) }
Int main() { std.read<std.Resource>() }
JIANG
    step generic_borrow 42 2
    generic_hot generic_borrow_hot 42 2

    # 按实参沿两层模板选择方法。未选中的方法仍可能有错误，切换后只检查新方法及其依赖。
    cache="$dir/generic-dispatch-$mode"
    cat >dispatch <<'JIANG'
public trait HasValue { Int value(self); Int spare(self); }
public struct Data { public Int n; }
public extend Data: HasValue {
    public Int value(self) { self.n }
    public Int spare(self) { absent() }
}
Int helper(Int x) { x + 2 }
@where(T: HasValue)
public Int read<T>(T v) { inner<T>(v) }
@where(T: HasValue)
Int inner<T>(T v) { v.value() }
JIANG
    cat >dispatch_main <<'JIANG'
import std;
Int extra() { std.read<std.Data>(std.Data(n = 42)) }
Int main() { extra() }
JIANG
    cp dispatch src/std/std.jiang
    cp dispatch_main main.jiang
    step dispatch 42 2
    generic_hot dispatch_hot 42 5
    require_stat_eq "$log" artifact_template_hit 2
    require_stat_eq "$log" artifact_instance_hit 3
    sed 's/absent()/another_error()/' dispatch >src/std/std.jiang
    step dispatch_unused 42 0
    sed 's/public Int value(self)/Int value(self)/' dispatch >src/std/std.jiang
    reject dispatch_private 42 private_access
    sed 's/Int value(self);/Bool value(self);/' dispatch >src/std/std.jiang
    reject dispatch_signature 42 function_body_type_mismatch
    sed 's/{ self.n }/{ missing() }/;s/absent()/helper(self.n)/;s/v.value()/v.spare()/' dispatch >switched
    cp switched src/std/std.jiang
    "$JIANGC" --mode "$mode" --artifact-cache-dir "$cache" --check main.jiang
    step dispatch_swap 44 1
    generic_hot dispatch_swap_hot 44 6
    sed 's/{ extra() }/{ 0 }/' dispatch_main >main.jiang
    step dispatch_dead 0 1
    generic_hot dispatch_dead_hot 0 1
    sed 's/x + 2/absent()/' switched >src/std/std.jiang
    reject dispatch_hidden 0
    sed 's/{ extra() }/{ 0 }/;s/std.read<std.Data>(std.Data(n = 42))/0/' dispatch_main >main.jiang
    step dispatch_last 0 0

    # 同一类型、不同模板分别选中两个方法。恢复第一份证明时不能依赖第二份已先完成。
    cache="$dir/generic-pair-$mode"
    sed '/^Int helper/,$d;s/absent()/self.n + 1/' dispatch >src/std/std.jiang
    cat >>src/std/std.jiang <<'JIANG'
@where(T: HasValue)
public Int read<T>(T v) { v.value() }
@where(T: HasValue)
public Int other<T>(T v) { v.spare() }
JIANG
    cat >pair_main <<'JIANG'
import std;
Int first() { std.read<std.Data>(std.Data(n = 30)) }
Int second() { std.other<std.Data>(std.Data(n = 11)) }
Int main() { first() + second() }
JIANG
    cp pair_main main.jiang
    step dispatch_pair 42 2
    generic_hot dispatch_pair_hot 42 7
    sed 's/std.other/std.read/' pair_main >main.jiang
    step dispatch_same 41 2
    generic_hot dispatch_same_hot 41 5
  }
  for mode in debug release; do
    cache="$dir/cache-$mode"
    cp base src/std/std.jiang
    cp main main.jiang
    step first 0 1
    printf '// comment\n' >>main.jiang
    # 检查边已闭合，尚未发射的库实现无需正文。
    step warm 0 0
    require_stat_eq "$log" artifact_parsed_bodies 0
    # extra 不从入口可达，仍要求检查 first 及其私有依赖。无调用的 second 保持未选中。
    sed 's/{ 42 }/{ missing() }/' base >src/std/std.jiang
    reject transitive 0
    sed 's/std.first()/0/' main >main.jiang
    step last_use 0 0
    cp main main.jiang
    reject restore 0
    cp base src/std/std.jiang
    sed 's/Int main() { 0 }/Int main() { extra() }/' main >main.jiang
    step emitted 42 2
    printf '// comment\n' >>main.jiang
    step hot 42 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    require_stat_eq "$log" artifact_emission_same 1
    sed 's/{ 42 }/{ 43 }/' base >src/std/std.jiang
    step implementation 43 1
    sed 's/std.first()/std.second()/' main >main.jiang
    reject choose 43
    # 只装入实际选择的重载。取址也要求检查目标，未调用的用户函数只产生语义依赖。
    cat >src/std/std.jiang <<'JIANG'
public Int select(Int x) { x }
public Int select(Bool x) { absent() }
public Int by_address() { select(42) }
public Int standalone() { 19 }
JIANG
    cat >main.jiang <<'JIANG'
import std;
Int extra() { std.standalone() }
Int main() { RawFn<Int> fn = std.by_address; fn() }
JIANG
    step overload 42 2
    printf '// overload\n' >>main.jiang
    step overload_warm 42 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    sed 's/standalone()/standalone() + 1/' main.jiang >edited
    cp edited main.jiang
    step semantic_only 42 0
    require_stat_eq "$log" artifact_parsed_bodies 3
    require_stat_eq "$log" artifact_body_materialized 3
    sed 's/select(42)/select(false)/' src/std/std.jiang >edited
    cp edited src/std/std.jiang
    reject change_overload 42

    # 按值入库、借用转发给私有函数。检查根与发射根各自复核同一份布局。
    cache="$dir/record-$mode"
    cat >record_lib <<'JIANG'
public struct Box: Copyable { public UInt8 pad; public Int value; }
public Int read(Box b) { helper(b$.ref()) }
Int helper(Box& b) { b.value }
public Int second() { unused() }
JIANG
    cp record_lib src/std/std.jiang
    cat >record_main <<'JIANG'
import std;
Int extra() { std.read(std.Box(pad = 1, value = 21)) }
Int main() { 0 }
JIANG
    cp record_main main.jiang
    step record_first 0 1
    printf '// record\n' >>main.jiang
    step record_unused 0 0
    require_stat_eq "$log" artifact_check_hit 3
    require_stat_eq "$log" artifact_parsed_bodies 0
    sed 's/b.value/not_found()/' record_lib >src/std/std.jiang
    reject record_helper 0
    cp record_lib src/std/std.jiang
    sed 's/{ 0 }/{ extra() }/' record_main >main.jiang
    step record_used 21 2
    printf '// used\n' >>main.jiang
    step record_hot 21 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    require_stat_eq "$log" artifact_body_materialized 3
    sed 's/b.value/b.value + 1/' record_lib >src/std/std.jiang
    step record_edit 22 1
    sed 's/UInt8/UInt64/' record_lib >src/std/std.jiang
    step record_wide 21 2

    # 只装入库中用到的外部声明，两个实际提供者在用户文件中。未发射的调用也必须检查权限。
    cache="$dir/link-$mode"
    cat >link_lib <<'JIANG'
@link_symbol("jiang_plus")
public extern Int amount(Int n);
public Int read(Int n) { amount(n) }
public Int other() { absent() }
JIANG
    cp link_lib src/std/std.jiang
    cat >link_main <<'JIANG'
import std;
@link_symbol("jiang_plus")
Int plus(Int n) { n + 1 }
@link_symbol("jiang_minus")
Int minus(Int n) { n - 1 }
Int extra() { std.read(41) }
Int main() { 0 }
JIANG
    cp link_main main.jiang
    step link_first 0 1
    printf '// edited\n' >>main.jiang
    step link_unused 0 0
    require_stat_eq "$log" artifact_parsed_bodies 0
    sed 's/extern Int/extern [C] Int/' link_lib >src/std/std.jiang
    reject link_permission 0 unsafe_call_requires_unsafe_context
    cp link_lib src/std/std.jiang
    sed 's/{ 0 }/{ extra() }/' link_main >main.jiang
    step link_used 42 2
    printf '// used\n' >>main.jiang
    step link_hot 42 0
    require_stat_eq "$log" artifact_parsed_bodies 1
    require_stat_eq "$log" artifact_body_materialized 2
    sed 's/jiang_plus/jiang_minus/' link_lib >src/std/std.jiang
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" main.jiang >"$dir/check.log" 2>&1
    step link_rebind 40 1
    sed 's/amount(Int n)/amount(Int n, Int m)/;s/amount(n)/amount(n, n)/' link_lib >src/std/std.jiang
    reject link_conflict 40 conflicting_link_symbol

    # 按需装入的链接定义按检查队列首次使用排序。pair 本身尚未发射，仍能改变库对象的成员。
    cache="$dir/lazy-$mode"
    cat >lazy_lib <<'JIANG'
@link_symbol("jiang_lazy_b")
public Int second() { 2 }
@link_symbol("jiang_lazy_a")
public Int first() { 1 }
@link_symbol("jiang_lazy_other")
public Int other() { absent() }
public Int pair() { first() + second() + first() }
JIANG
    cp lazy_lib src/std/std.jiang
    cat >lazy_main <<'JIANG'
import std;
Int extra() { std.pair() }
Int main() { 42 }
JIANG
    cp lazy_main main.jiang
    step lazy_first 42 2
    linked_order 'jiang_lazy_a jiang_lazy_b'
    printf '// warm\n' >>main.jiang
    step lazy_warm 42 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    linked_order 'jiang_lazy_a jiang_lazy_b'
    sed 's/first() + second() + first()/second() + first() + second()/' lazy_lib >src/std/std.jiang
    step lazy_swap 42 1
    linked_order 'jiang_lazy_b jiang_lazy_a'
    printf '// swapped\n' >>main.jiang
    step lazy_swap_warm 42 0
    linked_order 'jiang_lazy_b jiang_lazy_a'
    sed 's/std.pair()/std.first()/' lazy_main >main.jiang
    step lazy_drop 42 1
    linked_order 'jiang_lazy_a'
    sed 's/std.pair()/0/' lazy_main >main.jiang
    step lazy_none 42 0
    linked_order ''
    printf '// empty\n' >>main.jiang
    step lazy_empty 42 0
    linked_order ''
    cp lazy_main main.jiang
    step lazy_back 42 1
    linked_order 'jiang_lazy_b jiang_lazy_a'
    sed 's/{ 42 }/{ extra() }/' lazy_main >main.jiang
    step lazy_use 5 2
    printf '// used\n' >>main.jiang
    step lazy_used 5 0
    require_stat_eq "$log" artifact_parsed_bodies 3
    sed 's/{ 1 }/{ 11 }/' lazy_lib >src/std/std.jiang
    step lazy_edit 24 1
    linked_order 'jiang_lazy_a jiang_lazy_b'
    sed 's/std.pair()/std.other()/' lazy_main >main.jiang
    reject lazy_bad 24

    # 仅嵌套入口调用按需库。即使创建者没有从 main 可达，也要复核库实现的传递依赖。
    cache="$dir/closure-$mode"
    cat >closure <<'JIANG'
import std;
Int apply(Fn<Int, Int> f, Int x) { f(x) }
Int extra() { Int a = 1; apply({ [a] x => std.first() + a + x }, 1) }
Int main() { 0 }
JIANG
    cp closure main.jiang
    sed 's/42/40/' base >src/std/std.jiang
    step closure 0 1
    printf '// closure\n' >>src/std/std.jiang
    step closure_warm 0 0
    require_stat_eq "$log" artifact_check_hit 4
    require_stat_eq "$log" artifact_parsed_bodies 1
    sed 's/{ 42 }/{ missing() }/' base >src/std/std.jiang
    reject closure_hidden 0
    sed 's/42/40/' base >src/std/std.jiang
    sed 's/{ 0 }/{ extra() }/' closure >main.jiang
    step closure_used 42 2
    printf '// live\n' >>src/std/std.jiang
    step closure_used_warm 42 0
    require_stat_eq "$log" artifact_emission_same 1
    sed 's/42/41/' base >src/std/std.jiang
    step closure_edit 43 1
    require_stat_eq "$log" artifact_parsed_bodies 3
    sed 's/{ 42 }/{ missing() }/' base >src/std/std.jiang
    reject closure_live 43

    # 用户函数只在退出时隐式调用库中的析构函数。检查队列仍需遍历它的私有依赖。
    cache="$dir/drop-$mode"
    cat >drop_lib <<'JIANG'
public struct Resource: Movable {
    public Int*! drops;
    deinit(self) { unsafe { self.drops$.set(bump()); } }
}
Int bump() { 42 }
Int ignored() { do_not_check() }
JIANG
    cat >drop_main <<'JIANG'
import std;
Void consume(Int&! count) { std.Resource item = std.Resource(drops = unsafe { count$.mut_ptr() }); }
Int extra() { Int count! = 0; consume(count$.mut_ref()); count }
Int main() { 0 }
JIANG
    cp drop_lib src/std/std.jiang
    cp drop_main main.jiang
    step drop_unused 0 1
    printf '// unused\n' >>main.jiang
    step drop_unused_warm 0 0
    require_stat_eq "$log" artifact_check_hit 2
    require_stat_eq "$log" artifact_parsed_bodies 2
    sed 's/{ 42 }/{ missing() }/' drop_lib >src/std/std.jiang
    reject drop_hidden 0
    cp drop_lib src/std/std.jiang
    sed 's/{ 0 }/{ extra() }/' drop_main >main.jiang
    step drop_used 42 2
    printf '// used\n' >>main.jiang
    step drop_used_warm 42 0
    require_stat_eq "$log" artifact_parsed_bodies 2
    sed 's/{ 42 }/{ 43 }/' drop_lib >src/std/std.jiang
    step drop_edit 43 1
    cp drop_main main.jiang
    step drop_removed 0 1

    # 未调用的异步定义、必须执行的常量和按需库共存。求值需要正文，库对象可以独立命中。
    cache="$dir/mixed-$mode"
    sed 's/42/40/' base >src/std/std.jiang
    cat >mixed <<'JIANG'
import std;
const Int k = inc();
Int inc() { 2 }
async Int dormant() { 7 }
Int unused() { 9 }
Int main() { std.first() + k }
JIANG
    cp mixed main.jiang
    step mixed 42 2
    printf '// check again\n' >>main.jiang
    step mixed_hot 42 0
    require_stat_eq "$log" artifact_check_hit 1
    require_stat_eq "$log" artifact_body_materialized 3
    require_stat_eq "$log" artifact_parsed_bodies 2
    require_stat_eq "$log" artifact_reference_scan 0
    sed 's/{ 2 }/{ 3 }/' mixed >main.jiang
    step mixed_value 43 1
    require_stat_eq "$log" artifact_check_hit 1
    require_stat_eq "$log" artifact_check_evaluated 1
    require_stat_eq "$log" artifact_check_rejected 1
    require_stat_ge "$log" artifact_check_missing 1
    require_stat_eq "$log" artifact_reference_scan 1
    require_stat_eq "$log" artifact_body_materialized 2
    sed 's/42/41/' base >src/std/std.jiang
    step mixed_helper 44 1
    sed 's/std.first() + k/k/' main.jiang >removed
    cp main.jiang added
    cp removed main.jiang
    step mixed_remove 3 1
    cp added main.jiang
    step mixed_add 44 2
    sed 's/{ 9 }/{ std.second() }/' added >main.jiang
    reject mixed_unused 44
    sed 's/{ 7 }/{ missing() }/' added >main.jiang
    reject mixed_async 44
    generic_roots
  done
)

check_package_roots() (
  local dir="$WORK_DIR/package-roots" mode kind input cache log total
  local flags=()
  mkdir -p "$dir/app" "$dir/lib"
  printf '%s\n' '#package { name = "app"; root = "main.jiang"; dependencies { dep = "../lib"; } }' >"$dir/app/package.jiang"
  printf '%s\n' '#package { name = "dep"; type = .lib; root = "lib.jiang"; }' >"$dir/lib/package.jiang"
  printf '%s\n' 'import sub = "sub.jiang";' 'public Int value() { sub.hidden() }' 'public Int bonus() { 2 }' >"$dir/base"
  step() {
    local label="$1" code="$2" exports="$3" emitted="$4" build root object
    for build in cached cold; do
      root="$cache"
      if [ "$build" = cold ]; then root="$dir/$mode-$kind-$label"; fi
      log="$dir/$mode-$kind-$label-$build.log"
      "$JIANGC" --artifact-cache-dir "$root" --artifact-stats "${flags[@]}" \
        -o "$dir/$build" "$input" >"$log" 2>&1
      if [ "$kind" = app ]; then expect_exit "$dir/$build" "$code"; fi
      if [ "$(uname -s)" = Darwin ]; then
        nm -gU "$dir/$build"
      else
        nm -g --defined-only "$dir/$build"
      fi | awk '/\.jiang\.f/ {print $NF}' | LC_ALL=C sort >"$dir/$build.symbols"
    done
    cmp "$dir/cached.symbols" "$dir/cold.symbols"
    [ "$(awk 'END {print NR}' "$dir/cold.symbols")" = "$exports" ] || fail "unexpected exports for $label"
    for object in "$root"/*.o; do cmp "$object" "$cache/${object##*/}"; done
    log="$dir/$mode-$kind-$label-cached.log"
    require_stat_eq "$log" artifact_emitted_units "$emitted"
    require_stat_eq "$log" artifact_reused_units "$((total - emitted))"
    require_stat_eq "$log" artifact_prediction_mismatch 0
  }
  for mode in debug release; do
    for kind in app lib; do
      flags=(--mode "$mode")
      total=3
      if [ "$kind" = lib ]; then flags+=(--emit-dylib); total=2; fi
      input="$dir/$kind"
      cache="$dir/cache-$mode-$kind"
      cp "$dir/base" "$dir/lib/lib.jiang"
      printf '%s\n' 'public Int hidden() { 40 } public Int extra() { 1 }' >"$dir/lib/sub.jiang"
      printf '%s\n' 'import dep; Int main() { dep.value() }' >"$dir/app/main.jiang"
      step first 40 2 "$total"
      printf '// comment\n' >>"$dir/lib/lib.jiang"
      step warm 40 2 0
      require_stat_eq "$log" artifact_parsed_bodies "$total"
      require_stat_eq "$log" artifact_body_materialized 0
      require_stat_eq "$log" artifact_emission_same 1
      require_stat_eq "$log" artifact_link_count 0
      if [ "$kind" = app ]; then
        # 首次调用一个独立库已经提供的实现，只有调用方需要重建。
        printf '%s\n' 'import dep; Int main() { dep.value() + dep.bonus() }' >"$dir/app/main.jiang"
        step first_call 42 2 1
        require_stat_eq "$log" artifact_parsed_bodies 4
        printf '%s\n' 'import dep; Int main() { dep.value() }' >"$dir/app/main.jiang"
        step last_call 40 2 1
        # 只改清单，名字和实现都未改变。库根的可见性改变，入口的跨包引用也必须重发射。
        cp "$dir/lib/package.jiang" "$dir/manifest"
        sed 's/\.lib/.bin/' "$dir/manifest" >"$dir/lib/package.jiang"
        step internal 40 0 2
        require_stat_eq "$log" artifact_parsed_sources 0
        require_stat_eq "$log" artifact_module_writes 0
        cp "$dir/manifest" "$dir/lib/package.jiang"
        step standalone 40 2 2
        require_stat_eq "$log" artifact_parsed_sources 0
        require_stat_eq "$log" artifact_object_miss 0
      fi
      # 可达成员不变，隐藏函数改为公开。提供方及其调用方都要发射。
      printf 'public alias promoted = sub.hidden;\n' >>"$dir/lib/lib.jiang"
      step promote 40 3 2
      printf 'public alias again = sub.hidden;\n' >>"$dir/lib/lib.jiang"
      step repeat 40 3 0
      require_stat_eq "$log" artifact_link_count 0
      # 增删此前未调用的公开根，只影响定义所在文件。
      cp "$dir/lib/lib.jiang" "$dir/exposed"
      printf 'public alias other = sub.extra;\n' >>"$dir/lib/lib.jiang"
      step add 40 4 1
      cp "$dir/exposed" "$dir/lib/lib.jiang"
      step remove 40 3 1
      cp "$dir/base" "$dir/lib/lib.jiang"
      step hide 40 2 2
      printf '%s\n' 'public Int hidden() { 41 } public Int extra() { 1 }' >"$dir/lib/sub.jiang"
      step edit 41 2 1
      require_stat_eq "$log" artifact_parsed_bodies "$total"
    done
  done
  printf 'PASS package roots, first call, re-exports and linkage visibility\n'
)

check_build_context_lookup() {
  local fixture="$WORK_DIR/context-lookup"
  local cache="$WORK_DIR/context-lookup-cache"
  local output="$WORK_DIR/context-lookup-output"
  local lookup
  mkdir -p "$fixture"
  printf '%s\n' \
    '#doc(module)' '    目标索引回归的配置，版本变化属于构建输入。' '#end' \
    '#package { name = "unused_package_metadata_probe"; root = "main.jiang"; version = "1";' \
    '}' >"$fixture/package.jiang"
  printf '%s\n' \
    '#doc(module)' '    通过普通导入把配置版本用于运行结果。' '#end' \
    'import "package.jiang";' \
    'public const UInt8[]& version = package.info.version;' \
    'Int main() { version.length - 1 }' >"$fixture/main.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/lookup-cold.log" "$output" "$fixture"
  expect_exit "$output" 0
  if grep -aFq 'unused_package_metadata_probe' "$output"; then
    fail "compile-time package metadata leaked into the executable"
  fi
  lookup="$(find "$cache" -type f -name '*.jiangbuild' -print | head -n 1)"
  [ -n "$lookup" ] || fail "build context lookup was not published"
  printf 'broken' >"$lookup"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/lookup-recover.log" "$output" "$fixture"
  require_stat_eq "$WORK_DIR/lookup-recover.log" artifact_manifest_found 0
  require_stat_eq "$WORK_DIR/lookup-recover.log" artifact_reference_hit 0
  require_stat_ge "$WORK_DIR/lookup-recover.log" artifact_reference_scan 1
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/lookup-hot.log" "$output" "$fixture"
  require_stat_eq "$WORK_DIR/lookup-hot.log" artifact_parsed_sources 0
  if [ "$(uname -s)" = Darwin ]; then
    require_stat_eq "$WORK_DIR/lookup-hot.log" artifact_output_hit 1
  else
    require_stat_ge "$WORK_DIR/lookup-hot.log" artifact_reference_hit 1
  fi
  rm "$lookup"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/lookup-missing.log" "$output" "$fixture"
  [ -f "$lookup" ] || fail "missing build context lookup was not restored"
  perl -0pi -e 's/version = "1"/version = "20"/' "$fixture/package.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/lookup-version.log" "$output" "$fixture"
  require_stat_eq "$WORK_DIR/lookup-version.log" artifact_output_hit 0
  expect_exit "$output" 1
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/lookup-version-hot.log" "$output" "$fixture"
  require_stat_eq "$WORK_DIR/lookup-version-hot.log" artifact_parsed_sources 0
  expect_exit "$output" 1
}

check_hidden_caller_coverage() {
  local fixture="$WORK_DIR/hidden-caller-coverage"
  local cache="$WORK_DIR/hidden-caller-cache"
  local output="$WORK_DIR/hidden-caller"
  mkdir -p "$fixture"
  printf '%s\n' \
    '#doc(module)' '    声明缓存回归的包入口。' '#end' \
    '#package { name = "hidden_caller_coverage"; root = "main.jiang"; }' >"$fixture/package.jiang"
  printf '%s\n' \
    'import api = "./api.jiang";' \
    'Int main() { api.value() }' >"$fixture/main.jiang"
  printf '%s\n' 'public Int value() { 7 }' >"$fixture/api.jiang"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/hidden-caller-cold.log" \
    "$output" "$fixture"
  expect_exit "$output" 7

  printf '%s\n' 'public Int value() { 8 }' >"$fixture/api.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/hidden-caller-hot.log" \
    "$output" "$fixture"
  # 入口只读取调用签名。实现变化时，仍要从命中的入口重放引用并更新库对象。
  local log="$WORK_DIR/hidden-caller-hot.log" object
  require_stat_eq "$log" artifact_parsed_sources 1
  require_stat_eq "$log" artifact_restored_sources 1
  require_stat_eq "$log" artifact_parsed_bodies 1
  require_stat_eq "$log" artifact_emitted_units 1
  require_stat_eq "$log" artifact_reused_units 1
  require_stat_eq "$log" artifact_object_miss 1
  require_stat_eq "$log" artifact_object_hit 1
  require_stat_eq "$log" artifact_link_count 1
  expect_exit "$output" 8
  compile_executable "$JIANGC" "$WORK_DIR/hidden-clean" "$WORK_DIR/hidden-clean.log" \
    "$WORK_DIR/hidden-clean-app" "$fixture"
  expect_exit "$WORK_DIR/hidden-clean-app" 8
  for object in "$WORK_DIR/hidden-clean"/*.o; do cmp "$object" "$cache/${object##*/}"; done
}

# 从接口读取到实现签名时，函数值和构造调用必须按需恢复 body，不能当成 extern。
check_cached_callable_values() {
  local fixture="$WORK_DIR/callable-values"
  local cache="$WORK_DIR/callable-values-cache"
  local output="$WORK_DIR/callable-values-app"
  mkdir -p "$fixture"
  cat >"$fixture/dep.jiang" <<'JIANG'
public Int first() { return 1; }
public Int second() { return 2; }
public struct Number {
    public Int value;
    public init(self, Int value) { self.value = value; }
}
JIANG
  printf '%s\n' 'alias dep = import "./dep.jiang";' \
    'Int main() { return dep.first(); }' >"$fixture/main.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/callable-cold.log" "$output" "$fixture/main.jiang"
  expect_exit "$output" 1
  printf '%s\n' 'alias dep = import "./dep.jiang";' \
    'Int main() { RawFn<Int> callback = dep.second; return callback(); }' >"$fixture/main.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/callable-changed.log" "$output" "$fixture/main.jiang"
  require_stat_ge "$WORK_DIR/callable-changed.log" artifact_interface_hit 1
  expect_exit "$output" 2
  printf '%s\n' 'alias dep = import "./dep.jiang";' \
    'Int main() { RawFn<Int> callback = dep.second; return callback() + dep.Number(3).value; }' \
    >"$fixture/main.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/callable-init.log" "$output" "$fixture/main.jiang"
  require_stat_ge "$WORK_DIR/callable-init.log" artifact_interface_hit 1
  expect_exit "$output" 5
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/callable-hot.log" "$output" "$fixture/main.jiang"
  require_stat_eq "$WORK_DIR/callable-hot.log" artifact_emitted_units 0
  expect_exit "$output" 5
}

check_metadata_only_change() {
  local fixture="$WORK_DIR/metadata-fixture"
  local input="$fixture/package/run/source_dependency_app"
  local dependency="$fixture/package/check/source_dependency_util/util.jiang"
  local cache="$WORK_DIR/metadata-cache"
  mkdir -p "$fixture"
  cp -R "$ROOT_DIR/test/lang/package" "$fixture/package"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/metadata-cold.log" \
    "$WORK_DIR/metadata-cold" "$input"
  touch -m -t 203001010000.00 "$dependency"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/metadata-hot.log" \
    "$WORK_DIR/metadata-hot" "$input"
  require_stat_eq "$WORK_DIR/metadata-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/metadata-hot.log" artifact_emitted_units 0
  expect_exit "$WORK_DIR/metadata-hot" 52
}

check_check_then_codegen() {
  local input="$ROOT_DIR/test/lang/package/run/source_dependency_app"
  local cache="$WORK_DIR/check-codegen-cache"

  check_only "$cache" "$WORK_DIR/check-cold.log" "$input"
  if [ -d "$cache" ]; then
    [ -z "$(find "$cache" -type f \( -name '*.o' -o -name '*.jiangbuild' \) -print -quit)" ] \
      || fail "--check published native objects or a build manifest"
  fi

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/check-codegen.log" \
    "$WORK_DIR/check-codegen" "$input"
  require_stat_ge "$WORK_DIR/check-codegen.log" artifact_emitted_units 1
  require_stat_ge "$WORK_DIR/check-codegen.log" artifact_object_miss 1
  require_stat_eq "$WORK_DIR/check-codegen.log" artifact_link_count 1
  require_stat_eq "$WORK_DIR/check-codegen.log" artifact_output_hit 0
  check_only "$cache" "$WORK_DIR/check-after-codegen.log" "$input"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/check-codegen-hot.log" \
    "$WORK_DIR/check-codegen-hot" "$input"
  require_stat_eq "$WORK_DIR/check-codegen-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/check-codegen-hot.log" artifact_emitted_units 0
  require_stat_eq "$WORK_DIR/check-codegen-hot.log" artifact_link_count 1
  expect_exit "$WORK_DIR/check-codegen-hot" 52
}

write_import_graph_fixture() {
  local fixture="$1"
  mkdir -p "$fixture"
  printf '%s\n' \
    '#doc(module)' '    声明缓存回归的包入口。' '#end' \
    '#package { name = "import_graph"; root = "main.jiang"; }' >"$fixture/package.jiang"
  printf '%s\n' \
    'import api = "./api.jiang";' \
    'Int main() { api.value() - 7 }' >"$fixture/main.jiang"
  printf '%s\n' 'public Int value() { 7 }' >"$fixture/api.jiang"
}

check_import_graph_changes() {
  local fixture="$WORK_DIR/import-graph"
  local cache="$WORK_DIR/import-graph-cache"
  write_import_graph_fixture "$fixture"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/import-cold.log" \
    "$WORK_DIR/import-cold" "$fixture"

  printf '%s\n' \
    'import extra = "./extra.jiang";' \
    'public Int value() { extra.value() }' >"$fixture/api.jiang"
  printf '%s\n' 'public Int value() { 7 }' >"$fixture/extra.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/import-add.log" \
    "$WORK_DIR/import-add" "$fixture"

  printf '%s\n' \
    'import api = "./api.jiang";' \
    'public Int value() { 7 }' >"$fixture/extra.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/import-cycle.log" \
    "$WORK_DIR/import-cycle" "$fixture"

  printf '%s\n' 'public Int value() { 7 }' >"$fixture/api.jiang"
  rm -f "$fixture/extra.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/import-delete.log" \
    "$WORK_DIR/import-delete" "$fixture"

  mv "$fixture/api.jiang" "$fixture/renamed.jiang"
  perl -0pi -e 's/api[.]jiang/renamed.jiang/' "$fixture/main.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/import-rename.log" \
    "$WORK_DIR/import-rename" "$fixture"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/import-hot.log" \
    "$WORK_DIR/import-hot" "$fixture"
  require_stat_eq "$WORK_DIR/import-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/import-hot.log" artifact_emitted_units 0
  expect_exit "$WORK_DIR/import-hot" 0
}

check_diagnostic_equivalence() {
  local fixture="$WORK_DIR/diagnostic-equivalence"
  local cached="$WORK_DIR/diagnostic-cache"
  local clean="$WORK_DIR/diagnostic-clean-cache"
  write_import_graph_fixture "$fixture"
  compile_executable "$JIANGC" "$cached" "$WORK_DIR/diagnostic-seed.log" \
    "$WORK_DIR/diagnostic-seed" "$fixture"
  printf '%s\n' 'public Int value( {' >"$fixture/api.jiang"

  if "$JIANGC" --artifact-cache-dir "$cached" --check "$fixture" \
    >"$WORK_DIR/diagnostic-cached.log" 2>&1; then
    fail "cached invalid source unexpectedly compiled"
  fi
  if "$JIANGC" --artifact-cache-dir "$clean" --check "$fixture" \
    >"$WORK_DIR/diagnostic-clean.log" 2>&1; then
    fail "clean invalid source unexpectedly compiled"
  fi
  cmp "$WORK_DIR/diagnostic-clean.log" "$WORK_DIR/diagnostic-cached.log"
}

check_corrupt_cache_recovery() {
  local input="$ROOT_DIR/test/lang/package/run/source_dependency_app"
  local cache="$WORK_DIR/recovery-cache"
  local object_file
  local interface_file
  local build_file

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/recovery-cold.log" \
    "$WORK_DIR/recovery-cold" "$input"
  object_file="$(find "$cache" -type f -name '*.o' -print -quit)"
  [ -n "$object_file" ] || fail "no cached object found"
  # 模拟进程在写完临时 object、尚未原子替换时退出。孤立临时文件不能
  # 影响最后一次成功的 object/record。
  cp "$object_file" "$object_file.object.tmp.interrupted"
  : >"$object_file"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/truncated-object.log" \
    "$WORK_DIR/truncated-object" "$input"
  require_stat_ge "$WORK_DIR/truncated-object.log" artifact_object_stale 1
  require_stat_ge "$WORK_DIR/truncated-object.log" artifact_emitted_units 1
  expect_exit "$WORK_DIR/truncated-object" 52
  rm -f "$object_file.object.tmp.interrupted"

  # 语义记录按源文件定位，和对象不共用文件名。仅链接时不读取语义记录。
  interface_file="$(find "$cache" -type f -name '*.jiangmodule' -print -quit)"
  [ -s "$interface_file" ] || fail "no module record found"
  # 模拟旧扩展名和中断写入。两者都不能被当作当前的成功记录。
  local interrupted
  interrupted="$(mktemp -d "$cache/.jiang.XXXXXXXX")"
  cp "$interface_file" "$interrupted/semantic"
  mv "$interface_file" "${interface_file%.jiangmodule}.sema"
  check_only "$cache" "$WORK_DIR/legacy-module.log" "$input"
  require_stat_eq "$WORK_DIR/legacy-module.log" artifact_module_writes 1
  cmp "$interface_file" "$interrupted/semantic"
  mv "$interrupted" "$WORK_DIR/interrupted"
  printf 'broken-interface\n' >"$interface_file"
  if [ "$(uname -s)" = Darwin ]; then
    compile_executable "$JIANGC" "$cache" "$WORK_DIR/corrupt-interface.log" \
      "$WORK_DIR/corrupt-interface" "$input"
    require_stat_eq "$WORK_DIR/corrupt-interface.log" artifact_object_miss 0
    require_stat_eq "$WORK_DIR/corrupt-interface.log" artifact_emitted_units 0
    expect_exit "$WORK_DIR/corrupt-interface" 52
  fi
  check_only "$cache" "$WORK_DIR/module-repair.log" "$input"
  require_stat_eq "$WORK_DIR/module-repair.log" artifact_module_writes 1
  cmp "$interface_file" "$WORK_DIR/interrupted/semantic"

  # 错放的完整记录也必须重新生成。先前的成功清单仍能独立使用。
  build_file="$(find "$cache" -type f -name '*.jiangbuild')"
  [ -s "$build_file" ] || fail "no build state found"
  cp "$build_file" "$interface_file"
  check_only "$cache" "$WORK_DIR/module-mismatch.log" "$input"
  require_stat_eq "$WORK_DIR/module-mismatch.log" artifact_module_writes 1
  cmp "$interface_file" "$WORK_DIR/interrupted/semantic"
  if [ "$(uname -s)" = Darwin ]; then
    compile_executable "$JIANGC" "$cache" "$WORK_DIR/module-relink.log" \
      "$WORK_DIR/module-relink" "$input"
    require_stat_eq "$WORK_DIR/module-relink.log" artifact_object_miss 0
    require_stat_eq "$WORK_DIR/module-relink.log" artifact_emitted_units 0
    expect_exit "$WORK_DIR/module-relink" 52
  fi

  : >"$build_file"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/truncated-manifest.log" \
    "$WORK_DIR/truncated-manifest" "$input"
  require_stat_ge "$WORK_DIR/truncated-manifest.log" artifact_emitted_units 1
  expect_exit "$WORK_DIR/truncated-manifest" 52

  [ -s "$build_file" ] || fail "build state was not republished"
  mv "$build_file" "${build_file%.jiangbuild}.build"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/missing-manifest.log" \
    "$WORK_DIR/missing-manifest" "$input"
  require_stat_eq "$WORK_DIR/missing-manifest.log" artifact_manifest_found 0
  require_stat_ge "$WORK_DIR/missing-manifest.log" artifact_emitted_units 1
  [ -s "$build_file" ] || fail "missing new manifest after legacy cache recovery"
  expect_exit "$WORK_DIR/missing-manifest" 52
  require_no_temporary_files "$cache"
}

check_compiler_build_invalidation() {
  local compiler="$WORK_DIR/jiangc-build-id"
  local cache="$WORK_DIR/compiler-build-cache"
  local input="$ROOT_DIR/test/lang/package/run/source_dependency_app"
  cp "$JIANGC" "$compiler"
  chmod +x "$compiler"
  # 编译器身份取自可执行文件的内容。测试仅修改临时副本，路径和修改时间保持不变。
  local prior="$WORK_DIR/compiler-before" modules
  cp -p "$compiler" "$prior"

  compile_executable "$compiler" "$cache" "$WORK_DIR/compiler-a.log" \
    "$WORK_DIR/compiler-a" "$input"
  compile_executable "$compiler" "$cache" "$WORK_DIR/compiler-a-hot.log" \
    "$WORK_DIR/compiler-a-hot" "$input"
  require_stat_eq "$WORK_DIR/compiler-a-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/compiler-a-hot.log" artifact_emitted_units 0

  modules="$(find "$cache" -name '*.jiangmodule' | wc -l | tr -d ' ')"
  [ "$modules" -gt 0 ] || fail "compiler build did not save file interfaces"
  if [ "$(uname -s)" = Darwin ]; then
    codesign --force --sign - --identifier jiang.artifact.smoke "$compiler"
  else
    printf 'artifact-smoke-build-b' >>"$compiler"
  fi
  touch -r "$prior" "$compiler"
  if cmp -s "$prior" "$compiler"; then fail "compiler identity did not change"; fi
  compile_executable "$compiler" "$cache" "$WORK_DIR/compiler-b.log" \
    "$WORK_DIR/compiler-b" "$input"
  require_stat_ge "$WORK_DIR/compiler-b.log" artifact_object_miss 1
  require_stat_ge "$WORK_DIR/compiler-b.log" artifact_emitted_units 1
  require_stat_eq "$WORK_DIR/compiler-b.log" artifact_restored_sources 0
  require_stat_eq "$WORK_DIR/compiler-b.log" artifact_parsed_sources "$modules"
  [ "$(find "$cache" -name '*.jiangmodule' | wc -l | tr -d ' ')" -eq "$((2 * modules))" ] \
    || fail "compiler build identities shared file interfaces"
  expect_exit "$WORK_DIR/compiler-b" 52
}

check_emit_object_contract_and_target() {
  local source="$WORK_DIR/object-contract.jiang"
  local cache="$WORK_DIR/object-cache"
  local cold="$WORK_DIR/object-cold.o"
  local hot="$WORK_DIR/object-hot.o"
  local wasm="$WORK_DIR/object-wasm.o"
  write_object_fixture "$source"

  compile_object "$cache" "$WORK_DIR/object-cold.log" "$cold" "$source"
  compile_object "$cache" "$WORK_DIR/object-hot.log" "$hot" "$source"
  cmp "$cold" "$hot"
  normalized_symbols "$cold" "$WORK_DIR/object-cold.symbols"
  normalized_symbols "$hot" "$WORK_DIR/object-hot.symbols"
  cmp "$WORK_DIR/object-cold.symbols" "$WORK_DIR/object-hot.symbols"
  "$CC_BIN" "$hot" -o "$WORK_DIR/object-hot-bin"
  expect_exit "$WORK_DIR/object-hot-bin" 0

  compile_object "$cache" "$WORK_DIR/object-wasm.log" "$wasm" "$source" \
    --target wasm32-unknown-unknown --no-link-libc
  compile_object "$cache" "$WORK_DIR/object-wasm-hot.log" "$WORK_DIR/object-wasm-hot.o" "$source" \
    --target wasm32-unknown-unknown --no-link-libc
}

check_cross_package_const_generic() {
  local input="$ROOT_DIR/test/lang/package/run/source_const_generic_app"
  local cache="$WORK_DIR/const-generic-cache"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/const-generic-cold.log" \
    "$WORK_DIR/const-generic-cold" "$input"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/const-generic-hot.log" \
    "$WORK_DIR/const-generic-hot" "$input"
  require_stat_eq "$WORK_DIR/const-generic-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/const-generic-hot.log" artifact_emitted_units 0
  require_stat_ge "$WORK_DIR/const-generic-hot.log" artifact_object_hit 1
  expect_exit "$WORK_DIR/const-generic-cold" 0
  expect_exit "$WORK_DIR/const-generic-hot" 0
}

check_shared_generic_callers() {
  check_shared_mode debug
  check_shared_mode release
}

check_shared_mode() (
  local mode="$1" WORK_DIR="$WORK_DIR/shared-$1"
  local fixture="$WORK_DIR/shared-generic-callers"
  local cache="$WORK_DIR/shared-generic-cache"
  mkdir -p "$fixture"
  printf '%s\n' \
    '#doc(module)' '    声明缓存回归的包入口。' '#end' \
    '#package { name = "shared_generic_callers"; root = "main.jiang"; }' >"$fixture/package.jiang"
  printf '%s\n' \
    'public T identity<T>(T value) {' \
    '    value' \
    '}' \
    '' \
    'public T second<T>(T value) {' \
    '    value' \
    '}' \
    '' \
    'Int hidden() {' \
    '    1' \
    '}' >"$fixture/common.jiang"
  printf '%s\n' \
    'import common = "./common.jiang";' \
    '' \
    'public Int left() {' \
    '    common.identity<Int>(2)' \
    '}' >"$fixture/left.jiang"
  printf '%s\n' \
    'import common = "./common.jiang";' \
    '' \
    'public Int right() {' \
    '    common.identity<Int>(4)' \
    '}' >"$fixture/right.jiang"
  printf '%s\n' \
    'import left = "./left.jiang";' \
    'import right = "./right.jiang";' \
    '' \
    'Int main() {' \
    '    left.left() + right.right() - 6' \
    '}' >"$fixture/main.jiang"

  # 实例随定义文件发射。用本轮空缓存的对象名单排除历史文件，再核对真实提供方和调用方。
  local shared provider object
  work() {
    local log="$WORK_DIR/shared-generic-$1.log"
    require_stat_eq "$log" artifact_parsed_bodies "$2"
    require_stat_eq "$log" artifact_template_loaded "$3"
    # 公开调用者也能只复核检查，按实际到达的调用者和模板分别计数。
    require_stat_eq "$log" artifact_body_materialized "$4"
  }
  step() {
    local label="$1" units="$2" emitted="$3" definitions="$4" readers="$5" misses="$6" expected="${7:-0}"
    local log="$WORK_DIR/shared-generic-$label.log" output="$WORK_DIR/shared-generic-$label"
    local clean="$WORK_DIR/clean-$label" object
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture" "$mode"
    expect_exit "$output" "$expected"
    require_stat_eq "$log" artifact_emitted_units "$emitted"
    require_stat_eq "$log" artifact_reused_units "$((units - emitted))"
    require_stat_eq "$log" artifact_object_miss "$misses"
    require_stat_eq "$log" artifact_object_hit "$((units - misses))"
    require_stat_eq "$log" artifact_prediction_mismatch 0
    compile_executable "$JIANGC" "$clean" "$clean.log" "$clean-app" "$fixture" "$mode"
    expect_exit "$clean-app" "$expected"
    require_stat_eq "$clean.log" artifact_emitted_units "$units"
    : >"$clean.symbols"
    for object in "$clean"/*.o; do
      cmp "$object" "$cache/${object##*/}"
      nm -g "$object" | awk 'NF >= 2 && $NF ~ /^_?[.]jiang[.]f/ { print $(NF-1), $NF }' >>"$clean.symbols"
    done
    awk '$1 == "T" {print $2}' "$clean.symbols" | LC_ALL=C sort >"$clean.defs"
    nm "$output" | awk 'NF >= 2 && $(NF-1) ~ /^[tT]$/ && $NF ~ /^_?[.]jiang[.]f/ { print $NF }' \
      | LC_ALL=C sort >"$clean.linked"
    cmp "$clean.defs" "$clean.linked"
    [ "$(wc -l <"$clean.defs")" -eq "$definitions" ] || fail "wrong definition count in $label"
    [ -z "$(uniq -d "$clean.defs")" ] || fail "duplicate provider in $label"
    if [ "$label" = cold ]; then
      shared="$(awk '$1 == "U" {print $2}' "$clean.symbols" | sort | uniq -d)"
    fi
    [ "$(grep -Fxc "T $shared" "$clean.symbols")" = 1 ] || fail "missing shared instance in $label"
    [ "$(grep -Fxc "U $shared" "$clean.symbols")" = "$readers" ] || fail "wrong caller count in $label"
  }
  step cold 4 4 4 2 4
  for object in "$WORK_DIR/clean-cold"/*.o; do
    if nm -g "$object" | awk -v sym="$shared" '$NF == sym && $(NF-1) == "T" {found=1} END {exit !found}'; then
      provider="$cache/${object##*/}"
    fi
  done
  [ -s "$provider" ] || fail "no cached template provider"
  perl -0pi -e 's/Int hidden\(\) \{\n    1\n\}/Int hidden() {\n    2\n}/' \
    "$fixture/common.jiang"
  step private 4 0 4 2 0
  work private 3 1 3
  require_stat_eq "$WORK_DIR/shared-generic-private.log" artifact_reference_scan 0
  printf '\n// retry\n' >>"$fixture/main.jiang"
  step repeat 4 0 4 2 0
  work repeat 2 1 3

  # 调用方可以在提供方缺失时继续复用。只重建一次模板，保留两处调用。
  : >"$provider"
  printf '\n// repair\n' >>"$fixture/main.jiang"
  step repair 4 1 4 2 1
  work repair 2 1 3

  perl -0pi -e \
    's/common\.identity<Int>\(4\)/common.identity<Int>(4) + common.second<Int>(1) - 1/' \
    "$fixture/right.jiang"
  step add 4 2 5 2 2
  work add 2 2 3

  perl -0pi -e \
    's/common\.identity<Int>\(4\) \+ common\.second<Int>\(1\) - 1/common.identity<Int>(4)/' \
    "$fixture/right.jiang"
  step remove 4 2 4 2 0
  work remove 2 1 2
  cmp "$WORK_DIR/clean-cold.defs" "$WORK_DIR/clean-remove.defs"

  printf '%s\n' \
    'public T identity<T>(T value) {' \
    '    T result = value;' \
    '    result' \
    '}' \
    '' \
    'public T second<T>(T value) {' \
    '    value' \
    '}' \
    '' \
    'Int hidden() {' \
    '    2' \
    '}' >"$fixture/common.jiang"
  # 语义记录先更新，旧发射证明仍须因模板正文变化而失效。
  "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" --artifact-stats "$fixture" \
    >"$WORK_DIR/shared-check.log" 2>&1
  step template 4 1 4 2 1
  work template 3 1 3
  require_stat_eq "$WORK_DIR/shared-generic-template.log" artifact_reference_scan 1

  printf '%s\n' \
    'import left = "./left.jiang";' \
    '' \
    'Int main() {' \
    '    left.left() - 2' \
    '}' >"$fixture/main.jiang"
  step unreachable 3 1 3 1 1
  work unreachable 1 1 2

  # 同一模板的不同函数指针类型不能合并。另一个模板的两种实参却可以共享同一实现。
  printf '%s\n' 'import common = "./common.jiang";' \
    'public Int left() { if common.identity<Bool>(true) { common.identity<Int>(2) } else { 0 } }' \
    >"$fixture/left.jiang"
  step types 3 2 4 1 2
  work types 1 1 1
  printf '\n// both types\n' >>"$fixture/main.jiang"
  step types_repeat 3 0 4 1 0
  work types_repeat 1 1 2
  printf '%s\n' 'public Int unused<T>(Int value) { value }' >>"$fixture/common.jiang"
  printf '%s\n' 'import common = "./common.jiang";' \
    'public Int left() { common.identity<Int>(2) + common.unused<Int>(1) - common.unused<Bool>(1) }' \
    >"$fixture/left.jiang"
  step merge 3 2 4 1 2
  printf '\n// same signature\n' >>"$fixture/main.jiang"
  step merge_repeat 3 0 4 1 0
  work merge_repeat 1 2 3

  # 改指的调用方损坏时，提供方仍从对象复用。重建调用方不能创建第二份实例。
  for object in "$WORK_DIR/clean-merge"/*.o; do
    if nm -g "$object" | awk -v sym="$shared" '$NF == sym && $(NF-1) == "U" {found=1} END {exit !found}'; then
      : >"$cache/${object##*/}"
    fi
  done
  printf '\n// repair caller\n' >>"$fixture/main.jiang"
  step merged_repair 3 1 4 1 1
  perl -0pi -e 's/unused<Int>\(1\) - common.unused<Bool>/unused<Bool>(1) - common.unused<Int>/' "$fixture/left.jiang"
  step reorder 3 2 4 1 2
  printf '\n// new representative\n' >>"$fixture/main.jiang"
  step reorder_repeat 3 0 4 1 0
  work reorder_repeat 1 2 3
  if cmp -s "$WORK_DIR/clean-merge.defs" "$WORK_DIR/clean-reorder.defs"; then
    fail "first instance did not change after reordering"
  fi

  # 模板签名、实例实参和两处调用均不变，先单独检查再构建，结果必须采用新的实现。
  printf '%s\n' 'public Int offset<T>(T value) { 40 }' >>"$fixture/common.jiang"
  printf '%s\n' 'import common = "./common.jiang";' \
    'public Int left() { common.identity<Int>(2) + common.offset<Int>(3) }' >"$fixture/left.jiang"
  step offset 3 2 4 1 2 40
  perl -0pi -e 's/\{ 40 \}/\{ 41 \}/' "$fixture/common.jiang"
  "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$fixture"
  step changed 3 1 4 1 1 41
  work changed 2 2 3
  perl -0pi -e 's/\{ 41 \}/\{ false \}/' "$fixture/common.jiang"
  local kind root
  for kind in cached clean; do
    root="$cache"
    if [ "$kind" = clean ]; then root="$WORK_DIR/invalid-cache"; fi
    if "$JIANGC" --mode "$mode" --artifact-cache-dir "$root" -o "$WORK_DIR/shared-generic-changed" "$fixture" \
        >"$WORK_DIR/$kind.err" 2>&1; then
      fail "accepted invalid template in $kind build"
    fi
    expect_exit "$WORK_DIR/shared-generic-changed" 41
  done
  grep -q 'common.jiang:' "$WORK_DIR/cached.err"
  cmp "$WORK_DIR/cached.err" "$WORK_DIR/clean.err"
  printf 'PASS %s shared instances, provider repair, distinct signatures and reordered calls\n' "$mode"
)

# 同一函数指针类型下，模板的有效替换项决定能否共享。重放时必须逐层绑定具体实参。
check_forwarded_instances() (
  local mode dir cache units
  order() {
    printf '%s\n' 'import item = "./item.jiang";' 'import right = "./right.jiang";' \
      "Int main() { $1 }" >"$dir/main.jiang"
  }
  choose() {
    printf '%s\n' 'import lib = "./lib.jiang";' 'import item = "./item.jiang";' \
      "Int main() { lib.forward<$1>() + item.other() - lib.forward<$2>() }" >"$dir/main.jiang"
  }
  step() {
    local log="$dir/$1.log" cold="$dir/cold-$1" object
    compile_executable "$JIANGC" "$cache" "$log" "$dir/app" "$dir/main.jiang" "$mode"
    expect_exit "$dir/app" "$2"
    require_stat_eq "$log" artifact_prediction_mismatch 0
    require_stat_eq "$log" artifact_emitted_units "$3"
    if [ "$#" -gt 3 ]; then
      require_stat_eq "$log" artifact_reference_hit "$4"
      require_stat_eq "$log" artifact_reference_scan 0
    fi
    compile_executable "$JIANGC" "$cold" "$cold.log" "$dir/clean" "$dir/main.jiang" "$mode"
    expect_exit "$dir/clean" "$2"
    require_stat_eq "$cold.log" artifact_emitted_units "$units"
    require_stat_eq "$log" artifact_reused_units "$((units - $3))"
    for object in "$cold"/*.o; do cmp "$object" "$cache/${object##*/}"; done
  }
  reject() {
    local phase store kind args
    for phase in check build; do
      args=(--check)
      if [ "$phase" = build ]; then args=(-o "$dir/app"); fi
      for kind in hot cold; do
        store="$cache"
        if [ "$kind" = cold ]; then store="$dir/$1-$phase"; fi
        if "$JIANGC" --mode "$mode" --artifact-cache-dir "$store" "${args[@]}" "$dir/main.jiang" \
            >"$dir/$kind.err" 2>&1; then fail "accepted $1"; fi
        grep -q "$2" "$dir/$kind.err"
        grep -q "$3.jiang:" "$dir/$kind.err"
        expect_exit "$dir/app" "$4"
      done
      cmp "$dir/hot.err" "$dir/cold.err"
    done
  }
  pick() {
    printf '%s\n' 'import lib = "./lib.jiang"; import item = "./item.jiang";' \
      "Int main() { $1 + item.other() }" >"$dir/main.jiang"
  }
  repeat() {
    printf '// extra\n' >>"$dir/item.jiang"
    step "$1_warm" "$2" 0 "$3"
  }
  check_protocols() {
    local dir="$WORK_DIR/protocol-$mode" units=3 object index=0
    local cache="$dir/cache"
    mkdir -p "$dir"
    printf '%s\n' 'public Int other() { 10 }' >"$dir/item.jiang"
    printf '%s\n' 'public trait HasValue { Int value(self); }' \
      'public struct Data { public Int n; }' \
      'public extend Data: HasValue { public Int value(self) { self.n } }' >"$dir/original"
    cp "$dir/original" "$dir/lib.jiang"
    printf '%s\n' 'import lib = "./lib.jiang"; import item = "./item.jiang";' \
      '@where(T: lib.HasValue)' 'Int read<T>(T v) { v.value() }' \
      'Int main() { read<lib.Data>(lib.Data(n = 32)) + item.other() }' >"$dir/main.jiang"
    step first 42 3
    repeat first 42 4
    # 分别损坏包含具体实现、模板调用和无关函数的对象，只有对应单元需要发射。
    for object in "$dir/cold-first"/*.o; do
      printf 'broken' >"$cache/${object##*/}"
      printf '// repair\n' >>"$dir/item.jiang"
      step "repair-$index" 42 1
      index=$((index + 1))
    done
    repeat repaired 42 4
    sed 's/public Int value/Int value/' "$dir/original" >"$dir/lib.jiang"
    reject private-impl private_access lib 42
    sed 's/self.n/false/' "$dir/original" >"$dir/lib.jiang"
    reject invalid-impl function_body_type_mismatch lib 42
    sed 's/value(self);/value(self); Int missing(self);/' "$dir/original" >"$dir/lib.jiang"
    reject added-requirement missing_trait_method_impl lib 42
    sed 's/Int value(self);/Bool value(self);/' "$dir/original" >"$dir/lib.jiang"
    reject changed-requirement function_body_type_mismatch main 42
    sed 's/self.n/self.n + 1/' "$dir/original" >"$dir/lib.jiang"
    step edited 43 1
    repeat edited 43 4
    printf '%s\n' 'public trait HasValue { Int value(self); }' \
      'public struct Data: HasValue { public Int n; public Int value(self) { self.n + 2 } }' >"$dir/lib.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step moved 44 2
    repeat moved 44 4
    sed '/public extend/d' "$dir/original" >"$dir/lib.jiang"
    reject removed-impl generic_constraint_not_satisfied main 44

    # 中间模板转发约束，只有最内层的实际操作引用具体方法。
    cache="$dir/chain"
    units=4
    cp "$dir/original" "$dir/lib.jiang"
    printf '%s\n' 'import lib = "./lib.jiang";' '@where(T: lib.HasValue)' \
      'public Int read<T>(T v) { v.value() * 2 }' >"$dir/bridge.jiang"
    printf '%s\n' 'import lib = "./lib.jiang"; import item = "./item.jiang"; import b = "./bridge.jiang";' \
      '@where(T: lib.HasValue)' 'Int via<T>(T v) { b.read<T>(v) }' \
      'Int main() { via<lib.Data>(lib.Data(n = 16)) + item.other() }' >"$dir/main.jiang"
    step chain 42 4
    repeat chain 42 5
    sed 's/self.n/self.n + 1/' "$dir/original" >"$dir/lib.jiang"
    step chain_edit 44 1
    repeat chain_edit 44 5

    # 同一个要求在两个实例中选择不同实现。重复引用和撤销最后一次调用都要重算。
    cache="$dir/pair"
    units=3
    printf '%s\n' 'public trait HasValue { Int value(self); }' \
      'public struct Data: Copyable { public Int n; }' \
      'public struct Second: HasValue & Copyable { public Int n; public Int value(self) { self.n + 1 } }' \
      'public extend Data: HasValue { public Int value(self) { self.n } }' >"$dir/lib.jiang"
    printf '%s\n' 'import lib = "./lib.jiang"; import item = "./item.jiang";' \
      '@where(T: lib.HasValue & Copyable)' 'Int read<T>(T v) { v.value() + v.value() }' \
      'Int main() { read<lib.Data>(lib.Data(n = 10)) + read<lib.Second>(lib.Second(n = 5)) + item.other() }' \
      >"$dir/main.jiang"
    step pair 42 3
    repeat pair 42 6
    perl -0pi -e 's/self.n \}/self.n + 1 }/' "$dir/lib.jiang"
    step pair_edit 44 1
    repeat pair_edit 44 6
    perl -0pi -e 's/read<lib.Data>\(lib.Data\(n = 10\)\) \+ //' "$dir/main.jiang"
    step one 22 2
    repeat one 22 4
    printf 'PASS %s protocol forwarding, implementation selection and repeated requirements\n' "$mode"
  }
  for mode in debug release; do
    units=3
    dir="$WORK_DIR/forwarded-$mode"
    cache="$dir/cache"
    mkdir -p "$dir"
    printf '%s\n' 'public Int forward<N: const Int>() { size<N>() }' \
      'Int size<N: const Int>() { N + 2 }' >"$dir/lib.jiang"
    printf '%s\n' 'public Int other() { 40 }' >"$dir/item.jiang"
    choose 10 8
    step first 42 3
    printf '// unchanged\n' >>"$dir/item.jiang"
    step repeat 42 0 6
    choose 8 10
    step swapped 38 2
    # 先刷新语义记录。旧清单中只有内层模板的正文已变化。
    perl -0pi -e 's/N \+ 2/N * 2/' "$dir/lib.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step changed 36 1
    printf '// inspect new template\n' >>"$dir/item.jiang"
    step after 36 0 6
    choose 8 8
    step same 40 2
    printf '// only one application\n' >>"$dir/item.jiang"
    step again 40 0 4

    # 原调用文件均未变。只调换入口的引用顺序，再移除排在前面的调用方。
    units=4
    dir="$WORK_DIR/selection-$mode"
    cache="$dir/cache"
    mkdir -p "$dir"
    printf '%s\n' 'public Int unused<T>(Int value) { value }' >"$dir/lib.jiang"
    printf '%s\n' 'import lib = "./lib.jiang";' 'public Int first() { lib.unused<Int>(30) }' >"$dir/item.jiang"
    printf '%s\n' 'import lib = "./lib.jiang";' 'public Int second() { lib.unused<Bool>(12) }' >"$dir/right.jiang"
    order 'item.first() + right.second()'
    step split 42 4
    printf '// split\n' >>"$dir/main.jiang"
    step split_repeat 42 0 4
    order 'right.second() + item.first()'
    step swapped 42 4
    printf '// swapped\n' >>"$dir/main.jiang"
    step swapped_repeat 42 0 4
    units=3
    order 'item.first()'
    step removed 30 3
    printf '// single\n' >>"$dir/main.jiang"
    step single 30 0 3

    # 三层转发同一记录。只改字段布局也必须复核内层实例及调用方。
    units=2
    dir="$WORK_DIR/record-$mode"
    cache="$dir/cache"
    mkdir -p "$dir"
    printf '%s\n' 'public T identity<T>(T v) { middle<T>(v) }' 'T middle<T>(T v) { inner<T>(v) }' \
      'T inner<T>(T v) { v }' 'public Int amount<N: const Int>() { N + 2 }' >"$dir/lib.jiang"
    printf '%s\n' 'public struct Point { public UInt8 pad; public Int x; }' >"$dir/item.jiang"
    printf '%s\n' 'import lib = "./lib.jiang"; import item = "./item.jiang";' \
      'item.Point pass(item.Point x) { lib.identity<item.Point>(x) }' \
      'Int main() { pass(item.Point(pad = 1, x = 5)).x + lib.amount<35>() }' >"$dir/main.jiang"
    step record 42 2
    printf '// same layout\n' >>"$dir/item.jiang"
    step record_repeat 42 0 6
    perl -0pi -e 's/UInt8 pad/Int64 pad/' "$dir/item.jiang"
    step layout 42 2
    perl -0pi -e 's/amount<35>/amount<36>/' "$dir/main.jiang"
    step argument 43 2
    printf '// new argument\n' >>"$dir/main.jiang"
    step final 43 0 6

    # 泛型正文不变，具体实参新增析构后，实例必须发出对当前析构函数的调用。
    dir="$WORK_DIR/drop-instance-$mode"
    cache="$dir/cache"
    mkdir -p "$dir"
    printf '%s\n' 'import lib = "./lib.jiang"; import item = "./item.jiang";' \
      'Int main() { lib.read() + item.other() }' >"$dir/main.jiang"
    printf '%s\n' 'public Int other() { 30 }' >"$dir/item.jiang"
    printf '%s\n' 'public Void finish<T: Movable>(T value) {}' >"$dir/generic.jiang"
    printf '%s\n' 'public Int bump() { 12 }' >"$dir/dep.jiang"
    cat >"$dir/lib.jiang" <<'JIANG'
import data = "./new.jiang";
import g = "./generic.jiang";
Void consume(Int&! drops) { g.finish<data.Resource>(data.Resource(drops = unsafe { drops$.mut_ptr() })); }
public Int read() { Int drops! = 0; consume(drops$.mut_ref()); drops }
JIANG
    cat >"$dir/resource" <<'JIANG'
import dep = "./dep.jiang";
public struct Resource: Movable {
    public Int*! drops;
    deinit(self) { unsafe { self.drops$.set(self.drops$.get() + dep.bump()); } }
}
JIANG
    units=4
    sed '/deinit/d' "$dir/resource" >"$dir/new.jiang"
    step plain 30 4
    printf '// plain\n' >>"$dir/item.jiang"
    step plain_warm 30 0 5
    units=6
    cp "$dir/resource" "$dir/new.jiang"
    step add_drop 42 3
    require_stat_eq "$dir/add_drop.log" artifact_parsed_bodies 5
    require_stat_eq "$dir/add_drop.log" artifact_template_loaded 1
    printf '// cleanup\n' >>"$dir/item.jiang"
    step drop_warm 42 0 7
    # 只改模板时，实际清理目标仍须入队。先检查再构建时也须重新核对旧引用。
    printf '%s\n' 'public Void finish<T: Movable>(T value) { Int local = 3; }' >"$dir/generic.jiang"
    step template_drop 42 1
    printf '%s\n' 'public Void finish<T: Movable>(T value) { Int local = 4; }' >"$dir/generic.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step checked_drop 42 1
    require_stat_eq "$dir/checked_drop.log" artifact_parsed_bodies 6
    # 带位置的断言需要回退。未被源码直接调用的析构器仍必须有定义。
    printf '%s\n' 'public Void finish<T: Movable>(T value) { assert(1 == 1); }' >"$dir/generic.jiang"
    step fallback_drop 42 1
    printf '%s\n' 'public Void finish<T: Movable>(T value) {}' >"$dir/generic.jiang"
    step restore_drop 42 1
    sed 's/dep.bump()/dep.bump() + 2/' "$dir/resource" >"$dir/new.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step drop_edit 44 1
    units=4
    sed '/deinit/d' "$dir/resource" >"$dir/new.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step remove_drop 30 1
    require_stat_eq "$dir/remove_drop.log" artifact_parsed_bodies 4
    require_stat_eq "$dir/remove_drop.log" artifact_template_loaded 1
    printf '// removed\n' >>"$dir/item.jiang"
    step removed_warm 30 0 5

    # 同一模板的两个实例分别清理。只给第一个实参增加析构，不能丢掉第二个实例原先的目标。
    cache="$dir/pair-cache"
    cat >>"$dir/resource" <<'JIANG'
public struct Other: Movable {
    public Int*! drops;
    deinit(self) { unsafe { self.drops$.set(self.drops$.get() * 2 + 1); } }
}
JIANG
    cat >"$dir/lib.jiang" <<'JIANG'
import data = "./new.jiang";
import g = "./generic.jiang";
Void consume(Int&! drops) {
    Int*! ptr = unsafe { drops$.mut_ptr() };
    g.finish<data.Resource>(data.Resource(drops = ptr));
    g.finish<data.Other>(data.Other(drops = ptr));
}
public Int read() { Int drops! = 0; consume(drops$.mut_ref()); drops }
JIANG
    units=5
    sed '/dep.bump()/d' "$dir/resource" >"$dir/new.jiang"
    step pair 31 5
    printf '// two instances\n' >>"$dir/item.jiang"
    step pair_warm 31 0 7
    units=6
    cp "$dir/resource" "$dir/new.jiang"
    step pair_add 55 3
    require_stat_eq "$dir/pair_add.log" artifact_template_loaded 1
    printf '// both drop\n' >>"$dir/item.jiang"
    step pair_repeat 55 0 9
    # 改成转发后，由内层实例负责清理。撤销第一个析构时仍须执行第二个。
    printf '%s\n' 'Void end<T: Movable>(T x) {}' \
      'public Void finish<T: Movable>(T value) { end<T>(value); }' >"$dir/generic.jiang"
    step pair_forward 55 1
    require_stat_eq "$dir/pair_forward.log" artifact_parsed_bodies 7
    printf '// forwarded\n' >>"$dir/item.jiang"
    step pair_forward_warm 55 0 11
    units=5
    sed '/dep.bump()/d' "$dir/resource" >"$dir/new.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step pair_remove 31 2
    require_stat_eq "$dir/pair_remove.log" artifact_parsed_bodies 5
    printf '// single cleanup\n' >>"$dir/item.jiang"
    step pair_remove_warm 31 0 9

    # 三个模板分属不同文件。按需加载内层模板，只有成员或输入变化的单元重新发射。
    cache="$dir/chain-cache"
    units=8
    cp "$dir/resource" "$dir/new.jiang"
    printf '%s\n' 'struct Spare: Movable { public Int x; deinit(self) { assert(self.x == 7); } }' >>"$dir/item.jiang"
    printf '%s\n' 'public Void final<T: Movable>(T x) {}' >"$dir/leaf.jiang"
    printf '%s\n' 'import leaf = "./leaf.jiang";' \
      'public Void end<T: Movable>(T x) { leaf.final<T>(x); }' >"$dir/mid.jiang"
    printf '%s\n' 'import mid = "./mid.jiang";' \
      'public Void finish<T: Movable>(T value) { mid.end<T>(value); Int local = 1; }' >"$dir/generic.jiang"
    step chain 55 8
    printf '// three levels\n' >>"$dir/item.jiang"
    step chain_warm 55 0 13
    perl -0pi -e 's/local = 1/local = 2/' "$dir/generic.jiang"
    step outer_edit 55 1
    require_stat_eq "$dir/outer_edit.log" artifact_parsed_bodies 8
    require_stat_eq "$dir/outer_edit.log" artifact_template_loaded 2
    perl -0pi -e 's/local = 2/local = 3/' "$dir/generic.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step checked_outer 55 1
    require_stat_eq "$dir/checked_outer.log" artifact_parsed_bodies 8
    require_stat_eq "$dir/checked_outer.log" artifact_template_loaded 3
    perl -0pi -e 's/; }/; Int local = 8; }/' "$dir/mid.jiang"
    step middle_edit 55 1
    require_stat_eq "$dir/middle_edit.log" artifact_parsed_bodies 9
    require_stat_eq "$dir/middle_edit.log" artifact_template_loaded 1

    # 先移除再恢复第二个实参，按当前引用顺序共同发射两个实例。
    cp "$dir/lib.jiang" "$dir/both"
    sed '/g.finish<data.Other>/d' "$dir/both" >"$dir/lib.jiang"
    step one_argument 42 5
    cp "$dir/both" "$dir/lib.jiang"
    step both_arguments 55 5
    printf '// restored\n' >>"$dir/item.jiang"
    step both_warm 55 0 13

    # 内层约束变化必须重新检查转发点。检查和构建都保留旧输出。
    printf '%s\n' 'public Void final<T: Copyable>(T x) {}' >"$dir/leaf.jiang"
    reject bad-bound generic_constraint_not_satisfied mid 55

    # 相同指针类型的直调能共享实现。取址始终保留原始实例，即使同一实例的直调已经改指。
    dir="$WORK_DIR/generic-address-$mode"
    cache="$dir/cache"
    units=3
    mkdir -p "$dir"
    printf '%s\n' 'public struct Box<T> { public T value; public Int pick(Int a) { a + 1 } }' >"$dir/lib.jiang"
    printf '%s\n' 'public Int other() { 10 }' >"$dir/item.jiang"
    pick 'lib.Box<Int>.pick(10) + lib.Box<Bool>.pick(20)'
    step called 42 3
    repeat called 42 3
    pick 'RawFn<Int, Int> f = lib.Box<Bool>.pick; lib.Box<Int>.pick(10) + lib.Box<Bool>.pick(2) + f(17)'
    step both 42 2
    repeat both 42 4
    local object
    for object in "$dir/cold-both"/*.o; do
      if nm -g "$object" | awk '/ T _?[.]jiang[.]f/ { n++ } END { exit n != 2 }'; then
        printf 'broken' >"$cache/${object##*/}"
      fi
    done
    printf '// repair provider\n' >>"$dir/item.jiang"
    step provider 42 1
    for object in "$dir/cold-both"/*.o; do
      if nm -g "$object" | grep -Eq ' T _?main$'; then printf 'broken' >"$cache/${object##*/}"; fi
    done
    printf '// repair caller\n' >>"$dir/item.jiang"
    step caller 42 1
    pick 'RawFn<Int, Int> f = lib.Box<Int>.pick; f(31)'
    step only 42 2
    repeat only 42 3
    cp "$dir/lib.jiang" "$dir/original"
    sed 's/public Int pick/Int pick/' "$dir/original" >"$dir/lib.jiang"
    reject private-method private_access main 42
    sed 's/public struct/struct/' "$dir/original" >"$dir/lib.jiang"
    reject hidden-owner private_access main 42
    printf '%s\n' 'public trait Mark {}' >"$dir/lib.jiang"
    sed 's/Box<T>/Box<T: Mark>/' "$dir/original" >>"$dir/lib.jiang"
    reject owner-bound generic_constraint_not_satisfied main 42
    sed 's/a + 1/a + 2/' "$dir/original" >"$dir/lib.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step changed 43 1
    repeat changed 43 3

    # 取址的实例已在队列中先完成物化。此时另一个函数的直调不会再进入共享表。
    cp "$dir/original" "$dir/lib.jiang"
    pick 'RawFn<Int, Int> f = lib.Box<Bool>.pick; later() + f(17)'
    printf '%s\n' 'Int later() { lib.Box<Int>.pick(10) + lib.Box<Bool>.pick(2) }' >>"$dir/main.jiang"
    step late 42 2
    repeat late 42 5

    # 独立检查先写入两个模板，首次构建也须把已复核的证明交给转换阶段。
    dir="$WORK_DIR/nested-address-$mode"
    cache="$dir/cache"
    units=4
    mkdir -p "$dir"
    cp "$WORK_DIR/generic-address-$mode/original" "$dir/lib.jiang"
    printf '%s\n' 'public Int other() { 10 }' >"$dir/item.jiang"
    printf '%s\n' 'import lib = "./lib.jiang";' \
      'public Int invoke<T>(Int n) { RawFn<Int, Int> f = lib.Box<T>.pick; f(n) }' >"$dir/bridge.jiang"
    printf '%s\n' 'import b = "./bridge.jiang"; import item = "./item.jiang";' \
      'Int main() { b.invoke<Int>(10) + b.invoke<Bool>(20) + item.other() }' >"$dir/main.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step nested 42 4
    repeat nested 42 6
    perl -0pi -e 's/f\(n\)/f(n) + 1/' "$dir/bridge.jiang"
    step outer 44 1
    repeat outer 44 6
    perl -0pi -e 's/a \+ 1/a + 2/' "$dir/lib.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step inner 46 1
    repeat inner 46 6
    check_protocols
    printf 'PASS %s forwarded constants and records, static method addresses and cross-file selection\n' "$mode"
  done
)

# 私有字节不请求全局定义。具名存储按当前入口重新闭合，再按首次取址顺序排到函数之后。
check_static_inputs() (
  local dir mode cache log units
  step() {
    local label="$1" expected="$2" emitted="$3" cold="$dir/cold-$1" object
    log="$dir/$label.log"
    compile_executable "$JIANGC" "$cache" "$log" "$dir/hot" "$dir/main.jiang" "$mode"
    expect_exit "$dir/hot" "$expected"
    require_stat_eq "$log" artifact_prediction_mismatch 0
    require_stat_eq "$log" artifact_emitted_units "$emitted"
    require_stat_eq "$log" artifact_reused_units "$((units - emitted))"
    compile_executable "$JIANGC" "$cold" "$cold.log" "$dir/clean" "$dir/main.jiang" "$mode"
    expect_exit "$dir/clean" "$expected"
    require_stat_eq "$cold.log" artifact_emitted_units "$units"
    for object in "$cold"/*.o; do cmp "$object" "$cache/${object##*/}"; done
    nm "$dir/hot" | awk '/[.]jiang[.][fg]/ {print $NF}' | LC_ALL=C sort >"$dir/hot.symbols"
    nm "$dir/clean" | awk '/[.]jiang[.][fg]/ {print $NF}' | LC_ALL=C sort >"$dir/cold.symbols"
    cmp "$dir/cold.symbols" "$dir/hot.symbols"
  }
  repeat() {
    printf '// unrelated edit\n' >>"$dir/item.jiang"
    step "$1" "$2" 0
    require_stat_eq "$log" artifact_reference_hit "$(stat_value "$dir/cold-$1.log" artifact_reference_scan)"
    require_stat_eq "$log" artifact_reference_scan 0
    require_stat_eq "$log" artifact_emission_same 1
    require_stat_eq "$log" artifact_object_miss 0
  }
  invalid() {
    local kind root
    for kind in hot clean; do
      root="$cache"
      if [ "$kind" = clean ]; then root="$dir/invalid-$1"; fi
      local args=(-o "$dir/$kind")
      if [ "${3:-}" = --check ]; then args=(--check); fi
      if "$JIANGC" --mode "$mode" --artifact-cache-dir "$root" "${args[@]}" "$dir/main.jiang" \
          >"$dir/$kind.err" 2>&1; then fail "expected $1"; fi
      grep -q "$1" "$dir/$kind.err"
      expect_exit "$dir/$kind" "$2"
    done
    cmp "$dir/hot.err" "$dir/clean.err"
  }
  # 显式构造的目标是第一个位置参数。覆盖当前候选、初始化完整性和放置后的引用顺序。
  constructors() {
    local dir="$WORK_DIR/constructors-$mode" units=3 object index=0
    local cache="$dir/cache" base='public struct Data { public Int n; public init(self, Int v) { self.n = v; } }'
    mkdir -p "$dir"
    construct_main() {
      printf '%s\n' 'import lib = "./lib.jiang"; import item = "./item.jiang";' \
        "Int main() { $1 + item.other() }" >"$dir/main.jiang"
    }
    reject_init() {
      printf '%s\n' "$2" >"$dir/lib.jiang"
      invalid "$1" 42 --check
      invalid "$1" 42
    }
    printf '%s\n' 'public Int other() { 10 }' >"$dir/item.jiang"
    printf '%s\n' "$base" >"$dir/lib.jiang"
    construct_main 'lib.Data(32).n'
    step first 42 3
    repeat again 42
    for object in "$dir/cold-first"/*.o; do
      printf broken >"$cache/${object##*/}"
      printf '// repair\n' >>"$dir/item.jiang"
      step "repair$index" 42 1
      index=$((index + 1))
    done
    reject_init private_access "${base/public init/init}"
    reject_init call_arg_type_mismatch 'public struct Data { public Int n; public init(self, Bool v) { self.n = 40; } }'
    reject_init missing_field_initializer "${base/self.n = v;/}"
    reject_init missing_field_initializer "${base/Int n;/Int n; public Int unused;}"
    reject_init private_access "${base/public Int n/Int n}"
    printf '%s\n' "${base/= v;/= v + 1;}" >"$dir/lib.jiang"
    step edited 43 1
    repeat edited_again 43
    printf '%s\n' "${base/= v;/= v + 2;}" >"$dir/lib.jiang"
    "$JIANGC" --mode "$mode" --artifact-cache-dir "$cache" --check "$dir/main.jiang"
    step checked 44 1
    repeat checked_again 44
    printf '%s\n' "$base" >"$dir/lib.jiang"
    step reset 42 1
    construct_main 'lib.Data(30).n + lib.Data(2).n'
    step twice 42 1
    repeat two 42
    construct_main 32
    units=2
    step none 42 1
    repeat removed 42

    cache="$dir/choices"
    units=3
    construct_main 'lib.Data(30).n'
    step value 40 3
    printf '%s\n' 'public struct Data { public Int x; public Int n;' \
      '  public init(self, Int v) { self.x = 1; self.n = v + self.x; } }' >"$dir/lib.jiang"
    step layout 41 2
    repeat laid_out 41
    printf '%s\n' "$base" 'public extend Data { public init(self, Int a, Int b) { self.n = 37; } }' >"$dir/lib.jiang"
    step extension 40 2
    repeat extended 40
    construct_main 'lib.Data(10, 22).n'
    step other 47 2
    repeat selected 47

    # 原扩展仍可见时，新增的记录构造器可能排在它之前。
    cache="$dir/priority"
    local extension='public extend Data { public init(self, Int v) { self.n = v; } }'
    printf '%s\n' 'public struct Data { public Int n; }' "$extension" >"$dir/lib.jiang"
    construct_main 'lib.Data(32).n'
    step prior 42 3
    repeat prior_again 42
    reject_init call_arg_type_mismatch \
      "public struct Data { public Int n; public init(self, Bool b) { self.n = 40; } }"$'\n'"$extension"
    reject_init private_access \
      "public struct Data { public Int n; init(self, Int v) { self.n = 40; } }"$'\n'"$extension"
    printf '%s\n' "${base/= v;/= v + 1;}" "$extension" >"$dir/lib.jiang"
    step switch 43 2
    repeat switched 43

    cache="$dir/overloads"
    printf '%s\n' 'public struct Data { public Int n; public init(self, Int x, Int y) { self.n = x + y; }' \
      '  public init(self, Int v) { self.n = v; } }' >"$dir/lib.jiang"
    construct_main 'lib.Data(32).n'
    step last 42 3
    repeat second 42
    construct_main 'lib.Data(9, 10).n + lib.Data(13).n'
    # 同一提供文件的两个定义共享一个对象。
    step both 42 2
    repeat both_again 42

    cache="$dir/named"
    printf '%s\n' "${base/init(/init make(}" >"$dir/lib.jiang"
    construct_main 'lib.Data.make(32).n'
    step named 42 3
    repeat named_again 42
    cache="$dir/pinned"
    printf '%s\n' "${base/Data/Data: !Movable}" >"$dir/lib.jiang"
    construct_main 'lib.Data local = lib.Data(32); local.n'
    step pinned 42 3
    repeat pinned_again 42
    cache="$dir/borrow"
    printf '%s\n' 'public struct Data { public Int& n; public init(self, Int& v) { self.n = v; } }' >"$dir/lib.jiang"
    construct_main 'Int v = 32; lib.Data(v$.ref()).n$.get()'
    step borrowed 42 3
    repeat borrowed_again 42
    cache="$dir/default"
    printf '%s\n' "${base/Int v/Int v = 32}" >"$dir/lib.jiang"
    construct_main 'lib.Data().n'
    step defaulted 42 3
    repeat defaulted_again 42
  }
  storage_main() {
    mkdir -p "$dir"
    printf '%s\n' 'import lib = "./lib.jiang"; import item = "./item.jiang";' \
      'Int main() { lib.read() + item.other() }' >"$dir/main.jiang"
    printf '%s\n' 'public Int other() { 30 }' >"$dir/item.jiang"
  }
  read_data() {
    printf '%s\n' 'import dep = "./dep.jiang";' "public Int read() { $1 }" >"$dir/lib.jiang"
  }
  # 逐一破坏对象。只有提供存储的单元需要重新物化初值。
  repair_storage() {
    local object index=0
    for object in "$dir/cold-first"/*.o; do
      printf broken >"$cache/${object##*/}"
      printf '// repair\n' >>"$dir/item.jiang"
      step "repair$index" 42 1
      require_stat_eq "$log" artifact_object_miss 1
      index=$((index + 1))
    done
  }
  # 求值使用真实正文，运行期只发射取址的存储和从入口可达的函数。
  evaluated_inputs() {
    local dir="$WORK_DIR/initializers-$mode" units=4
    local cache="$dir/cache"
    storage_main
    read_data 'dep.a'
    init_value() {
      printf '%s\n' "$1" 'public Int a! = value();' >"$dir/dep.jiang"
    }
    init_value 'Int value() { 12 }'
    step first 42 4
    repeat hot 42
    repair_storage
    init_value 'Int value() { 12 / 0 }'
    invalid global_initializer_not_constant 42 --check
    invalid global_initializer_not_constant 42
    init_value 'Bool value() { true }'
    invalid global_initializer_type_mismatch 42 --check
    invalid global_initializer_type_mismatch 42
    init_value 'Int value() { 13 }'
    step changed 43 1
    init_value 'Int value() { 14 }'
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step checked 44 1
    repeat current 44

    # 重复调用只记录一次。改变未执行的分支保留初值，切换分支后改查另一条依赖。
    cache="$dir/branches"
    printf '%s\n' 'Int left() { 6 }' 'Int right() { 13 }' \
      'Int value(Bool use) { if use { left() + left() } else { right() } }' \
      'public Int a! = value(true);' >"$dir/dep.jiang"
    step branch 42 4
    repeat branch_hot 42
    perl -0pi -e 's/13/14/' "$dir/dep.jiang"
    step unexecuted 42 0
    perl -0pi -e 's/6/7/' "$dir/dep.jiang"
    step executed 44 1
    perl -0pi -e 's/true/false/;s/14/15/' "$dir/dep.jiang"
    step switch 45 1
    repeat switched 45
    perl -0pi -e 's/7/8/' "$dir/dep.jiang"
    step former 45 0

    # 同一函数也可从运行期调用。移除初值的最后一次取址，不应移除仍在调用的函数。
    cache="$dir/shared"
    printf '%s\n' 'Int leaf() { 12 }' 'public Int value() { leaf() }' >"$dir/value.jiang"
    printf '%s\n' 'import v = "./value.jiang";' 'public Int a! = v.value();' >"$dir/dep.jiang"
    step nested 42 4
    repeat nested_hot 42
    perl -0pi -e 's/12/13/' "$dir/value.jiang"
    step transitive 43 1
    perl -0pi -e 's/13/14/' "$dir/value.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step transitive_checked 44 1
    units=5
    printf '%s\n' 'import dep = "./dep.jiang"; import v = "./value.jiang";' \
      'public Int read() { dep.a + v.value() }' >"$dir/lib.jiang"
    step both 58 2
    repeat dual 58
    perl -0pi -e 's/14/15/' "$dir/value.jiang"
    step shared_edit 60 2
    units=4
    perl -0pi -e 's/dep.a \+ //' "$dir/lib.jiang"
    step removed 45 1
    repeat last 45

    # 先缓存运行期函数，再让初值使用它。按本轮求值结果和运行期成员核对对象。
    cache="$dir/later"
    units=5
    printf '%s\n' 'Int leaf() { 12 }' 'public Int value() { leaf() }' >"$dir/value.jiang"
    printf '%s\n' 'import dep = "./dep.jiang"; import v = "./value.jiang";' \
      'public Int read() { dep.a + v.value() }' >"$dir/lib.jiang"
    printf '%s\n' 'import v = "./value.jiang";' 'public Int a! = 12;' >"$dir/dep.jiang"
    step plain 54 5
    repeat only_runtime 54
    perl -0pi -e 's/12/v.value() + 1/' "$dir/dep.jiang"
    step added 55 1
    repeat also_evaluated 55
    require_stat_eq "$log" artifact_body_materialized 4
    perl -0pi -e 's/12/13/' "$dir/value.jiang"
    step replaced 57 2
    perl -0pi -e 's/v.value\(\) \+ 1/10/' "$dir/dep.jiang"
    step detached 53 1
    repeat detached_hot 53

    # 取址传参和返回函数指针都由求值器决定实际执行的目标。
    units=4
    cache="$dir/address"
    read_data 'dep.a'
    printf '%s\n' 'Int value() { 12 }' 'Int same() { 15 }' 'Int apply(RawFn<Int> f) { f() }' \
      'public Int a! = apply(value);' >"$dir/dep.jiang"
    step callback 42 4
    repeat callback_hot 42
    perl -0pi -e 's/apply\(value\)/apply(same)/' "$dir/dep.jiang"
    step rebound 45 1
    repeat rebound_hot 45
    perl -0pi -e 's/15/13/' "$dir/dep.jiang"
    step new_value 43 1

    cache="$dir/pointer"
    printf '%s\n' 'Int value() { 12 }' 'Int other() { 20 }' \
      'RawFn<Int> pick(Bool use) { if use { value } else { other } }' \
      'public Int a! = pick(true)();' >"$dir/dep.jiang"
    step pick 42 4
    repeat pick_hot 42
    perl -0pi -e 's/20/21/' "$dir/dep.jiang"
    step unused_target 42 0
    perl -0pi -e 's/12/13/' "$dir/dep.jiang"
    step new_target 43 1
    perl -0pi -e 's/if use/if !use/' "$dir/dep.jiang"
    step select 51 1
    repeat select_hot 51
    perl -0pi -e 's/13/14/' "$dir/dep.jiang"
    step old_target 51 0
    perl -0pi -e 's/21/22/' "$dir/dep.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step select_checked 52 1
    repeat select_final 52
  }
  # 读取方依赖布局和写权限，提供方还依赖本轮初值。最后一次取址消失时去掉存储。
  aggregate_inputs() {
    local kind dir cache units
    for kind in record array; do
      dir="$WORK_DIR/$kind-$mode"
      cache="$dir/cache"
      units=4
      storage_main
      if [ "$kind" = record ]; then
        printf '%s\n' 'public struct Pair { public Int x; public Int y; }' \
          'public Pair a! = Pair(x = 12, y = 0);' >"$dir/dep.jiang"
        read_data 'dep.a.x + dep.a.y'
      else
        printf '%s\n' 'public Int[2] a! = [12, 0];' >"$dir/dep.jiang"
        read_data 'dep.a[0] + dep.a[1]'
      fi
      step first 42 4
      repeat again 42
      repair_storage
      perl -0pi -e 's/12/13/' "$dir/dep.jiang"
      step changed 43 1
      perl -0pi -e 's/13/14/' "$dir/dep.jiang"
      "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
      step checked 44 1
      repeat current 44
      if [ "$kind" = record ]; then
        perl -0pi -e 's/Int x; public Int y;/Int y; public Int x;/' "$dir/dep.jiang"
      else
        perl -0pi -e 's/Int\[2\]/Int[3]/;s/14, 0/14, 0, 1/' "$dir/dep.jiang"
      fi
      step layout 44 2
      repeat layout_hot 44
      read_data '11'
      units=3
      step removed 41 1
      repeat absent 41
      if grep -q '[.]jiang[.]g' "$dir/hot.symbols"; then fail "unused $kind global"; fi
      units=4
      cache="$dir/write"
      if [ "$kind" = record ]; then
        perl -0pi -e 's/Int x;/Int x!;/' "$dir/dep.jiang"
        read_data 'dep.a.x = 12; dep.a.x + dep.a.y'
      else
        read_data 'dep.a[0] = 12; dep.a[0] + dep.a[1]'
      fi
      step write 42 4
      repeat write_hot 42
      perl -0pi -e 's/a! =/a =/' "$dir/dep.jiang"
      invalid immutable_assignment_target 42 --check
      invalid immutable_assignment_target 42
      if [ "$kind" = record ]; then
        perl -0pi -e 's/a =/a! =/;s/Int x!;/Int x;/' "$dir/dep.jiang"
        invalid immutable_assignment_target 42 --check
        invalid immutable_assignment_target 42
      fi
    done

    # 只读绑定仍须核对内部写权限，内层类型变化沿数组和记录传给读取方。
    dir="$WORK_DIR/nested-$mode"
    cache="$dir/cache"
    units=4
    storage_main
    printf '%s\n' 'public struct Pair { public Int x; public Int y; }' \
      'public struct Box { public Pair[2] pairs; }' 'Int value() { 12 }' \
      'public Box a = Box(pairs = [Pair(x = value(), y = 0), Pair(x = 1, y = 0)]);' >"$dir/dep.jiang"
    read_data 'dep.a.pairs[0].x + dep.a.pairs[1].y'
    step nested 42 4
    repeat nested_hot 42
    perl -0pi -e 's/12/13/' "$dir/dep.jiang"
    step nested_value 43 1
    perl -0pi -e 's/Int x; public Int y;/Int y; public Int x;/' "$dir/dep.jiang"
    step nested_layout 43 2
    repeat nested_current 43
    perl -0pi -e 's/public Int x;/Int x;/' "$dir/dep.jiang"
    invalid private_access 43 --check
    invalid private_access 43
  }
  # 具名切片与记录的私有字节随提供方发射。保留每一处引用的顺序。
  byte_inputs() {
    local kind dir cache units
    for kind in slice label; do
      dir="$WORK_DIR/$kind-$mode"
      cache="$dir/cache"
      units=4
      storage_main
      if [ "$kind" = slice ]; then
        printf '%s\n' 'public UInt8[]& a = "12";' >"$dir/dep.jiang"
        read_data 'Int(dep.a[1]) - 38'
      else
        printf '%s\n' 'public struct Box { public UInt8[]& pre; public UInt8[]& bytes; }' \
          'public Box a = Box(pre = "zz", bytes = "12");' >"$dir/dep.jiang"
        read_data 'Int(dep.a.bytes[1]) - 38 + Int(dep.a.pre[0]) - 122'
      fi
      step first 42 4
      repeat again 42
      repair_storage
      perl -0pi -e 's/12/13/' "$dir/dep.jiang"
      step changed 43 1
      repeat current 43
      perl -0pi -e 's/13/146/' "$dir/dep.jiang"
      "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
      step checked 44 1
      repeat longer 44
      perl -0pi -e 's/\[1\]/[2]/' "$dir/lib.jiang"
      step index 46 1
      read_data '11'
      units=3
      step removed 41 1
      repeat absent 41
    done
  }
  # 多块初值仍在本轮求值。分支选择与边界检查决定实际取到的值和诊断。
  branch_inputs() {
    local dir="$WORK_DIR/branch-$mode" units=4
    local cache="$dir/cache"
    storage_main
    read_data 'Int(dep.a[1]) - 38'
    printf '%s\n' 'public UInt8[]& a = "0123"[1..3];' >"$dir/dep.jiang"
    step cut 42 4
    repeat cut_again 42
    perl -0pi -e 's/1\.\.3/2..4/' "$dir/dep.jiang"
    step shift 43 1
    repeat shifted 43
    perl -0pi -e 's/0123/0124/' "$dir/dep.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step shifted_check 44 1
    printf '%s\n' 'public UInt8[]& a = "014"[1..];' >"$dir/dep.jiang"
    step suffix 44 1
    repeat suffix_hot 44
    perl -0pi -e 's/1\.\./4../' "$dir/dep.jiang"
    invalid comptime_invalid_slice 44 --check
    invalid comptime_invalid_slice 44

    cache="$dir/choice"
    read_data 'dep.a'
    printf '%s\n' 'Int yes() { 12 }' 'Int no() { 20 }' \
      'public Int a! = if true { yes() } else { no() };' >"$dir/dep.jiang"
    step choice 42 4
    repeat choice_again 42
    perl -0pi -e 's/20/21/' "$dir/dep.jiang"
    step idle 42 0
    perl -0pi -e 's/12/13/' "$dir/dep.jiang"
    step active 43 1
    perl -0pi -e 's/true/false/' "$dir/dep.jiang"
    step flip 51 1
    repeat flipped 51
  }
  # 哨兵参与布局，元素个数和取址来源仍按本轮类型验证。
  sentinel_inputs() {
    local dir="$WORK_DIR/sentinel-$mode" units=4
    local cache="$dir/array"
    storage_main
    read_data 'Int(dep.a[0])'
    printf '%s\n' 'public UInt8[2:0] a! = [12, 0];' >"$dir/dep.jiang"
    step array 42 4
    repeat array_hot 42
    perl -0pi -e 's/:0/:1/' "$dir/dep.jiang"
    step changed_tail 42 2
    repeat changed_hot 42
    perl -0pi -e 's/12/13/' "$dir/dep.jiang"
    step changed_value 43 1
    perl -0pi -e 's/:1/:256/' "$dir/dep.jiang"
    invalid sentinel_value_out_of_range 43 --check
    invalid sentinel_value_out_of_range 43

    cache="$dir/slice"
    read_data 'Int(dep.a[1]) - 38'
    printf '%s\n' 'public UInt8[:0]& a = "12";' >"$dir/dep.jiang"
    step slice 42 4
    repeat slice_hot 42
    perl -0pi -e 's/12/14/' "$dir/dep.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step checked 44 1
    repeat checked_hot 44
    perl -0pi -e 's/:0/:1/' "$dir/dep.jiang"
    invalid global_initializer_type_mismatch 44 --check
    invalid global_initializer_type_mismatch 44
  }
  # 同一个泛型声明可同时提供多个布局。区分实例、字段与初值的变更。
  generic_storage() {
    local dir="$WORK_DIR/generic-storage-$mode" units=4
    local cache="$dir/box" box='public struct Box<T> { public T value; }'
    storage_main
    read_data 'dep.a.value'
    printf '%s\n' "$box" 'public Box<Int> a! = Box<Int>(value = 12);' >"$dir/dep.jiang"
    step first 42 4
    repeat again 42
    repair_storage
    perl -0pi -e 's/public T value;/T value;/' "$dir/dep.jiang"
    invalid private_access 42 --check
    invalid private_access 42
    printf '%s\n' "$box" 'public Box<Int> a! = Box<Int>(value = 13);' >"$dir/dep.jiang"
    step edited 43 1
    perl -0pi -e 's/13/14/' "$dir/dep.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step checked 44 1
    repeat checked_hot 44
    perl -0pi -e 's/public T/public Int tag; public T/;s/value =/tag = 0, value =/' "$dir/dep.jiang"
    step field 44 2
    repeat field_hot 44

    cache="$dir/mixed"
    read_data 'dep.a.value + Int(dep.b.value)'
    printf '%s\n' "$box" 'public Box<Int> a! = Box<Int>(value = 12);' \
      'public Box<UInt8> b! = Box<UInt8>(value = 0);' >"$dir/dep.jiang"
    step mixed 42 4
    repeat mixed_hot 42
    perl -0pi -e 's/UInt8/UInt16/g' "$dir/dep.jiang"
    step wider 42 2
    repeat wider_hot 42
    perl -0pi -e 's/value = 0/value = 1/' "$dir/dep.jiang"
    step updated 43 1
    repeat updated_hot 43

    # 实例集合不变，交换两个绑定的实参也必须让读取方失效。
    cache="$dir/swap"
    read_data 'Int(dep.a.value) + Int(dep.b.value)'
    printf '%s\n' "$box" 'public Box<UInt16> a! = Box<UInt16>(value = 12);' \
      'public Box<UInt8> b! = Box<UInt8>(value = 0);' >"$dir/dep.jiang"
    step pair 42 4
    repeat pair_hot 42
    perl -0pi -e 's/UInt8/TEMP/g; s/UInt16/UInt8/g; s/TEMP/UInt16/g' "$dir/dep.jiang"
    step swapped 42 2
    repeat swapped_hot 42

    cache="$dir/nested"
    read_data 'dep.a.value.value'
    printf '%s\n' "$box" 'public Box<Box<Int>> a! = Box<Box<Int>>(value = Box<Int>(value = 12));' >"$dir/dep.jiang"
    step nested 42 4
    repeat nested_hot 42
    perl -0pi -e 's/public T/public Int tag; public T/;s/value =/tag = 0, value =/g' "$dir/dep.jiang"
    step nested_field 42 2
    repeat nested_again 42

    cache="$dir/length"
    read_data 'dep.a.value[0]'
    printf '%s\n' 'public struct Box<T, N: const Int> { public T[N] value; }' \
      'public Box<Int, 2> a! = Box<Int, 2>(value = [12, 0]);' >"$dir/dep.jiang"
    step fixed 42 4
    repeat fixed_hot 42
    perl -0pi -e 's/Int, 2/Int, 3/g; s/12, 0/12, 0, 1/' "$dir/dep.jiang"
    step longer 42 2
    repeat longer_hot 42
    read_data 'dep.a.value[0] + dep.a.value[2]'
    step index 43 1
    repeat index_hot 43
  }
  # 容器和静态方法各自提供形参。查找只用接收者，具体应用还要保留后缀实参。
  method_inputs() {
    local dir="$WORK_DIR/method-inputs-$mode" units=4
    local cache="$dir/direct" base='public struct Box<T> { public T value; public U pick<U>(U x) { x } }'
    storage_main
    printf '%s\n' "$base" >"$dir/dep.jiang"
    read_data 'dep.Box<Bool>.pick<Int>(12)'
    step first 42 4
    repeat again 42
    printf '%s\n' 'public struct Box<T> { public T value; public Int pick<U>(Int x) { x + 1 }' \
      '  public U pick<U>(U x) { x } }' >"$dir/dep.jiang"
    invalid ambiguous_call_overload 42 --check
    invalid ambiguous_call_overload 42
    printf '%s\n' "$base" >"$dir/dep.jiang"
    read_data 'RawFn<Int, Int> f = dep.Box<Bool>.pick; f(12)'
    invalid initializer_type_mismatch 42 --check
    invalid initializer_type_mismatch 42
    read_data 'dep.Box<Bool>.pick<Int>(13)'
    step edited 43 1
    repeat edited_hot 43
    read_data 'dep.Box<Int>.pick<Int>(13)'
    step owner 43 2
    read_data 'Int(dep.Box<Int>.pick<UInt8>(14))'
    step local_arg 44 2
    repeat local_hot 44

    cache="$dir/inferred"
    read_data 'dep.Box<Bool>.pick(12)'
    step inferred 42 4
    repeat inferred_hot 42
    printf '%s\n' 'public struct Box<T> { public T value; public Int pick(Int x) { x + 1 }' \
      '  public U pick<U>(U x) { x } }' >"$dir/dep.jiang"
    step switched 43 2
    repeat switched_hot 43

    cache="$dir/forward"
    printf '%s\n' "$base" >"$dir/dep.jiang"
    printf '%s\n' 'import dep = "./dep.jiang";' 'U call<T, U>(U x) { dep.Box<T>.pick<U>(x) }' \
      'public Int read() { call<Bool, Int>(12) }' >"$dir/lib.jiang"
    step forwarded 42 4
    repeat forward_hot 42
    printf '%s\n' "${base/public U pick/U pick}" >"$dir/dep.jiang"
    invalid private_access 42 --check
    invalid private_access 42
    printf '%s\n' 'public trait Mark {}' "${base/pick<U>/pick<U: Mark>}" >"$dir/dep.jiang"
    invalid generic_constraint_not_satisfied 42 --check
    invalid generic_constraint_not_satisfied 42
    printf '%s\n' "$base" >"$dir/dep.jiang"
    perl -0pi -e 's/12/13/' "$dir/lib.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step checked 43 1
    repeat checked_hot 43

    cache="$dir/constant"
    printf '%s\n' 'public struct Box<T> { public T value;' \
      '  @where(N: const Int) public Int pick<N>(Int x) { x + N } }' >"$dir/dep.jiang"
    read_data 'dep.Box<Bool>.pick<12>(0)'
    step constant 42 4
    repeat constant_hot 42
    read_data 'dep.Box<Bool>.pick<13>(0)'
    step changed 43 2
    repeat changed_hot 43

    cache="$dir/concrete"
    printf '%s\n' 'public struct Box { public Int value; public U pick<U>(U x) { x } }' >"$dir/dep.jiang"
    read_data 'dep.Box.pick<Int>(12)'
    step concrete 42 4
    repeat concrete_hot 42
  }
  # 退出时的调用不在源码的显式应用里。检查多次清理的顺序和具体实例是否随本轮类型重绑。
  generic_cleanup() {
    local dir="$WORK_DIR/generic-cleanup-$mode" units=4 object index=0
    local cache="$dir/constant"
    storage_main
    counter_body() {
      printf '%s\n' 'import dep = "./dep.jiang";' "Void consume(Int&! count) { $1 }" \
        'public Int read() { Int n! = 0; consume(n$.mut_ref()); n }' >"$dir/lib.jiang"
    }
    local total='total = unsafe { count$.mut_ptr() }'
    local one="dep.Counter<12> c = dep.Counter<12>($total);"
    local a="dep.Counter<4> c = dep.Counter<4>($total);" b="dep.Counter<2> d = dep.Counter<2>($total);"
    cat >"$dir/dep.jiang" <<'JIANG'
public struct Counter<N: const Int>: Movable {
    public Int*! total;
    deinit(self) { unsafe { self.total$.set(self.total$.get() * 2 + N); } }
}
JIANG
    counter_body "$one"
    step first 42 4
    repeat first_hot 42
    require_stat_eq "$log" artifact_reference_hit 5
    for object in "$dir/cold-first"/*.o; do
      printf broken >"$cache/${object##*/}"
      printf '// repair\n' >>"$dir/item.jiang"
      step "repair$index" 42 1
      index=$((index + 1))
    done
    repeat repaired 42
    counter_body "$a $b"
    step both 38 2
    repeat both_hot 38
    require_stat_eq "$log" artifact_reference_hit 6
    counter_body "$b $a"
    step swapped 40 2
    repeat swapped_hot 40
    counter_body "$one"
    step single 42 2
    repeat single_hot 42
    perl -0pi -e 's/public Int\*!/Int*!/' "$dir/dep.jiang"
    invalid private_set 42 --check
    invalid private_set 42
    perl -0pi -e 's/Int\*!/public Int*!/;s/\+ N/+ missing()/' "$dir/dep.jiang"
    invalid unknown_function 42 --check
    invalid unknown_function 42

    cache="$dir/typed"
    local header='public struct Counter<T>: Movable { public T item; public Int*! total;'
    local drop='deinit(self) { unsafe { self.total$.set(self.total$.get() + 12); } }'
    counter_body "dep.Counter<Int> c = dep.Counter<Int>(item = 1, $total);"
    printf '%s\n' "$header" "$drop" '}' >"$dir/dep.jiang"
    step typed 42 4
    repeat typed_hot 42
    printf '%s\n' 'public trait Marker {}' "${header/<T>/<T: Marker>}" "$drop" '}' >"$dir/dep.jiang"
    invalid generic_constraint_not_satisfied 42 --check
    invalid generic_constraint_not_satisfied 42
    printf '%s\n' "$header" 'public Int extra;' "$drop" '}' >"$dir/dep.jiang"
    invalid missing_field_initializer 42 --check
    invalid missing_field_initializer 42
    printf '%s\n' "$header" "${drop/12/13}" '}' >"$dir/dep.jiang"
    step changed 43 1
    repeat changed_hot 43
    printf '%s\n' "$header" "${drop/12/14}" '}' >"$dir/dep.jiang"
    "$JIANGC" --mode "$mode" --artifact-cache-dir "$cache" --check "$dir/main.jiang"
    step checked 44 1
    repeat checked_hot 44
    printf '%s\n' "$header" '}' >"$dir/dep.jiang"
    units=3
    step removed 30 1
    repeat removed_hot 30
    printf '%s\n' "$header" "${drop/12/15}" '}' >"$dir/dep.jiang"
    units=4
    step restored 45 2
    repeat restored_hot 45
  }
  # 具体签名按读取重绑，泛型实例按调用顺序重绑。两个同签名的辅助函数不可交换。
  template_helpers() {
    local dir="$WORK_DIR/template-helpers-$mode" units=4 object index=0
    local cache="$dir/mixed"
    local up='public Int up(Int n) { n * 2 }' down='public Int down(Int n) { n - 4 }'
    local inner='public U id<U>(U value) { value }'
    local call='dep.down(dep.id<Int>(dep.up(n + 2))) + N'
    storage_main
    helper_lib() {
      printf '%s\n' 'import dep = "./dep.jiang";' "Int outer<N: const Int>(Int n) { $1 }" \
        "public Int read() { outer<$2>(0) }" >"$dir/lib.jiang"
    }
    helper_reject() {
      printf '%s\n' "$2" "$3" "$inner" >"$dir/dep.jiang"
      invalid "$1" 42 --check
      invalid "$1" 42
    }
    printf '%s\n' "$up" "$down" "$inner" >"$dir/dep.jiang"
    helper_lib "$call" 12
    step first 42 4
    repeat again 42
    require_stat_eq "$log" artifact_template_loaded 2
    require_stat_eq "$log" artifact_instance_hit 2
    for object in "$dir/cold-first"/*.o; do
      printf broken >"$cache/${object##*/}"
      printf '// repair\n' >>"$dir/item.jiang"
      step "repair$index" 42 1
      index=$((index + 1))
    done
    repeat repaired 42
    helper_reject private_access "$up" "${down/public /}"
    helper_reject call_arg_type_mismatch 'public Bool up(Int n) { false }' "$down"
    helper_reject unknown_function "$up" 'public Int down(Int n) { missing(n) }'
    up='public Int up(Int n) { n * 3 }'
    printf '%s\n' "$up" "$down" "$inner" >"$dir/dep.jiang"
    step helper_edit 44 1
    repeat helper_hot 44
    printf '%s\n' "$inner" "$down" "$up" >"$dir/dep.jiang"
    step reordered 44 0
    helper_lib "$call" 13
    step changed 45 1
    require_stat_eq "$log" artifact_template_loaded 2
    require_stat_eq "$log" artifact_parsed_bodies 4
    repeat changed_hot 45

    cache="$dir/address"
    local address='RawFn<Int, Int> f = dep.down; f(dep.id<Int>(dep.up(n + 2))) + N'
    helper_lib "$address" 12
    step address 44 4
    repeat address_hot 44
    helper_lib "$address" 14
    "$JIANGC" --mode "$mode" --artifact-cache-dir "$cache" --check "$dir/main.jiang"
    step checked 46 1
    require_stat_eq "$log" artifact_template_loaded 2
    repeat checked_hot 46

    cache="$dir/drop"
    cat >"$dir/dep.jiang" <<'JIANG'
Int bump(Int n) { n }
public struct Counter<N: const Int>: Movable {
    public Int*! total;
    deinit(self) { unsafe { self.total$.set(self.total$.get() + bump(N)); } }
}
JIANG
    cat >"$dir/lib.jiang" <<'JIANG'
import dep = "./dep.jiang";
Void consume(Int&! count) { dep.Counter<12> c = dep.Counter<12>(total = unsafe { count$.mut_ptr() }); }
public Int read() { Int n! = 0; consume(n$.mut_ref()); n }
JIANG
    step cleanup 42 4
    repeat cleanup_hot 42
    perl -0pi -e 's/\{ n \}/\{ n + 1 \}/' "$dir/dep.jiang"
    step private_edit 43 1
    repeat private_hot 43
  }
  for mode in debug release; do
    constructors
    evaluated_inputs
    aggregate_inputs
    byte_inputs
    branch_inputs
    sentinel_inputs
    generic_storage
    method_inputs
    generic_cleanup
    template_helpers
    dir="$WORK_DIR/storage-$mode"
    cache="$dir/cache"
    storage_main
    units=3
    printf '%s\n' 'public Int read() { UInt8[]& text = "az"; if text[0] == 97 { 12 } else { 13 } }' >"$dir/lib.jiang"
    step bytes 42 3
    repeat bytes_repeat 42
    perl -0pi -e 's/"az"/"bz"/' "$dir/lib.jiang"
    step same_length 43 1
    repeat changed_repeat 43

    printf '%s\n' 'Int data! = 12;' 'public Int read() { data }' >"$dir/lib.jiang"
    step local 42 1
    repeat local_repeat 42
    perl -0pi -e 's/= 12/= 13/' "$dir/lib.jiang"
    step local_edit 43 1
    repeat local_changed 43

    units=4
    read_data 'dep.a + dep.b + dep.a'
    printf '%s\n' 'public Int a! = 4;' 'public Int b! = 3;' >"$dir/dep.jiang"
    step imported 41 2
    repeat imported_repeat 41
    read_data 'dep.b + dep.a + dep.a'
    step reorder 41 2
    repeat reordered 41
    perl -0pi -e 's/= 4/= 5/' "$dir/dep.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step edited 43 1
    read_data 'dep.a'
    step last_b 35 2
    repeat single 35
    read_data 'dep.a = 9; dep.a'
    step write 39 1
    repeat write_repeat 39

    # 写权限撤回必须使旧读取失效。冷热构建均诊断且不替换成功输出。
    perl -0pi -e 's/a! =/a =/' "$dir/dep.jiang"
    invalid immutable_assignment_target 39
    perl -0pi -e 's/a =/a! =/' "$dir/dep.jiang"
    read_data '12'
    units=3
    step unused 42 1
    repeat unused_repeat 42

    # 被调文件也含静态数据，单独损坏另一份纯存储对象时仍能复用它。
    printf '%s\n' 'public Int a! = 4;' >"$dir/dep.jiang"
    printf '%s\n' 'import dep = "./dep.jiang";' 'Int b! = 8;' 'public Int read() { b + dep.a }' >"$dir/lib.jiang"
    units=4
    step mixed 42 2
    repeat mixed_repeat 42
    local object
    for object in "$dir/cold-mixed"/*.o; do
      if nm -g "$object" | awk '/[.]jiang[.]g/ {g=1} /[.]jiang[.]f/ {f=1} END {exit !g || f}'; then
        : >"$cache/${object##*/}"
      fi
    done
    printf '// repair\n' >>"$dir/main.jiang"
    step repair 42 1
    require_stat_eq "$log" artifact_object_miss 1
    repeat fixed 42
    printf '%s\n' 'public Int a! = 5;' >"$dir/dep.jiang"
    step outside 43 1
    perl -0pi -e 's/b! = 8/b! = 9/' "$dir/lib.jiang"
    step inside 44 1
    perl -0pi -e 's/b \+ dep.a/dep.a + b/' "$dir/lib.jiang"
    step switched 44 1
    repeat switched_repeat 44
    # 求值函数只用于初值，不能沿用先前的独立标量证明。
    read_data 'dep.a'
    printf '%s\n' 'Int value() { 15 }' 'public Int a! = value();' >"$dir/dep.jiang"
    units=4
    step evaluation 45 2
    repeat evaluated 45

    # 裸指针写入和普通存储走同一条发射路径。修改写入值只应重建所在文件。
    units=3
    cat >"$dir/lib.jiang" <<'JIANG'
public Int read() {
    Int v! = 0;
    unsafe { Int*! ptr = v$.mut_ptr(); ptr$.set(12); }
    v
}
JIANG
    cache="$dir/pointers"
    step pointer 42 3
    repeat pointer_repeat 42
    perl -0pi -e 's/set\(12\)/set(13)/' "$dir/lib.jiang"
    step pointer_edit 43 1
    repeat pointer_changed 43

    # 只由析构函数使用提供方。撤掉最后一次清理后应移除提供方。
    cache="$dir/cleanup"
    cat >"$dir/lib.jiang" <<'JIANG'
import dep = "./dep.jiang";
struct Resource: Movable {
    Int*! drops;
    deinit(self) { unsafe { self.drops$.set(self.drops$.get() + dep.bump()); } }
}
Void consume(Int&! drops) { Resource owned = Resource(drops = unsafe { drops$.mut_ptr() }); }
public Int read() { Int drops! = 0; consume(drops$.mut_ref()); drops }
JIANG
    printf '%s\n' 'public Int bump() { 12 }' >"$dir/dep.jiang"
    units=4
    step cleanup 42 4
    repeat cleanup_repeat 42
    printf '%s\n' 'public Int bump() { 13 }' >"$dir/dep.jiang"
    step cleanup_edit 43 1
    repeat cleanup_changed 43
    perl -0pi -e 's/consume\(drops\$\.mut_ref\(\)\);//' "$dir/lib.jiang"
    units=3
    step cleanup_removed 30 1
    repeat cleanup_last 30

    # 声明文件与使用方分开。字段布局不变，新增析构仍须补入两次清理和唯一的提供方。
    cache="$dir/nested"
    cat >"$dir/lib.jiang" <<'JIANG'
import data = "./new.jiang";
struct Pair: Movable { data.Resource first; data.Resource second; }
Void consume(Int&! drops) {
    Int*! ptr = unsafe { drops$.mut_ptr() };
    Pair owned = Pair(first = data.Resource(drops = ptr), second = data.Resource(drops = ptr));
}
public Int read() { Int drops! = 0; consume(drops$.mut_ref()); drops }
JIANG
    printf '%s\n' 'public Int bump() { 12 }' >"$dir/dep.jiang"
    printf '%s\n' 'import dep = "./dep.jiang";' 'public struct Resource: Movable { public Int*! drops; }' >"$dir/plain"
    cp "$dir/plain" "$dir/new.jiang"
    step no_drop 30 3
    repeat no_drop_repeat 30
    sed 's/; }/; deinit(self) { unsafe { self.drops$.set(self.drops$.get() + dep.bump()); } } }/' \
      "$dir/plain" >"$dir/new.jiang"
    units=5
    step added_drop 54 3
    repeat nested_repeat 54
    perl -0pi -e 's/dep\.bump\(\)/dep.bump() + 2/' "$dir/new.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step edited_drop 58 1
    repeat edited_repeat 58
    cp "$dir/plain" "$dir/new.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    units=3
    step lost_drop 30 1
    repeat lost_repeat 30

    # 未被调用的函数也不能继续移出新增析构的记录字段。诊断位置及旧输出均须保持。
    cache="$dir/partial"
    cat >"$dir/lib.jiang" <<'JIANG'
import dep = "./dep.jiang";
struct Holder: Movable { dep.Resource resource; }
Int^ take(Holder holder) { holder.resource.value }
public Int read() { 12 }
JIANG
    printf '%s\n' 'public struct Resource: Movable { public Int^ value; }' >"$dir/dep.jiang"
    step partial 42 3
    repeat partial_repeat 42
    perl -0pi -e 's/; }/; deinit(self) {} }/' "$dir/dep.jiang"
    invalid partial_move_from_deinit_type 42 --check
    invalid partial_move_from_deinit_type 42
    perl -0pi -e 's/deinit\(self\) \{\} //' "$dir/dep.jiang"
    repeat partial_restored 42

    # 签名相同但导入改指。先检查覆盖接口，构建仍须重新查找存储的提供方。
    cache="$dir/redirect"
    units=4
    read_data 'dep.a'
    printf '%s\n' 'public Int a! = 3 * 4;' >"$dir/dep.jiang"
    step expression 42 4
    repeat expression_repeat 42
    perl -0pi -e 's/dep\.jiang/new.jiang/' "$dir/lib.jiang"
    printf '%s\n' 'public Int a! = 3 + 4;' >"$dir/new.jiang"
    "$JIANGC" --check --mode "$mode" --artifact-cache-dir "$cache" "$dir/main.jiang"
    step redirect 37 2
    repeat redirect_repeat 37
    printf '%s\n' 'Int x! = 6;' 'public Int a! = x + 2;' >"$dir/new.jiang"
    invalid comptime_global_not_supported 37
    printf 'PASS %s private bytes, ordered globals, permissions, evaluation and cleanup writes\n' "$mode"
  done
)

# 两个调用方共享泛型和全局存储。只更改一个函数体时，另一调用方及入口必须复用对象。
check_file_objects() {
  local fixture="$WORK_DIR/file units" cache="$WORK_DIR/file cache" mode log output
  mkdir -p "$fixture"
  cat >"$fixture/main.jiang" <<'JIANG'
alias left = import "./left.jiang";
alias right = import "./right.jiang";
Int main() { left.read() + right.read() }
JIANG
  cat >"$fixture/original" <<'JIANG'
public Int x! = 1;
public T identity<T>(T value) { value }
JIANG
  printf '%s\n' 'alias shared = import "./common.jiang";' \
    'public Int read() { shared.identity<Int>(shared.x + 20) }' >"$fixture/right.jiang"
  for mode in debug release; do
    log="$fixture/$mode.log"
    output="$fixture/$mode"
    cp "$fixture/original" "$fixture/common.jiang"
    cp "$fixture/right.jiang" "$fixture/left.jiang"
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
    require_stat_eq "$log" artifact_object_miss 4
    require_stat_eq "$log" artifact_object_hit 0
    expect_exit "$output" 42
    sed 's/+ 20/+ 21/' "$fixture/right.jiang" >"$fixture/left.jiang"
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
    require_stat_eq "$log" artifact_object_hit 3
    require_stat_eq "$log" artifact_object_miss 1
    expect_exit "$output" 43
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
    if [ "$(uname -s)" = Darwin ]; then
      require_output_hit "$log"
    else
      require_stat_eq "$log" artifact_object_hit 4
    fi
    require_stat_eq "$log" artifact_object_miss 0
    expect_exit "$output" 43
    sed 's/x! = 1/x! = 2/' "$fixture/original" >"$fixture/common.jiang"
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
    require_stat_eq "$log" artifact_object_hit 3
    require_stat_eq "$log" artifact_object_miss 1
    expect_exit "$output" 45
  done
}

# 不同对象引用同一标记，同时验证名义声明和泛型特化。
check_type_ids() {
  local fixture="$WORK_DIR/type ids" cache="$WORK_DIR/type cache" mode log output owner
  mkdir -p "$fixture"
  cat >"$fixture/entry" <<'JIANG'
alias left = import "./left.jiang";
alias right = import "./right.jiang";
struct Unused { Int x; }
TypeID unreachable() { return Unused$.type_id(); }
Int main() {
    if (left.marker() != right.marker() || left.marker() != Int$.type_id()) { return 1; }
    if (left.local() == right.local()) { return 2; }
    if (left.box() != right.box() || left.box() == left.Box<UInt>$.type_id()) { return 3; }
    return left.code();
}
JIANG
  cat >"$fixture/original" <<'JIANG'
struct Same { Int x; }
public TypeID local() { return Same$.type_id(); }
public TypeID marker() { return Int$.type_id(); }
JIANG
  cp "$fixture/original" "$fixture/right.jiang"
  cat >>"$fixture/right.jiang" <<'JIANG'
alias left = import "./left.jiang";
public TypeID box() { return left.Box<Int>$.type_id(); }
JIANG
  cat >>"$fixture/original" <<'JIANG'
public struct Box<T> { T value; }
public TypeID box() { return Box<Int>$.type_id(); }
public Int code() { return 42; }
JIANG
  for mode in debug release; do
    log="$fixture/$mode.log"
    output="$fixture/$mode"
    cp "$fixture/entry" "$fixture/main.jiang"
    cp "$fixture/original" "$fixture/left.jiang"
    "$JIANGC" --mode "$mode" --emit-llvm "$fixture/main.jiang" >"$output.ll"
    [ "$(grep -c '^@\.jiang\.type\..* = internal global i8 0' "$output.ll")" = 5 ] \
      || fail "unexpected type markers in $output.ll"
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
    expect_exit "$output" 42
    sed 's/return 42/return 43/' "$fixture/original" >"$fixture/left.jiang"
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
    require_stat_ge "$log" artifact_object_hit 3
    require_stat_eq "$log" artifact_object_miss 1
    expect_exit "$output" 43
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
    require_stat_eq "$log" artifact_object_miss 0
    expect_exit "$output" 43
    # 依次撤掉共享标记的引用，验证原定义不再可达时其余单元仍能链接。
    for owner in left right; do
      sed "s/$owner\.marker()/Int\$.type_id()/g" "$fixture/entry" >"$fixture/main.jiang"
      compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
      expect_exit "$output" 43
    done
  done
}

# 新增不可达类型会改变驻留次序，不能改变另一个文件中虚表和适配器的类型标记。
check_receiver_ids() {
  local fixture="$WORK_DIR/receiver ids" cache="$WORK_DIR/receiver cache" mode log output
  mkdir -p "$fixture"
  cat >"$fixture/entry" <<'JIANG'
alias dispatch = import "./dispatch.jiang";
// extra
Int main() {
    if (dispatch.Box$.type_id().raw_value() == 0) { return 1; }
    return dispatch.invoke();
}
JIANG
  cat >"$fixture/dispatch.jiang" <<'JIANG'
trait Value { @life() Int value(self); }
public struct Box: Value {
    Int data;
    @life() Int value(self) { self.data }
}
public Int invoke() {
    Box box = Box(data = 42);
    Value.Any& any = Value$.ref(box);
    RawFn<Int, Value.Receiver> method = any.value;
    return method(any.receiver);
}
JIANG
  for mode in debug release; do
    output="$fixture/$mode"
    log="$output.log"
    cp "$fixture/entry" "$fixture/main.jiang"
    "$JIANGC" --mode "$mode" --emit-llvm "$fixture/main.jiang" >"$output.ll"
    [ "$(grep -c '^@\.jiang\.type\..* = internal global i8 0' "$output.ll")" = 1 ] \
      || fail "receiver and TypeID must share a marker"
    grep -q ' = internal constant .*ptrtoint (ptr @\.jiang\.type\.' "$output.ll" \
      || fail "missing receiver marker relocation"
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
    expect_exit "$output" 42
    sed 's|^// extra$|struct Unused { Int[7] n; }|' "$fixture/entry" >"$fixture/main.jiang"
    compile_executable "$JIANGC" "$cache" "$log" "$output" "$fixture/main.jiang" "$mode"
    require_stat_ge "$log" artifact_object_hit 2
    require_stat_eq "$log" artifact_object_miss 0
    expect_exit "$output" 42
  done
}

check_global_only_dependency() {
  local fixture="$WORK_DIR/global-only"
  local app="$fixture/app"
  local dependency="$fixture/globals"
  local cache="$WORK_DIR/global-only-cache"
  mkdir -p "$app" "$dependency"
  printf '%s\n' \
    '#doc(module)' '    显式加载只包含全局变量的依赖包。' '#end' \
    '#package {' \
    '    name = "app"; root = "main.jiang";' \
    '    dependencies { globals = "../globals"; }' \
    '}' >"$app/package.jiang"
  printf '%s\n' \
    'import globals;' \
    '' \
    'Int main() {' \
    '    globals.value - 7' \
    '}' >"$app/main.jiang"
  printf '%s\n' \
    '#doc(module)' '    声明缓存回归的包入口。' '#end' \
    '#package { name = "globals"; root = "globals.jiang"; }' >"$dependency/package.jiang"
  printf '%s\n' 'public Int value! = 7;' >"$dependency/globals.jiang"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/global-only-cold.log" \
    "$WORK_DIR/global-only-cold" "$app"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/global-only-hot.log" \
    "$WORK_DIR/global-only-hot" "$app"
  require_stat_eq "$WORK_DIR/global-only-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/global-only-hot.log" artifact_emitted_units 0
  expect_exit "$WORK_DIR/global-only-cold" 0
  expect_exit "$WORK_DIR/global-only-hot" 0
}

check_public_alias_dependency() {
  local fixture="$WORK_DIR/public-alias"
  local cache="$WORK_DIR/public-alias-cache"
  mkdir -p "$fixture"
  printf '%s\n' \
    '#doc(module)' '    声明缓存回归的包入口。' '#end' \
    '#package { name = "public_alias"; root = "main.jiang"; }' >"$fixture/package.jiang"
  printf '%s\n' \
    'import dep = "./dep.jiang";' \
    '' \
    'Int main() {' \
    '    dep.Number(value = 0).value' \
    '}' >"$fixture/main.jiang"
  printf '%s\n' \
    'import api = "./api.jiang";' \
    '' \
    'public alias Number = api.middle.Number;' >"$fixture/dep.jiang"
  printf '%s\n' \
    'public import middle = "./middle.jiang";' >"$fixture/api.jiang"
  printf '%s\n' \
    'public alias * = import "./leaf.jiang";' >"$fixture/middle.jiang"
  printf '%s\n' \
    'public struct Number {' \
    '    public Int value;' \
    '}' >"$fixture/leaf.jiang"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/public-alias-cold.log" \
    "$WORK_DIR/public-alias-cold" "$fixture"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/public-alias-hot.log" \
    "$WORK_DIR/public-alias-hot" "$fixture"
  require_stat_eq "$WORK_DIR/public-alias-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/public-alias-hot.log" artifact_emitted_units 0
  expect_exit "$WORK_DIR/public-alias-cold" 0
  expect_exit "$WORK_DIR/public-alias-hot" 0
}

check_deferred_const_instances() {
  local fixture="$WORK_DIR/deferred-const"
  local cache="$WORK_DIR/deferred-const-cache"
  local prefix="$WORK_DIR/deferred-const"
  cp -R "$ROOT_DIR/test/compiler/fixture/deferred_const_cache" "$fixture"
  check_only "$cache" "$prefix-check-cold.log" "$fixture/main.jiang"
  check_only "$cache" "$prefix-check-hot.log" "$fixture/main.jiang"
  require_stat_eq "$prefix-check-hot.log" artifact_group_check_hit 1
  require_stat_eq "$prefix-check-hot.log" artifact_parsed_sources 0
  require_stat_eq "$prefix-check-hot.log" artifact_restored_sources 2
  compile_executable "$JIANGC" "$cache" "$prefix-cold.log" "$prefix-cold" "$fixture/main.jiang"
  expect_exit "$prefix-cold" 68
  require_stat_eq "$prefix-cold.log" artifact_template_loaded 1
  compile_executable "$JIANGC" "$cache" "$prefix-hot.log" "$prefix-hot" "$fixture/main.jiang"
  expect_exit "$prefix-hot" 68
  require_stat_eq "$prefix-hot.log" artifact_emitted_units 0
  require_stat_eq "$prefix-hot.log" artifact_reused_units 2
  require_stat_eq "$prefix-hot.log" artifact_frontend_count 0
  require_stat_eq "$prefix-hot.log" artifact_link_count 1
  cp "$fixture/library_changed.jiang" "$fixture/library.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-changed.log" "$prefix-changed" "$fixture/main.jiang"
  expect_exit "$prefix-changed" 80
  require_stat_ge "$prefix-changed.log" artifact_emitted_units 1
  compile_executable "$JIANGC" "$cache" "$prefix-changed-hot.log" "$prefix-changed" "$fixture/main.jiang"
  expect_exit "$prefix-changed" 80
  require_output_hit "$prefix-changed-hot.log"
  cp "$ROOT_DIR/test/compiler/fixture/deferred_const_cache/library.jiang" "$fixture/library.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-restored.log" "$prefix-restored" "$fixture/main.jiang"
  expect_exit "$prefix-restored" 68
  cp "$fixture/library_helper_changed.jiang" "$fixture/library.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-helper.log" "$prefix-helper" "$fixture/main.jiang"
  expect_exit "$prefix-helper" 74
  cp "$fixture/library_failed.jiang" "$fixture/library.jiang"
  local attempt
  for attempt in 1 2; do
    if compile_executable "$JIANGC" "$cache" "$prefix-failed-$attempt.log" \
      "$prefix-failed" "$fixture/main.jiang"; then
      fail "failed const instance unexpectedly compiled"
    fi
    grep -q 'comptime_assertion_failed' "$prefix-failed-$attempt.log" \
      || fail "const instance failure diagnostic missing"
  done
  cp "$ROOT_DIR/test/compiler/fixture/deferred_const_cache/library.jiang" "$fixture/library.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-retry.log" "$prefix-retry" "$fixture/main.jiang"
  expect_exit "$prefix-retry" 68
}

check_member_alias_interface() {
  local cache="$WORK_DIR/member-alias-cache"
  local input="$ROOT_DIR/test/lang/import/run/alias_member_public.jiang"
  check_only "$cache" "$WORK_DIR/member-alias-cold.log" "$input"
  check_only "$cache" "$WORK_DIR/member-alias-hot.log" "$input"
  require_stat_ge "$WORK_DIR/member-alias-hot.log" artifact_interface_hit 1
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/member-alias-run.log" \
    "$WORK_DIR/member-alias-run" "$input"
  expect_exit "$WORK_DIR/member-alias-run" 0
}

check_namespace_wildcard() {
  local form="${1:-wildcard}"
  local fixture="$WORK_DIR/namespace-$form"
  local cache="$WORK_DIR/namespace-$form-cache"
  local prefix="$WORK_DIR/namespace-$form"
  cp -R "$ROOT_DIR/test/compiler/fixture/namespace_wildcard" "$fixture"
  if [ "$form" = named ]; then
    cp "$fixture/api_named.jiang" "$fixture/api.jiang"
  fi
  if [ "$form" = async ] || [ "$form" = global ] || [ "$form" = lambda ] \
    || [ "$form" = trait ] || [ "$form" = trait_extension ] \
    || [ "$form" = trait_extension_concrete ]; then
    cp "$fixture/right_$form.jiang" "$fixture/right.jiang"
  fi
  if [ "$form" = async_unused ]; then
    cp "$fixture/right_async.jiang" "$fixture/right.jiang"
    cp "$fixture/main_async_unused.jiang" "$fixture/main.jiang"
  fi
  cp "$fixture/settings.jiang" "$fixture/settings_left.jiang"
  local input="$fixture/main.jiang"
  check_only "$cache" "$prefix-cold.log" "$input"
  check_only "$cache" "$prefix-hot.log" "$input"
  if [ "$(stat_value "$prefix-hot.log" artifact_group_check_hit)" = 1 ]; then
    require_stat_eq "$prefix-hot.log" artifact_parsed_sources 0
    require_stat_ge "$prefix-hot.log" artifact_restored_sources 1
  else
    require_stat_ge "$prefix-hot.log" artifact_interface_hit 1
  fi
  compile_executable "$JIANGC" "$cache" "$prefix-left.log" "$prefix-left" "$input"
  expect_exit "$prefix-left" 41
  cp "$fixture/settings_right.jiang" "$fixture/settings.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-right.log" "$prefix-right" "$input"
  expect_exit "$prefix-right" 42
  compile_executable "$JIANGC" "$cache" "$prefix-right-hot.log" "$prefix-right-hot" "$input"
  expect_exit "$prefix-right-hot" 42
  require_stat_eq "$prefix-right-hot.log" artifact_emitted_units 0
  cp "$fixture/settings_left.jiang" "$fixture/settings.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-left-again.log" "$prefix-left-again" "$input"
  expect_exit "$prefix-left-again" 41
}

check_namespace_named() {
  check_namespace_wildcard named
}

check_namespace_async() {
  check_namespace_wildcard async
}

check_namespace_async_unused() {
  check_namespace_wildcard async_unused
}

check_namespace_lambda() {
  check_namespace_wildcard lambda
}

check_namespace_global() {
  check_namespace_wildcard global
}

check_namespace_trait() {
  check_namespace_wildcard trait
}

check_namespace_trait_extension() {
  check_namespace_wildcard trait_extension
}

check_namespace_trait_extension_concrete() {
  check_namespace_wildcard trait_extension_concrete
}

check_attribute_alias_interface() {
  local cache="$WORK_DIR/attribute-alias-cache"
  local input="$ROOT_DIR/test/lang/generic/run/alias_attribute_import.jiang"
  check_only "$cache" "$WORK_DIR/attribute-alias-cold.log" "$input"
  check_only "$cache" "$WORK_DIR/attribute-alias-hot.log" "$input"
  # 完整检查证明命中时无须逐签名恢复，两个文件的接口都应已装入。
  require_stat_eq "$WORK_DIR/attribute-alias-hot.log" artifact_group_check_hit 1
  require_stat_eq "$WORK_DIR/attribute-alias-hot.log" artifact_restored_sources 2
  require_stat_eq "$WORK_DIR/attribute-alias-hot.log" artifact_parsed_sources 0
  require_stat_eq "$WORK_DIR/attribute-alias-hot.log" artifact_parsed_bodies 0
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/attribute-alias-run.log" \
    "$WORK_DIR/attribute-alias-run" "$input"
  expect_exit "$WORK_DIR/attribute-alias-run" 0
  local invalid="$ROOT_DIR/test/lang/generic/fail/alias_attribute_import_no_leak.jiang"
  if check_only "$cache" "$WORK_DIR/attribute-alias-private.log" "$invalid"; then
    fail "function attribute alias leaked into its module after interface restore"
  fi
  grep -q 'unresolved_type' "$WORK_DIR/attribute-alias-private.log" \
    || fail "expected unresolved_type for function-local alias"
}

check_trait_interface() {
  local fixture="$WORK_DIR/trait-interface"
  local cache="$WORK_DIR/trait-interface-cache"
  mkdir -p "$fixture"
  printf '%s\n' \
    '#doc(module)' '    声明缓存回归的包入口。' '#end' \
    '#package { name = "trait_interface"; root = "main.jiang"; }' >"$fixture/package.jiang"
  printf '%s\n' \
    'import dep = "./dep.jiang";' \
    '' \
    'Int main() {' \
    '    dep.Id id! = dep.Id(index = 0);' \
    '    dep.write_u64<dep.Id>(id$.mut_ref());' \
    '    id.normalize(0)' \
    '}' >"$fixture/main.jiang"
  printf '%s\n' \
    'public trait Indexable {' \
    '    Int to_index(self);' \
    '    Self from_index(Int index);' \
    '    Int doubled(self) {' \
    '        self.to_index() + self.to_index()' \
    '    }' \
    '    Int normalize(self, UInt8 value);' \
    '    Int normalize(self, Int value) {' \
    '        self.normalize(UInt8(value))' \
    '    }' \
    '}' >"$fixture/trait.jiang"
  printf '%s\n' \
    'import contract = "./trait.jiang";' \
    '' \
    'public struct Id: contract.Indexable, Hasher {' \
    '    public Int index;' \
    '' \
    '    public Int to_index(self) {' \
    '        self.index' \
    '    }' \
    '' \
    '    public Id from_index(Int index) {' \
    '        Id(index = index)' \
    '    }' \
    '' \
    '    public Int normalize(self, UInt8 value) {' \
    '        Int(value)' \
    '    }' \
    '' \
    '    public Void write(Self&! self, UInt8[]& bytes) {}' \
    '    public Void write(Self&! self, UInt8 value) {}' \
    '    public UInt64 finish(self) { 0 }' \
    '}' \
    '' \
    'public Void write_u64<H: Hasher>(H&! value) {' \
    '    value.write(UInt64(0));' \
    '}' \
    '' \
    'Int private_helper() {' \
    '    1' \
    '}' >"$fixture/dep.jiang"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/trait-interface-cold.log" \
    "$WORK_DIR/trait-interface-cold" "$fixture"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/trait-interface-hot.log" \
    "$WORK_DIR/trait-interface-hot" "$fixture"
  require_stat_eq "$WORK_DIR/trait-interface-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/trait-interface-hot.log" artifact_emitted_units 0
  expect_exit "$WORK_DIR/trait-interface-cold" 0
  expect_exit "$WORK_DIR/trait-interface-hot" 0
  perl -0pi -e 's/Int private_helper\(\) \{\n    1\n\}/Int private_helper() {\n    2\n}/' \
    "$fixture/dep.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/trait-interface-private.log" \
    "$WORK_DIR/trait-interface-private" "$fixture"
  require_stat_eq "$WORK_DIR/trait-interface-private.log" artifact_emitted_units 1
  expect_exit "$WORK_DIR/trait-interface-private" 0
  perl -0pi -e 's/Int private_helper\(\)/public Int private_helper()/' "$fixture/dep.jiang"
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/trait-interface-public.log" \
    "$WORK_DIR/trait-interface-public" "$fixture"
  require_stat_ge "$WORK_DIR/trait-interface-public.log" artifact_emitted_units 1
  expect_exit "$WORK_DIR/trait-interface-public" 0
}

check_concurrent_publish() {
  local input="$ROOT_DIR/test/lang/package/run/source_dependency_app"
  local cache="$WORK_DIR/concurrent-cache"
  local pid_a
  local pid_b

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/concurrent-a.log" \
    "$WORK_DIR/concurrent-a" "$input" &
  pid_a=$!
  compile_executable "$JIANGC" "$cache" "$WORK_DIR/concurrent-b.log" \
    "$WORK_DIR/concurrent-b" "$input" &
  pid_b=$!
  wait "$pid_a" || fail "first concurrent compiler failed"
  wait "$pid_b" || fail "second concurrent compiler failed"
  expect_exit "$WORK_DIR/concurrent-a" 52
  expect_exit "$WORK_DIR/concurrent-b" 52
  local emitted_total
  local object_count
  emitted_total="$((
    $(stat_value "$WORK_DIR/concurrent-a.log" artifact_emitted_units)
    + $(stat_value "$WORK_DIR/concurrent-b.log" artifact_emitted_units)
  ))"
  object_count="$(find "$cache" -type f -name '*.o' | wc -l | tr -d ' ')"
  local compiled=0 frontends=0 log
  for log in "$WORK_DIR/concurrent-a.log" "$WORK_DIR/concurrent-b.log"; do
    compiled="$((compiled + $(stat_value "$log" artifact_object_miss)))"
    frontends="$((frontends + $(stat_value "$log" artifact_frontend_count)))"
    require_stat_eq "$log" artifact_link_count 1
  done
  [ "$frontends" = 1 ] || fail "same cold target entered the frontend $frontends times"
  [ "$compiled" = "$object_count" ] || fail "concurrent compilers built $compiled units for $object_count objects"
  [ "$emitted_total" = "$object_count" ] \
    || fail "concurrent compilers emitted ${emitted_total} units for ${object_count} objects"
  require_no_temporary_files "$cache"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/concurrent-hot.log" \
    "$WORK_DIR/concurrent-hot" "$input"
  require_stat_eq "$WORK_DIR/concurrent-hot.log" artifact_object_miss 0
  require_stat_eq "$WORK_DIR/concurrent-hot.log" artifact_object_stale 0
  require_stat_eq "$WORK_DIR/concurrent-hot.log" artifact_emitted_units 0
}

check_backend_emission() {
  local input="$ROOT_DIR/test/lang/package/run/source_dependency_app"
  local cache="$WORK_DIR/backend-emission-cache"
  local failed_cache="$WORK_DIR/backend-failed-unit-cache"
  local repeat_cache="$WORK_DIR/backend-failed-unit-repeat-cache"
  local output="$WORK_DIR/backend-emission"
  local failed_output="$WORK_DIR/backend-failed-unit"

  "$JIANGC" --artifact-cache-dir "$cache" --artifact-stats \
    -o "$output" "$input" >"$WORK_DIR/backend-emission.log" 2>&1
  expect_exit "$output" 52
  require_stat_ge "$WORK_DIR/backend-emission.log" artifact_emitted_units 2

  "$JIANGC" --artifact-cache-dir "$cache" --artifact-stats \
    -o "$output" "$input" >"$WORK_DIR/backend-emission-hot.log" 2>&1
  require_output_hit "$WORK_DIR/backend-emission-hot.log"
  require_no_temporary_files "$cache"

  # 由真实的驱动入口拒绝第一个单元，记录是否误入链接，重试时使用同一驱动和缓存。
  local driver="$WORK_DIR/fail-unit" root log
  export REAL_DRIVER
  REAL_DRIVER="$(command -v "${LLVM_CLANG:-clang}")"
  cat >"$driver" <<'EOF'
#!/bin/sh
set -eu
if [ "${FAIL_UNIT:-}" = 1 ]; then
  case " $* " in
    *" -c "*) case "$*" in
      */0.ll) echo 'failed compiling unit 0' >&2; exit 1 ;;
    esac ;;
    *) touch "$LINKED"; exit 1 ;;
  esac
fi
exec "$REAL_DRIVER" "$@"
EOF
  chmod +x "$driver"
  for root in "$failed_cache" "$repeat_cache"; do
    log="$root.log"
    if FAIL_UNIT=1 LINKED="$WORK_DIR/linked" "$JIANGC" --linker "$driver" --artifact-cache-dir "$root" \
        --artifact-stats -o "$failed_output" "$input" >"$log" 2>&1; then
      fail "failed object compilation unexpectedly succeeded"
    fi
    grep -x 'failed compiling unit 0' "$log" >"$log.diagnostic"
    [ ! -e "$failed_output" ] && [ ! -e "$WORK_DIR/linked" ] || fail "failed object reached linking"
    [ -z "$(find "$root" -type f \( -name '*.jiangbuild' -o -name '*.o' \) -print -quit)" ] \
      || fail "failed backend emission published build state"
    require_no_temporary_files "$root"
  done
  cmp "$failed_cache.log.diagnostic" "$repeat_cache.log.diagnostic"

  "$JIANGC" --linker "$driver" --artifact-cache-dir "$failed_cache" --artifact-stats \
    -o "$failed_output" "$input" >"$WORK_DIR/backend-failed-unit-retry.log" 2>&1
  require_stat_ge "$WORK_DIR/backend-failed-unit-retry.log" artifact_emitted_units 2
  require_stat_eq "$WORK_DIR/backend-failed-unit-retry.log" artifact_object_hit 0
  expect_exit "$failed_output" 52
  require_no_temporary_files "$failed_cache"
}

check_explicit_cache_clean() {
  local input="$WORK_DIR/clean.jiang"
  local cache="$WORK_DIR/clean-cache"
  write_object_fixture "$input"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/clean-cold.log" \
    "$WORK_DIR/clean-cold" "$input"
  [ -d "$cache" ] || fail "cold build did not create cache root"
  "$JIANGC" --artifact-cache-dir "$cache" --clean-artifact-cache
  [ ! -e "$cache" ] || fail "explicit cache clean left cache root behind"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/clean-rebuild.log" \
    "$WORK_DIR/clean-rebuild" "$input"
  require_stat_ge "$WORK_DIR/clean-rebuild.log" artifact_emitted_units 1
}

check_failed_link_discards_manifest() {
  local source="$WORK_DIR/failed-link.jiang"
  local cache="$WORK_DIR/failed-link-cache"
  local output="$WORK_DIR/failed-link"
  write_object_fixture "$source"

  if "$JIANGC" --artifact-cache-dir "$cache" --artifact-stats \
    --linker "$WORK_DIR/missing-linker" -o "$output" "$source" \
    >"$WORK_DIR/failed-link.log" 2>&1
  then
    fail "missing linker unexpectedly succeeded"
  fi
  [ -z "$(find "$cache" -type f -name '*.jiangbuild' -print -quit)" ] \
    || fail "failed link published build state"

  compile_executable "$JIANGC" "$cache" "$WORK_DIR/failed-link-retry.log" \
    "$output" "$source"
  require_stat_ge "$WORK_DIR/failed-link-retry.log" artifact_emitted_units 1
  require_stat_eq "$WORK_DIR/failed-link-retry.log" artifact_object_hit 0
  expect_exit "$output" 0
}

# 使用真实链接命令做同步点。仅改变间接依赖中的私有函数，旧对象和输出仍然等价。
check_source_change_before_link() (
  local fixture="$WORK_DIR/source-change-fixture"
  local input="$fixture/package/run/source_dependency_app"
  local dependency="$fixture/package/check/source_dependency_util/util.jiang"
  local cache="$WORK_DIR/source-change-cache" output="$WORK_DIR/source-change"
  local driver="$fixture/driver" log="$WORK_DIR/source-change.log" image
  mkdir -p "$fixture"
  cp -R "$ROOT_DIR/test/lang/package" "$fixture/package"
  export REAL_DRIVER
  REAL_DRIVER="$(command -v "${LLVM_CLANG:-clang}")"
  cat >"$driver" <<'EOF'
#!/bin/sh
set -eu
case " $* " in
  *" -c "*) ;;
  *) if [ -n "${CHANGED_DEPENDENCY:-}" ]; then
       perl -0pi -e 's/Int hidden\(\) \{\n    98\n\}/Int hidden() {\n    97\n}/ or die "missing fixture"' "$CHANGED_DEPENDENCY"
     fi ;;
esac
exec "$REAL_DRIVER" "$@"
EOF
  chmod +x "$driver"
  build_changed() {
    "$JIANGC" --linker "$driver" --artifact-cache-dir "$cache" --artifact-stats -o "$output" "$input" >"$1" 2>&1
  }
  build_changed "$WORK_DIR/source-change-seed.log"
  expect_exit "$output" 52
  image="$(find "$cache" -name '*.jiangbuild' -type f)"
  cp "$image" "$fixture/before"
  cp "$output" "$fixture/output"
  perl -0pi -e 's/Int hidden\(\) \{\n    99\n\}/Int hidden() {\n    98\n}/' "$dependency"
  if CHANGED_DEPENDENCY="$dependency" build_changed "$log"; then
    fail "source change before link unexpectedly succeeded"
  fi
  grep -Fq 'input changed during compilation' "$log" || fail "source-change diagnostic missing"
  cmp "$output" "$fixture/output"
  cmp "$image" "$fixture/before"
  expect_exit "$output" 52
  require_no_temporary_files "$cache"
  build_changed "$WORK_DIR/source-change-retry.log"
  require_stat_ge "$WORK_DIR/source-change-retry.log" artifact_emitted_units 1
  expect_exit "$output" 52
  printf 'PASS dependency edit during link, retained output and manifest, retry\n'
)

# 原生回调绕过宿主直接读磁盘。每轮重新展开，随后按本轮结果复核普通定义、转换和对象。
check_dialect_cache_isolation() (
  local dir="$WORK_DIR/language" cache="$WORK_DIR/dialect-cache" output="$WORK_DIR/dialect-app"
  local input="$dir/run/language_aliases" helper="$dir/fixtures/language/policy.jiang" log image object
  mkdir -p "$dir/run" "$dir/fixtures"
  cp -R "$ROOT_DIR/test/rebuild/run/language_aliases" "$input"
  cp -R "$ROOT_DIR/test/rebuild/fixtures/language" "$dir/fixtures/language"
  cat >"$input/main.jiang" <<'JIANG'
alias plain = import "plain.jiang";
alias one = import "one.schema";
alias two = import "two.table";
Int main() {
    Int? value = #doc { answer };
    (value ?? 0) + #asm { nested #doc.query { answer } } + one.first() + two.second() + plain.zero()
}
JIANG
  printf 'public Int zero() { 0 }\npublic Int unused() { 7 }\n' >"$input/plain.jiang"
  sed 's/return builder.integer(input.name_span, "20");/return builder.integer(input.name_span, policy.number());/' \
    "$dir/fixtures/language/model.jiang" >"$dir/model"
  cp "$dir/model" "$dir/fixtures/language/model.jiang"
  cat >>"$helper" <<'JIANG'
import std;
@life()
public UInt8[]& number() {
    UInt8[]^ selector = try std.fs.read_all("selector") catch { return "0"; };
    UInt8[]^ value = try std.fs.read_all(selector[..]) catch { return "0"; };
    if (value.length == 1 && value[0] == 49) { return "21"; }
    return "20";
}
JIANG
  printf left >"$dir/selector"
  printf 0 >"$dir/left"
  printf 1 >"$dir/right"
  build_language() {
    log="$dir/$1.log"
    shift
    (cd "$dir" && "$JIANGC" --artifact-cache-dir "$cache" --artifact-stats \
      -o "$output" "$@" "$input") >"$log" 2>&1
  }
  check_language() {
    local phase="$1" expected="$2"
    shift 2
    build_language "$phase" "$@"
    require_stat_eq "$log" artifact_output_hit 0
    require_stat_eq "$log" artifact_frontend_count 1
    expect_exit "$output" "$expected"
  }
  reject_language() {
    local phase="$1"
    if build_language "$phase"; then fail "accepted invalid language $phase"; fi
    if (cache="$dir/$phase-cache"; build_language "${phase}_clean"); then fail "accepted clean $phase"; fi
    cmp "$dir/$phase.log" "$dir/${phase}_clean.log"
    cmp "$output" "$dir/before"
    cmp "$image" "$dir/saved"
  }
  # 只声明语言映射时，未调用的实现不应阻止热交付。即使实现损坏也无需加载。
  (
    input="$dir/run/plain"
    cache="$dir/plain-cache"
    output="$dir/plain-app"
    mkdir -p "$input"
    cp "$dir/run/language_aliases/package.jiang" "$input/package.jiang"
    printf 'Int main() { 17 }\n' >"$input/main.jiang"
    build_language plain-cold
    expect_exit "$output" 17
    cp "$helper" "$dir/plain-policy"
    printf 'public Int invalid(\n' >"$helper"
    build_language plain-warm
    require_stat_eq "$log" artifact_output_hit 1
    require_stat_eq "$log" artifact_frontend_count 0
    expect_exit "$output" 17
    cp "$dir/plain-policy" "$helper"
  )
  check_language cold 42
  check_language warm 42
  require_stat_ge "$log" artifact_check_hit 1
  require_stat_ge "$log" artifact_core_hit 1
  require_stat_ge "$log" artifact_reference_hit 1
  require_stat_eq "$log" artifact_emitted_units 0
  require_stat_eq "$log" artifact_reused_units 4
  printf 0 >"$dir/right"
  check_language unread 42
  require_stat_eq "$log" artifact_module_writes 0
  printf right >"$dir/selector"
  check_language equal 42
  require_stat_eq "$log" artifact_emitted_units 0
  printf 1 >"$dir/left"
  check_language detached 42
  require_stat_eq "$log" artifact_emitted_units 0
  printf 1 >"$dir/right"
  printf 'int extra(void) { return 0; }\n' | "$CC_BIN" -x c -c -o "$dir/extra.o" -
  check_language changed 44 --link-arg "$dir/extra.o"
  require_stat_eq "$log" artifact_module_writes 1
  require_stat_eq "$log" artifact_object_miss 1
  require_stat_eq "$log" artifact_emitted_units 1
  require_stat_eq "$log" artifact_reused_units 3
  (cache="$dir/clean"; output="$dir/clean-app"; check_language fresh 44 --link-arg "$dir/extra.o")
  for object in "$dir/clean"/*.o; do cmp "$object" "$cache/${object##*/}"; done
  image="$(find "$cache" -name '*.jiangbuild')"
  cp "$output" "$dir/before"
  cp "$image" "$dir/saved"
  cp "$helper" "$dir/original"
  printf 'public Int invalid(\n' >"$helper"
  reject_language broken
  grep -Fq 'policy.jiang' "$log" || fail "missing provider diagnostic"
  cp "$dir/original" "$helper"
  cp "$input/package.jiang" "$dir/package"
  sed 's/"table"/"other"/' "$dir/package" >"$input/package.jiang"
  reject_language mapping
  cp "$dir/package" "$input/package.jiang"
  sed 's/return "21"/return "22"/' "$dir/original" >"$helper"
  check_language implementation 46
  cp "$dir/original" "$helper"
  check_language restored 44
  require_no_temporary_files "$cache"
  printf 'PASS current language expansion, opaque reads, mixed objects and failure recovery\n'
)

check_language_dylib() {
  TEST_ROOT="$ROOT_DIR/test/rebuild" \
    TEST_JOBS=1 \
    TEST_FILTER='run/language_aliases/main\.jiang' \
    JIANGC="$JIANGC" \
    bash "$ROOT_DIR/script/test.sh"
}

# 直接记录真实驱动调用。只改链接对象时复用模块，链接仍须消费新的文件内容。
check_module_objects() (
  local dir="$WORK_DIR/module objects"
  local cache="$dir/cache A"
  mkdir -p "$dir"
  export REAL_DRIVER
  REAL_DRIVER="$(command -v "${LLVM_CLANG:-clang}")"
  export CALLS="$dir/calls"
  cat >"$dir/driver" <<'EOF'
#!/bin/sh
set -eu
case " $* " in
  *" -c "*) echo compile >>"$CALLS" ;;
  *) echo link >>"$CALLS"
     if [ -n "${FAIL_LINK:-}" ]; then exit 7; fi
     if [ -n "${MUTATE_SOURCE:-}" ]; then printf 'Int main() { 0 }\n' >"$MUTATE_SOURCE"; fi ;;
esac
exec "$REAL_DRIVER" "$@"
EOF
  chmod +x "$dir/driver"
  printf 'extern [C] Int value(); Int main() { unsafe { value() } }\n' >"$dir/main.jiang"
  make_value() {
    printf '#include <stdint.h>\nintptr_t value(void) { return %s; }\n' "$1" |
      "$REAL_DRIVER" -x c -c -o "$dir/$2.o" -
  }
  build_module() {
    local name="$1" expected="$2"
    shift 2
    : >"$CALLS"
    "$JIANGC" --linker "$dir/driver" --artifact-cache-dir "$cache" --artifact-stats \
      -o "$dir/$name" "$@" "$dir/main.jiang" >"$dir/$name.log" 2>&1
    [ "$(paste -sd , "$CALLS")" = "$expected" ] || fail "unexpected driver calls for $name"
  }
  check_exit() {
    local status=0
    "$dir/$1" || status=$?
    [ "$status" = "$2" ] || fail "$1 returned $status"
  }
  make_value 41 first
  make_value 42 second
  build_module cold compile,link --link-arg "$dir/first.o"
  check_exit cold 41
  require_stat_eq "$dir/cold.log" artifact_object_miss 1
  build_module warm link --link-arg "$dir/second.o"
  check_exit warm 42
  require_stat_eq "$dir/warm.log" artifact_object_hit 1
  make_value 43 second
  build_module warm link --link-arg "$dir/second.o"
  require_stat_eq "$dir/warm.log" artifact_objects_same 1
  require_stat_eq "$dir/warm.log" artifact_link_same 0
  require_stat_eq "$dir/warm.log" artifact_predicted_unchanged 0
  check_exit warm 43
  build_module relink link --link-arg "$dir/second.o"
  check_exit relink 43
  printf broken >"$(find "$cache" -name '*.o' -type f)"
  build_module repaired compile,link --link-arg "$dir/first.o"
  require_stat_eq "$dir/repaired.log" artifact_object_stale 1
  check_exit repaired 41
  build_module hot link --link-arg "$dir/first.o"
  build_module optimized compile,link --mode release --link-arg "$dir/first.o"
  build_module raw.o compile --emit-obj
  build_module again.o '' --emit-obj --link-arg ignored
  cmp "$dir/raw.o" "$dir/again.o"
  cache="$dir/cache B"
  if FAIL_LINK=1 "$JIANGC" --linker "$dir/driver" --artifact-cache-dir "$cache" \
      -o "$dir/failed" "$dir/main.jiang" --link-arg "$dir/first.o" >"$dir/failed.log" 2>&1; then
    fail "failed link accepted"
  fi
  grep -Fq 'link failed' "$dir/failed.log"
  build_module recovered compile,link --link-arg "$dir/first.o"
  printf 'extern [C] Int value(); Int main() { unsafe { value() + 1 } }\n' >"$dir/main.jiang"
  build_module changed compile,link --link-arg "$dir/first.o"
  check_exit changed 42
  printf '\n# driver revision\n' >>"$dir/driver"
  build_module driver_change compile,link --link-arg "$dir/first.o"
  check_exit driver_change 42
  build_module final link --link-arg "$dir/first.o"
  check_exit final 42
  # 同一份输入交付多种产物。安装名和输出路径仅在链接阶段使用。
  printf '@link_symbol("jiang_value") public Int value() { 42 } Int main() { value() }\n' >"$dir/main.jiang"
  build_module libA.so compile,link --emit-dylib
  build_module libB.so link --emit-dylib
  if [ "$(uname -s)" = Darwin ]; then
    otool -D "$dir/libB.so" | grep -Fxq '@rpath/libB.so'
  fi
  build_module host.o compile --emit-obj
  build_module wasm.o compile --emit-obj --target wasm32-unknown-unknown
  build_module wasm-copy.o '' --emit-obj --target wasm32-unknown-unknown
  cmp "$dir/wasm.o" "$dir/wasm-copy.o"
  file "$dir/wasm.o" | grep -qi webassembly
  build_module host-again.o '' --emit-obj
  cmp "$dir/host.o" "$dir/host-again.o"
  printf 'PASS shared library install name and host/wasm objects\n'

  cache="$dir/race"
  printf 'previous\n' > "$dir/old"
  cp "$dir/old" "$dir/unchanged"
  if MUTATE_SOURCE="$dir/main.jiang" "$JIANGC" --linker "$dir/driver" --artifact-cache-dir "$cache" \
      -o "$dir/unchanged" "$dir/main.jiang" >"$dir/race.log" 2>&1; then
    fail "changed source accepted"
  fi
  grep -Fq 'input changed during compilation' "$dir/race.log"
  cmp "$dir/old" "$dir/unchanged"
  [ ! -d "$cache" ] || [ -z "$(find "$cache" -name '*.o' -print -quit)" ] || fail "published stale object"
  printf 'Int main() { 42 }\n' >"$dir/main.jiang"
  local a b
  "$JIANGC" --linker "$dir/driver" --artifact-cache-dir "$cache" -o "$dir/race-a" "$dir/main.jiang" &
  a=$!
  "$JIANGC" --linker "$dir/driver" --artifact-cache-dir "$cache" -o "$dir/race-b" "$dir/main.jiang" &
  b=$!
  wait "$a"
  wait "$b"
  check_exit race-a 42
  check_exit race-b 42
  build_module parallel link
  check_exit parallel 42
  [ -z "$(find "$cache" -name '.jiang.*' -print -quit)" ] || fail "temporary object left behind"
  printf 'PASS changed source rejected and concurrent publication\n'
  printf 'PASS compile, cache hit, relink, corruption, mode, object, failed link, directory, source and driver change\n'
)

# 对照清单必须来自一次成功的实际构建。更换文件和导入边界时仍执行正常前端与链接。
check_build_manifest() (
  local dir="$WORK_DIR/manifest" cache="$WORK_DIR/records" log image status size
  mkdir -p "$dir/sub"
  export FIXTURE="$dir" REAL_DRIVER
  REAL_DRIVER="$(command -v "${LLVM_CLANG:-clang}")"
  cat >"$dir/driver" <<'EOF'
#!/bin/sh
set -eu
case " $* " in
  *" -c "*) ;;
  *) case "${CHANGE:-}" in
       add) echo '#package { root="a.jiang"; }' >"$FIXTURE/sub/package.jiang" ;;
       remove) mv "$FIXTURE/package.jiang" "$FIXTURE/before" ;;
       redirect) ln -sfn b.jiang "$FIXTURE/sub/lib.jiang" ;;
       fail) exit 19 ;;
     esac ;;
esac
exec "$REAL_DRIVER" "$@"
EOF
  chmod +x "$dir/driver"
  printf 'alias lib = import "./sub/lib.jiang"; Int main() { lib.answer() }\n' >"$dir/main.jiang"
  printf 'public Int answer() { 42 }\n' >"$dir/sub/a.jiang"
  printf 'public Int answer() { 43 }\n' >"$dir/sub/b.jiang"
  ln -s a.jiang "$dir/sub/lib.jiang"
  run_manifest() {
    log="$dir/$1.log"
    "$JIANGC" --linker "$dir/driver" --artifact-cache-dir "$cache" --artifact-stats \
      -o "$dir/app" "$dir/main.jiang" >"$log" 2>&1
  }
  run_manifest cold
  require_stat_eq "$log" artifact_manifest_found 0
  require_stat_eq "$log" artifact_manifest_published 1
  require_stat_eq "$log" artifact_emitted_units 2
  [ "$(stat_value "$log" artifact_recorded_requests)" -gt 0 ] || fail "missing request evidence"
  image="$(find "$cache" -name '*.jiangbuild' -type f)"
  test -s "$image"
  run_manifest warm
  for key in manifest_found previous_output_valid inputs_same requests_same emission_same objects_same link_same; do
    require_stat_eq "$log" "artifact_$key" 1
  done
  require_stat_eq "$log" artifact_predicted_unchanged 1
  require_stat_eq "$log" artifact_prediction_mismatch 0
  require_stat_eq "$log" artifact_output_hit 0
  require_stat_eq "$log" artifact_link_count 1
  printf 'not an executable' >"$dir/app"
  run_manifest tampered
  require_stat_eq "$log" artifact_previous_output_valid 0
  printf 'broken' >"$image"
  run_manifest repair
  require_stat_eq "$log" artifact_manifest_found 0
  require_stat_eq "$log" artifact_manifest_published 1
  cp "$image" "$dir/saved"
  cp "$dir/app" "$dir/previous"
  printf 'public Int answer() { 44 }\n' >"$dir/sub/a.jiang"
  for action in fail add remove redirect; do
    if [ "$action" = remove ]; then echo '#package { root="main.jiang"; }' >"$dir/package.jiang"; fi
    if CHANGE="$action" run_manifest "$action"; then fail "published despite $action"; fi
    if [ "$action" != fail ]; then grep -Fq 'input changed during compilation' "$log"; fi
    cmp "$image" "$dir/saved"
    cmp "$dir/app" "$dir/previous"
    [ "$(find "$cache" -name '*.o' | wc -l)" -eq 2 ] || fail "published unverified object"
    if [ "$action" = add ]; then
      if run_manifest rejected; then fail "foreign package accepted"; fi
      grep -Fq 'cross_package_file_import' "$log"
      if (cache="$dir/foreign"; run_manifest rejected_clean); then fail "foreign package accepted"; fi
      cmp "$dir/rejected.log" "$dir/rejected_clean.log"
      mv "$dir/sub/package.jiang" "$dir/added"
    fi
  done
  run_manifest redirected
  require_stat_eq "$log" artifact_inputs_same 0
  require_stat_eq "$log" artifact_requests_same 0
  require_stat_eq "$log" artifact_emission_same 0
  status=0
  "$dir/app" || status=$?
  [ "$status" = 43 ] || fail "redirected executable returned $status"
  run_manifest stable
  require_stat_eq "$log" artifact_previous_output_valid 1
  require_stat_eq "$log" artifact_requests_same 1
  echo 'PASS manifest comparison, damage, failed link and package/path changes at publication'

  # 同路径、同长度、同 mtime 改写驱动，跨越历史 64 KiB 截点。
  cp "$dir/driver" "$dir/base"
  for size in 65535 65536 65537 66028; do
    cp "$dir/base" "$dir/driver"
    printf '\n#%*s' "$((size - $(wc -c <"$dir/base") - 2))" '' >>"$dir/driver"
    touch -t 202201010000 "$dir/driver"
    cp -p "$dir/driver" "$dir/good"
    "$JIANGC" --emit-obj --linker "$dir/driver" --artifact-cache-dir "$cache" \
      "$dir/main.jiang" -o "$dir/test.o"
    printf '#!/bin/sh\nexit 19\n#' >"$dir/driver"
    printf '%*s' "$((size - $(wc -c <"$dir/driver")))" '' >>"$dir/driver"
    touch -r "$dir/good" "$dir/driver"
    if "$JIANGC" --emit-obj --linker "$dir/driver" --artifact-cache-dir "$cache" \
        "$dir/main.jiang" -o "$dir/test.o" >"$dir/bad.log" 2>&1; then fail "driver change missed"; fi
    grep -Fq 'object emission failed' "$dir/bad.log"
    cp -p "$dir/good" "$dir/driver"
    "$JIANGC" --emit-obj --linker "$dir/driver" --artifact-cache-dir "$cache" --artifact-stats \
      "$dir/main.jiang" -o "$dir/test.o" >"$dir/fixed.log" 2>&1
    require_stat_eq "$dir/fixed.log" artifact_object_hit 1
  done
  echo 'PASS preserved-time driver replacement around 64 KiB'
  # 封装驱动强制每轮进入前端。只由未发射定义读取的名字随检查证明覆盖。
  cache="$WORK_DIR/proofs"
  cat >"$dir/main.jiang" <<'EOF'
trait Value { Int value(self); }
struct A { Int n; }
struct B { Int n; }
extend A: Value { Int value(self) { self.n } }
extend B: Value { Int value(self) { self.n } }
@where(T: Value)
Int read<T>(T v) { v.value() }
struct Local { Int n; }
Int unused() { Local(n = extra()).n }
Int extra() { 55 }
T same<T>(T v) { v }
Int number! = same<Int>(0);
Int main() { number + read<B>(B(n = 41)) + read<A>(A(n = 1)) }
EOF
  JIANG_ARTIFACT_DETAILS=1 run_manifest proof-cold
  local proof_image detailed_size count
  proof_image="$(find "$cache" -name '*.jiangbuild' -type f)"
  detailed_size="$(wc -c <"$proof_image")"
  count="$(stat_value "$log" artifact_recorded_requests)"
  [ "$count" -gt 0 ] || fail "empty request set"
  expect_exit "$dir/app" 42
  # 冷、热、再热保留明细，再双向切换摘要，保证比较不依赖上一轮的存储形式。
  for action in proof-hot proof-repeat proof-compact proof-expanded; do
    if [ "$action" = proof-compact ]; then
      JIANG_ARTIFACT_DETAILS=0 run_manifest "$action"
      [ "$(wc -c <"$proof_image")" -lt "$detailed_size" ] || fail "expected compact comparison records"
    else
      JIANG_ARTIFACT_DETAILS=1 run_manifest "$action"
    fi
    require_stat_eq "$log" artifact_recorded_requests "$count"
    require_stat_eq "$log" artifact_manifest_published 1
    require_stat_eq "$log" artifact_emission_same 1
    require_stat_eq "$log" artifact_objects_same 1
    require_stat_eq "$log" artifact_frontend_count 1
    require_stat_ge "$log" artifact_check_hit 2
    require_stat_eq "$log" artifact_predicted_unchanged 1
    require_stat_eq "$log" artifact_requests_same 1
    require_stat_eq "$log" artifact_prediction_mismatch 0
    expect_exit "$dir/app" 42
  done
  # 只改变发现顺序，约束与初值共同读取的实现集合不变。实际调用顺序仍有意义。
  "$JIANGC" --dump-request-records "$dir/main.jiang" >"$dir/order.before"
  sed 's/read<B>(B(n = 41)) + read<A>(A(n = 1))/read<A>(A(n = 1)) + read<B>(B(n = 41))/' \
    "$dir/main.jiang" >"$dir/reordered"
  mv "$dir/reordered" "$dir/main.jiang"
  "$JIANGC" --dump-request-records "$dir/main.jiang" >"$dir/order.after"
  for key in checked_constraints storage_request; do
    grep "^$key " "$dir/order.before" >"$dir/prior"
    grep "^$key " "$dir/order.after" >"$dir/current"
    cmp "$dir/prior" "$dir/current"
  done
  run_manifest reordered
  require_stat_eq "$log" artifact_requests_same 0
  sed 's/55/56/' "$dir/main.jiang" >"$dir/revised"
  mv "$dir/revised" "$dir/main.jiang"
  run_manifest unused-edit
  require_stat_eq "$log" artifact_requests_same 0
  expect_exit "$dir/app" 42
  echo 'PASS checked definitions and ordered request comparison'

)

# 发布使用原子替换。硬链接能区分未动的文件与内容相同的重复写入。
snapshot_modules() {
  local file
  mkdir "$2"
  for file in "$1"/*.jiangmodule; do ln "$file" "$2/"; done
}

changed_modules() {
  local file
  for file in "$1"/*.jiangmodule; do
    if [ ! "$file" -ef "$2/${file##*/}" ]; then printf '%s\n' "$file"; fi
  done
}

# 不同文件具有相同的局部辅助声明序号。重排导入和改变位置后，判别值与关联表达式仍属于各自的文件。
check_declaration_expressions() (
  local dir="$WORK_DIR/expressions" cache="$WORK_DIR/expr-cache" log object
  mkdir -p "$dir"
  cat >"$dir/base" <<'JIANG'
enum Width<T> { first(T) = T$.size(), next }
enum Tag { first = amount(), next }
trait Count { associated count: const Int; }
struct Box: Count { associated count = amount() + 1; }
Int amount() { 19 }
Int read<T: Count<count = 20>>(T x) { Int(Tag.next) }
public Int value() { Width<UInt8> w = .next; assert(Int(w) == 2); read(Box()) }
JIANG
  cp "$dir/base" "$dir/left.jiang"
  sed 's/{ 19 }/{ 21 }/;s/count = 20/count = 22/' "$dir/base" >"$dir/right.jiang"
  printf '%s\n' 'import a = "./left.jiang";' 'import b = "./right.jiang";' \
    'Int main() { a.value() + b.value() }' >"$dir/main.jiang"
  check_only "$cache" "$dir/first" "$dir/main.jiang"
  check_only "$cache" "$dir/second" "$dir/main.jiang"
  require_stat_eq "$dir/second" artifact_parsed_sources 0
  require_stat_eq "$dir/second" artifact_restored_sources 3
  sed '1h;1d;2G' "$dir/main.jiang" >"$dir/reordered"
  cp "$dir/reordered" "$dir/main.jiang"
  compile_executable "$JIANGC" "$cache" "$dir/rebound" "$dir/app" "$dir/main.jiang"
  require_stat_eq "$dir/rebound" artifact_restored_sources 2
  expect_exit "$dir/app" 42
  compile_executable "$JIANGC" "$dir/empty" "$dir/fresh" "$dir/clean" "$dir/main.jiang"
  for object in "$dir/empty"/*.o; do cmp "$object" "$cache/${object##*/}"; done
  printf '// moved\n' >"$dir/left.jiang"
  sed 's/{ 19 }/{ 20 }/' "$dir/base" >>"$dir/left.jiang"
  for log in "$cache" "$dir/reject"; do
    if "$JIANGC" --check --artifact-cache-dir "$log" "$dir/main.jiang" >"$log.err" 2>&1; then
      fail "missed changed associated expression"
    fi
  done
  cmp "$cache.err" "$dir/reject.err"
  grep -q generic_constraint_not_satisfied "$cache.err" || fail "expected changed associated constant"
  expect_exit "$dir/app" 42
  printf 'PASS rebound discriminants, associated constants, parameter layouts and import order\n'
)

check_semantic_records() {
  local dir="$WORK_DIR/semantic" cache="$WORK_DIR/semantic cache"
  local main="$dir/main.jiang" lib="$dir/lib.jiang" image
  mkdir -p "$dir"
  cat >"$main" <<'JIANG'
import lib = "./lib.jiang";
public Int unused() { 5 }
Int run() { lib.value() }
Int main() { run() }
JIANG
  printf 'public Int value() { 1 }\n' >"$lib"
  verify_sema() {
    local log="$dir/$1.log"
    "$JIANGC" --check --artifact-cache-dir "$cache" --artifact-stats "$main" >"$log" 2>&1 || {
      cat "$log" >&2
      fail "semantic check failed"
    }
    # 签名计数包含本轮求解后与证明相符的借用、记录和模板。正文是否命中另计。
    require_stat_eq "$log" artifact_interface_hit "$2"
    require_stat_eq "$log" artifact_check_hit "$3"
    require_stat_eq "$log" artifact_module_writes "$4"
  }
  reject_edit() {
    if "$JIANGC" --check --artifact-cache-dir "$cache" "$main" >"$dir/cached" 2>&1; then
      fail "cached check missed $1"
    fi
    if "$JIANGC" --check "$main" >"$dir/clean" 2>&1; then fail "expected $1"; fi
    cmp "$dir/cached" "$dir/clean"
  }
  reject_sema() {
    reject_edit "$1"
    cmp "$dir/saved" "$image"
    [ -z "$(changed_modules "$cache" "$dir/good")" ] || fail "published a failed check"
  }
  verify_parse() {
    local log="$dir/$1.log"
    require_stat_eq "$log" artifact_parsed_sources "$2"
    require_stat_eq "$log" artifact_restored_sources "$3"
    require_stat_eq "$log" artifact_parsed_bodies "$4"
  }
  verify_sema cold 0 0 2
  verify_parse cold 2 0 0
  snapshot_modules "$cache" "$dir/cold"
  verify_sema warm 4 4 0
  verify_parse warm 0 2 0
  [ -z "$(changed_modules "$cache" "$dir/cold")" ] || fail "rewrote warm cache"
  printf 'public Int value() { 222 }\n' >"$lib"
  verify_sema implementation 4 3 1
  verify_parse implementation 1 1 0
  verify_sema repeat 4 4 0
  verify_parse repeat 0 2 0
  image="$(changed_modules "$cache" "$dir/cold")"
  [ -s "$image" ] && [ -s "$dir/cold/${image##*/}" ] || fail "expected one replacement at a stable path"
  snapshot_modules "$cache" "$dir/good"
  cp "$image" "$dir/saved"
  printf 'public Bool value() { true }\n' >"$lib"
  reject_sema 'changed result type'
  printf 'Int value() { 222 }\n' >"$lib"
  reject_sema 'hidden definition'
  printf 'public Int value() { 222 }\n' >"$lib"
  cp "$main" "$dir/before"
  sed 's/{ 5 }/{ false }/' "$dir/before" >"$main"
  reject_sema 'invalid uncalled function'
  cp "$dir/before" "$main"
  printf 'truncated' >"$image"
  verify_sema corrupt 3 3 1
  verify_parse corrupt 1 1 0
  cmp "$image" "$dir/saved"
  compile_executable "$JIANGC" "$cache" "$dir/build.log" "$dir/app" "$main"
  [ -s "$(find "$cache" -type f -name '*.jiangbuild')" ] || fail "missing native build record"
  [ -z "$(find "$cache" -type f \( -name '*.sema' -o -name '*.build' \) -print -quit)" ] \
    || fail "legacy cache extension was published"
  require_stat_eq "$dir/build.log" artifact_interface_hit 4
  require_stat_eq "$dir/build.log" artifact_check_hit 1
  require_stat_eq "$dir/build.log" artifact_body_materialized 2
  # 只取入口和调用到的 run、value。即使 unused 公开，也不需要它的正文。
  verify_parse build 0 2 3
  local status=0
  "$dir/app" || status=$?
  [ "$status" = 222 ] || fail "missing executable implementation"
  require_stat_eq "$dir/build.log" artifact_module_writes 0
  verify_sema after_build 4 4 0
  # 插入无关声明改变槽位，增加同名候选只让真正读取它的 run 重查。
  printf 'Int other() { 1 }\npublic Int value() { 222 }\n' >"$lib"
  verify_sema insert 4 4 1
  verify_parse insert 1 1 0
  printf 'public Int value() { 222 }\nInt other() { 1 }\n' >"$lib"
  verify_sema reorder 5 5 1
  printf 'public Int value() { 222 }\npublic Int value(Int n) { n }\n' >"$lib"
  verify_sema add_candidate 4 3 2
  verify_parse add_candidate 1 1 1
  verify_sema candidate_warm 5 5 0
  verify_parse candidate_warm 0 2 0
  # 参数个数筛选早于签名请求，新增默认值必须让调用方重新选择并给出与冷检查相同的诊断。
  sed 's/Int n)/Int n = 2)/' "$lib" >"$dir/default_candidate"
  cp "$dir/default_candidate" "$lib"
  reject_edit 'overload with a new default argument'
  printf 'public Int value(Int n) { n }\npublic Int value() { 222 }\n' >"$lib"
  verify_sema reorder_candidate 5 3 2
  verify_parse reorder_candidate 1 1 1
  printf 'public Int value() { 222 }\n' >"$lib"
  verify_sema drop_candidate 4 3 2
  verify_parse drop_candidate 1 1 1
  sed 's/Int run() { lib.value() }/Int run() { 8 }/' "$dir/before" >"$main"
  verify_sema remove_read 4 3 1
  printf 'public Bool value() { true }\n' >"$lib"
  verify_sema unrelated 3 3 1
  verify_parse unrelated 1 1 0
  printf 'public Bool value() { true }\npublic Int value(Int n) { n }\n' >"$lib"
  verify_sema overload 4 4 1
  cat >"$main" <<'JIANG'
Int bump() { 2 }
struct Resource: Movable {
    Int*! drops;
    deinit(self) {
        unsafe { self.drops$.set(self.drops$.get() + bump()); }
    }
}
Void consume(Int&! drops) {
    Resource owned = Resource(drops = unsafe { drops$.mut_ptr() });
}
@alias(Output = T)
T identity<T>(Output value) { Output result = value; result }
Int extra(Int value = 3) { value }
Int main() {
    Int drops! = 0;
    consume(drops$.mut_ref());
    identity<Int>(drops) + extra()
}
JIANG
  verify_sema cleanup 1 0 1
  verify_sema cleanup_warm 0 0 0
  require_stat_eq "$dir/cleanup_warm.log" artifact_group_check_hit 1
  require_stat_eq "$dir/cleanup_warm.log" artifact_parsed_bodies 0
  require_stat_eq "$dir/cleanup_warm.log" artifact_parsed_sources 0
  require_stat_eq "$dir/cleanup_warm.log" artifact_restored_sources 1
  compile_executable "$JIANGC" "$cache" "$dir/cleanup.log" "$dir/app" "$main"
  # 缺少对象时，六个已复核的定义仍须提供正文，其中包括带默认值的函数和默认表达式。
  require_stat_eq "$dir/cleanup.log" artifact_body_materialized 5
  require_stat_eq "$dir/cleanup.log" artifact_check_hit 0
  require_stat_eq "$dir/cleanup.log" artifact_template_loaded 1
  expect_exit "$dir/app" 5
  sed 's/identity<Int>(drops) + extra()/if identity<Bool>(true) { drops + extra() } else { 0 }/' \
    "$main" >"$dir/specialized"
  cp "$dir/specialized" "$main"
  compile_executable "$JIANGC" "$cache" "$dir/generic.log" "$dir/app" "$main"
  expect_exit "$dir/app" 5
  sed 's/value = 3/value = 8/' "$dir/specialized" >"$main"
  compile_executable "$JIANGC" "$cache" "$dir/default.log" "$dir/app" "$main"
  require_stat_eq "$dir/default.log" artifact_check_hit 0
  expect_exit "$dir/app" 10
  # 交换导入时两个库都还存在，读到的函数签名也相同，唯有绑定目标改变。
  printf 'public Int value() { 23 }\n' >"$dir/other.jiang"
  printf 'public Int value() { 14 }\n' >"$lib"
  printf 'import other = "./other.jiang";\n' >"$main"
  cat "$dir/before" >>"$main"
  # 上一步的入口没有独立检查证明，不能仅按声明头相同计为命中。
  verify_sema bind 0 0 3
  verify_sema bind_warm 5 5 0
  snapshot_modules "$cache" "$dir/bound"
  sed 's@./other.jiang@./lib.jiang@; /import lib =/s@./lib.jiang@./other.jiang@' "$main" >"$dir/swapped"
  cp "$dir/swapped" "$main"
  verify_sema redirect 5 4 1
  verify_parse redirect 1 2 0
  verify_sema redirect_warm 5 5 0
  verify_parse redirect_warm 0 3 0
  [ -s "$(changed_modules "$cache" "$dir/bound")" ] || fail "redirect rewrote dependencies"
  compile_executable "$JIANGC" "$cache" "$dir/redirect_build.log" "$dir/app" "$main"
  expect_exit "$dir/app" 23
  # 按值和借用的参数都可读取成员。仅改实现不打开调用方，布局改变只重查两个读取者。
  cache="$WORK_DIR/layout cache"
  cat >"$main" <<'JIANG'
import lib = "./lib.jiang";
Int read(lib.Value v) { v.field }
Int borrow(lib.Value& v) { v.field }
UInt32 echo(UInt32 x) { x }
Int main() { 0 }
JIANG
  write_record() {
    printf 'public struct Value: Copyable { %s }\npublic Int extra() { %s }\n' "$1" "$2" >"$lib"
  }
  write_record 'public Int field;' 1
  verify_sema layout 0 0 2
  verify_sema layout_warm 5 5 0
  verify_parse layout_warm 0 2 0
  write_record 'public Int field;' 2
  verify_sema layout_edit 5 4 1
  verify_parse layout_edit 1 1 0
  write_record 'public Int added; public Int field;' 2
  verify_sema new_layout 3 3 2
  verify_parse new_layout 1 1 2
  verify_sema layout_repeat 5 5 0
  # 单独保留借用读取者，防止按值读取者的诊断遮蔽引用失效。
  sed '/^Int read(/d' "$main" >"$dir/borrow"
  cp "$dir/borrow" "$main"
  verify_sema only_borrow 4 4 1
  verify_sema borrow_repeat 4 4 0
  write_record 'public Int added; public Int other;' 2
  reject_edit 'missing borrowed field'
  grep -q unresolved_member_for_type "$dir/cached" || fail "expected member diagnostic"

  cat >"$lib" <<'JIANG'
public struct Good: Copyable { public Int field; }
public struct Other: Copyable { public Int other; }
public alias Value = Good;
JIANG
  verify_sema type_alias 2 2 2
  verify_sema type_alias_warm 3 3 0
  verify_parse type_alias_warm 0 2 0
  sed 's/Value = Good/Value = Other/' "$lib" >"$dir/redirect"
  cp "$dir/redirect" "$lib"
  reject_edit 'redirected nominal alias'

  # 联合证明覆盖完整的检查输入。改模板后重查实际调用者，不替换调用方的接口。
  cache="$WORK_DIR/generic check cache"
  printf 'public T identity<T>(T value) { value }\n' >"$lib"
  printf 'import lib = "./lib.jiang";\nInt main() { lib.identity<Int>(3) }\n' >"$main"
  verify_sema template 0 0 2
  verify_sema template_warm 0 0 0
  verify_parse template_warm 0 2 0
  require_stat_eq "$dir/template_warm.log" artifact_group_check_hit 1
  snapshot_modules "$cache" "$dir/template-good"
  printf 'public T identity<T>(T value) { T result = value; result }\n' >"$lib"
  verify_sema template_edit 2 0 1
  verify_parse template_edit 1 1 1
  require_stat_eq "$dir/template_edit.log" artifact_group_check_hit 0
  image="$(changed_modules "$cache" "$dir/template-good")"
  [ -s "$image" ] || fail "expected exactly one changed module after template edit"
  verify_sema template_repeat 0 0 0
  verify_parse template_repeat 0 2 0
  require_stat_eq "$dir/template_repeat.log" artifact_group_check_hit 1
  printf 'public T identity<T>(T value) { false }\n' >"$lib"
  reject_edit 'invalid template'
  printf 'public T identity<T>(T value) { T result = value; result }\n' >"$lib"
  printf broken >"$image"
  verify_sema template_repair 1 0 1
  require_stat_eq "$dir/template_repair.log" artifact_group_check_hit 0
  compile_executable "$JIANGC" "$cache" "$dir/template_build.log" "$dir/app" "$main"
  require_stat_eq "$dir/template_build.log" artifact_group_check_hit 0
  expect_exit "$dir/app" 3
  # 直接调用同时核对类型和常量实参。无关源码改变时，两个模板及三个实例都不应重新解析。
  cache="$WORK_DIR/instances cache"
  cat >"$lib" <<'JIANG'
public T identity<T>(T value) { value }
@where(N: const Int)
public Int answer<N>() { N }
Int private_leaf() { 1 }
JIANG
  printf 'public Int extra() { 1 }\n' >"$dir/other.jiang"
  cat >"$main" <<'JIANG'
import lib = "./lib.jiang";
import other = "./other.jiang";
Bool flag() { lib.identity<Bool>(true) }
Int main() { lib.identity<Int>(3) + other.extra() }
Int size() { lib.answer<7>() }
JIANG
  verify_instances() {
    require_stat_eq "$dir/$1.log" artifact_template_hit "$2"
    require_stat_eq "$dir/$1.log" artifact_instance_hit "$3"
    require_stat_eq "$dir/$1.log" artifact_group_check_hit 0
  }
  verify_sema instances 0 0 3
  printf 'public Int extra() { 2 }\n' >"$dir/other.jiang"
  verify_sema unrelated_edit 7 6 1
  verify_parse unrelated_edit 1 2 0
  verify_instances unrelated_edit 2 3
  # 只改 identity，使用 answer 的函数继续命中。模板正文摘要由定义持有。
  sed 's/{ value }/{ T tmp = value; tmp }/' "$lib" >"$dir/tmp"
  cp "$dir/tmp" "$lib"
  verify_sema change_template 7 4 1
  verify_parse change_template 1 2 2
  verify_instances change_template 1 1
  printf 'UInt32 also(UInt32 n) { lib.identity<UInt32>(n) }\n' >>"$main"
  verify_sema add_instance 7 6 1
  verify_parse add_instance 1 2 0
  require_stat_eq "$dir/add_instance.log" artifact_template_loaded 1
  verify_instances add_instance 2 3
  require_stat_eq "$dir/add_instance.log" artifact_body_materialized 1
  printf 'public Int extra() { 3 }\n' >"$dir/other.jiang"
  verify_sema reuse_new 8 7 1
  verify_instances reuse_new 2 4
  verify_parse reuse_new 1 2 0
  # 私有闭合正文与模板位于同一个文件。局部复核后，再次检查应命中完整的新版本。
  sed 's/{ 1 }/{ 123 }/' "$dir/tmp" >"$lib"
  verify_sema private_leaf 0 0 1
  verify_parse private_leaf 1 2 0
  require_stat_eq "$dir/private_leaf.log" artifact_isolated_checks 1
  verify_sema leaf_warm 0 0 0
  require_stat_eq "$dir/leaf_warm.log" artifact_group_check_hit 1
  snapshot_modules "$cache" "$dir/before_bad_leaf"
  sed 's/{ 1 }/{ false }/' "$dir/tmp" >"$lib"
  reject_edit 'ill-typed private leaf'
  [ -z "$(changed_modules "$cache" "$dir/before_bad_leaf")" ] || fail "published an invalid edit"
  sed 's/{ 1 }/{ answer<3>() }/' "$dir/tmp" >"$lib"
  check_only "$cache" "$dir/new_edge.log" "$main"
  require_stat_eq "$dir/new_edge.log" artifact_isolated_checks 0
  # 新增约束后用当前实参重新求解，不能继承之前的标量实例证明。
  sed 's/@where(N: const Int)/@where(N: const Int, N == 8)/' "$dir/tmp" >"$lib"
  reject_edit 'changed constant constraint'
  grep -q generic_constraint_not_satisfied "$dir/cached" || fail "expected a constraint diagnostic"
  # 转发顺序与声明顺序相反。按调用边闭合，新增实例从文件内的 JIR 恢复，不重新解析模板。
  cache="$WORK_DIR/forward cache"
  cat >"$lib" <<'JIANG'
public T relay<T>(T v) { wrap<T>(v) }
T wrap<T>(T v) { identity<T>(v) }
T identity<T>(T v) { v }
public Int forward<N: const Int>() { size<N>() }
Int size<N: const Int>() { N + 2 }
JIANG
  cat >"$main" <<'JIANG'
import lib = "./lib.jiang";
import other = "./other.jiang";
struct Point { Int x; }
Point pass(Point x) { lib.relay<Point>(x) }
Int main() { lib.forward<7>() + lib.relay<Int>(2) + other.extra() }
JIANG
  verify_sema forward_cold 0 0 3
  printf 'public Int extra() { 19 }\n' >"$dir/other.jiang"
  verify_sema forward_edit 8 7 1
  verify_instances forward_edit 5 6
  verify_parse forward_edit 1 2 0
  require_stat_eq "$dir/forward_edit.log" artifact_template_loaded 0
  snapshot_modules "$cache" "$dir/forward_before"
  printf 'Bool fresh(Bool x) { lib.relay<Bool>(x) }\nInt extra2() { lib.forward<9>() }\n' >>"$main"
  verify_sema forward_new 8 3 1
  verify_parse forward_new 1 2 0
  require_stat_eq "$dir/forward_new.log" artifact_template_loaded 5
  [ -s "$(changed_modules "$cache" "$dir/forward_before")" ] || fail "rewrote unchanged template file"
  compile_executable "$JIANGC" "$cache" "$dir/forward_build.log" "$dir/app" "$main"
  require_stat_eq "$dir/forward_build.log" artifact_template_loaded 5
  require_stat_eq "$dir/forward_build.log" artifact_module_writes 0
  expect_exit "$dir/app" 30
  sed 's/identity<T>(T v) { v }/identity<T>(T v) { T tmp = v; tmp }/' "$lib" >"$dir/new_inner"
  cp "$dir/new_inner" "$lib"
  verify_sema inner_edit 10 2 1
  verify_instances inner_edit 2 2
  verify_parse inner_edit 1 2 3
  sed 's/T tmp = v; tmp/false/' "$dir/new_inner" >"$lib"
  reject_edit 'invalid nested template'

  # 同一模板的聚合和标量实参分别复核。修改字段只撤下聚合实参的证明。
  cache="$WORK_DIR/argument layout cache"
  sed '/^public Int forward/,$d' "$dir/new_inner" >"$lib"
  cat >"$main" <<'JIANG'
import lib = "./lib.jiang";
import item = "./item.jiang";
item.Point pass(item.Point x) { lib.relay<item.Point>(x) }
Int other(Int x) { lib.relay<Int>(x) }
Int main() { pass(item.Point(x = 5)).x }
JIANG
  printf 'public struct Point { public Int x; }\n' >"$dir/item.jiang"
  verify_sema argument_cold 0 0 3
  printf 'public Int extra() { 19 }\n' >>"$dir/item.jiang"
  verify_sema argument_edit 6 6 1
  verify_instances argument_edit 3 4
  verify_parse argument_edit 1 2 0
  printf 'public struct Point { public Int x!; }\npublic Int extra() { 19 }\n' >"$dir/item.jiang"
  verify_sema argument_layout 6 2 2
  verify_instances argument_layout 3 3
  verify_parse argument_layout 1 2 2
  require_stat_eq "$dir/argument_layout.log" artifact_template_loaded 3
  compile_executable "$JIANGC" "$cache" "$dir/argument_build.log" "$dir/app" "$main"
  expect_exit "$dir/app" 5
  printf 'public struct Point { public Bool x; }\n' >"$dir/item.jiang"
  reject_edit 'changed generic argument layout'

  # 在扩展和记录自身之间切换实现。模板仍可装入，具体调用必须选中新的目标。
  cache="$WORK_DIR/provider cache"
  cat >"$main" <<'JIANG'
import other = "./other.jiang";
import item = "./item.jiang";
@where(T: item.HasValue)
Int read<T>(T v) { v.value() }
Int via(item.Data v) { read<item.Data>(v) }
Int main() { via(item.Data(n = 9)) + other.extra() }
JIANG
  cat >"$dir/item.jiang" <<'JIANG'
public trait HasValue { Int value(self); }
public struct Data { public Int n; }
public extend Data: HasValue { public Int value(self) { self.n } }
JIANG
  verify_sema provider_cold 0 0 3
  printf 'public Int extra() { 20 }\n' >"$dir/other.jiang"
  verify_sema provider_edit 5 4 1
  verify_instances provider_edit 1 2
  verify_parse provider_edit 1 2 0
  require_stat_eq "$dir/provider_edit.log" artifact_template_loaded 0
  cat >"$dir/item.jiang" <<'JIANG'
public trait HasValue { Int value(self); }
public struct Data: HasValue { public Int n; public Int value(self) { self.n + 1 } }
JIANG
  verify_sema provider_change 3 1 2
  verify_instances provider_change 1 1
  require_stat_eq "$dir/provider_change.log" artifact_template_loaded 1
  compile_executable "$JIANGC" "$cache" "$dir/provider_build.log" "$dir/app" "$main"
  require_stat_eq "$dir/provider_build.log" artifact_template_loaded 1
  expect_exit "$dir/app" 30
  sed 's/Data: HasValue/Data/' "$dir/item.jiang" >"$dir/no_provider"
  cp "$dir/no_provider" "$dir/item.jiang"
  reject_edit 'removed trait implementation'
  grep -q generic_constraint_not_satisfied "$dir/cached" || fail "expected missing implementation diagnostic"

  # 比较操作的 Int 中间值不在 Bool 返回签名中，需从通用 IR 记录恢复。
  cache="$WORK_DIR/typed comparison cache"
  printf 'public Bool large<N: const Int>() { N > 2 }\n' >"$lib"
  cat >"$main" <<'JIANG'
import lib = "./lib.jiang";
Bool first() { lib.large<3>() }
Int main() { if first() { return 10; } return 0; }
JIANG
  verify_sema compare_cold 0 0 2
  printf 'Bool second() { lib.large<1>() }\n' >>"$main"
  verify_sema compare_new 3 2 1
  verify_parse compare_new 1 1 0
  require_stat_eq "$dir/compare_new.log" artifact_template_loaded 1
  compile_executable "$JIANGC" "$cache" "$dir/compare_build.log" "$dir/app" "$main"
  require_stat_eq "$dir/compare_build.log" artifact_template_loaded 1
  require_stat_eq "$dir/compare_build.log" artifact_module_writes 0
  expect_exit "$dir/app" 10

  # 暂时无法恢复接口的文件不能因为整组证明无法命中而反复写盘。
  cache="$WORK_DIR/discriminant cache"
  cp "$ROOT_DIR/test/lang/nominal/run/enum_comptime_discriminant.jiang" "$main"
  printf '\nT identity<T>(T value) { value }\n' >>"$main"
  check_only "$cache" "$dir/discriminant.log" "$main"
  check_only "$cache" "$dir/discriminant_warm.log" "$main"
  require_stat_eq "$dir/discriminant_warm.log" artifact_module_writes 0
  # 不要求未选中的异步候选本身可恢复。名字不变时复用调用方，可见性改变时只重查 run。
  cache="$dir/name-cache"
  cp "$dir/before" "$main"
  printf 'public Int value() { 222 }\npublic async Int value(Bool x) { 3 }\n' >"$lib"
  verify_sema mixed_names 0 0 2
  printf '// edit\n' >>"$lib"
  verify_sema mixed_names_edit 4 4 1
  verify_parse mixed_names_edit 1 1 0
  printf 'public Int value() { 222 }\nasync Int value(Bool x) { 3 }\n' >"$lib"
  verify_sema hidden_candidate 4 3 2
  verify_parse hidden_candidate 1 1 1

  # 两个目标签名相同。转发改指后，再编辑旧目标不应影响调用方，新目标改型则必须拒绝。
  cache="$dir/forward-cache"
  printf 'public Int value() { 1 }\n' >"$dir/a.jiang"
  printf 'public Int value() { 2 }\n' >"$dir/b.jiang"
  printf 'import a = "./a.jiang";\nimport b = "./b.jiang";\npublic alias value = a.value;\n' >"$lib"
  verify_sema forward_name 0 0 4
  sed 's/= a.value/= b.value/' "$lib" >"$dir/retarget"
  cp "$dir/retarget" "$lib"
  verify_sema retarget 5 4 2
  verify_parse retarget 1 3 1
  verify_sema retarget_warm 5 5 0
  printf 'public Bool value() { false }\n' >"$dir/a.jiang"
  verify_sema old_target 4 4 1
  verify_parse old_target 1 3 0
  cp "$dir/a.jiang" "$dir/b.jiang"
  reject_edit 'changed signature of the new alias target'

  # 转换读取了一个空名字。新增同名函数后不能继续沿用转换的检查结果。
  cache="$dir/empty-name-cache"
  printf 'Int main() { Int(2) }\n' >"$main"
  verify_sema empty_name 0 0 1
  verify_sema empty_warm 1 1 0
  printf 'Int Int(Bool n) { 9 }\n' >>"$main"
  reject_edit 'a new binding shadows a conversion'
  # 省略参数的调用读取默认函数签名。修改表达式只重查默认函数，去掉默认值则重做重载选择。
  cache="$dir/parameters"
  cat >"$main" <<'JIANG'
import lib = "./lib.jiang";
Int omitted() { lib.pick() }
Int explicit() { lib.pick(4) }
Int main() { omitted() + explicit() }
JIANG
  printf 'public Int pick(Int x = 2) { x }\n' >"$lib"
  verify_sema parameter_first 0 0 2
  printf '// edit\n' >>"$lib"
  verify_sema parameter_edit 5 5 1
  verify_parse parameter_edit 1 1 0
  printf 'public Int pick(Int x = 8) { x }\n' >"$lib"
  verify_sema parameter_value 5 4 1
  verify_parse parameter_value 1 1 0
  compile_executable "$JIANGC" "$cache" "$dir/parameter_build.log" "$dir/app" "$main"
  expect_exit "$dir/app" 12
  printf 'public Int pick(Int x = false) { x }\n' >"$lib"
  reject_edit 'invalid default expression'
  printf 'public Int pick(Int x) { x }\n' >"$lib"
  reject_edit 'removed default expression'

  cache="$dir/nested-defaults"
  printf 'public Int pick(Int x = inner()) { x }\nInt inner(Int y = 2) { y }\n' >"$lib"
  verify_sema nested_first 0 0 2
  printf 'public Int pick(Int x = inner()) { x }\nInt inner(Int y = pick()) { y }\n' >"$lib"
  reject_edit 'recursive default expression'
  grep -q recursive_parameter_default "$dir/cached" || fail "expected recursive default"

  # 默认表达式在调用点展开。用局部变量隔离互斥检查，避免可变全局借用先被拒绝。
  cache="$dir/borrowed-defaults"
  cat >"$main" <<'JIANG'
Int sum(Int&! x, Int& y) { x$.get() + y$.get() }
Int read(Int value = {
    Int left! = 1;
    Int right = 2;
    sum(left$.mut_ref(), right$.ref())
}) { value }
Int main() { read() }
JIANG
  verify_sema borrowed_first 0 0 1
  sed 's/right[$].ref()/left$.ref()/' "$main" >"$dir/borrow_conflict"
  cp "$dir/borrow_conflict" "$main"
  reject_edit 'borrowed defaults alias after an edit'
  grep -q mutable_borrow_conflict "$dir/cached" || fail "expected conflicting default borrows"

  # 只读全局允许共享借用。只改默认值的来源时，同一签名不能掩盖非法借用。
  cache="$dir/global-defaults"
  cat >"$main" <<'JIANG'
Int left = 1;
Int right = 2;
Int writable! = 3;
Int read(Int& x = left$.ref(), Int& y = right$.ref()) { x$.get() + y$.get() }
Int main() { read() }
JIANG
  verify_sema global_first 0 0 1
  sed 's/right[$].ref()/writable$.ref()/' "$main" >"$dir/global_conflict"
  cp "$dir/global_conflict" "$main"
  reject_edit 'default borrows a mutable global after an edit'
  grep -q mutable_global_borrow "$dir/cached" || fail "expected mutable global borrow"

  # 未调用的用户函数也要检查。跨文件切换借用来源时，聚合、递归转发和调用者必须按当前契约求解。
  cache="$dir/forwarded-borrow"
  cat >"$main" <<'JIANG'
import dep = "./lib.jiang";
@region(a)
struct Box {
    @life(a)
    Int& item;
}
@life(return: left)
Box relay(Int& left, Int& right, Int depth) {
    if depth > 0 { return relay(left, right, depth - 1); }
    return Box(item = dep.pick(left, right));
}
Int main() { 0 }
JIANG
  printf '@life(return: left)\npublic Int& pick(Int& left, Int& right) { left }\n' >"$lib"
  check_only "$cache" "$dir/relay_first.log" "$main"
  check_only "$cache" "$dir/relay_repeat.log" "$main"
  printf '@life(return: right)\npublic Int& pick(Int& left, Int& right) { right }\n' >"$lib"
  reject_edit 'changed aggregate borrow through recursive forwarding'
  grep -q return_lifetime_source_not_allowed "$dir/cached" || fail "expected changed borrow source"
  printf '@life(return: left)\npublic Int& pick(Int& left, Int& right) { left }\n' >"$lib"
  check_only "$cache" "$dir/relay_retry.log" "$main"

  # 字段默认函数也通过签名读取。类型名已绑定但布局未就绪时，必须按所属文件请求布局。
  cache="$dir/fields"
  cat >"$main" <<'JIANG'
import lib = "./lib.jiang";
Int omitted() { lib.Box().value }
Int explicit() { lib.Box(value=4).value }
Int main() { omitted() + explicit() }
JIANG
  printf 'public struct Box: Copyable { public Int value = 2; }\n' >"$lib"
  verify_sema field_first 0 0 2
  printf '// edit\n' >>"$lib"
  verify_sema field_edit 4 4 1
  verify_parse field_edit 1 1 0
  printf 'public struct Box: Copyable { public Int value = 8; }\n' >"$lib"
  verify_sema field_value 4 3 1
  verify_parse field_value 1 1 0
  compile_executable "$JIANGC" "$cache" "$dir/field_build.log" "$dir/app" "$main"
  expect_exit "$dir/app" 12
  printf 'public struct Box: Copyable { public Int value = false; }\n' >"$lib"
  reject_edit 'invalid field initializer'
  printf 'public struct Box: Copyable { public Int value; }\n' >"$lib"
  reject_edit 'removed field initializer'
  printf 'PASS semantic records, declaration edits, caller reuse, diagnostics and on-demand implementation\n'
}

check_metadata_values() {
  local fixture="$WORK_DIR/metadata values" cache="$WORK_DIR/values cache"
  local app="$fixture/app" dep="$fixture/dep" cold file
  mkdir -p "$app" "$dep"
  printf '%s\n' '#package { name = "meta_app"; root = "main.jiang"; dependencies { dep = "../dep"; } }' > "$app/package.jiang"
  printf '%s\n' '#package { name = "meta_dep"; root = "lib.jiang"; }' > "$dep/package.jiang"
  printf '%s\n' 'public struct Empty {}' > "$app/empty.jiang"
  cat > "$app/main.jiang" <<'JIANG'
import dep;
import empty = "./empty.jiang";
@meta(module: dep.Tag(value = dep.make()))
@meta(dep.Tag(value = dep.make()))
@meta(dep.Tag(value = dep.make() + 1))
struct Data {}
Int main() { 0 }
JIANG
  check_values() {
    local log="$fixture/$1.log" hit="$2"
    shift 2
    "$JIANGC" --check --artifact-stats --artifact-cache-dir "$cache" "$@" "$app" >"$log" 2>&1 || {
      cat "$log" >&2
      fail "metadata check failed"
    }
    require_stat_eq "$log" artifact_metadata_hit "$hit"
    require_stat_eq "$log" artifact_metadata_miss "$((1-hit))"
  }
  write_helper() {
    printf 'public struct Tag: Copyable { public Int value; } public Int make() { %s }\n' "$1" > "$dep/lib.jiang"
  }
  write_helper 42
  check_values cold 0
  require_stat_eq "$fixture/cold.log" artifact_module_writes 3
  check_values initial_warm 1
  require_stat_eq "$fixture/initial_warm.log" artifact_parsed_sources 0
  require_stat_eq "$fixture/initial_warm.log" artifact_restored_sources 3
  # 重建三个标签表达式，沿求值调用补入 make。同文件的 main 已经独立通过检查。
  require_stat_eq "$fixture/initial_warm.log" artifact_parsed_bodies 4
  require_stat_eq "$fixture/initial_warm.log" artifact_check_hit 1
  require_stat_eq "$fixture/initial_warm.log" artifact_body_materialized 1
  snapshot_modules "$cache" "$fixture/cold"
  printf '\n' >>"$app/main.jiang"
  check_values owner_edit 1
  require_stat_eq "$fixture/owner_edit.log" artifact_module_writes 1
  cold="$(changed_modules "$cache" "$fixture/cold")"
  [ -s "$cold" ] || fail "missing metadata payload"
  cp "$cold" "$fixture/original"
  check_values warm 1
  compile_executable "$JIANGC" "$cache" "$fixture/native.log" "$fixture/program" "$app"
  require_stat_eq "$fixture/native.log" artifact_metadata_hit 1
  "$fixture/program"
  [ "$(find "$cache" -type f -name '*.jiangmodule' | wc -l)" -eq 3 ] || fail "expected three source records"
  [ -z "$(find "$cache" -type f -name '*.meta')" ] || fail "unexpected separate metadata file"
  cmp "$cold" "$fixture/original"
  printf 'bad' > "$cold"
  check_values corrupt 0
  cmp "$cold" "$fixture/original"
  check_values repaired 1
  printf 'public struct Empty {} Int spare() { 4 }\n' >"$app/empty.jiang"
  check_values unrelated 1
  require_stat_eq "$fixture/unrelated.log" artifact_module_writes 1
  write_helper 52
  check_values changed 0
  require_stat_eq "$fixture/changed.log" artifact_parsed_sources 1
  require_stat_eq "$fixture/changed.log" artifact_restored_sources 2
  require_stat_eq "$fixture/changed.log" artifact_module_writes 2
  check_values changed_again 1
  write_helper 42
  check_values reverted 1
  file="$(find "$cache" -type f -name '*.jiangmodule' ! -path "$cold" -print -quit)"
  cp "$file" "$cold"
  check_values misplaced 0
  require_stat_eq "$fixture/misplaced.log" artifact_module_writes 1
  check_values repaired_edit 1
  sed 's/make() + 1/make() + 2/' "$app/main.jiang" >"$fixture/tag_edit"
  cp "$fixture/tag_edit" "$app/main.jiang"
  check_values tag_edit 0
  require_stat_eq "$fixture/tag_edit.log" artifact_module_writes 1
  check_values tag_warm 1
  check_values release 0 --mode release
  check_values release_warm 1 --mode release
  check_values wasm 0 --target wasm32-unknown-unknown
  check_values wasm_warm 1 --target wasm32-unknown-unknown
  printf '%s\n' '#package { name = "meta_dep"; root = "lib.jiang"; version = "2"; }' > "$dep/package.jiang"
  check_values manifest 0
  check_values manifest_warm 1
  local count
  count="$(find "$cache" -type f -name '*.jiangmodule' | wc -l)"
  write_helper invalid_name
  if "$JIANGC" --check --artifact-stats --artifact-cache-dir "$cache" "$app" >"$fixture/rejected.log" 2>&1; then
    fail "metadata cache concealed an invalid dependency"
  fi
  [ "$(find "$cache" -type f -name '*.jiangmodule' | wc -l)" -eq "$count" ] || fail "published a failed check"
  printf 'PASS cross-process metadata, corruption, dependency edit, recovery, build mode, target, manifest and failed check\n'
}

run_check() {
  local name="$1"
  local title="$2"
  local function_name="$3"
  if [ -n "$ARTIFACT_CACHE_SMOKE_FILTER" ] && [[ ! "$name" =~ $ARTIFACT_CACHE_SMOKE_FILTER ]]; then
    return
  fi
  printf '== artifact cache smoke: %s ==\n' "$title"
  "$function_name"
}

[ -x "$JIANGC" ] || fail "missing compiler: $JIANGC"
command -v "$CC_BIN" >/dev/null 2>&1 || fail "missing C linker: $CC_BIN"
command -v nm >/dev/null 2>&1 || fail "missing nm"

run_check manifest "native build manifest and publication" check_build_manifest
run_check expressions "declaration expressions and file identity" check_declaration_expressions
run_check semantic "cross-process signatures and checks" check_semantic_records
run_check metadata_values "cross-process metadata values" check_metadata_values
run_check module_objects "object reuse and output publication" check_module_objects
run_check output_reuse "complete output and independent linking" check_output_reuse
run_check cold_hot "cold/hot and profiles" check_cold_hot_and_profiles
run_check pass_references "conversion stages and definition references" check_pass_references
run_check library_references "library public roots" check_library_references
run_check coroutine_plans "cross-file coroutine plans" check_coroutine_plans
run_check static_domains "cross-file static domain identity" check_static_domains
run_check early_units "early per-file objects" check_early_units
run_check linked_roots "explicit link roots and ABI checks" check_linked_roots
run_check demand_roots "semantic and emitted roots of on-demand libraries" check_demand_roots
run_check package_roots "multiple package roots and visibility" check_package_roots
run_check context_lookup "build context lookup recovery and configuration change" check_build_context_lookup
run_check invalidation "dependency invalidation" check_dependency_invalidation
run_check coverage "hidden caller object coverage" check_hidden_caller_coverage
run_check callable_values "cached function values and constructors" check_cached_callable_values
run_check metadata "mtime-only source change" check_metadata_only_change
run_check check_codegen "--check and codegen transition" check_check_then_codegen
run_check import_graph "import graph changes" check_import_graph_changes
run_check diagnostics "clean/cache diagnostic equivalence" check_diagnostic_equivalence
run_check recovery "corrupt cache recovery" check_corrupt_cache_recovery
run_check compiler_build "compiler build identity" check_compiler_build_invalidation
run_check object_contract "object contract and target" check_emit_object_contract_and_target
run_check const_generic "const generic closure" check_cross_package_const_generic
run_check deferred_const "deferred const instance restore and invalidation" check_deferred_const_instances
run_check shared_generic "shared generic callers" check_shared_generic_callers
run_check forwarded_instances "forwarded instances" check_forwarded_instances
run_check static_inputs "private bytes and named storage" check_static_inputs
run_check release_units "per-file debug and release objects" check_file_objects
run_check type_ids "cross-file type identity and object reuse" check_type_ids
run_check receiver_ids "trait object receiver identity and object reuse" check_receiver_ids
run_check global_only "global-only dependency" check_global_only_dependency
run_check public_alias "public alias dependency" check_public_alias_dependency
run_check member_alias "member alias interface ownership" check_member_alias_interface
run_check namespace_wildcard "namespace wildcard selection and invalidation" check_namespace_wildcard
run_check namespace_named "named namespace selection and invalidation" check_namespace_named
run_check namespace_async "cached async body selection and invalidation" check_namespace_async
run_check namespace_async_unused "cached non-root async template dependency" check_namespace_async_unused
run_check namespace_lambda "cached nested lambda body selection and invalidation" check_namespace_lambda
run_check namespace_global "cached global storage selection and invalidation" check_namespace_global
run_check namespace_trait "cached trait eval and drop dependencies" check_namespace_trait
run_check namespace_trait_extension "cached extension trait default dispatch" check_namespace_trait_extension
run_check namespace_trait_extension_concrete "cached concrete extension trait dispatch" check_namespace_trait_extension_concrete
run_check attribute_alias "function attribute alias interface" check_attribute_alias_interface
run_check trait_interface "trait interface" check_trait_interface
run_check backend_emission "serial backend emission" check_backend_emission
run_check concurrent "concurrent publication" check_concurrent_publish
run_check clean "explicit cache clean" check_explicit_cache_clean
run_check partial "failed link does not publish manifest" check_failed_link_discards_manifest
run_check source_race "source change before link" check_source_change_before_link
run_check dialect_cache "language provider inputs and recovery" check_dialect_cache_isolation
run_check dylib "language dylib" check_language_dylib

SUCCESS=1
printf 'artifact cache smoke passed\n'
