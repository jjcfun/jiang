"""用指定宿主原样编译固定语法包，核对根文件的声明序列、可执行结果和诊断位置。"""
import hashlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
ROOTS = {
    "calc": ["function"],
    "named": ["function"],
    "sql": ["function"],
    "root": ["alias", "function"],
    "aliases": ["alias", "alias", "function"],
    "roles": ["function"] * 4 + ["record"] + ["function"] * 3,
}
ERRORS = {
    "calc_trailing": ("custom_syntax_error", 6, 37),
    "wrong_role": ("lang_syntax_invalid_request", 6, 15),
    "bad_span": ("lang_syntax_invalid_request", 6, 15),
    "nested": ("lang_syntax_invalid_request", 6, 15),
    "stale": ("lang_syntax_invalid_request", 6, 22),
}


def check_sources():
    manifest = ROOT / "test/profile/language-packages.sha256"
    pinned = set()
    for line in manifest.read_text().splitlines():
        digest, name = line.split("  ", 1)
        source = ROOT / name
        pinned.add(source)
        if hashlib.sha256(source.read_bytes()).hexdigest() != digest:
            raise SystemExit(f"语法包源码与基线不同 {name}")
    if not pinned:
        raise SystemExit("语法包源码基线为空")
    for directory in {source.parent for source in pinned}:
        for source in directory.rglob("*.jiang"):
            if source not in pinned:
                raise SystemExit(f"语法包新增了未登记的源码 {source.relative_to(ROOT)}")


def check_host(host, work):
    def compile_case(*args, failure=False):
        result = subprocess.run([host, "--artifact-cache-dir", work / "cache", *args],
                                cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if result.returncode != int(failure):
            raise SystemExit(f"{args} exited {result.returncode}\n{result.stdout}")
        return result.stdout

    for name, expected in ROOTS.items():
        package = f"test/rebuild/run/language_{name}"
        syntax = compile_case("--dump-syntax", package)
        actual = re.findall(r"^jiang\.syntax\.(\w+)\(", syntax, re.MULTILINE)
        if actual != expected:
            raise SystemExit(f"{package} expected {expected}, got {actual}")
        binary = work / name
        compile_case(package, "-o", binary)
        status = subprocess.run([binary], cwd=ROOT).returncode
        if status != 42:
            raise SystemExit(f"{package} exited {status}, expected 42")
        print("PASS", package, actual, status, flush=True)

    for name, (code, line, column) in ERRORS.items():
        package = f"test/rebuild/fail/language_{name}"
        output = compile_case("--check", package, failure=True)
        expected = [f"{package}/main.jiang:{line}:{column}", code]
        if output.splitlines()[:2] != expected:
            raise SystemExit(f"{package} expected {expected}, got {output}")
        print("PASS", *expected, flush=True)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 script/language_regression.py /path/to/jiangc")
    check_sources()
    with tempfile.TemporaryDirectory(prefix="jiang-language-") as directory:
        check_host(Path(sys.argv[1]).resolve(), Path(directory))
    check_sources()
