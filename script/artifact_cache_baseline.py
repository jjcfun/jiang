#!/usr/bin/env python3
"""在独立进程中构建编译器样本。每次编辑都以同源码、同输出路径的空缓存构建为准。"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import resource
import shutil
import subprocess
import sys
import tempfile
import time


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def replace(path, before, after):
    text = path.read_text()
    require(text.count(before) == 1, f"找不到唯一编辑点 {before!r}")
    path.write_text(text.replace(before, after))


def files(cache):
    return [p for p in cache.rglob("*") if p.is_file() and p.stat().st_size]


def measure(command, source, cache, log):
    # 只对本轮私有缓存标记访问时间。保留旧文件句柄，原子替换后仍可判断旧文件是否被读。
    # 统计触及的不同文件字节，重复读取算一次。文件系统不维护 atime 时明确留空。
    old = {}
    probe = log.with_suffix(".probe")
    probe.write_bytes(b"1")
    os.utime(probe, ns=(0, probe.stat().st_mtime_ns))
    probe.read_bytes()
    before = {p: p.stat() for p in files(cache)}
    limit, _ = resource.getrlimit(resource.RLIMIT_NOFILE)
    atime = probe.stat().st_atime_ns > 0 and (limit == resource.RLIM_INFINITY or len(before) + 32 < limit)
    probe.unlink()
    try:
        if atime:
            for path, info in before.items():
                old[path] = path.open("rb")
                os.utime(path, ns=(0, info.st_mtime_ns))
        marks = {}
        start = time.perf_counter()
        with log.open("w") as output, subprocess.Popen(
            command, cwd=source, env=dict(os.environ, PWD=str(source)),
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
        ) as child:
            for line in child.stdout:
                if line.startswith("artifact_"):
                    marks[line.split("=", 1)[0]] = time.perf_counter() - start
                output.write(line)
            _, status, usage = os.wait4(child.pid, 0)
            child.returncode = os.waitstatus_to_exitcode(status)
        elapsed = time.perf_counter() - start
        require(not child.returncode, f"编译失败，见 {log}")
        read = sum(before[p].st_size for p, f in old.items() if os.fstat(f.fileno()).st_atime_ns) if atime else None
    finally:
        for f in old.values():
            f.close()
    after = {p: p.stat() for p in files(cache)}
    written = sum(s.st_size for p, s in after.items() if p not in before or not os.path.samestat(before[p], s))
    stats = {k: int(v) for k, v in re.findall(r"artifact_(\w+)=(\d+)", log.read_text())}
    require(stats.get("prediction_mismatch") == 0, f"清单预测不一致或缺少统计，见 {log}")
    require(stats["object_miss"] + stats["object_hit"] == stats["emitted_units"] + stats["reused_units"],
            f"对象工作量不一致，见 {log}")
    if stats["output_hit"]:
        require(not any(stats[k] for k in ("frontend_count", "object_hit", "object_miss", "link_count")),
                f"完整命中重复计数，见 {log}")
    return dict(seconds=elapsed, user=usage.ru_utime, system=usage.ru_stime,
                rss=usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024),
                read_unique=read, written=written, cache_size=sum(s.st_size for s in after.values()),
                marks=marks, stats=stats)


def run(args, work, mode):
    root = work / mode
    source = root / "source"
    shutil.copytree(work / "common", source)
    cache = root / "cache"
    output = root / "sample"
    cli = source / "src/compiler/driver/cli.jiang"
    # 修改有真实调用者的默认实参。只改默认值也必须重算省略实参的调用。
    replace(cli, "Int run(process.ProgramArguments args)", "Int run(process.ProgramArguments args, Int offset = 0)")
    replace(cli, "return version();", "return version() + offset;")
    link = []

    def build(label, store, code):
        cmd = [str(args.compiler), "--mode", mode, "--linker", args.linker, "--artifact-cache-dir", str(store),
               "--artifact-stats", *link, "-o", str(output), "src/compiler/jiangc.jiang"]
        data = measure(cmd, source, store, root / (label + ".log"))
        result = subprocess.run([output, "--version"], cwd=source, capture_output=True)
        prefix = b"jiang " if label == "cold" or label.startswith("hot") else b"sample "
        require(result.returncode == code and result.stdout.startswith(prefix), f"{label} 运行结果不符")
        symbols = subprocess.check_output(["nm", "-g", output])
        require((b"jiang_cache_marker" in symbols) == bool(link), f"{label} 链接符号不符")
        data.update(mode=mode, label=label, command=cmd, source=digest(cli), binary=digest(output),
                    symbols=hashlib.sha256(symbols).hexdigest(), exit=code, stdout=result.stdout.decode())
        with (work / "runs.jsonl").open("a") as report:
            print(json.dumps(data), file=report)
        print(mode, label, round(data["seconds"], 3), data["rss"], data["read_unique"], data["written"], flush=True)
        return data

    def compare(actual, expected):
        for key in ("binary", "symbols", "stdout", "exit", "source"):
            require(actual[key] == expected[key], f"{actual['label']} 与冷编译的 {key} 不一致")

    def edited(label, code, repeats=1):
        # 每次从同一版输出和同一组缓存出发。复制和校验不计入编译时间。
        if repeats > 1:
            shutil.copytree(cache, root / "prior")
            shutil.copy2(output, root / "previous")
        for i in range(repeats):
            if i:
                shutil.rmtree(cache)
                shutil.copytree(root / "prior", cache)
                shutil.copy2(root / "previous", output)
            current = build(f"{label}-{i+1}", cache, code)
            if i:
                compare(current, initial)
            else:
                initial = current
        fresh = root / ("clean-" + label)
        control = build(label + "-clean", fresh, code)
        require(not control["stats"]["manifest_found"], "对照组意外复用旧清单")
        compare(initial, control)
        objects = list(fresh.rglob("*.o"))
        require(objects, f"{label} 缺少对照对象")
        for obj in objects:
            require(digest(obj) == digest(cache / obj.relative_to(fresh)), f"{label} 对象不一致 {obj}")

        return len(objects)

    first = build("cold", cache, 0)
    for i in range(args.hot):
        compare(build(f"hot-{i+1}", cache, 0), first)
    replace(cli, 'out.write_all("jiang ")', 'out.write_all("sample ")')
    edited("private", 0, args.repeat)
    replace(cli, "Int offset = 0)", "Int offset = 1)")
    prior_count = edited("public", 1)
    extra = cli.with_name("extra.jiang")
    extra.write_text("#doc(module)\n    增加一个实际发射的文件单元。\n#end\npublic Int value() { 2 }\n")
    replace(cli, "import std;", 'import std;\nalias extra = import "./extra.jiang";')
    replace(cli, "return version() + offset;", "return version() + offset + extra.value();")
    require(edited("emission", 3) == prior_count + 1, "新增文件没有产生独立发射单元")
    link.extend(("--link-arg", str(work / "marker.o")))
    edited("link", 3)


def main():
    repo = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=os.getenv("CURRENT_JIANGC") or os.getenv("JIANGC")
                        or repo / "build/bin/jiangc.next")
    parser.add_argument("--linker", default=os.getenv("LLVM_CLANG", "clang"))
    parser.add_argument("--mode", choices=["debug", "release", "both"], default="both")
    parser.add_argument("--hot", type=int, default=5)
    parser.add_argument("--repeat", type=int, default=3)
    args = parser.parse_args()
    args.compiler = args.compiler.resolve(strict=True)
    require(args.hot > 0 and args.repeat > 0, "样本数必须大于零")
    args.linker = shutil.which(args.linker)
    require(args.linker, "找不到 clang")
    (repo / "build").mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="artifact-baseline.", dir=repo / "build"))
    print(work, flush=True)
    source = work / "common"
    shutil.copytree(repo / "src", source / "src")
    shutil.copy2(repo / "package.jiang", source)
    tools = {str(p): [digest(p), subprocess.check_output([p, "--version"], text=True)]
             for p in (args.compiler, Path(args.linker))}
    require("-bootstrap" not in tools[str(args.compiler)][1].splitlines()[0], "请指定本轮主树的 next")
    inputs = {str(p.relative_to(source)): digest(p) for p in source.rglob("*") if p.is_file()}
    (work / "identity.json").write_text(json.dumps(dict(tools=tools, sources=inputs, platform=platform.platform(),
                                                      script=digest(Path(__file__))), indent=2))
    subprocess.run([args.linker, "-x", "c", "-", "-c", "-o", work / "marker.o"],
                   input=b"int jiang_cache_marker(void) {return 7;}\n", check=True)
    print("mode case seconds rss read_unique written", flush=True)
    for mode in ("debug", "release") if args.mode == "both" else (args.mode,):
        run(args, work, mode)
    require(all(digest(Path(p)) == v[0] for p, v in tools.items()), "测量期间工具发生变化")


if __name__ == "__main__":
    main()
