#!/usr/bin/env bash
# Equivalent callers must not inherit their callees' private move paths.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
compiler="${JIANGC:-$root/build/bin/jiangc.next}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/frames.jiang" <<'JIANG'
async Int read_value(Int& value) { value$.get() }
async Int layer1(Int& v) { read_value(v) + read_value(v) + read_value(v) }
async Int layer2(Int& v) { layer1(v) + layer1(v) + layer1(v) }
async Int layer3(Int& v) { layer2(v) + layer2(v) + layer2(v) }
async Int layer4(Int& v) { layer3(v) + layer3(v) + layer3(v) }
struct TestDomain: Domain<kind = .serial> {
    associated ExecutorType = SerialExecutor;
    SerialExecutor make_executor(Self& self) { SerialExecutor() }
}
const TestDomain TestDomainValue = TestDomain();
Int main() {
    coroutine.sync(TestDomainValue) {
        Int value = 1;
        layer4(value$.ref())
    }
}
JIANG
if ! JIANG_BORROW_MEMORY_STATS=1 "$compiler" --artifact-cache-dir "$work/cache" \
    --check "$work/frames.jiang" > "$work/stats" 2>&1; then
  cat "$work/stats" >&2
  exit 1
fi
awk '
  /^borrow_memory=end / && / name=layer[1-4] / {
    print
    for (i = 1; i <= NF; i++) {
      if ($i ~ /^paths=/) {
        if (expected && expected != $i) exit 1
        expected = $i
        count++
      }
    }
  }
  /^borrow_memory=end / && / name=__lambda / {
    for (i = 1; i <= NF; i++) {
      if ($i ~ /^paths=/) {
        split($i, fields, "=")
        if (fields[2] > largest) largest = fields[2]
      }
    }
  }
  END {
    split(expected, layer, "=")
    if (count != 4 || !largest || largest > layer[2]) exit 1
  }
' "$work/stats"
