# Jiang 编译器开发流程

日常构建、测试、重试和发布都必须遵守当前分支的自举链。不得自行指定自举版本，
不得用已有 next、临时编译器或额外中间版本生成 next。固定种子不匹配时停止并核查来源。

严格自举是发布的必要条件。必须从规定的上一版正式发行产物开始，按顺序重建所有必需的过渡编译器，
再用冻结的同一份发布源码生成 next 和 stable。记录各阶段的源码、编译器摘要和工具链，
使用本轮 stable 完成发布验证。任何一步失败都阻止发布。仅有 next 或聚焦测试通过不能替代这项验收。

## 0.7 正式入口

0.6.1 在异步循环中可能从错误的局部槽读取已经移入协程帧的数组下标。
`src/compiler/jiangc.jiang` 是唯一的编译器入口。
自举链为 `0.6.1 stable → 0.7.0-bootstrap next → 0.7.0 next → stable`。
过渡源码位于 `bootstrap/0.7.0` 工作树。该版本减少嵌套协程的借用分析和布局计算开销，
限制大子帧的内嵌，并将取消通知与子协程恢复分开调度。帧布局计算包含隐式取消路径，
以便恢复后仍能按初始化状态清理局部值。旧种子可能丢失只在取消时读取的析构标志。
该种子在检查泛型 Trait 约束时区分不同实参，保证构造方言权限按类型检查。
`std.jiang` 改为目录模块后，过渡编译器展开 `#package` 时必须通过 `__jiang_package_types`
直接加载 `src/std/package_info.jiang`。`src/std/jiang/package.jiang` 只声明模块。
旧种子在标准库清单报 `unresolved type in namespace: PackageInfo` 时需要重建过渡编译器。
过渡编译器还需解析 Trait 形参上的默认类型并在声明处检查类型名，才能读取 `std.jiang.Syntax<S = EmptyState>`。
省略实参的实例化由 0.7 next 验证。过渡编译器自身只需要编译声明。
0.7 的 `PackageInfo` 不含 `generate`。过渡编译器的 `validate_generate` 只在字段存在时校验旧配置。
若旧种子编译 `import std;` 返回成功却没有输出，请检查这处改动并验证发射的 LLVM IR 非空。
默认不修改 bootstrap 源码。只有按规定的自举链实际构建 next 失败，且已定位为 bootstrap 的问题时，
才允许针对该故障做最小修复，保留失败日志并从规定的前驱重建。next 或 stable 的测试失败不能单独作为修改 bootstrap 的理由。
bootstrap 只负责构建 next，不运行测试用例。日常回归使用本轮主仓库的 next，发布验证使用本轮 stable。
过渡编译器还支持 `T$.type_id()`，从当前标准库解析 `TypeID`，为特化后的具体类型发射静态标记。
因此可以直接编译使用 `D$.type_id()` 注册方言的 0.7 源码。
泛型异步函数按具体实参收集闭包引用。过渡编译器在创建协程帧后若又扫描未代换的模板，
会为没有实例的闭包预留入口，报 `jil_unfinished_generated_function`。修复过渡源码后须从规定的 stable 重建。

首次准备种子或过渡源码发生变化时，在主仓库根目录设置 `BOOTSTRAP_SOURCE` 指向过渡工作树。

```bash
export BUILD_DIR="$PWD/build/rebuild-0.7/bootstrap"
(
  cd "${BOOTSTRAP_SOURCE:?set BOOTSTRAP_SOURCE to the bootstrap checkout}"
  BOOTSTRAP_RELEASE_VERSION=0.6.1 BOOTSTRAP_BIN="$HOME/.jiang/versions/0.6.1/bin/jiangc" \
    COMPILER_BUILD_MODE=release BOOTSTRAP_DEPTH=next VERIFY=none bash script/build_next.sh
)
```

