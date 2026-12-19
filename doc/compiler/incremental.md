# Incremental Compilation 设计

本文记录 0.6.1 的方案。0.7 见[统一主流程](../rebuild/README.md#统一主流程)与[依赖和失效](../rebuild/README.md#依赖与失效)。

增量编译只复用具有稳定身份的语义事实和构建产物。`DefId`、`TypeId`、Semantic Model node、
`jil.FunctionId` 等均为单次 compilation 的 handle，不能写入长期缓存。

## 持久边界

语义与产物持久化为三类内容，另有构建目标到成功上下文的轻量索引：

```text
cache/<context-key>/
  sources/<stable-source-id>.ji
  objects/<stable-source-id>.o
  objects/<stable-source-id>.mono.o
  builds/<target-id>.jbuild
cache/targets/<environment-and-invocation-key>/builds/<target-id>.context
```

- `.ji` 是单个 source 的纯语义 interface。
- `.o` 与 `.mono.o` 是 debug 模式的粗粒度 codegen work product。
- `.jbuild` 是单个 build target 的上次成功状态；只有 debug 保存 work-product index。
- release 使用 whole-package codegen，不保存细粒度 object 记录。

不存在 `.jd`、`.jai`、每 object sidecar、逐泛型实例 object 或 object closure。源码改名会形成新的
stable source identity；旧文件由显式 cache clean 清理，当前不实现自动 GC 或缓存数据库。

## Context 与稳定身份

`context-key` 隔离所有会改变语义或机器码的构建上下文：

- compiler build/schema 和 language version；
- target/ABI；
- LLVM/toolchain；
- debug/release backend profile；
- package/lang 配置产生的 import-resolution fingerprint。

源码内容变化不改变 context。stable source identity 由 package identity 与规范化包内相对路径
生成，不包含 `SourceId` 或源码 hash。同一 source 的 `.ji`、`.o` 和 `.mono.o` 共用这个 identity，
只由目录与固定后缀区分。

原生包配置及其初始化 helper 属于本次编译输入。完成求值的配置模块连同导入闭包纳入最终
模块图，即使 root 没有显式导入 `package.jiang`，也与源码依赖图使用同一调度范围；初始化
阶段已完成的声明和常量继续复用。

## `.ji`：纯语义 source interface

`.ji` header 保存：

- format/schema 与 compiler version；
- stable source identity；
- source mtime、size 和 source hash；
- package-visible 与 public interface fingerprint；
- section table 的位置和数量。

section table 当前描述 import summary、interface、generic template、source map 和可选 documentation。
每项保存 offset、length 与内容 hash。interface section 保存 declaration signature/body fingerprint，不保存
QueryValue、Semantic Model 会话对象或任何 session-local ID。`.ji` 不保存 object、链接输入或
codegen summary。

documentation section 稀疏保存 module Markdown，以及公开 declaration 的 stable symbol identity
到 Markdown 的映射。它拥有独立 section hash，不进入 interface、object、monomorph 或 codegen
fingerprint；普通编译不需要读取，文档工具可以按需单独读取。

长驻 `CompilerSession` 可以在 `SourceStore` 中为文件路径设置未保存文本 overlay。overlay 与磁盘
source 共用规范化路径和 `SourceId`，每次内容变化递增 revision；存在 overlay 时不读取旧 `.ji`
header，也不发布新的 `.ji`。清除 overlay 后，下一轮重新读取磁盘并按内容 hash 正常失效。

单次 compilation 内，同一路径只验证一次磁盘快照。后续 import 复用 `SourceId`、正文及已计算的
content hash；下一轮清除验证标记，重新读取或校验 `.ji` header。模块的 stable source identity
按本轮 `ModuleId` 记忆，随 generation 一起清除，避免在每次声明观察时重复路径规范化与哈希。

workspace 打开时先建立 `PackageHandle`，只解析 root path/package manifest。源码路径进入 module graph
时由 `SourceStore` 建立或复用 `SourceInfo` 与 session-local `SourceId`；`.ji` header 命中不读取正文，
cache miss 或 overlay 才 materialize 完整 `Source`。stable source identity 只由 stable package identity
和规范化 source path 计算，不包含 `SourceId` 数值。后续 `compile_loaded` 复用规范化入口路径，
但每轮重新读取 SourceStore、执行 import discovery 并重建 session-local ModuleGraph 和语义表；
package 对象不缓存旧 `DefId` 或 `TypeId`。

每轮 check 完成后，`CompilerQueries` 组合当前 `SourceMap`、Semantic Model 和 `TypeCheckStore`，
按 source byte offset 提供 definition、type 和 span 查询。查询结果是本轮 session-local ID，
不会写入 `.ji`，调用方不能跨 `begin_compilation` 保留 `NodeId`、`DefId` 或 `TypeId`。
`QueryEngine` 由每个 `CompilerSession` 独立持有。新一轮编译清空含本轮 ID 的查询；
稳定声明身份对应的 signature/body fingerprint 完成值留在本会话内，源码模型重算或
`.ji` 接口恢复时按稳定身份显式失效并发布新值。
成功解析的纯 Jiang AST 按 `SourceId` 与正文 hash 留在本会话，重建模块图时复制给本轮使用；
失败解析和依赖 Lang Provider 的解析不缓存。编辑后的源码重新解析，未改源码避免重复词法与语法分析。

编辑器前端允许 imported source 使用错误恢复 AST，并在函数签名已完成时保留部分 body。
未解析引用形成 invalid node，已有局部声明仍可用于补全；失败状态与诊断继续保留，
不发布 declaration observations 或 `.ji` 成功缓存。普通编译仍在语法或语义错误处失败。

读取分阶段进行：

```text
source graph       -> header + compact import summary
resolve/type check -> interface section
monomorph          -> generic template section
documentation tool -> documentation section
```

读取 section 时使用 `read_at` 并校验 section hash，不为每个 source 长期保持文件句柄。
`--check` 只发布 `.ji`，不读取或修改 `.jbuild`，也不生成 object fingerprint。

## SourceDependencyGraph

`SourceDependencyGraph` 是单次 compilation 的 source 级依赖图：

- 节点由连续 `SourceNodeId` 标识，保存 stable source/package identity、相对路径、旧 `.ji` 的
  package/public interface fingerprint 和 dirty/candidate；
- 正向边为 `source -> dependency`；
- 反向边为 `dependency -> importer`；
- identity 到 node 的 hash 索引只用于查找，不决定分析顺序。

构图从 root 递归进行。source metadata 未变时沿用 `.ji` header 的 source hash；metadata 改变时才
读取源码重新计算 hash。旧 import summary 缺失、损坏、context 不匹配或 source hash 变化时，从
当前源码重新收集 import。

完整构图后按 dependency SCC 拓扑顺序分析，SCC 内按 stable source identity 排序；调度本身不扩大
源码失效范围。未改动的 SCC 继续整体恢复 interface；普通编译需要回源时仍保守分析整个 SCC。
编辑器前端对包含改动的循环依赖先建立当前声明签名，并保留常量初始化、字段默认值及 enum 显式值。
未改动且未打开的文件，只有自身签名与成功接口一致、实际观察的依赖全部通过校验，才跳过函数体构造。
观察失效的文件恢复完整源码模型，并继续校验其调用方，直到不再产生新的回源；打开的 overlay 保留完整
函数体以供编辑器查询。函数体内的 lambda 由成功接口恢复词法声明身份，实际需要执行时再恢复或分析
函数体；回退源码时复用尚未物化的 lambda 声明，避免父函数保留重复成员。复用文件沿用原来的成功
`.ji`，不把只有签名的模型发布成完整快照。

source 重算后比较旧/新可见 interface fingerprint：同 package importer 比较 package surface，跨 package
importer 比较 public surface；未变化时不产生 candidate。发生变化的直接 importer 再用自身 `.ji`
observations 验证实际读取的 signature、body、namespace-name 或完整 namespace surface：全部匹配则恢复
interface/model，任一不匹配才回源。缺少 observation、旧 schema、损坏 artifact 或无法定位 stable symbol
时安全回源；不建立通用 declaration dependency graph。

`--check` 可以直接复用 fresh source 的 interface。debug/release 若未命中 `.jbuild` 快速路径，
仍需从源码恢复 codegen 所需的普通函数 body；纯语义 `.ji` 不保存这些 body。source graph
负责失效与分析顺序，不改变 release 的 whole-package object 粒度。

## Debug Codegen Unit

debug 按 stable source identity 建立最多两个 unit：

```text
source unit:
  普通非泛型函数、global、entry wrapper 和其他稳定定义

monomorph unit:
  该 source 的最终 JIL 实际引用的 concrete instance 闭包
```

闭包从 source unit 的 function/global roots 出发，覆盖 lowering 生成的 shim、析构函数和
coroutine 变体。同一实例可以进入多个调用方的 monomorph unit，并由 weak/linkonce 定义合并；
这样复用任一调用方 source object 时，它所需的泛型符号都由同 source identity 的 `.mono.o`
覆盖。unit 和实例 fingerprint 均稳定排序，不依赖 `ModuleId`、`DefId` 或 hash map 遍历顺序。

source unit fingerprint 覆盖 source body、interface、layout、target、compiler 与 backend profile。
monomorph unit fingerprint 覆盖排序后的 concrete instance key、generic body/layout 与相同 codegen
上下文。普通 source body 变化不会无条件使 `.mono.o` stale；实例集合变化也不会无条件重编 `.o`。

复用只有一条路径：

1. 从当前 JIL 建立本轮 CGU plan。
2. 在当前 target 的 `.jbuild` 中查找 `(stable source identity, unit kind)`。
3. 比较 input fingerprint。
4. 用稳定路径检查 object。mtime/size 命中时不读取 object；metadata 变化时才重新 hash。
5. miss 时只生成对应 `.o` 或 `.mono.o`，同目录临时文件完成后原子替换。
6. link plan 只消费本轮 CGU，不恢复历史 link closure。

package-level provenance、属性和 verifier 事实只准备一次，再供所有 stale unit 使用。JIL 到 owned
LLVM unit 的 lowering 按 stable unit 顺序串行完成；每个 unit 随后只持有独立 LLVM
Context/Module 和 owned emission 输入，不再访问 CompilerStore、JIL、DiagnosticStore、
BuildManifest 或 LinkPlan。LLVM pass 与 object emission 可以在 worker Domain 中并发执行；
all-hit/no-op 不进入 object emission。

## Release 与用户 object 输出

release 始终执行 whole-package codegen 和整体优化。输入失效时完整重建临时 package object，
链接完成后删除它；`.jbuild` 只保存最终成功快照，不保存 source/monomorph work product。

`--emit-obj -o file.o` 在所有模式下保持单文件用户契约，直接执行 whole-package object emission。
debug 内部的多个 work product 不暴露为用户输出。

## `.jbuild` 与快速 no-op

每个 target/context 只有一个 `.jbuild`。header 保存 format、context 与 invocation fingerprint。
`last_success` 保存：

- 可达 source 的相对路径列表；
- source stat 聚合 fingerprint；
- 最终输出的 mtime、size 与内容 fingerprint。

debug 额外保存每 source 最多两个固定 work-product 记录：

```text
stable source identity
unit kind
input fingerprint
object hash
object mtime / size
```

路径由 identity 与 kind 推导，不写入记录。`.jbuild` 不保存泛型成员列表、source graph、
Semantic Model、绝对源码路径或 link closure。

编译启动时先加载 `.jbuild`，对旧 reachable source 执行 `stat`。invocation、source snapshot 和
最终输出均命中时，在 parse、sema、JIL、codegen 和 linker 之前返回成功。新建但不可达的源码不属于
输入。metadata 变化会进入正常 source graph；这只能扩大重编范围，不能改变程序语义。

原生包初始化前，由工具链、编译器、目标、模式与调用参数定位 `.context` 索引，取得上次成功的
context key 和源码路径基准，再按上述规则验证原有 `.jbuild`。配置及求值 helper 都属于源码快照，
变化时进入完整包初始化。索引不保存 `PackageInfo`、声明或求值结果；缺失、损坏及清单不匹配
均视为 miss。成功构建和常规 no-op 命中后原子刷新索引，因此不需要为了查找缓存再次求值配置。

## 发布与并发

`.ji`、object 和 `.jbuild` 均采用“同目录临时文件 + 原子替换”。object 发布后才可写入
work-product index；只有链接和最终输出成功后才更新 `last_success`。进程中断可能造成下一次少量
重复 codegen，但不会产生错误命中。

每个 stale unit 只写自己的临时 object。成功 unit 会独立原子发布 object 与 work-product 记录；
失败 unit 只清理自己的临时文件。任一 unit 失败时本轮不链接，
也不更新 `last_success`，但其他
已经成功发布的 object 可以在下一次构建中复用。coordinator 会等待全部已启动 worker，并按
stable unit 顺序汇总诊断与统计。

同一 target/context 使用 advisory build lock：

1. 无锁读取 `.jbuild` 尝试 no-op；
2. miss 后获取 target lock；
3. 等待完成后再次检查 no-op；
4. 持锁执行正常构建和 `.jbuild` 发布。

不同 target/context 不共享 target lock。发布缓存前再次比较本轮读取的 source snapshot；源码在
编译期间变化时放弃发布新 cache state。缓存缺失、损坏、截断或发布失败均按 miss 处理。

## 可观测统计

`--artifact-stats` 输出：

- interface hit/miss/stale；
- `.ji` section read 与 parsed source 数；
- SourceGraph dirty source 与本轮累计标记的 importer candidate 数；
- object hit/miss/stale；
- emitted/reused unit 与 linked object 数；
- `.jbuild` no-op hit 数。

统计只用于测试和性能分析，不进入 cache key，也不改变调度结果。

## 后续边界

source closure 由 `SourceDependencyGraph` 负责；细粒度失效依据 importer `.ji` 的 declaration
observations；object 复用由完整 object key 和 `.jbuild` 负责。observations 是 source artifact 的
复用契约，不另建持久 package graph 或通用 query graph。
未来出现可独立复用的 declaration L2 value 时，应围绕该 value 的 owner 设计它自己的
依赖与失效裁决，不建立无结果的通用图。
