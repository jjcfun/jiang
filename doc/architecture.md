# Jiang 编译器架构

Jiang 编译器围绕稳定的阶段边界组织。本文只保留整体架构、跨阶段边界和目录约定；
各阶段的详细设计放在对应阶段文档中。

本文描述 0.6.1 编译器。0.7 的[框架架构](rebuild/ir-framework.md#框架架构)、
[方言体系](rebuild/ir-framework.md#方言体系)和[并发执行](rebuild/ir-framework.md#并发执行)见[重构设计](rebuild/README.md)。

## 顶层流程

```text
driver/cli -> pipeline.compile
                |
                v
        source/package -> lang registry -> syntax parse -> module graph/resolve -> Semantic Model
                              |                 |                 |
                              v                 v                 v
                       provider dylib      public syntax       comptime eval
                         prepare             API               source select

        Semantic Model -> type facts + const values -> generic JIL -> reachable instance views -> backend output
                 \                    \                 \                   \
                  --------------------- on-demand layout facts ------------------
```

流程中的几个块对应：

- `source/package`：入口文件或 package manifest 归一化、source 读取和 `SourceId` 建立。
  工作目录内同一文件的绝对路径和相对路径归一为同一个 source identity。
- `lang registry`：先按入口 source path 构建 provider registry，再按 module graph/package
  补全 package 级 registry。manifest 中的 `type = lang` dependency alias 可以覆盖 builtin 短名；
  `#jiang.*` 始终选择 compiler builtin provider。provider 通过 typed syntax factory 直接生成
  当前 compiler AST unit 中的节点，并返回 opaque `Ast` 根句柄。
- `Semantic Model`：resolve 直接生成的未类型化语义树。
- `type facts + const values`：`TypeCheckStore` 和 `ComptimeStore`。条件声明与普通 const 请求编译期值，
  编译调度按需准备其语义和 JIL 依赖，通过统一 JIL 执行器求值，再由消费者发布声明或保存值。
- `generic JIL`：每个源码函数 lowering 和 borrow check 一次，允许包含泛型参数的 CFG。
- `reachable instance views`：从真实入口和调用引用出发，以 `InstanceKey` 渐进发现实例；
  `InstanceReader` 解释 generic JIL，不复制 CFG。
- `backend output`：LLVM IR、object file 或 executable。
- `layout facts`：由 Semantic Model、type facts 和 target layout 按需查询得到，供 JIL、borrow/drop 和
  backend 使用。

异步执行分为四层：Core 声明 `Domain`、`Executor`、`ExecutorJob` 与标准
`main_domain`/`global_domain`；compiler lowering 生成 type-erased `DomainDescriptor`；
runtime scheduler 维护 Domain identity、serial gate、Task/continuation 生命周期；
`system.thread` 再把统一 Queue、Group、Mutex、main queue 和启动线程语义映射到平台 provider。

编译器内部通过 `support/domains.jiang` 提供两个执行身份：`domains.coordinator` 使用独立的
串行 Executor，`domains.worker` 使用有界 custom Executor。worker limit 必须在第一次使用前配置。
Domain 只提供调度能力，不持有 `CompilerStore`，也不隐式保证 compiler facts 可跨线程访问；具体阶段
必须在提交 Job 前明确共享状态边界。编译器不复用 `main_domain`，避免把 CLI 调度绑定到进程启动线程
和 main queue pump。

当前 root module 加载前会先加载 `src/compiler/core.jiang`。core 源码声明 compiler-known
trait、builtin named type 的 namespace 外壳、body-less builtin trait implementation，以及 `$`
intrinsic 接口。std 和用户 package 仍走普通 module graph；core package 不能由用户直接 import。

`layout` 是 store 层事实，不从 JIL body 生成。它消费 Semantic Model、`TypeCheckStore`、
`TypeStore` 和 target layout。JIL instance、borrow check、drop elaboration
和 backend 都可以按需查询 layout；各阶段不能绕过 `LayoutStore` 自己推导 field offset、size
或 ABI 表达。

`--check` 当前仍会跑到 JIL、borrow check 和 drop elaboration，保证源码级语言契约不只停在
type check。

## 架构规则

Jiang 编译器采用 `CompilerStore + Phase Contract + Pass Pipeline` 的开发模式。每个阶段只生产
本阶段事实，跨阶段访问必须通过显式 store API。新增功能先确定阶段归属，再实现代码。

### 总原则

- 编译器内部数据按事实表组织，不让 AST/Semantic Model/JIL 节点直接持有跨阶段复杂对象。
- `DefId`、`sem.NodeId`、`TypeId`、`LayoutId`、`jil.FunctionId` 都是 session-local handle。
- 跨次编译身份统一使用 `StableKey`，不能写入 session-local ID。
- fingerprint 只表示内容摘要，artifact cache key 只能由 `StableKey` 和编译配置组合计算得到。
- 每个事实只能有一个 owner store；其他模块只能查询或引用，不能复制一份并长期维护。
- 每张新增 store 都必须明确 owner、key、value、生命周期和失效条件。
- `span`、`SourceMap` 和 source offset 只用于诊断定位，不能参与符号身份、重载匹配或缓存 key。
- 自举修复必须优先修正语义或 IR 边界，不能通过绕过语法、跳过检查或
  backend 补语义解决。

### 阶段 Contract

- 编译级调度
  - 负责：依赖驱动的声明分析、JIL lowering、borrow/drop、求值及失败传播。
  - Resolver 和 Sema 通过调用方提供的求值能力获取编译期值，不依赖执行器实现。
  - 阶段允许交错，但每次调用都必须满足输入契约；递归请求前结束当前阶段对可变状态的借用。
  - 完成状态按声明、表达式或实例记录；共享 store 的存在不授予各阶段任意修改其他阶段事实的权限。
- `syntax`
  - 生产：token、AST、语法诊断。
  - 消费：source text、keyword store、lang registry。
  - 禁止：名字解析、类型判断、布局、codegen 语义。
- `lang`
  - 生产：lang provider registry、provider dynamic library handle、compiler-owned AST fragment。
  - 消费：package manifest、artifact cache、host dynamic library loader、`std.jiang.syntax.Provider`。
  - 禁止：生成 Semantic Model/JIL/backend IR、依赖普通 import/name resolve 查找 provider。
- `resolve`
  - 生产：core/module graph、namespace、`DefId`、名字绑定、Semantic Model。
  - 消费：AST、source、package manifest、compiler-known core root。
  - 禁止：类型推导、layout、JIL/backend 逻辑。
- `type_check`
  - 生产：`TypeCheckStore`、trait/overload/type facts、typed Semantic Model operation、builtin operation lowering kind、
    trait companion type facts、const initializer 的 `ComptimeValue`。
  - 消费：Semantic Model、resolve facts。
  - 允许：保留 `sem.NodeId` 原位把普通 call/wrapper 规范化为 typed Semantic Model operation；相关类型与选择结果仍写入
    `TypeCheckStore`。
  - 禁止：重新 resolve 名字、计算 ABI layout、生成 JIL。
- `comptime`
  - 生产：source selection 所需的条件值及普通编译期值。
  - 消费：完成语义检查与安全检查的 JIL、实例绑定、target facts 和编译上下文提供的常量。
  - 禁止：另行解释 AST/Semantic Model、读取程序运行期状态、隐式执行外部副作用。
  - 条件值由 resolver 用于选择声明，普通 const 由语义查询保存；执行器不自行修改 namespace。
- `jil`
  - 生产：template CFG，以及实例读取所需的 local、place、rvalue、terminator 和实例身份。
  - 消费：Semantic Model、type facts、builtin operation lowering kind、layout query。
  - 禁止：重新 resolve/type check、按源码文本重新判断 builtin operation、写 backend symbol。
  - 备注：`Trait.Any` 动态调用、`Trait.VTable` slot 和 `Trait.Receiver` 构造在 JIL lowering
    中消费 type check 已选出的 companion facts，不在 JIL 里重新做 trait lookup。
- `layout`
  - 生产：size、align、field index、ABI representation，包括 `Trait.Any` / `Trait.VTable` /
    `Trait.Receiver` 的 erased runtime representation。
  - 消费：TypeId、type facts、target data layout。
  - 禁止：类型推导、读取 JIL 控制流、插入 drop。
- `borrow_check`
  - 生产：borrow/drop safety 结果。
  - 消费：JIL、type facts、layout。
  - 禁止：修改 Semantic Model/type facts、处理数据竞争策略。
- `drop_elaborate`
  - 生产：elaborated JIL CFG。
  - 消费：JIL、borrow store、drop/layout query。
  - 禁止：重新判断类型规则、生成 backend-only 节点。
- `jil/verifier`
  - 生产：pass boundary 的结构验证结果。
  - 消费：lowering、drop 输入/输出和最终 JIL。
  - 禁止：修改 CFG、补造缺失语义或把失败降级成 backend fallback。
- `backend`
  - 生产：LLVM IR、object、executable。
  - 消费：elaborated JIL、layout、target、symbols。
  - 禁止：语言语义判断、Semantic Model fallback、修改 JIL/layout。
- `incremental`
  - 生产：`StableKey`、fingerprint、source dependency graph、`.ji` semantic interface、
    debug codegen unit 与 `.jbuild` build state。
  - 消费：source、interface、object artifact。
  - 禁止：缓存 session-local Semantic Model/type/JIL 对象。

如果某个实现需要违反上述 contract，优先修改前一阶段产出的事实，
而不是在后一阶段补临时逻辑。

### CompilerContext 与 CompilerStore

`CompilerContext` 是一次编译 session 的运行上下文，目前只保存 target 和统一 store。
命令行选项、输出模式和 reporter 作为 driver/pipeline 参数或诊断模块职责存在，不挂在
`CompilerContext` 上。

```text
CompilerContext
  target
  store: CompilerStore
  query: QueryEngine   # typed query caches + observation recorder
```

`CompilerStore` 是所有业务事实集合的生命周期所有者。长期事实和单次 compilation cache 都挂在
这里，但每个 store 自己声明生命周期和失效规则。

```text
CompilerStore
  diagnostics
  sources
  source_map
  symbols
  defs
  types
  typeck
  comptime_store
  resolve
  model
  layouts
  artifacts
  object_artifacts
  source_dependencies
  incremental
```

`CompilerStore` 的演进方向（求值机制由 `CompilerContext` 持有、阶段产物转查询值、
写路径收敛到 owner）见 [Database 设计](compiler/database.md) §7-§8。

`DiagnosticStore` 放在 `CompilerStore` 内，因为它保存编译过程中产生的诊断事实。
`DiagnosticReporter` 不放进 `CompilerStore`，它只负责终端输出和未来 LSP 消息发布。
编译完成后由 reporter 按顺序把 store 中的诊断发布给调用方选择的 `Sink`；CLI 使用 stderr sink，
compiler service 可以直接查询 store 或使用 LSP sink，不把终端 I/O 注入编译 pass。

`CompilerSession` 长期持有 `CompilerContext`，每轮 compilation 重建 session-local 语义表，
同时保留 `SourceStore`、symbol interner、artifact 统计容器和 stable identity 映射。
`PackageHandle` 只保存规范化 root path，不在读取正文前建立完整 `Source`。workspace/package 加载与
`compile_loaded` 分离；后者每轮重新读取源码并重建 ModuleGraph、Semantic Model 和类型事实。
`SourceStore` 是源码读取的统一入口：没有 overlay 时读取磁盘，IDE/LSP 设置 overlay 后优先读取
未保存文本；root source 和普通 import 不能绕过它直接读取源码文件。每个逻辑源码先由
`SourceInfo` 保存 session-local `SourceId`、稳定 `SourceKey`、content hash 与 revision；只有实际
读取正文时才建立完整 `Source`，其 text 非 optional。`.ji` header 命中只建立 `SourceInfo` 并跳过
正文读取与 parser。
源码诊断直接读取已载入的 `Source` 快照，不重新读取磁盘。
`SourceKey` 使用 `.file(path)` / `.virtual(name)` payload enum 区分文件路径和虚拟名称。
`CompilerQueries` 是只读 service facade：按 source byte offset 查询当前 compilation 的 `NodeId`、
definition、type 和 span，并直接返回已有 `DefId`、`TypeId` 与 `SourceLoc`。definition 跳转范围使用
`DefRecord.name.span`，声明主体范围仍由 `SourceMap.def_span` 表达。

### Store 规则

- `CompilerStore` 是业务事实集合的生命周期所有者。
- `SourceStore` 以 `SourceInfo` 保存源码身份、hash 和 revision，以完整 `Source` 按需保存 owned text、
  lazy `line_starts` 和 overlay 状态；overlay 跨 compilation 保留，但不进入 `.ji`、object 或 `.jbuild`。
- `SourceMap` 保存 `NodeId` / `DefId` 的正向位置事实，并为 source byte offset 查询维护当前
  compilation 的反向 span 索引；索引随 session-local 语义表一起重建。
- `CompilerContext` 不直接平铺业务 store；所有业务 store 都通过 `ctx.store` 访问。
- 阶段产物只有确实被多个后续阶段消费时才挂入 `CompilerStore`。
- `ModuleResolver` 私有持有尚未完成 lowering 的 owned `AstUnit`，不把 AST 放入长期 store。
- root parse 后先由 `begin_module_graph` 发布 declaration skeleton；可执行 root 先 demand `main` body，无
  `main` 的 library/check root 则 demand 本 root 的源码 declaration。查询实际使用的 import 会在此时扩展
  graph，随后 `seal_module_graph` 才补齐未使用 import closure。seal 使用可增长 module worklist 和单 import
  ensure 状态机；最终 model sweep 通过同一 declaration ensure 入口推进，不另建 eager Semantic Model。
- declaration lookup 可以在 seal 前请求精确 import 下标：目标 namespace/skeleton 发布后重试当前 declaration，
  同一个 `ModuleGraph` 同步吸收查询发现的 module/edge，并按同一 binding key 逐个确保 callable overload
  signature；传递 public wildcard 与跨模块 extension target 复用该入口。最终 seal 只负责补齐未使用 import 和
  固化 graph。
- 命名 import 在 target resolve 前发布 namespace alias skeleton，resolve 后只连接目标 namespace；
  `import *` 保存 lazy wildcard namespace edge，lookup 时按 binding visibility 读取目标 public surface，不批量
  复制 alias DefId，也不让 private 同名声明遮住其他 public re-export。namespace 在 bind 时维护本地 binding
  index；wildcard 冲突只递归读取参与比较的 public surface，不扫描全局 binding 表，并按相同 `DefId` 去重菱形
  re-export。
- `ResolveStore` 保存 package、module、namespace、import/export 和 def store，是名字事实 owner。
- `sem_store.Store` 保存每个 `DefId` 的 Semantic Model signature/body 和 declaration Sema 推进状态，是
  Semantic Model 事实 owner。
- resolve lowering 对所有 declaration 使用同一套 signature/body 状态：callable body、global initializer、
  field default、enum discriminant 和 associated const value 都不在 signature-only 请求中生成；type/trait 与
  extension 的共享 header 只生成一次，member 继续按各自 `DefId` 推进。
- `TypeStore` 保存 `TypeId -> TypeInfo` 的类型实体。
- `TypeCheckStore` 保存 node/def/call/pattern 的类型事实，不和 `TypeStore` 合并所有权语义。
- declaration signature 与 body check 按声明及其依赖推进；检查签名不意味着检查函数体。
  package type check 补齐未引用声明及跨声明约束，并复用此前完成的检查结果。
- `ComptimeStore` 保存 `DefId -> ComptimeValue` 的编译期常量事实。它只服务 sema、
  public interface artifact 和 Semantic Model->JIL lowering；JIL 之后的阶段只能看 `jil.Const`、
  `jil.Global` 和 `jil.StaticValue`。
- `src/compiler/core.jiang` 是 compiler-known 源码入口，`src/compiler/core/` 保存它导入的实现文件。core
  不作为用户可 import package；其中的
  body-less trait implementation 只声明 builtin type 的 trait 关系，具体 lowering 仍由
  type check / JIL / layout 的 compiler-known facts 承接。
- `LayoutStore` 独立保存 concrete type layout；layout 不是 type check store 的一部分。
- `jil.Store` 是单次 pipeline 中的阶段产物；pipeline 的 `BorrowCheckStore` 结果发布到
  `CompilerStore.borrowck`，作为 borrow facts 的唯一
  owner。backend 直接消费 drop elaboration 后的同一个 `jil.Store`，不维护一份
  等价 JIL。
- `IncrementalSymbolStore` 保存 stable id 和当前 session id 的映射，不保存语义对象本体。

### Pass 规则

- 每个 pass 必须有明确输入和输出，不能顺手修复其他阶段遗漏的语义。
- pass 可以查询上游事实，但不能修改上游事实表。
- pass 修改 JIL 时只产生普通 JIL block、statement 和 terminator。
- lowering、drop elaboration 输出以及 backend 入口共享同一 JIL verifier contract；
  `--verify-jil` 在开发构建中显式执行检查，普通构建不为完整 JIL 重复支付遍历成本。
- backend 只能消费满足 final verifier contract 的 elaborated JIL。
- backend 不消费 `ComptimeValue`。标量 const 必须在 JIL lowering 前降成 `jil.Const`；
  复合 const 作为运行时值使用时，必须先 materialize 成 readonly `jil.Global`。
- 如果 backend 需要理解语言级结构，说明 JIL 还没有表达清楚。
- layout query 可以被 JIL、borrow/drop 和 backend 使用，但 field offset/size/align 只能来自
  `LayoutStore`。

### 开发检查清单

新增或修改一个语言功能前，先回答：

1. 这个语义属于哪个阶段？
2. 这个阶段新增或修改哪张事实表？
3. 下游阶段能否只靠这些事实工作？
4. 是否引入了 session-local ID 到 artifact/cache？
5. 是否把 source span 当成身份或匹配条件？
6. 是否让 backend、layout 或 parser 承担了不属于它的语义？
7. 是否需要新增 lang test、smoke test 或 artifact/incremental test？

回答不清楚时，先调整阶段 contract 或数据模型，再写实现。

## 阶段边界

- `driver` 把进程参数转换成编译请求，直接创建 `CompilerContext` 并调用 pipeline。
- `pipeline` 以已加载 package 的 root file 为入口串联各阶段，并负责跨阶段错误处理。CLI 兼容入口
  先加载 package 再执行；长驻 service 可以复用 `PackageHandle`。目录入口显式加载
  `package.jiang`，通过普通语义检查与编译期求值取得包信息后选择 root；文件入口把该文件
  作为 root source。配置源码变更时重新求值并更新入口，不自动发现上层或子目录中的原生包。
- `source` 负责包加载、路径处理、文件读取和 source ID；包信息保存在普通常量存储中，
  PackageRecord 关联配置声明、包身份和依赖，不复制一份配置值。
- `core` 在 root module 前加载，提供 compiler-known trait、builtin type namespace 壳和
  intrinsic 声明；它不参与用户 import 解析。
- `syntax` 只产生 token 和 AST；详见 [AST 设计](compiler/ast.md)。
- `diagnostic` 负责诊断数据结构、终端输出和未来 LSP 位置转换。
- `source_map` 属于 `source` 模块，保存 `DefId` / `sem.NodeId` 到源码 span 的定位事实。
- `resolve` 负责 import、module graph、namespace 和名字解析，并直接生成 Semantic Model；
  详见 [Resolve 设计](compiler/resolve.md)。
- `sema/model.jiang` 与 `sema/model/` 保存 resolved、未类型化的 Semantic Model；
  详见 [Semantic Model 设计](compiler/semantic-model.md)。
- `sema` 还负责类型检查、trait、generic、overload 和类型转换；
  详见 [Type Check 设计](compiler/type-check.md)。
- JIL 单态化在 template lowering 之后按可达引用生成 concrete instance；
  详见 [JIL 单态化设计](compiler/monomorph.md)。
- `jil` 包含 JIL 数据定义、Semantic Model -> JIL lowering 和 drop elaboration；JIL lowering 可以查询
  layout 做布局相关的 representation 决策，但 layout 仍由 `layout` 模块统一计算；
  详见 [JIL 设计](compiler/jil.md)。
- `layout` 负责 concrete type layout 查询和缓存；详见 [Layout 设计](compiler/layout.md)。
- `borrow_check` 消费 JIL、`TypeCheckStore` 和 layout；详见
  [Borrow Check 设计](compiler/borrow-check.md)。
- `backend` 把 elaborated JIL 和 layout 转成 LLVM IR、object file 或可执行产物；
  详见 [Backend 设计](compiler/backend.md)。
- `generate` 在输入与生成器完成语义检查后，按需准备生成入口的 JIL 与 borrow/drop 并调用一次；
  复用编译期执行器，资源读取与事务输出由生成阶段控制。`reflect` 提供定义级只读句柄和视图，
  不暴露函数 body 或编译器内部模型，句柄仅在当前求值会话有效；详见[反射与生成](compiler/reflection.md)。
- `incremental` 负责 hashing、cache key、依赖图和复用策略；详见
  [Incremental Compilation 设计](compiler/incremental.md)。
- `lang` 负责 `type = lang` provider discovery、入口 source path/package 两级 registry 构建、
  wrapper dylib 构建、host dylib 加载和 syntax-stage provider invocation；
  详见 [DSL / Lang Package](compiler/dsl.md)。
- `artifact` 保存 source/interface/object/package artifact 的 key、fingerprint、path 和物理容器
  适配；`.ji` 分段保存语义 interface、文档和读取记录等事实，debug object 记录位于 `.jbuild`，路径由 stable source
  identity 与固定 unit kind 推导，不保存 session-local ID。
  release executable 使用 whole-package codegen；
  `package_fingerprint` /
  `package_artifact` 只服务 module graph 之前发现的 lang provider dylib。
- `store` 是跨阶段事实集合聚合点；普通阶段通过 store API 查询，
  不直接依赖其他阶段内部表。
- `support` 只放可复用容器和工具，不 import 编译阶段模块。

## CompilerStore

`CompilerStore` 是跨阶段事实集合的生命周期所有者。具体 entry/key 类型仍由 owner 模块定义。

- `store.jiang` 定义 `CompilerStore`。
- `resolve/interner.jiang` 定义 `SymbolStore`；关键字分类是 symbol 的附加事实。
- `resolve/def.jiang` 定义 `DefKind`、`Visibility`、`NameDomain`、`DefRecord` 和 `DefStore`。
- `resolve/namespace.jiang` 定义持久 namespace、namespace binding 和 lookup key。
- `resolve/store.jiang` 组合 package/module、import/export 和 namespace store。
- `ResolveStore.modules` 是 `ModuleId -> ModuleRecord` 主表。
- `ResolveStore.source_modules` 是 `SourceId -> ModuleId` 的辅助 store。
- `sem_store.Store`、`TypeStore`、`TypeCheckStore`、`LayoutStore`、`BorrowCheckStore`
  和 `IncrementalSymbolStore` 都挂在 `CompilerStore`。
- `SourceArtifactCache` 和 `ObjectArtifactCache` 挂在 `CompilerStore`，用于
  artifact 复用统计和 object 复用。
- `jil.Store` 和 `ModuleGraph` 是单次 pipeline 调用中的阶段产物；
  pipeline borrow result 在完成后移入 `CompilerStore.borrowck`。
- `ModuleResolver` 是本次 `compile_package` active AST 的唯一 owner；module 完成 Semantic Model
  lowering 后立即释放对应 AST。
- 后续需要缓存或依赖追踪的跨阶段问题，再在 `store.jiang` 增加高阶查询入口。

## 查询化改造（Database）

编译器求值方式正从“线性 pipeline + 全量 CompilerContext 传递”向查询驱动
迁移。目标形态与完整设计见 [Database 设计](compiler/database.md)，要点：

- 每个查询使用一张 typed `QueryCache<K, V>` 按需求值，key/value 由业务本身决定。
- `ctx.query` 只聚合 typed wrapper 和明确的 session 机制；稳定 source/declaration 查询直接使用
  `StableSourceId` 或 `StableSymbolId`，不建立统一 key enum。
- 递归不是统一栈的属性：type-check body/node/def、trait、lifetime shape、const 和 JIL body
  分别用自己的 typed cache 状态定义重入结果，避免第二套 cycle
  provenance。
- wrapper 通过固定地址 `Mutex<QueryCache<...>>` 提供共享入口，锁不跨 compute 或 I/O 持有。
- layout 调用点已经全部接线；它没有持久 QueryValue，因此只使用本轮 L1 memo。
  epoch 清理由 `begin_compilation` 统一承担。
- source import closure 由 `SourceGraph` 负责，importer 的细粒度失效由 `.ji` declaration
  observations 裁决；object 复用由 object key 和 `.jbuild` 负责，不建立通用 query graph。
- 反射按事实及集合分别记录读取依赖，包括空结果、文档和来源信息。普通 comptime 读取约束 object 复用，
  生成阶段读取独立保存；事实所有权、查询范围和失效边界详见[反射与生成](compiler/reflection.md)。
- 新代码遵循严格借用模式：可变访问显式 `&!`，不允许把共享 store 引用存入
  长期结构；现有宽松代码按迁移路径逐步收紧，不以放松新代码为代价。
- `QueryEngine` 保持同步，Movable 阶段 owner 不进入 cache。

## 源码目录

```text
src/
  compiler/     编译器、runtime 与私有 system/support
    source/     package、source file、source manager、source map
    syntax/     token、lexer、parser、flat AST
    lang/       provider registry、wrapper dylib 与 runtime bridge
    artifact/   source .ji、object key、package artifact key/path、fingerprint
    db/         QueryEngine、per-query cache 与 typed query
    diagnostic/ diagnostic model、source map、reporter
    resolve/    symbol store、import/module/name resolve
    sema/       Semantic Model、type check、generic、trait、comptime
    jil/        JIL model、lower、analysis 与 optimize
    backend/    target、codegen unit、LLVM emission 与 link
    system/     私有 host/target OS provider、startup、filesystem、process
    support/    arena、list、hash、unicode 等通用工具
  std/          用户可导入的标准库 package
  lang/         随发行版提供的 builtin/custom language provider
  tool/         可选的叶子工具，不被 compiler、lang 或 std 依赖
```

`src/compiler/system/` 是 compiler、runtime 与 public `std` 共用的私有系统能力层，负责 host/target
OS、filesystem、process、dynamic library 和 target info。它不是用户可直接导入的 public package；
面向用户的 OS 能力由 `std` wrapper 暴露可移植语义。

`compiler`、`lang`、`std` 可以按实际 ownership 和启动需求直接复用彼此；不为制造形式上的单向图
增加 adapter 或复制结构。新增 `tool` 时，它只能作为依赖发起方。

## Support 容器

业务事实集合统一命名为 `Store`。`support` 只提供底层容器实现，
不建立额外的业务层命名分类。

- `WyHashMap<K, V>`：默认的内存 hash 映射；key 必须满足 `Hashable`，而 `Hashable` 继承
  `Equatable`。它使用 `WyHasher`；稳定 artifact fingerprint 仍使用 BLAKE3。`get` 返回 `V?`，
  `get_ref` 返回 `V&?`。
- `ArrayTable<Id, T>`：append-only 实体主表；`next_id` 和 `append`
  通过 `Indexable.from_index` 返回强类型 Id。
- `SideTable<Id, T>`：已有 Id 到附加数据的直接索引表，适合半稠密 side data。
- `MultiTable<K, V>`：一个 key 对多个 value，适合同名符号链、依赖边和反向索引。
- `InternTable<K, V>`：去重驻留表，维护 `K -> index` 和 `index -> V`。

`Indexable` 负责强类型 Id 和连续下标之间的转换：

```jiang
public trait Indexable {
    Int to_index(self);
    Self from_index(Int index);
}
```

## 代码规范

这部分记录编译器源码本身的命名和组织规则。语言用户侧的语法设计放在
[语言设计](language-design.md)。

### 命名

- 类型、trait、enum、struct 使用 `PascalCase`。
- 函数、方法、局部变量、字段、模块文件名使用 `lower_snake_case`。
- 常量与其他 value binding 一样使用 `lower_snake_case`。
- 缩写词按普通单词处理，只首字母大写：
  - 使用 `CompilerStore`，不要用 `CompilerSTORE`。
  - 使用 `ModuleId`、`DefId`、`AstId`、`sem.NodeId`、`jil.FunctionId`。
  - 使用 `LspServer`、`Utf8`、`Utf16`。
- 文件名使用 lower snake case：`source_manager.jiang`、`type_check.jiang`。
- 数据/模型文件优先使用名词：`token.jiang`、`type.jiang`。

### 后缀语义

- `*Id`：轻量句柄，通常实现 `Indexable`。
- `*Record`：实体表中的存储行。
- `*Entry`：lookup bucket、链表或临时索引中的条目。
- `*Key`：可 hash、可缓存或可持久化的查询键。
- `*Store`：业务事实集合；保存数据并按 key/id 查询数据的结构都使用这个后缀。
- `*System`：跨阶段状态聚合和生命周期所有者。

### 代码风格

- 不为无效状态增加默认构造；确实可能缺失时使用 optional。
- 不用 `none`、`invalid`、`-1` 这类哨兵表达正常业务缺失。
- 注释使用中文，解释结构意图和不变量，不复述代码。
- 单行不超过 120 个字符。
- 新增抽象必须降低真实复杂度，不能只为了“看起来分层”。

## 导入纪律

阶段内部仍优先避免无意义的循环 import；源码层不强制 `compiler`、`lang`、`std` 单向分层。
`src/tool` 只能依赖前三者，不能成为它们的依赖。

## 测试目录

- `test/compiler/`：按编译器内部阶段归档的测试目录，覆盖 backend、driver、incremental、
  IR dump/lower、query、resolve、sema 和 syntax 等阶段。`test/compiler/compiler.jiang`
  将各模块公开的 `run()` 聚合为一个 executable；统一 runner 按 case 分进程执行，避免
  为每个内部断言程序重复编译完整编译器源码。
- `test/compiler/fixture/`：编译器阶段测试的辅助输入。
- `test/lang/`：源码级语言语义用例。目录按语言功能优先组织，每个功能目录内部再按
  `check`、`fail`、`emit`、`run` 测试结果类型分组；覆盖策略见
  [Language Testing 设计](compiler/lang-testing.md)。
- `test/profile/`：同一 runner 的显式用例清单。smoke 只是日常快速选择的 profile，
  不拥有独立目录或测试语义；self-host、backend CLI 和 release smoke 仍是单独的端到端工作流。

`test/lang` 当前按语言功能组织，每个功能目录内部再按结果类型组织。功能目录会随语言能力增长，
例如 aggregate、backend、comptime、constant、control_flow、driver、error_handling、
function、generic、import、lang_package、lang_provider、lifetime、literal、nominal、
ownership、package、process、runtime、syntax、system、token 和 type 等。不要在架构文档里
维护完整目录镜像；新增语言功能时按实际功能归档，并保证结果类型目录语义一致。

```text
test/lang/
  <feature>/
    check/
    fail/
    emit/
    run/
```

- `check/`：期望 `jiang --check` 成功。
- `fail/`：期望 `jiang --check` 失败，可用 `// expected: diagnostic_code` 精确匹配诊断。
- `emit/`：期望 `jiang --emit-llvm` 成功。
- `run/`：需要生成并运行目标程序的端到端用例，可用 `// expected-exit: N` 匹配退出码。
- `diagnostic/` 或专门 fixture：用于精确检查多条 diagnostic、span 和消息的用例。

运行方式：

```bash
JIANGC=/path/to/jiangc ./script/lang_check.sh
```

`lang_check.sh` 递归扫描 `*/check/*.jiang`、`*/fail/*.jiang`、`*/emit/*.jiang` 和
`*/run/*.jiang`，每个用例都会打印通过/失败状态。
