# 从旧版 artifact_cache_smoke.sh 保留的反射用例，依赖原脚本的辅助函数。
check_reflection_documentation() {
  local fixture="$WORK_DIR/reflection-doc"
  local cache="$WORK_DIR/reflection-doc-cache"
  local prefix="$WORK_DIR/reflection-doc"
  cp -R "$ROOT_DIR/test/compiler/fixture/reflection_doc_cache" "$fixture"
  check_only "$cache" "$prefix-check-cold.log" "$fixture/app"
  compile_executable "$JIANGC" "$cache" "$prefix-cold.log" "$prefix-cold" "$fixture/app"
  expect_exit "$prefix-cold" 1
  check_only "$cache" "$prefix-check-hot.log" "$fixture/app"
  compile_executable "$JIANGC" "$cache" "$prefix-hot.log" "$prefix-hot" "$fixture/app"
  expect_exit "$prefix-hot" 1
  require_stat_eq "$prefix-hot.log" artifact_emitted_units 0

  cp "$fixture/library_changed.jiang" "$fixture/library/main.jiang"
  check_only "$cache" "$prefix-check-changed.log" "$fixture/app"
  compile_executable "$JIANGC" "$cache" "$prefix-changed.log" "$prefix-changed" "$fixture/app"
  expect_exit "$prefix-changed" 4
  require_stat_ge "$prefix-changed.log" artifact_emitted_units 1
  compile_executable "$JIANGC" "$cache" "$prefix-changed-hot.log" "$prefix-changed" "$fixture/app"
  expect_exit "$prefix-changed" 4
  require_stat_eq "$prefix-changed-hot.log" artifact_no_op_hits 1

  cp "$fixture/library_unread.jiang" "$fixture/library/main.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-unread.log" "$prefix-unread" "$fixture/app"
  expect_exit "$prefix-unread" 4
  require_stat_eq "$prefix-unread.log" artifact_emitted_units 0
  cp "$fixture/library_removed.jiang" "$fixture/library/main.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-removed.log" "$prefix-removed" "$fixture/app"
  expect_exit "$prefix-removed" 0
  require_stat_ge "$prefix-removed.log" artifact_emitted_units 1
  cp "$ROOT_DIR/test/compiler/fixture/reflection_doc_cache/library/main.jiang" "$fixture/library/main.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-restored.log" "$prefix-restored" "$fixture/app"
  expect_exit "$prefix-restored" 1

  compile_executable "$JIANGC" "$cache" "$prefix-local-cold.log" "$prefix-local" "$fixture/local"
  expect_exit "$prefix-local" 1
  compile_executable "$JIANGC" "$cache" "$prefix-local-hot.log" "$prefix-local-hot" "$fixture/local"
  expect_exit "$prefix-local-hot" 1
  require_stat_eq "$prefix-local-hot.log" artifact_emitted_units 0
  cp "$fixture/local_changed.jiang" "$fixture/local/main.jiang"
  check_only "$cache" "$prefix-local-check.log" "$fixture/local"
  compile_executable "$JIANGC" "$cache" "$prefix-local-changed.log" "$prefix-local" "$fixture/local"
  expect_exit "$prefix-local" 4
  require_stat_ge "$prefix-local-changed.log" artifact_emitted_units 1
}

write_reflection_location_input() {
  printf '#doc(module)\n    位置输入。\n#end\npublic Int unused() {%sreturn 1; }\n' "$2" >"$1"
  printf 'public struct Box {\npublic Int field;\n}\n' >>"$1"
}

write_reflection_location_local() {
  write_reflection_location_input "$1" "$2"
  cat >>"$1" <<'EOF'
Int width<T>() { return reflect.type_of<T>().members().get(0).location().line; }
const Int line = width<Box>();
Int main() { return line; }
EOF
}

