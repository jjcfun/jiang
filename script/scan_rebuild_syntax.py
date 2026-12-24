#!/usr/bin/env python3
"""并行导出正例的语法 IR。可用上一批日志检查回退，不做包解析或语义检查。"""

import argparse
import os
import platform
import re
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def sources():
    host = {"Darwin": "macos", "Linux": "linux"}.get(platform.system(), "unsupported")
    for path in sorted(Path("test/lang").rglob("*.jiang")):
        if path.name == "package.jiang" or not {"run", "check", "emit"}.intersection(path.parts):
            continue
        marker = re.search(rb"test-platform:[ \t]*(\S+)", path.read_bytes())
        if not marker or marker[1] == host.encode():
            yield str(path)


def probe(compiler, source, output):
    try:
        result = subprocess.run([compiler, "--dump-syntax", "-o", output, source],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30)
    except subprocess.TimeoutExpired:
        return "ERROR", "timeout"
    if result.returncode == 0:
        return ("PASS", "") if output.is_file() else ("ERROR", "missing output")
    detail = result.stdout.decode(errors="replace").strip().replace("\n", " ")
    if result.returncode != 1 or not detail or "invalid_syntax" in detail or "assertion failed" in detail:
        return "ERROR", f"exit={result.returncode} {detail}"
    return "FAIL", detail


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="上一批 syntax.log")
    parser.add_argument("--src", action="store_true", help="扫描 src 下的编译器与标准库源码")
    parser.add_argument("--strict", action="store_true", help="任意正例失败都返回非零状态")
    args = parser.parse_args()
    build = Path(os.environ.get("BUILD_DIR", "build"))
    compiler = Path(os.environ.get("JIANGC", build / "bin/jiangc.next"))
    log = build / ("src.log" if args.src else "syntax.log")
    jobs = int(os.environ.get("TEST_JOBS", "6"))
    previous = set()
    if args.baseline:
        previous = {line.split()[1] for line in args.baseline.read_text().splitlines() if line.startswith("PASS ")}
        if not previous or args.baseline.resolve() == log.resolve():
            parser.error("请指定另一批包含通过记录的语法日志")
    files = sorted(map(str, Path("src").rglob("*.jiang"))) if args.src else list(sources())
    if not files or not compiler.is_file() or jobs < 1:
        parser.error("请在仓库根目录检查 BUILD_DIR、TEST_JOBS 和扫描目录")
    passed = set()
    errors = 0
    with tempfile.TemporaryDirectory(dir=build) as work, ThreadPoolExecutor(jobs) as pool:
        results = [pool.submit(probe, compiler, path, Path(work) / str(i)) for i, path in enumerate(files)]
        with log.open("w") as stream:
            for path, future in zip(files, results):
                status, detail = future.result()
                print(f"{status} {path} {detail}".rstrip(), file=stream)
                if status == "PASS":
                    passed.add(path)
                elif status == "ERROR":
                    print(status, path, detail)
                    errors += 1
    print(f"syntax {len(passed)}/{len(files)}, errors {errors}, log {log}")
    if args.baseline:
        print(f"gained {len(passed - previous)}, lost {len(previous - passed)}")
        for path in sorted(previous - passed):
            print("LOST", path)
    return int(bool(errors or previous - passed or args.strict and len(passed) != len(files)))


if __name__ == "__main__":
    raise SystemExit(main())
