#!/usr/bin/env bash
# 保留既有脚本入口，参数与输出统一由基准程序处理。
set -eu
exec python3 "$(dirname "$0")/artifact_cache_baseline.py" "$@"
