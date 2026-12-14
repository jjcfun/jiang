#!/usr/bin/env bash
# 验证编译入口与各层输出。所有 Jiang 源码用例都交给独立构建的编译器。
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DIR="${BUILD_DIR:-$PWD/build/rebuild-0.7/dev}"
export BUILD_DIR
source script/llvm_env.sh
# macOS 测试 runner 还要单独构建 SDK 路径查询工具。工具本身使用种子构建。
BOOTSTRAP_BIN="${BOOTSTRAP_BIN:-$HOME/.jiang/versions/0.6.1/bin/jiangc}"
if [ "$(uname -s)" = Darwin ]; then jiang_ensure_build_helper; fi
export JIANGC="$BUILD_DIR/bin/jiangc"
export TEST_WORK_ROOT="$BUILD_DIR/tests"
TEST_ROOT=test/rebuild bash script/test.sh
cases='function/fail/callee_not_function|type/fail/main_(return_type_mismatch|parameter_not_supported)'
cases="$cases|runtime/run/main_(uint8_)?return_code|token/fail/missing_block_right_brace"
cases="$cases|ownership/fail/local_infer_drops_rhs_mutability"
TEST_ROOT=test/lang TEST_FILTER="/($cases)[.]jiang$" bash script/test.sh

work="$(mktemp -d "$BUILD_DIR/stages.XXXXXXXX")"
src=test/rebuild/run/calls.jiang
for stage in ast lang core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/$stage.txt" "$src"
done
grep -q 'function_decl' "$work/ast.txt"
grep -q 'jiang.lang.call(' "$work/lang.txt"
grep -q 'core.arith.addi(' "$work/core.txt"
grep -q 'core.func.call(' "$work/core.txt"
grep -q 'llvm.call(' "$work/llvm.txt"
grep -q 'llvm.return(' "$work/llvm.txt"
if grep -q 'jiang.lang[.]' "$work/core.txt" "$work/llvm.txt"; then
  echo "unexpected source operation after conversion" >&2
  exit 1
fi

src=test/rebuild/run/scalars.jiang
"$JIANGC" --dump-core -o "$work/cfg.txt" "$src"
"$JIANGC" --dump-llvm -o "$work/branches.txt" "$src"
"$JIANGC" --emit-llvm -o "$work/scalars.ll" "$src"
grep -q 'core.cf.cond_br(' "$work/cfg.txt"
grep -q 'llvm.cond_br(' "$work/branches.txt"
grep -q 'icmp ult i64' "$work/scalars.ll"
grep -q 'icmp slt i8' "$work/scalars.ll"
grep -q 'phi i1 ' "$work/scalars.ll"
grep -q 'phi i8 ' "$work/scalars.ll"
grep -q 'zext i8 ' "$work/scalars.ll"

src=test/rebuild/run/storage.jiang
for stage in lang core llvm; do
  "$JIANGC" "--dump-$stage" -o "$work/storage-$stage.txt" "$src"
done
grep -q 'jiang.place.parameter(' "$work/storage-lang.txt"
grep -q 'jiang.place.local(' "$work/storage-lang.txt"
grep -q 'jiang.ownership.copy(' "$work/storage-lang.txt"
grep -q 'jiang.place.store(' "$work/storage-lang.txt"
for op in alloc_init load store; do
  grep -q "core.mem.$op(" "$work/storage-core.txt"
  grep -q "llvm.$op(" "$work/storage-llvm.txt"
done
if grep -Eq '(jiang[.](place|ownership)|core[.]mem)[.][a-z_]+\(' "$work/storage-llvm.txt"; then
  echo "unexpected storage operation after LLVM conversion" >&2
  exit 1
fi

for n in 42 7; do
  printf 'Int main() { return %s; }\n' "$n" > "$work/input.jiang"
  "$JIANGC" --linker "$LLVM_CLANG" -o "$work/main" "$work/input.jiang"
  code=0
  "$work/main" || code=$?
  test "$code" = "$n"
done
if "$JIANGC" -o "$work/invalid" test/rebuild/fail/unsupported.jiang 2>"$work/diagnostic"; then exit 1; fi
test ! -e "$work/invalid"
grep -q 'unsupported.jiang:3:21' "$work/diagnostic"
grep -qx unsupported_syntax "$work/diagnostic"
echo "PASS compiler stages, native link, edit and diagnostic ($work)"
