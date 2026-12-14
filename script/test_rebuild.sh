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
cases="$cases|runtime/run/main_(uint8_|unit_)?return_code|token/fail/missing_block_right_brace"
cases="$cases|ownership/fail/local_infer_drops_rhs_mutability"
cases="$cases|control_flow/check/definite_assignment_if_else(_return)?"
cases="$cases|control_flow/fail/(local_maybe_uninitialized|use_before_initialization)"
cases="$cases|ownership/fail/(immutable_definite_assignment_reassign|local_infer_requires_initializer)"
cases="$cases|constant/fail/local_const_mutable"
cases="$cases|control_flow/fail/guard_else_must_exit"
cases="$cases|control_flow/fail/(for_in_range_bound_type_mismatch|compound_assignment_requires_numeric)"
cases="$cases|control_flow/fail/(unary_negate_requires_numeric|bitwise_not_requires_integer)"
cases="$cases|runtime/run/(unsigned_integer_widening|float16_builtin)"
TEST_ROOT=test/lang TEST_FILTER="/($cases)[.]jiang$" bash script/test.sh

work="$(mktemp -d "$BUILD_DIR/stages.XXXXXXXX")"
# 仅请求签名或 caller 的函数体时，被调函数体中的错误不能提前触发。
cat > "$work/demand.jiang" <<'EOF'
Int caller() { invalid(42) }
Int invalid(Int x) { missing }
EOF
"$JIANGC" --dump-signatures -o "$work/signatures" "$work/demand.jiang"
grep -q '#core.func.signature<@caller,' "$work/signatures"
grep -q '#core.func.signature<@invalid,' "$work/signatures"
test "$(wc -l < "$work/signatures")" -eq 2
"$JIANGC" --function caller --check "$work/demand.jiang"
"$JIANGC" --dump-llvm --function caller -o "$work/caller" "$work/demand.jiang"
test "$(grep -c 'llvm.func(' "$work/caller")" -eq 1
grep -q 'llvm.call(.*@invalid,' "$work/caller"
if "$JIANGC" --check "$work/demand.jiang" 2>"$work/bad-body"; then exit 1; fi
grep -qx unknown_name "$work/bad-body"
if "$JIANGC" --function missing --dump-signatures "$work/demand.jiang" 2>"$work/no-function"; then exit 1; fi
grep -qx unknown_function "$work/no-function"
if "$JIANGC" --function caller -o "$work/partial" "$work/demand.jiang" 2>"$work/partial.err"; then exit 1; fi
test ! -e "$work/partial"

deferred=test/rebuild/run/deferred.jiang
"$JIANGC" --function choose --dump-lang -o "$work/deferred.lang" "$deferred"
"$JIANGC" --function choose --dump-core -o "$work/deferred.core" "$deferred"
"$JIANGC" --emit-llvm -o "$work/deferred.ll" "$deferred"
grep -Fq 'jiang.place.uninit()' "$work/deferred.lang"
grep -Fq 'core.mem.alloc()' "$work/deferred.core"
test "$(grep -c ' = alloca ' "$work/deferred.ll")" -eq 1
test "$(grep -c '  store ' "$work/deferred.ll")" -eq 2
if grep -Eq 'undef|poison|alloc_init' "$work/deferred.ll" "$work/deferred.core"; then exit 1; fi
if "$JIANGC" -o "$work/unsafe" test/rebuild/fail/deferred_partial.jiang 2>"$work/unsafe.err"; then exit 1; fi
grep -qx immutable_assignment_target "$work/unsafe.err"
test ! -e "$work/unsafe"

# 跨越位集合的边界，确保后续批次仍能识别未赋值的变量。
awk 'BEGIN {
  print "Int main() {"
  for (i = 0; i < 130; ++i) print "Int x" i ";"
  for (i = 0; i < 129; ++i) print "x" i " = 1;"
  print "return x63 + x64 + x127 + x128 + x129; }"
}' > "$work/batches.jiang"
if "$JIANGC" --check "$work/batches.jiang" 2>"$work/batches.err"; then exit 1; fi
grep -qx use_before_initialization "$work/batches.err"
sed 's/return x63/x129 = 38; return x63/' "$work/batches.jiang" > "$work/initialized.jiang"
"$JIANGC" --check "$work/initialized.jiang"

"$JIANGC" --emit-llvm -o "$work/loop.ll" test/rebuild/run/loop_slots.jiang
awk '/^bb[0-9]+:/ { entry = ($0 == "bb0:") }
     / = alloca / { if (!entry) exit 1; slots++ }
     END { if (slots != 2) exit 1 }' "$work/loop.ll"
"$JIANGC" --emit-llvm -o "$work/range.ll" test/rebuild/run/range.jiang
grep -Eq 'phi i(32|64) .*%bb[0-9]+.*%bb[0-9]+.*%bb[0-9]+' "$work/range.ll"
"$JIANGC" --emit-llvm -o "$work/unit.ll" test/rebuild/run/unit.jiang
grep -q 'call void' "$work/unit.ll"
grep -q 'ret void' "$work/unit.ll"
if grep -Eq '= call void|phi void' "$work/unit.ll"; then exit 1; fi
"$JIANGC" --dump-core -o "$work/integer.core" test/rebuild/run/integer_ops.jiang
"$JIANGC" --emit-llvm -o "$work/integer.ll" test/rebuild/run/integer_ops.jiang
grep -Fq 'core.func.trap(' "$work/integer.core"
grep -Fq 'core.arith.intcast(' "$work/integer.core"
for op in sdiv srem udiv urem ashr lshr shl and or xor trunc; do
  grep -Fq " = $op " "$work/integer.ll"
done

"$JIANGC" --dump-core -o "$work/float.core" test/rebuild/run/float_casts.jiang
"$JIANGC" --emit-llvm -o "$work/float.ll" test/rebuild/run/float_casts.jiang
grep -Fq 'core.arith.fconstant(' "$work/float.core"
grep -Fq 'core.arith.fpcast(' "$work/float.core"
grep -Fq 'core.arith.fcmp(' "$work/float.core"
for op in fpext fptrunc fptosi fptoui sitofp uitofp fneg fcmp; do
  grep -Fq " = $op " "$work/float.ll"
done
"$JIANGC" --emit-llvm -o "$work/floating.ll" test/rebuild/run/floating.jiang
grep -Fq ' = phi float ' "$work/floating.ll"
grep -Fq ' = fadd half ' "$work/floating.ll"
grep -Fq ' = fdiv double ' "$work/floating.ll"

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