check_reflection_location() {
  local fixture="$WORK_DIR/reflection-location"
  local cache="$WORK_DIR/reflection-location-cache"
  local prefix="$WORK_DIR/reflection-location"
  cp -R "$ROOT_DIR/test/compiler/fixture/reflection_doc_cache" "$fixture"
  cat >"$fixture/reader/main.jiang" <<'EOF'
#doc(module)
    跨包读取字段位置。
#end
public Int width<T>() { return reflect.type_of<T>().members().get(0).location().line; }
EOF
  write_reflection_location_input "$fixture/library/main.jiang" '   '
  check_only "$cache" "$prefix-check-cold.log" "$fixture/app"
  compile_executable "$JIANGC" "$cache" "$prefix-cold.log" "$prefix-cold" "$fixture/app"
  expect_exit "$prefix-cold" 6
  compile_executable "$JIANGC" "$cache" "$prefix-hot.log" "$prefix-hot" "$fixture/app"
  expect_exit "$prefix-hot" 6
  require_stat_eq "$prefix-hot.log" artifact_emitted_units 0

  # 字节 offset 不变，仅将一个空格替换为换行。
  write_reflection_location_input "$fixture/library/main.jiang" $'\n  '
  check_only "$cache" "$prefix-check-changed.log" "$fixture/app"
  compile_executable "$JIANGC" "$cache" "$prefix-changed.log" "$prefix-changed" "$fixture/app"
  expect_exit "$prefix-changed" 7
  require_stat_ge "$prefix-changed.log" artifact_emitted_units 1
  compile_executable "$JIANGC" "$cache" "$prefix-changed-hot.log" "$prefix-changed" "$fixture/app"
  expect_exit "$prefix-changed" 7
  require_stat_eq "$prefix-changed-hot.log" artifact_no_op_hits 1

  # 只改变字段之后的空白；被读取的位置保持不变，不应额外发射 object。
  printf '\n\n' >>"$fixture/library/main.jiang"
  compile_executable "$JIANGC" "$cache" "$prefix-unread.log" "$prefix-unread" "$fixture/app"
  expect_exit "$prefix-unread" 7
  require_stat_eq "$prefix-unread.log" artifact_emitted_units 0
  write_reflection_location_input "$fixture/library/main.jiang" '   '
  compile_executable "$JIANGC" "$cache" "$prefix-reverted.log" "$prefix-reverted" "$fixture/app"
  expect_exit "$prefix-reverted" 6

  write_reflection_location_local "$fixture/local/main.jiang" '   '
  compile_executable "$JIANGC" "$cache" "$prefix-local-cold.log" "$prefix-local" "$fixture/local"
  expect_exit "$prefix-local" 6
  compile_executable "$JIANGC" "$cache" "$prefix-local-hot.log" "$prefix-local-hot" "$fixture/local"
  expect_exit "$prefix-local-hot" 6
  require_stat_eq "$prefix-local-hot.log" artifact_emitted_units 0
  write_reflection_location_local "$fixture/local/main.jiang" $'\n  '
  check_only "$cache" "$prefix-local-check.log" "$fixture/local"
  compile_executable "$JIANGC" "$cache" "$prefix-local-changed.log" "$prefix-local" "$fixture/local"
  expect_exit "$prefix-local" 7
  require_stat_ge "$prefix-local-changed.log" artifact_emitted_units 1
}

write_reflection_scalar_input() {
  printf '#doc(module)\n    标量反射缓存输入。\n#end\n' >"$1"
  printf 'public struct Box { public Int work(self, Int %s%s) { return %s; } }\n' "$2" "$3" "$4" >>"$1"
}

write_reflection_scalar_local() {
  local output="$1/local/main.jiang"
  write_reflection_scalar_input "$output" "$2" "$3" "$4"
  sed '1,/^#end$/d' "$1/reader/main.jiang" >>"$output"
  printf '\nconst Int result = width<Box>(); Int main() { return result; }\n' >>"$output"
}

