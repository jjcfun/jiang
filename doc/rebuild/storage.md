# 0.7 存储架构审计

范围为 [rebuild 入口](../../src/compiler/rebuild.jiang)及其增量调用者。以下描述当前工作树，目标分层见[框架架构](ir-framework.md#框架架构)。
旧编译器、LSP 和自举工具链各自持有的状态不计入这条路径。例如 [rebuild/signatures.jiang](../../src/compiler/rebuild/signatures.jiang) 仍引用 AST，当前由对照测试单独导入。

## 谁持有哪些数据

下图的实线表示持有，虚线表示读取或提交。编译调用方代表一组局部变量或增量调用者保留的对象，不需要新增总表。

```mermaid
flowchart TD
    C["编译调用方"] --> F["SourceStore / packages.Graph / FileInputs"]
    C --> P["convert.Pipeline"]
    P --> I["ir.Context · 身份与驻留"]
    P --> R["sema.Resolution"]
    R --> G["Mutex&lt;Declarations&gt; · 解析图及索引"]
    G --> AM["AnalysisManager · 符号作用域和块内唯一键"]
    R --> M["TypeMatcher · 名义实例与布局"]
    M -.从实例操作恢复.-> G
    R --> Q["RequestManager 句柄"]
    C --> S["signatures.Requests.index · 源码绑定图与声明索引"]
    S --> X["扩展与导入索引"]
    S --> A["Formals · 形参与关联类型槽"]
    A -.从投影操作恢复嵌套槽.-> G
    C --> O["Publication · Isolated&lt;FunctionBatch&gt; 与调用图"]
    O --> ZR["Functions · 函数体、符号槽位与来源证明"]
    ZR --> PU["ProofUsers · 按需建立的来源反向索引"]
    O --> ZW["FunctionChecks · 本轮队列、等待边和挂起帧"]
    D["revisions · 本轮变更位置与待检语法"] -.借用.-> F
    D -.声明预检.-> S
    D -.检查与替换.-> O
    W["函数任务 · 私有 Body、分析、诊断"] -.读取.-> F
    W -.查询.-> S
    W -.只读匹配.-> M
    W -.查询与发布.-> G
    W -.等待.-> Q
    W -.交回结果.-> O
    E["求值、实例化与发射的局部存储"] -.消费.-> O
```

| 生命周期 | 持有者与内容 | 更新与失效 |
| --- | --- | --- |
| 输入会话 | [SourceStore](../../src/compiler/source/store.jiang) 以 SourceId 对应路径、正文、覆盖、修订号和行表。路径键由 Arena 保持稳定 | 轮次开始清空本轮读标记。正文变化按文件记版本 |
| 输入会话 | [packages.Graph](../../src/compiler/rebuild/package_graph.jiang) 持有包清单、根、归属和已检查路径。[FileInputs](../../src/compiler/rebuild/inputs.jiang) 保存语法 Body、文件范围和预导入依赖 | 普通路径按文件修订复用。预导入还核对候选名、内建文件、导入目标和请求版本 |
| 会话 | [Context](../../src/compiler/ir/schema.jiang) 持有方言、操作原型与签名、符号身份、类型和属性 | 操作记录分已发布区与追加区，发布时移交。类型和属性分别加锁驻留，已发布页可直接读取。身份驻留不决定作用域可见性 |
| 每个 IR 单元 | [Body](../../src/compiler/ir/body.jiang) 的数组保存 Region、Block、Operation、Value、Use、跳转目标和属性句柄 | 由当前任务或声明图持有。操作句柄属于具体 Body。修改控制流和作用域后更新对应版本 |
| 每个 IR 单元 | [AnalysisManager](../../src/compiler/ir/analysis.jiang) 保存符号、结构化键索引和支配查询工作区 | 按块或控制流版本重算。清空后应由当前 Body 恢复 |
| 声明批次或增量会话 | [signatures.Index](../../src/compiler/dialect/jiang/sema/signatures.jiang) 组织导入、类型名、条件与待处理项。[Symbols](../../src/compiler/dialect/jiang/sema/symbols.jiang) 持有源码绑定图、模块、绑定槽和函数头索引 | 声明操作记录来源、作用域与绑定。批次共享读，编辑时独占更新。部分索引仍需显式维护 |
| 声明批次或增量会话 | [Resolution](../../src/compiler/dialect/jiang/sema/members.jiang) 中的声明图记录已解析签名、方法、投影、布局与约束。[TypeMatcher](../../src/compiler/dialect/jiang/sema/inference.jiang) 保存名义实例、实参键与已发布布局 | 图由一把锁保护。匹配索引在并行期只读。整图恢复须先汇合，再从相关操作重建 |
| 请求代次 | [RequestManager](../../src/compiler/ir/requests.jiang) 共享同一 Registry，保存键、代次、提交权、结果句柄、订阅者、等待边与跨编辑依赖 | 等待边用于检测当前任务环，输入和反向边用于后续失效。锁外计算、提交回调和唤醒。清空请求可能丢失依赖，不能等同清空分析缓存 |
| 单个任务 | [FunctionState](../../src/compiler/dialect/jiang/sema/functions.jiang)、[Conversion](../../src/compiler/rebuild/stages.jiang)、[DiagnosticStore](../../src/compiler/diagnostic.jiang) 保存局部解析、恢复位置、私有 Body、读取记录和诊断 | 挂起时由任务保留，提交前复核依赖。取消时丢弃未发布结果，按源序合并诊断 |
| 函数检查与发布 | [Ownership](../../src/compiler/dialect/jiang/ownership/regions.jiang) 持有局部关系和来源证明。[Publication](../../src/compiler/rebuild/stages.jiang) 持有调用图与一个隔离的 FunctionBatch。Functions 保存结果、符号槽位、构造器来源和接收者证明，FunctionChecks 保存本轮默认体、等待边和挂起帧 | 协调域同步提交。复核通过后释放检查工作区。检查模式可释放定义，增量模式保留已检查结果。含跨函数约束的更新仍可能整组重检 |
| 求值与实例化 | [evaluations.Requests](../../src/compiler/rebuild/evaluations.jiang) 保存求值根、实例、调用与静态初值。[evaluate.Pass](../../src/compiler/rebuild/evaluate.jiang) 持有调用帧与 [Memory](../../src/compiler/rebuild/storage.jiang) 中的单元、地址和元素映射。[Program](../../src/compiler/rebuild/reachability.jiang) 持有参数化定义、实例计划、可达工作队列与目标 Body | 按需展开。求值栈、局部内存及可达工作区随本次执行结束释放 |
| 转换与输出 | [Pipeline](../../src/compiler/rebuild/convert.jiang) 组装方言操作句柄、目标规则及转换目标。[PassManager](../../src/compiler/ir/pass.jiang) 持有步骤。[Output](../../src/compiler/rebuild/emit.jiang) 保存输出缓冲借用及私有符号编号 | 每次发射按确定顺序分配编号，当前增量路径不复用 LLVM 产物 |

## 哪些复杂度值得保留

- 符号身份、作用域查找和语义绑定回答不同问题。保留稳定身份、声明操作和可删除索引。删除同名声明后，旧身份仍可存在，但不能再查到旧定义。
- 源码绑定图保留用户写下的声明，解析图表达推导出的事实。两者可以同时存在。每条派生记录须能定位来源与失效条件。
- 任务等待图随协程结束而变化，编辑依赖图要保留到下一次修改。合并成一张无类型的边表会混淆两种失效时机。
- 函数局部分析和发射顺序属于单次工作。保持局部数组、映射和工作队列，避免每次读取跨域或加锁。

## 同一份数据是否存了多次

| 路径 | 实际保存的内容 | 判断 |
| --- | --- | --- |
| Context 注册与发布 | 操作签名按编号分布在已发布区与尾部，类型和属性使用只追加的页 | 没有为每个 worker 复制整套 Context。[连续编辑实测](#连续编辑实测)区分重复驻留和持续引入新值 |
| 源码图、解析图、请求结果 | 声明头、已解析签名、完成状态与结果句柄 | 句柄重复占位不等于深拷贝。主要风险是声明变更时漏掉某个索引或请求的失效 |
| [布局与模块求值](../../src/compiler/rebuild/evaluations.jiang) | `evaluate_closure` 对依赖闭包逐个调用 `Functions.snapshot`，复制 Body、作用域和语义事实，再构建临时 Program | 确有深拷贝。它为可变下降保留原定义，不是并发读写快照。多个求值根共享依赖时，先统计复制次数与操作数，再考虑复用已下降的只读定义 |
| [函数发布与复核](../../src/compiler/rebuild/stages.jiang) | 带借用来源的默认体可能再存一份 Body，实例复核也会克隆 Body | 检查能否只保留证明所需的来源和调用点。需要改写操作的复核仍需任务私有数据 |
| [目标转储](../../src/compiler/rebuild/pipeline.jiang) | 特定目标保留供转储的 Body 副本 | 调试输出有独立生命周期，统计时与普通发射分开 |

## 访问边界实测

[Isolated](../../src/compiler/support/isolated.jiang) 只在需要隔离的地方使用。正式入口在协调域持有函数集合。
同域提交走 `local`，独占阶段走 `exclusive`。两个入口在构造可变引用前都要取得同一个 `Access`，
离开作用域时释放。批量转换期间只有调用方保留访问权，工作任务只读已提交的索引，全部回收后才重新开放提交。

跨域使用 `isolation.run`。状态在协调域创建和析构，工作域只接收借用句柄。进入协调域可以挂起，
`Handle.with_mut` 的回调必须同步完成。当前生产路径没有让 worker 逐项跨域写入函数集合。

| 约束 | 验证 |
| --- | --- |
| 正常访问 | [两个 worker 各更新 100 次](../../test/compiler/ir/framework/run/isolated.jiang)，并检查本地独占访问结束后能重新进入回调 |
| 重叠访问 | 过渡编译器曾允许直接返回的独占引用与后续回调重叠。[保留 Access 期间再次进入](../../test/compiler/ir/framework/run/isolated_overlap.jiang)在创建第二份引用前终止进程 |
| 借用范围 | 拒绝[引用逃出独占作用域](../../test/compiler/ir/framework/fail/isolated_access.jiang)、[重复借用](../../test/compiler/ir/framework/fail/isolated_double.jiang)和[同步回调带出引用](../../test/compiler/ir/framework/fail/isolated_escape.jiang) |
| 跨域边界 | 拒绝[发送所有者借用](../../test/compiler/ir/framework/fail/isolated_owner.jiang)、[带出句柄](../../test/compiler/ir/framework/fail/isolated_handle.jiang)和[远端返回可变引用](../../test/compiler/ir/framework/fail/isolated_remote_escape.jiang) |
| 取消 | [同域挂起和跨域移交](../../test/compiler/ir/framework/run/isolated_cancel.jiang)覆盖排队时取消和写入后取消。前者跳过回调，后者保留已提交的修改，状态只析构一次 |

在 macOS 上用过渡编译器的 release 模式和一个 worker 测量计数器更新，预热后独立运行九次。
按每次更新的耗时中位数，直接调用 `local` 约 5 ns，同域 `with_mut` 约 10 ns，
逐项跨域约 297 ns，十项一次跨域约 25 ns。每轮分别执行 100 万、10 万、1 万、1 万次更新，
末尾核对计数。此结果包含协程调用和调度成本，不能单独推算队列等待时间。生产路径继续按批次交付结果。

过渡工具链存在缓存差异。用同一份源码、同一 `0.7.0-bootstrap next` 连续两次执行
`--artifact-cache-dir <同一初始空目录> --check test/compiler/ir/framework/run/isolated.jiang`，首次通过，第二次报
`binary_operand_type_mismatch`。仅保留入口文件的缓存也能复现。去掉隔离容器、域切换和泛型调用，
在普通 async 函数中创建 `Task<Int>`、等待结果并与整数比较，热检查仍失败。问题已缩小到过渡编译器的
异步函数缓存恢复路径，具体原因待查。

## 一轮编辑的数据边界

[FileInputs](../../src/compiler/rebuild/inputs.jiang) 比较文件版本、包根、别名和候选名。
[sema](../../src/compiler/dialect/jiang/sema/signatures.jiang) 核对导入目标和声明头，决定撤回哪些请求。
[revisions](../../src/compiler/rebuild/revisions.jiang) 只在本轮收集变更，复用函数转换和提交入口。

- 普通文件按请求版本选择失效或缺失的函数，按当前声明顺序确定目标位置。完整组先按符号找到旧位置，包括直接检查的参数默认函数。按需加载的定义仍须核对加载顺序。
- 两者形成相同的编辑计划。每项记录语法输入序号和目标槽位。转换器只向本轮工作区追加结果，不能根据语法序号决定覆盖哪个已发布函数。
- [统一写回](../../src/compiler/rebuild/stages.jiang)前检查目标、签名和按需加载顺序。普通文件的正文请求在写回时逐项复核读取凭据。只暂存变化项，未编辑的函数仍由原集合持有。
- 文件加载器不持有第二份已绑定导入表。普通批次在别名语法稳定时按模块核对[已有的直接导入边](../../src/compiler/dialect/jiang/sema/extensions.jiang)。边从源码声明图重建，核对期间无需取得解析图的声明锁。

[借用默认值复核](incremental.md#声明索引更新)复用调用方的出边，按默认值保存借用它的调用方。
反向索引随解析图保留，按节点读取。每轮只暂存受影响的调用方、所需默认体和遍历时的去重信息。
同一默认体按首次发现顺序加载一次。同批撤回时，每个受影响目标的来边只过滤一次。
若某个目标的最后一条借用边被撤回，还要按原顺序整理去重后的加载列表。

## 操作属性的空间边界

[Body](../../src/compiler/ir/body.jiang) 按操作记录属性偏移和长度。等长改写覆盖原区间，变长改写记下废弃槽数。
当废弃槽数达到操作数与有效属性数之和时，按操作顺序重新排列有效属性。整理只在独占改写时发生，
不改变操作、值或使用边的身份。删除操作和克隆函数体时也只复制有效区间。

[框架回归](../../test/compiler/ir/framework/run/core.jiang) 在三个操作中保留一个相邻属性，反复写入再清空两个属性 1,024 次。
原实现最终占用 2,049 个逻辑槽，整理后每次清空都不超过 5 个槽。这里统计属性句柄数组的长度，
不含预留容量，也不释放 Context 中已驻留的属性。

## 驻留记录的生命周期

[语法转换](../../src/compiler/rebuild/parse.jiang)保存整数字面量的原始拼写。
[语义转换](../../src/compiler/dialect/jiang/sema/functions.jiang)根据期望类型、符号和位宽检查它，
再生成[整数常量](../../src/compiler/dialect/core/arith/arith.jiang)，保留位模式与符号解释。
文件语法、已检查的函数、泛型定义和其他驻留参数都可能引用这些属性。
替换一个函数体只能释放它自己的属性槽，无法据此判定全会话中最后一个引用是否已消失。

[Interner](../../src/compiler/ir/schema.jiang)对类型、属性各维护一份索引。每个方言内，同名的第一个实例代表该名称，
其他实例用首项编号与有序参数定位。两类键命中后都核对内容。首项可能带参数，
[只读名称查询](../../test/compiler/ir/framework/run/interning.jiang)只返回确实存在的无参实例。
名称字节与参数分别按页追加，普通页各容纳 4,096 字节或 256 个参数。超长序列单独分配，空序列无需分配。
[并发读取](../../test/compiler/ir/framework/run/interner_concurrency.jiang)只访问已发布记录，写者只修改页尾未使用的空间。
当前会话内不回收编号。跨版本回收需要同时处理活跃任务、声明、请求以及嵌套参数中的引用。

## 连续编辑实测

[增量回归](../../test/compiler/ir/framework/run/function_tasks.jiang)用三个函数反复切换 `g(Int x) { x + 1 }` 与
`g(Int y) { y + 2 }`，每次重新检查 g 和调用方 f，独立函数 h 的请求版本保持不变。
回归运行 64 轮并与冷编译核对。另用带计数的独立构建运行 2,048 轮，以下为每个采样点的逻辑槽数。

| 版本 | 第 2 轮 | 第 16 轮 | 第 256 轮 | 第 2,048 轮 |
| --- | ---: | ---: | ---: | ---: |
| 解析图属性槽，361b677c0 | 15 | 57 | 777 | 6,153 |
| 解析图属性槽，按需整理 | 15 | 10 | 10 | 13 |
| 解析图有效属性 | 6 | 6 | 6 | 6 |

解析图有 4 个操作，源码绑定图有 5 个操作、16 个属性槽且全部有效。请求表保留 10 项，容量 32，
输入和反向依赖分别有 3 和 7 个键。Context 保留 3 个符号、19 个类型和 50 个属性，
按[页布局](../../src/compiler/ir/schema.jiang)计算，类型和属性各占一页。

另一组固定签名，每轮只把加数改为一个新的五位整数，从 10000 递增到 12048。只有 g 重检。
解析图属性槽稳定在 9，存活请求仍为 10。Context 属性数在四个采样点分别为 49、77、557、4,141，
最后需要 6 页。每轮新引入两个属性，整理 Body 无法回收仍由 Context 持有的驻留记录。

| 2,048 轮编辑 | 耗时中位数 | 峰值 RSS 中位数 |
| --- | ---: | ---: |
| 两版交替，调整前 | 1.159 s | 37.438 MiB |
| 两版交替，调整后 | 1.156 s | 37.297 MiB |
| 每轮新整数，调整后 | 0.763 s | 38.688 MiB |

使用同一台 macOS 主机和 `0.7.0-bootstrap next`（build-id 前缀 `2b4a26cf71d6`），
两个 worker。各程序串行启动三次，按单调时钟和 `wait4` 读取整个测试进程的耗时和峰值。
前两组时间和内存差异很小，只能确认历史槽增长得到控制。第三组重检范围不同，不能用于比较速度。

### 合并驻留索引后的对照

以 `21a5e84cc` 为基线，沿用上述工具链，每个程序独立串行运行五次。下表是耗时和峰值 RSS 的中位数。
增量用例仍是每轮替换一个五位整数。独立压力用例将 0 到 99,999 的十进制文本逐项驻留为无参属性，
并将对应位值和符号标记驻留为同名带参属性，再逆序查询。每轮核对全部身份和无参名称查询结果。

| 用例 | 调整前耗时 | 调整后耗时 | 调整前峰值 | 调整后峰值 |
| --- | ---: | ---: | ---: | ---: |
| 2,048 轮增量编辑 | 0.788 s | 0.761 s | 38.531 MiB | 38.078 MiB |
| 10 万组名称和常量 | 0.871 s | 0.734 s | 44.703 MiB | 34.438 MiB |

增量用例四个采样点的记录数均与基线一致。合并索引和按页保存文本降低了存储成本，
持续引入新值时驻留记录仍随会话增长。压力用例的内存降幅不能外推到完整编译。

## 源码位置与声明身份

[属性参数](../../src/compiler/ir/schema.jiang)用 `source_offset` 标记绝对源码偏移，用普通整数保存长度、维度值与权限标记。
驻留仍按完整属性去重。两处语义相同但位置不同的语法属性保留各自的句柄，诊断可读取新位置。
[声明头比较](../../src/compiler/dialect/jiang/sema/symbols.jiang)直接核对绑定操作中的属性。旧语法必须完全匹配。
新语法分为未变、仅偏移变化、签名变化。仅偏移变化时，即使函数名原地不动，也要更新嵌套属性的位置。
语义方言负责判断函数能否复用、哪些请求需要失效。没有新增声明副本或位置映射表。

## 索引从哪里恢复

完整恢复前先汇合任务。下表中的操作均属于 `jiang.sema`。声明索引从两张图恢复，无需重新解析源码。

| 派生数据 | 来源操作 | 恢复入口 |
| --- | --- | --- |
| 模块、包根、绑定、重载、函数头、形参 | 源码图的 `source_module`、`symbol_binding`、`function_header`、`nominal_header`、`parameter` | [Symbols.rebuild](../../src/compiler/dialect/jiang/sema/symbols.jiang) 校验图并重建作用域和槽位 |
| 导入、扩展方法、泛型条件 | 源码图的 `extension_binding`、`generic_conditions`、`condition_request` | [Index.restore_extensions](../../src/compiler/dialect/jiang/sema/signatures.jiang) 恢复实现及扩展索引。成员查询借用此索引 |
| 类型名和别名查询 | 源码图的 `type_binding`，解析图的 `alias_path`、`alias_bound` | `Resolution.restore_indices` 提取查询，`Symbols.restore_types` 补齐源码绑定 |
| 方法选择、嵌套投影去重 | 解析图的 `method_binding` 和 `projection` | [AnalysisManager](../../src/compiler/ir/analysis.jiang) 按块索引操作。键分别为需求与实现方的符号对、接收者身份。清空后首次查询从 IR 恢复 |
| 签名、约束、布局常量 | 解析图的 `declaration`、`declared`、`obligation`、`layout_constant` | [Resolution.restore_indices](../../src/compiler/dialect/jiang/sema/members.jiang) 重建图索引。签名请求按需重新发布 |
| 借用来源使用者 | 已检查函数中的构造和方法调用操作 | [ProofUsers](../../src/compiler/dialect/jiang/ownership/regions.jiang) 首次证明变化时建立，按来源符号查找使用者。编辑改变证明依赖序列时失效 |
| 默认值依赖 | 解析图的 `default_use` 和 `vacant_default_use` | [DefaultDependencies](../../src/compiler/dialect/jiang/sema/calls.jiang) 按调用方索引操作和目标，借用边另按目标反查调用方。空槽、存活边和加载顺序都从图恢复 |
| 名义实例匹配 | 解析图的 `nominal_instance` | 同一入口在锁外调用 `TypeMatcher.restore`，核对实例并收集布局根 |
| 关联类型槽 | 源码图的 `parameter` 和解析图的 `projection` | `Symbols.rebuild` 恢复直接槽，`restore_projections` 按父子顺序恢复嵌套槽到 `Formals` |

`signatures.Index.rebuild_bindings` 负责组合两张图的结果。只清空 AnalysisManager 不会重建方言持有的索引。
完整恢复失败后须修复图并重试，不能假定所有索引一起回滚。普通文件编辑继续使用局部失效。

## 优先调整

| 审计项 | 当前状态与风险 | 验收与后续工作 |
| --- | --- | --- |
| P0 增量更新 · 独立函数已统一 | 普通文件与预导入组共用正文预检、编辑计划、临时转换和结果写回。声明结构变化与按需加载顺序改变还会触发整组检查 | 扩展依赖记录到按需定义与跨函数约束。对照冷编译，检查未改调用方的 Body 身份及失败恢复 |
| P0 位置比较 · 核心完成 | 声明头统一标记偏移，整体移动和参数局部移动均保留语义签名。默认函数按文件内顺序命名，默认值及嵌套调用边可按变化项替换，借用来源沿依赖复核 | 成员编辑沿来源依赖逐层复核。递归、默认值展开或泛型重选仍可能整组重检 |
| P1 语义索引 · 部分完成 | 方法选择和投影去重已按块失效，实例匹配和布局常量由解析图恢复 | 约束仍按顺序发布和整图恢复。投影语义或候选变化时仍需核对依赖 |
| P1 职责拆分 · 已完成 | [tasks](../../src/compiler/rebuild/tasks.jiang) 已统一正式编译与增量重检的提交逻辑。等待队列和结果共用一个隔离边界，生命周期分开 | 挂起时拒绝收尾且保留原帧。恢复并复核后丢弃工作区。增量快速路径仅接受无待解依赖的结果，不能把未完成的检查带入下一轮 |
| P2 共享所有权与回收 · 未完成 | `RegistryHandle` 手写引用计数、裸指针和释放。连续引入新字面量时，Context 驻留页[仍会增长](#连续编辑实测) | 布局路径和求值帧借用会话请求表。`share()` 仅供需要独立存活的任务。区分语法临时属性和仍被请求、声明及函数体引用的属性，验证回收前后的句柄有效性 |

### 更改一个函数的验收路径

文件修订变化 → 只解析改动文件 → 比较声明及位置 → 失效受影响的请求 → 重检对应函数 → 按原位置提交。
只改正文且外部契约不变时检查调用方身份保持不变。改变签名、隐式约束或借用契约时检查依赖者重新验证。
任一步失败，旧任务不能发布到新版本。用冷编译核对诊断位置和最终产物。当前只覆盖部分独立函数，尚未满足全部条件。