每次构建都由上述 `0.7.0-bootstrap` 直接生成 next。先核对种子来源和摘要。
主工作树的构建脚本默认读取 `build/rebuild-0.7/bootstrap/bin/jiangc.next`，
按当前包版本推导所需的 `<version>-bootstrap`，核对实际版本，并拒绝通过 `BOOTSTRAP_RELEASE_VERSION` 改写版本。

```bash
export BUILD_DIR="$PWD/build"
COMPILER_BUILD_MODE=release BOOTSTRAP_DEPTH=next VERIFY=none bash script/build_next.sh
```

按需使用 `JIANGC="$BUILD_DIR/bin/jiangc.next" bash script/test_direct_ir.sh` 检查前端。
发布前在独立目录由固定种子生成 next，再由本轮 next 生成 stable 并完成全量验证。

```bash
BUILD_DIR="$PWD/build/0.7-strict" COMPILER_BUILD_MODE=release \
BOOTSTRAP_DEPTH=stable VERIFY=full bash script/build_next.sh
```

### 编译器自身的缓存对照

[构建脚本](../script/build_next.sh#L139)为种子生成 next 的步骤新建临时缓存，退出时清理。
`NEXT_ARTIFACT_CACHE_DIR` 供 next 构建 stable 时使用。重复使用同一个 `BUILD_DIR` 不能让种子复用上次的临时缓存。
日常回归用已核实来源、源码快照、版本和摘要的当前 bootstrap 生成 next，再用本轮 next 运行相关测试。各阶段缓存保持隔离。

测跨进程增量性能时，在独立源码副本中用本轮生成的 Release next 测试同一 Debug 目标。测量产物禁止用作自举种子或 next。
为每种驱动准备独立的空缓存和输出路径，分别运行冷构建、无变化、单文件编辑和编辑后无变化。
每轮使用新进程，保持种子、驱动、参数和路径不变。另用空缓存重建修改后的同一份源码，核对诊断、对象和可执行文件。

对照脚本实际选择的托管 LLVM 和系统 Clang 时，显式指定 `--linker`，使用 `--artifact-cache-dir` 和 `--artifact-stats`。
分开记录脚本端到端与直接调用的耗时。[统计口径](rebuild/incremental.md#怎样判断一次命中省了多少工作)区分完整输出命中、提前复用与生成 LLVM 后的对象命中。

用[基准脚本](../script/artifact_cache_baseline.py)同时测 Debug 和 Release，可用 `--mode debug` 只测一个目标。

```bash
bash script/artifact_cache_baseline.sh --compiler "$BUILD_DIR/bin/jiangc.next" --linker /usr/bin/clang
```

脚本在独立目录依次改私有正文、公开默认实参、发射集合和链接输入。默认测 5 次无修改、3 次从相同缓存出发的私有编辑，
其余各测一次。每种改动都与同源码空缓存对照对象、符号、可执行文件和运行结果。只用本轮 next，旧版脚本的
`STABLE_JIANGC` 和 `BASELINE_*` 开关已移除。首行给出保留的目录，含工具与输入摘要、逐轮日志及 `runs.jsonl`。
`seconds` 只计编译器调用，`marks` 是收到统计行的时刻。RSS 与缓存大小以字节计。
`read_unique` 按访问时间估算读过的不同缓存文件总大小，可能受其他进程影响，无法测量时留空。
`written` 统计新发布或原子替换的文件大小。两者都不能代表物理磁盘流量。

### 前端回归

沿用上述 `BUILD_DIR`，用同一个 next 检查语言正例和源码的语法 IR，随后验证定向用例的诊断与运行结果。
两次扫描分别写入 `syntax.log` 和 `src.log`。`--strict` 会让任意失败返回非零状态。

```bash
export JIANGC="$BUILD_DIR/bin/jiangc.next"
python3 script/scan_rebuild_syntax.py --strict
python3 script/scan_rebuild_syntax.py --src --strict
TEST_ROOT=test TEST_LIST=test/profile/frontend.txt TEST_RELEASE_RUNS=1 bash script/test.sh
TEST_ROOT=test TEST_LIST=test/profile/visibility.txt TEST_RELEASE_RUNS=1 bash script/test.sh
"$JIANGC" --emit-llvm test/rebuild/emit/naked_entry.jiang -o "$BUILD_DIR/naked.ll"
grep -F ') naked {' "$BUILD_DIR/naked.ll"
```

裸入口样例只用于检查发射结果。目标专用的寄存器约束须在对应架构上检查。

## 0.6.1 自举

0.6.1 使用已发布的 0.6.0 stable 自举。0.6.0 需要用普通文件导入语法前端。

```text
0.6.0 stable
  -> 0.6.1-bootstrap next
  -> 0.6.1 next
  -> 0.6.1 stable
```

过渡源码可放在独立的 `bootstrap/0.6.1` worktree 中，使用 0.6.0 stable 和
`BOOTSTRAP_DEPTH=next` 构建。正式工作区通过 `BOOTSTRAP_RELEASE_VERSION=0.6.1-bootstrap`
和 `BOOTSTRAP_BIN` 选用该 worktree 的 `build/bin/jiangc.next`。

直接提供 0.6.0 stable 时，`script/build_next.sh` 创建独立源码快照，在快照内把语法前端的
目录导入改为文件导入，再构建过渡编译器。过渡编译器编译正式源码，生成 next 和 stable。
每一阶段使用独立的缓存并记录产物的 build ID。
此流程适用于同一源码版本的 Git 检出和源码归档。种子归档、校验和及运行命令见 [构建指南](build-and-test.md)。

复现时固定源码版本、0.6.0 种子归档及 LLVM SDK，使用新的 `BUILD_DIR`。
发布前固定过渡源码对应的 `0.6.1-bootstrap` tag，并在最终发布源码上执行 `next → stable` 和完整验证。

日常开发可用 `BOOTSTRAP_DEPTH=next VERIFY=none`，再对生成的编译器运行聚焦测试，例如：

```bash
JIANGC=./build/bin/jiangc.next TEST_ROOT=test/lang/package bash ./script/test.sh
```

0.6.0 历史源码的自举链为 `0.5.6 stable → 0.6.0 next → 0.6.0 stable`。

## 0.5.6 发布收尾

发布说明见 [0.5.6 release notes](releases/0.5.6.md)。最终源码冻结后，
严格自举和全量回归必须使用同一源码及生成的 stable；不能把较早提交的全量结果当作最终发布验收。
小改动在开发期间只做聚焦回归，最终门禁集中执行。

发布前核对函数默认表达式、接口缓存恢复、Bool atomic、所有权和取消竞争修复。
macOS arm64 与 Linux x86_64 分别验证自举、平台测试、打包与隔离安装，
检查版本、归档及校验和，并编译运行随包示例。详细待办与实际结果记录在版本 TODO。
发布提交必须同步安装版本、下载链接和当前版本标记；正式产物由通过门禁的同一提交生成。

### 0.5.5 历史 bootstrap

0.5.5 使用固定 bootstrap 源码 `fb264686f5b35374aa7d979a732784a312c38e2f`，由 0.5.4 stable
生成 next，再编译 0.5.5 release。该流程只用于复现 0.5.5 历史版本，不是 0.5.6 的构建输入。

## 破坏性升级

如果上一版 stable 无法解析或编译新源码，先从上一版可编译的源码建立
`bootstrap/<version>`。过渡分支只实现让下一阶段可编译所需的最小能力，不作为用户 release。

如果一轮过渡仍不足，可以增加 `bootstrap/<version>-2`。不要预先固定阶段数量；每个阶段都必须
由前一阶段编译，并且其 `jiangc.next` 必须通过新语法所需的语言测试。

通用链路为：

```text
previous stable
  -> bootstrap/<version>
  -> bootstrap/<version>-2（仅在需要时）
  -> release/<version> next
  -> release/<version> stable
```

阶段数量不受单个 bootstrap 限制，但新增阶段必须由固定的前一阶段以 strict 模式编译，
只需生成并验证该阶段 next；最终仍须完成 release `next -> stable`。
不得通过关闭类型、借用或 lifetime 检查打通交接；临时工作区产物不能自行串接成 bootstrap 链。
只有固定前一阶段确实无法编译下一阶段时，才补充必要的 bootstrap 能力。

release 分支保留自己的线性提交历史；bootstrap 分支只提供编译下一阶段所需的过渡编译器。
各阶段必须使用独立 build 目录，不混用编译产物。

### 固定自举输入与重复构建

每个阶段使用固定的源码 commit/tag，并保留种子编译器、LLVM/linker 的版本及文件哈希。
分支名、未提交的工作区和临时编译器路径不能单独标识可复现输入。构建期间不要修改源码。

导入表达式迁移使用 `bootstrap/0.5.4` 过渡阶段：该阶段保留 stable 可编译的系统模块语法，
由 0.5.3 stable 构建；下一阶段使用其 `0.5.4-bootstrap` 产物：

```bash
BOOTSTRAP_RELEASE_VERSION=0.5.4-bootstrap \
BOOTSTRAP_BIN=/path/to/bootstrap-0.5.4/build/bin/jiangc.next \
BUILD_DIR="$PWD/build/repro-a" \
COMPILER_BUILD_MODE=release BOOTSTRAP_DEPTH=stable VERIFY=none \
bash script/build_next.sh
```

重复构建时更换为独立的 `BUILD_DIR`，保持其余输入一致；逐阶段比较同名产物。
`jiangc.next` 和 `jiangc` 的不同文件名可能影响平台签名，不能用二者直接比较代替同名重建验证。
逐字节比较失败时应定位差异，不默认忽略签名或其他元数据。
`VERIFY=none` 仅用于分离构建验证与测试执行，不替代正式发布的完整测试。
可复现构建也不等于无后门证明，不能替代独立工具链验证。

### 0.5.3 enum ADT 过渡

0.5.3 用 payload enum 替代普通 tagged union，并在 compiler 源码中使用 builtin `#doc`。
0.5.2 stable 不能直接解析迁移后的 release 编译器源码。唯一的 bootstrap 支持 payload enum，
并在 lexer 中跳过只影响文档产物的 `#doc`，自身不复制文档 AST、artifact 或 renderer：

```text
Jiang 0.5.2 stable
  -> bootstrap/0.5.3 next
  -> release/0.5.3 next
  -> release/0.5.3 stable
```

先在 `bootstrap/0.5.3` worktree 中直接使用已安装的 0.5.2 stable：

```bash
bash ./script/build_next.sh
```

bootstrap 只需生成 `build/bin/jiangc.next`，不生成 stable。release worktree 必须直接使用该 next
生成 release next 和 stable，不得从未记录身份的任意 `jiangc` 开始冷启动。

### 0.5.2 严格检查过渡模式

0.5.2 的 mutable receiver/place 写能力规则始终执行同一套分析。bootstrap2 使用 audit 编译
release next；生成的 next 随后以 strict 模式编译 stable。audit 仅是 bootstrap 交接内部使用的
过渡能力，release 编译器不提供切换检查模式的命令行参数，也不能将 audit 结果作为验证证据。

上述 audit 机制仅用于重现 0.5.2 历史阶段，应使用对应版本脚本。当前编译器和构建脚本
不提供非严格模式；release candidate 必须严格自举成功后才能进入发布验证。

## Linux 首次 hosted port seed

0.5.0 正式产物只有 macOS arm64 compiler。0.5.1 首次建立 Linux x86_64 hosted 自举时，
平台 seed 桥接“尚无 Linux 可执行 stable compiler”这一 host 缺口。最终 0.5.1 compiler source
包含 0.5.0 无法解析的迁移语法，因此首次 release seed 使用 `0.5.1-bootstrap` 过渡编译器；
发布后的常规构建直接使用 0.5.1 stable。

在已有兼容 0.5.1 compiler 的 host 上生成 Linux compiler ELF object：

```bash
BOOTSTRAP_RELEASE_VERSION=0.5.1 \
BOOTSTRAP_BIN=/path/to/compatible/jiangc \
bash ./script/linux_port_seed.sh emit-object
```

把 `build/linux-port-seed/jiangc-x86_64-linux-gnu.o`、同目录 manifest 与同一 source revision
传到 Linux x86_64。Linux host 必须先通过 `script/install_llvm.sh` 下载并校验 Jiang 固定的
LLVM 22.1.8 SDK；只有 LLVM 维护工作才使用 `--from-source`。脚本会校验 source revision、
object SHA-256 和 LLVM fork revision，然后完成
native link 与 `seed -> next -> stable` 两跳自举：

```bash
bash ./script/linux_port_seed.sh bootstrap
```

link 阶段会先编译运行 Linux hosted ABI probe，锁定当前 provider 使用的 `stat`、`dirent`、
pthread storage、`-pthread` 和 `-ldl` 边界。probe 通过后，manifest 记录 source、bootstrap、LLVM、
glibc、kernel、object、seed、next 和 stable 身份。只需诊断 native link 时也可以单独运行：

```bash
bash ./script/linux_port_seed.sh link
```

port seed 不能替代 release compiler，也不能绕过 `next -> stable` 和 release 验证。
macOS -> Linux hosted executable 仍不属于普通 cross compilation 承诺；跨 host 阶段只生成
可在 Linux 使用 native LLVM/toolchain 链接的 ELF object。

两跳自举完成后，先运行 Linux hosted process 聚焦门禁：

```bash
JIANGC=build/bin/jiangc bash ./script/linux_hosted_process_smoke.sh
```

该门禁覆盖 inherit/PATH、stdout pipe、128 KiB pipe drain、stderr discard 和 signal 退出码，
并由外层 shell 确认 discard 样例没有向父进程 stderr 泄漏内容。

main queue 与 pthread/futex 运行时聚焦门禁：

```bash
JIANGC=build/bin/jiangc bash ./script/linux_hosted_runtime_smoke.sh
```

该门禁覆盖 main-domain round-trip/shutdown/stress、serial/concurrent domain 和跨线程等待。

文件系统与 lang provider dynamic library 聚焦门禁：

```bash
JIANGC=build/bin/jiangc bash ./script/linux_hosted_fs_smoke.sh
JIANGC=build/bin/jiangc bash ./script/linux_hosted_dylib_smoke.sh
```

文件系统门禁覆盖读写、文件锁、file/dir 判断、dangling symlink 删除和原子替换；provider 对
partial result 与 `EINTR` 的循环边界由实现审计和 compiler system tests 共同约束。
dylib 门禁会真实构建、加载和调用 `.so` provider，并验证缓存失效与损坏产物诊断。

完整 Linux release 验证在 `linux-hosted-full.yml` 中执行两跳自举、全部 compiler/language tests、
打包和隔离安装 smoke。非 `release/**` 分支只通过 `workflow_dispatch` 手动运行；release 分支 push
自动触发。Linux package 由以下入口生成：

```bash
bash ./script/package_linux_release.sh
RELEASE_SMOKE_BUILD=0 bash ./script/release_smoke.sh
```

release smoke 使用安装后的 compiler 编译运行 Hello 与 hosted capability sample；`ABI.txt` 记录最终
ELF 的最低 glibc symbol version、解释器、动态库边界和 SHA-256。

## Jiang 0.4.9 的可复现自举链

0.4.9 的 lifetime 语法和编译器源码升级需要两个过渡编译器。发布后固定的链路为：

```text
Jiang 0.4.8 stable
  -> tag 0.4.9-bootstrap
  -> tag 0.4.9-bootstrap2
  -> tag 0.4.9 的 next
  -> Jiang 0.4.9 stable
```

在新机器上复现时，依次 checkout 对应 tag，并把前一阶段生成的 `build/bin/jiangc.next`
作为下一阶段的 `BOOTSTRAP_BIN`。最后在 `0.4.9` tag 上运行：

```bash
BOOTSTRAP_RELEASE_VERSION=0.4.9 \
BOOTSTRAP_BIN=/path/to/0.4.9-bootstrap2/build/bin/jiangc.next \
BOOTSTRAP_DEPTH=stable \
VERIFY=full \
bash ./script/build_next.sh
```

这些 tag 是历史自举输入。0.5.0 最初由 0.4.9 stable 建立 `bootstrap/0.5.0` next；
Domain/Executor ABI 跨越再由该 next 构建 `bootstrap/0.5.0-2`。发布链固定为：

```text
Jiang 0.4.9 stable
  -> bootstrap/0.5.0 next
  -> bootstrap/0.5.0-2 next
  -> release/0.5.0 next
  -> release/0.5.0 stable
```

复现 0.5.0 release 时应使用 `0.5.0-bootstrap2` tag 生成的 `jiangc.next`，不能退回 0.4.9
直接编译已经采用新 Domain ABI 的 compiler source。发布后的常规 `main` 开发直接使用
0.5.0 stable；`try ... catch` 新语法没有进入 compiler source，因此历史链无需第三层 transition。

## Jiang 0.5.1 的可复现自举链

0.5.1 的 generic initializer 与 `coroutine.sync` 迁移需要一个过渡编译器。发布链固定为：

```text
Jiang 0.5.0 stable
  -> tag 0.5.1-bootstrap next
  -> tag 0.5.1 的 next
  -> Jiang 0.5.1 stable
```

Linux 首次 seed 由 macOS 上的 `0.5.1-bootstrap` 生成 ELF object，再在 Linux 使用 native LLVM
和系统 toolchain 链接，并执行同一套 next/stable 两跳。GitHub Actions 通过固定 bootstrap commit
复现该过程；发布后的普通构建直接使用 Jiang 0.5.1 stable。

## 分支和 tag 规则

- `release/<version>` 是正式发布分支。
- `bootstrap/<version>` 只在破坏性升级时创建。
- 第二个过渡阶段使用 `bootstrap/<version>-2`，对应 tag `<version>-bootstrap2`。
- 第一个固定 checkpoint 使用 tag `<version>-bootstrap`。
- 用户 release tag `<version>` 只指向正式 release 源码。
- 发布后可以删除本地 bootstrap worktree；tag 保留可复现链。

## 迁移和验证规则

- 只迁移当前 bootstrap compiler 已支持的源码改动。
- 删除旧语法前，先保证下一阶段编译器可以解析新语法且相关语言测试通过。
- 闭包等后续破坏性语法若超过当前 stable 能力，再建立新的 bootstrap 链，不复用已发布版本的
  历史 worktree。
- 每完成一个功能可以提交；提交前运行直接相关测试。
- 测试失败时先修复该失败，不重复运行已经通过且与修改无关的部分。
- 完整自举和 full-test 留到发布验证阶段。
- 不为了通过测试恢复已经废弃的兼容语义。

## 注意事项

- 默认 bootstrap 使用固定 versioned path，不受 `~/.jiang/bin/jiangc` 当前指向影响。
- 不依赖仓库内 `dist/` 解压目录作为默认 bootstrap。
- bootstrap 和 release 阶段不能共享 build 产物。
- bootstrap checkpoint 必须能独立编译下一阶段，不能依赖未提交源码。
