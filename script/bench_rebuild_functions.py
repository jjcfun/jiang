#!/usr/bin/env python3
"""比较两个重建编译器在相同输入下的函数检查耗时和内存。"""

import argparse
import os
from pathlib import Path
from statistics import median
import sys
from tempfile import TemporaryDirectory
from time import perf_counter_ns


def measure(compiler: Path, source: Path):
    # 每次启动新进程，按进程记录峰值，避免累计此前编译的资源使用。
    start = perf_counter_ns()
    pid = os.posix_spawn(str(compiler), [str(compiler), "--check", str(source)], os.environ)
    _, status, usage = os.wait4(pid, 0)
    elapsed = (perf_counter_ns() - start) / 1_000_000
    if status:
        raise SystemExit(f"{compiler} 检查 {source} 失败，退出码 {os.waitstatus_to_exitcode(status)}")
    rss = usage.ru_maxrss / (1024**2 if sys.platform == "darwin" else 1024)
    return elapsed, usage.ru_utime * 1000, usage.ru_stime * 1000, rss


def compare(compilers, source, repeat):
    results = [[], []]
    # 各预热一次，交替先后顺序。
    for run in range(repeat + 1):
        for index in ((1, 0) if run % 2 else (0, 1)):
            sample = measure(compilers[index], source)
            if run:
                results[index].append(sample)
    for label, samples in zip(("baseline", "candidate"), results):
        wall, user, system, rss = zip(*samples)
        print(f"{source.stem},{label},{median(wall):.2f},{median(user):.2f},{median(system):.2f},{max(rss):.2f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--repeat", type=int, default=9)
    parser.add_argument("--package", type=Path, action="append", default=[], help="额外检查的包目录，可重复")
    args = parser.parse_args()
    if args.repeat < 1:
        parser.error("--repeat 必须为正数")
    for package in args.package:
        if not package.is_dir():
            parser.error(f"找不到包目录 {package}")
    print("case,compiler,wall_ms,user_ms,system_ms,peak_MiB")
    with TemporaryDirectory() as directory:
        for kind, count, depth in [
            ("call", 256, 1), ("call", 128, 24), ("call", 32, 100),
            ("add", 128, 24), ("add", 32, 100), ("add", 16, 600),
        ]:
            source = Path(directory) / f"{kind}_{count}_{depth}.jiang"
            expr = "step(" * depth + "n" + ")" * depth if kind == "call" else "n" + " + 1" * depth
            lines = ["Int step(Int n) { n + 1 }"]
            lines.extend(f"Int f{i}(Int n) {{ {expr} }}" for i in range(count))
            lines.append("Int main() { f0(1) }")
            source.write_text("\n".join(lines) + "\n", encoding="utf-8")
            compare((args.baseline, args.candidate), source, args.repeat)

        # 相同的工作量，分别把长函数集中、分散到各个批次中。
        for distribution, depths in [
            ("clustered", [600] * 8 + [1] * 56),
            ("spread", ([600] + [1] * 7) * 8),
        ]:
            source = Path(directory) / f"mixed_{distribution}.jiang"
            lines = [f"Int f{i}(Int n) {{ n{' + 1' * depth} }}" for i, depth in enumerate(depths)]
            lines.append("Int main() { f0(1) }")
            source.write_text("\n".join(lines) + "\n", encoding="utf-8")
            compare((args.baseline, args.candidate), source, args.repeat)
    for package in args.package:
        compare((args.baseline, args.candidate), package, args.repeat)


if __name__ == "__main__":
    main()