check_reflection_scalar() {
  local fixture="$WORK_DIR/reflection-scalar"
  local cache="$WORK_DIR/reflection-scalar-cache"
  local prefix="$WORK_DIR/reflection-scalar"
  cp -R "$ROOT_DIR/test/compiler/fixture/reflection_doc_cache" "$fixture"
  cat >"$fixture/reader/main.jiang" <<'EOF'
#doc(module)
    跨包读取函数与参数标量。
#end
public Int width<T>() {
    _ decl = reflect.type_of<T>().members().get(0);
    guard decl is .function(fn) else { return 0; }
    _ param = fn.signature().parameters.get(0);
    Int extra = if param.has_default() { 1 } else { 0 };
    return decl.name().length + param.name().length + extra;
}
EOF
  write_reflection_scalar_input "$fixture/library/main.jiang" value ' = 1' value
  check_only "$cache" "$prefix-check-cold.log" "$fixture/app"
  compile_executable "$JIANGC" "$cache" "$prefix-cold.log" "$prefix-cold" "$fixture/app"
  expect_exit "$prefix-cold" 10
  compile_executable "$JIANGC" "$cache" "$prefix-hot.log" "$prefix-hot" "$fixture/app"
  expect_exit "$prefix-hot" 10
  require_stat_eq "$prefix-hot.log" artifact_emitted_units 0

  write_reflection_scalar_input "$fixture/library/main.jiang" value ' = 9' 'value + 1'
  compile_executable "$JIANGC" "$cache" "$prefix-body.log" "$prefix-body" "$fixture/app"
  expect_exit "$prefix-body" 10
  write_reflection_scalar_input "$fixture/library/main.jiang" id ' = 9' id
  check_only "$cache" "$prefix-check-name.log" "$fixture/app"
  compile_executable "$JIANGC" "$cache" "$prefix-name.log" "$prefix-name" "$fixture/app"
  expect_exit "$prefix-name" 7
  require_stat_ge "$prefix-name.log" artifact_emitted_units 1
  write_reflection_scalar_input "$fixture/library/main.jiang" id '' id
  check_only "$cache" "$prefix-check-default.log" "$fixture/app"
  compile_executable "$JIANGC" "$cache" "$prefix-default.log" "$prefix-default" "$fixture/app"
  expect_exit "$prefix-default" 6
  compile_executable "$JIANGC" "$cache" "$prefix-default-hot.log" "$prefix-default-hot" "$fixture/app"
  expect_exit "$prefix-default-hot" 6
  require_stat_eq "$prefix-default-hot.log" artifact_emitted_units 0
  write_reflection_scalar_input "$fixture/library/main.jiang" value ' = 1' value
  compile_executable "$JIANGC" "$cache" "$prefix-restored.log" "$prefix-restored" "$fixture/app"
  expect_exit "$prefix-restored" 10

  write_reflection_scalar_local "$fixture" value ' = 1' value
  compile_executable "$JIANGC" "$cache" "$prefix-local.log" "$prefix-local" "$fixture/local"
  expect_exit "$prefix-local" 10
  compile_executable "$JIANGC" "$cache" "$prefix-local-hot.log" "$prefix-local-hot" "$fixture/local"
  expect_exit "$prefix-local-hot" 10
  require_stat_eq "$prefix-local-hot.log" artifact_emitted_units 0
  write_reflection_scalar_local "$fixture" id '' id
  check_only "$cache" "$prefix-local-check.log" "$fixture/local"
  compile_executable "$JIANGC" "$cache" "$prefix-local-changed.log" "$prefix-local-changed" "$fixture/local"
  expect_exit "$prefix-local-changed" 6
}

run_check reflection_documentation "reflection documentation and object invalidation" check_reflection_documentation
run_check reflection_location "reflection locations and object invalidation" check_reflection_location
run_check reflection_scalar "reflection declaration scalars and object invalidation" check_reflection_scalar
