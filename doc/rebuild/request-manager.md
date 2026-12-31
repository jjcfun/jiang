# RequestManager 的架构和原理

**`ir.RequestManager` 是 request 方言的运行时。** 它记录同一会话内谁读取了哪个结果。 编辑时沿使用链撤回受影响的结果，
下一次请求时再判断能否复用。实际计算仍由注册规则或持有正文、证明等数据的宿主执行。

| 需求 | 使用的能力 | 边界 |
|---|---|---|
| 当前会话内重用计算 | [请求表与图区域](#依赖在图区域中如何表示)负责去重、版本验证、撤回和按需复核 | 无需磁盘缓存 |
| 检查和改写已提交依赖 | [`--dump-requests`](#查看已发布的请求) 打印图区域，宿主可用[普通 Pass 改写](#用普通-pass-改写请求) | 执行票据和等待者只属于当前会话 |
| 跨进程取回可验证的值 | 宿主为[方言请求](#恢复已登记的方言请求)提供绑定和可选恢复回调 | [`--dump-request-records`](#导出成功结果) 的对照摘要不能替代实际值 |
| 复用对象与链接结果 | 驱动和后端复核[构建清单](incremental.md#构建清单如何对照) | 直接交付或仅链接可以跳过语义查询 |

## 谁创建查询

调用方按需求提出问题，阶段代码用本领域的稳定含义构造键，运行时统一管理会话内的键、生产权和输入版本。
请求图在读取和提交时形成。启动时只需登记生产规则和已知输入。

| 场景 | 谁定义问题 | 谁调度和提交 |
|---|---|---|
| 签名与正文 | 语义索引和正文任务按声明构造键 | 共享请求表认领，批量任务在安全的借用边界等待与提交 |
| Core 与 LLVM | [转换阶段](../../src/compiler/jiang/conversion/passes.jiang#L148)按工作根构造键 | 宿主向 Request 申请独占生产权，完成目标验证后提交。Pass 通过 `ask` 读取附加事实 |
| 静态组装的第三方查询 | 宿主登记方言规则，规则自己定义键和结果 | [resolve](../../src/compiler/ir/request/runtime.jiang#L862)处理命中、等待与生产，子查询经 `ask` 记录实际依赖 |
| 对象与链接 | 驱动和后端核对有序成员、工具、文件及产物 | 后端按构建清单和实际产物判断能否交付 |

**普通查询。** 静态宿主用 `ctx.shared.register(dialect, rule)` 登记规则。顶层调用 [`ctx.ask(key)`](../../src/compiler/ir/schema.jiang#L1154)。
规则通过收到的 `ask(child)` 查询子项，运行时将实际读取记在当前生产上。重新调用顶层入口会丢失这层父子关系。
检查成功可以交回键本身，计算也可以交回当前 Context 中的其他属性。动态包能声明的规则见[方言接入边界](language-extensions.md#语法入口与方言的职责)。

**Pass 执行。** 一次性改写可直接调用 `passes.run(ctx, unit)`。已有查询将自己的 `ask` 传给
`passes.run(ctx, unit, ask)`。宿主持有生产凭据时，使用 `stage.with_ask` 借出同一次生产的查询入口。
宿主按需保留工作副本并安装输出，Request 核对版本、提交和通知。详见[转换阶段](ir-framework.md#转换阶段的请求边界)。

**借用本次调用的数据。** [泛型准备](../../src/compiler/jiang/sema/generics/applications.jiang#L1738)用 `ctx.ask(key, compute, parent)`。
命中直接返回属性。认领成功才运行 `compute`，它通过收到的 `ask` 读取本次依赖。闭包可以借用诊断和当前定义，
调用结束后不会保存在 Context 中。相同键的计算应当等价，影响结果的输入仍须登记。结果失效后需要宿主再次提供计算。
独立注册的规则可由运行时重放，继续按值复核。

**宿主生产。** [解析](../../src/compiler/jiang/syntax/parse.jiang#L3698)和[语义任务](../../src/compiler/jiang/sema/tasks.jiang)
需要独占写入、挂起后接管或整组提交。下文的底层接口供这些宿主使用。

宿主需要独占工作根时，用 [try_start](../../src/compiler/ir/request/runtime.jiang#L1321) 一次取得生产权。
同键已完成或正忙时返回空，不启动第二次计算。需要区分命中、忙碌和等待的任务仍用 `try_request` 或 `request`，
只有获得 `produce(ticket)` 的任务才调用 [production](../../src/compiler/ir/request/runtime.jiang#L1315) 接管凭据。
分步计算可同时移交已有读取，交接后凭据只由该生产者收尾。

注册规则和宿主发布属性时共用[版本检查、换边与通知](../../src/compiler/ir/request/runtime.jiang#L1439)。
规则按值复核，手动发布默认按版本。签名写入需要在声明图临界区内提交，沿用
[commit_scoped](../../src/compiler/ir/request/runtime.jiang#L1375)，失败先回滚，释放借用后才唤醒等待者。
方言说明结果和输入如何稳定表达，构建宿主决定是否保存、保存位置和发布时机。

[同步快捷发布](../../src/compiler/ir/request/runtime.jiang#L1404)只借用调用方的读取切片。
它和注册规则都由生产者收尾。纯属性和外部写入共用[成功凭据及失败清理](../../src/compiler/ir/request/runtime.jiang#L1741)。
临时正文用 `Production.temporary` 校验并归还认领。任务取回原始读取，待整组检查通过再发布可复核版本。
底层 `finish` 和 `commit_scoped` 在预留失败时允许持票者重试。把认领移交给 `Production` 后，
失败由生产者收尾，调用方无需再次交还。取消在析构时放弃未完成的认领，允许其他请求者接管。

自定义派发通过 [dispatched](../../src/compiler/ir/request/runtime.jiang#L1051) 返回本次查询的结果与凭据。
`ir.request.Dispatch` 和宿主复核的最后一个参数为 `ir.request.Receipt&!`。每次调用借出空槽，
宿主成功时调用一次 `slot.add(read)`，或直接将槽交给 `resolve` 转发。已取得生产权并完成发布的宿主
可用 `slot.add(ticket, value)`。普通命中和订阅从原生产轮次交付版本，避免按键回读。
运行时检查键、值、会话和生产轮次，拒绝缺失或重复交付。传入累计读取时，运行时在校验后直接登记，按原顺序合并同一版本。
[方言归档](../../src/compiler/jiang/sema/tasks.jiang#L905)和正文或布局任务使用同一份凭据。
同键等值重发时，旧读取仍会使生产失败，不能按键从历史读取中任选一个版本。

## 1. 一次函数调用需要哪些请求

考虑同一文件中的两个函数。

```jiang
Int add(Int a, Int b) {
    return a + b;
}

Int main() {
    return add(1, 2);
}
```

检查 `main` 要知道 `add` 的签名。对普通直接调用，只要名字查找、签名和契约未变，调用方通常无须读取
`add` 的实现。下图省略了查找和布局等中间请求，箭头从输入指向使用者。

```mermaid
flowchart BT
    S["Source(main.jiang)"] --> P["Parse"]
    P --> SA["Signature(add)"]
    P --> SM["Signature(main)"]
    P --> BA["Body(add)"]
    P --> BM["Body(main)"]
    SA --> BA
    SA --> BM
    SM --> BM
```

`Body(add)` 表示已检查正文这一事实。大块数据仍在 Jiang 的定义集合中。
请求表保留与之配对的属性和版本，宿主负责确认正文、所引用区域和证明能否一起交付。

---

## 2. RequestManager 在编译器中的位置

[Context.shared](../../src/compiler/ir/schema.jiang#L1150) 让同一 Context 内的方言和编译任务共享
[ir.RequestManager](../../src/compiler/ir/ir.jiang#L72)。

```text
IR Context
├── Type Interner
├── Attribute Interner
├── Symbol Interner
├── Operation Registry
├── SourceManager
│
└── RequestManager
    ├── Producer Rules       请求生产规则
    └── Registry
        ├── entries          键到操作位置的索引、状态与代际
        ├── graph            request.graph 的图区域，节点属性保存键与结果
        │   └── UseDef       操作数与反向使用链
        ├── waits            活跃等待关系
        ├── parents          父子尝试关系
        └── slots            协程订阅记录
```

| 模块 | 拥有什么 | 何时使用 |
|---|---|---|
| [ir/request/runtime.jiang](../../src/compiler/ir/request/runtime.jiang#L134) | 请求键与结果的配对、认领、生产轮次、等待、订阅和回滚 | 查询、提交和编辑时 |
| [ir/request/inputs.jiang](../../src/compiler/ir/request/inputs.jiang) | 外部输入键、取值和复读所需的路径与摘要 | 读取、复核与交付时 |
| [ir/request/dialect.jiang](../../src/compiler/ir/request/dialect.jiang) | `request.graph`、`request.node` 和 `!request.token` 的含义与验证规则 | 提交、撤回、改写与打印都使用这棵操作树 |
| [records.jiang](../../src/compiler/ir/request/records.jiang) | 从已发布结果及有序输入导出比较证据 | 对照查询和阶段结果时 |
| [archive.jiang](../../src/compiler/ir/request/archive.jiang) | 方言绑定、稳定输入定位、可选结果和文件记录索引 | 静态宿主启用跨进程恢复时 |

`request` 是 IR 内建方言。运行时与方言同在 `ir/request/`，由 `Context` 持有请求表。
运行时直接使用 IR 的属性和图存储，执行查询时无需构造投影，也无需了解 Jiang 签名或目标文件。

普通规则接收 `ir.RequestInput& ask`，返回 `ir.RequestClaim`。其中 `.ready(value)` 携带一个 `ir.Attribute`。
顶层还保留 `ir.RequestManager` 和 `ir.RequestObservation`，供宿主持有请求表、核对输入版本。
宿主用到的生产凭据、派发、复核和通知等类型从 `ir.request` 取得。
[方言入口](../../src/compiler/ir/request.jiang)提供 `ir.request.export_records`
和 `ir.request.Archive` 等接口。[公共方言入口](../../src/compiler/dialect.jiang)的 `dialect.request`
指向同一命名空间。原先单独导入 `dialect/request` 目录的调用方改用 `ir.request`。

## 3. Request 是如何表示的

请求以驻留的 `Attribute` 为键。请求表里还有一个结果属性。对于纯属性计算，该属性可以完整表达结果。
对于已检查正文，结果属性可能只是函数签名。只比较签名无法判断正文是否仍然有效。

同一 Context 会将结构相同的请求键驻留为同一个 Attribute。RequestManager 直接用句柄查表。
签名请求和正文请求的键不同，即使它们引用同一个声明，也能分别记录依赖和验证结果。

### 查看已发布的请求

在仓库根目录，用包含请求方言的编译器检查[泛型调用样例](../../test/rebuild/run/const_param_relay.jiang)。

```bash
jiangc --dump-requests test/rebuild/run/const_param_relay.jiang
```

[编译入口](../../src/compiler/jiang/compile.jiang)对整个文件或包执行保留依赖的检查，成功后才输出请求图。
可用 `-o` 写入文件。`--dump-requests` 与 `--function` 互斥。独立求值包清单时使用的其他 Context 不在本图内。

以下节选取自一次实际输出。先找到键 `#jiang.function_body<@answer>`，
沿它的两个操作数可追到正文语法和签名。

```text
%2: !request.token = request.node() #jiang.signature_request<@main> #core.func.signature<@main, $0=!core.arith.sindex<64>>
%5: !request.token = request.node() #jiang.function_syntax<@answer> #jiang.function_syntax<@answer>
%11: !request.token = request.node() #jiang.signature_request<@answer> #core.func.signature<@answer, $0>
%13: !request.token = request.node(%5, %11) #jiang.function_body<@answer> #core.func.signature<@answer, $0>
```

- `request.graph` 包含一个图区域。节点可向前引用，遍历顺序和 `%N` 编号不保证跨次一致。
- `%13` 的输入是 `%5` 和 `%11`。为避免将共享结构递归展开成树，[打印器](../../src/compiler/ir/print.jiang)用 `$0=…` 定义嵌套项，后续的 `$0` 引用同一项。这些编号只在本次输出中有效。
- `request.node` 的两个属性依次是键和结果。它产生一个 `!request.token`，每个操作数引用一个输入的 token。
  零操作数表示当前没有登记直接输入，不能据此推断请求是外部输入，也不能证明结果可跨进程复用。
- [dump](../../src/compiler/ir/request/runtime.jiang) 在锁内验证区域，按块内次序打印就绪节点。
  提交中、已撤回和待复核的值都不输出。`published` 只为导出记录等需要在锁外编码的调用方收集有序输入。

打印文本只反映取样时已发布的依赖。后续编辑可能使这些记录失效，文本本身不能作为发布凭据。

## 4. 每个请求是如何执行的

核心逻辑在 [Registry.claim](../../src/compiler/ir/request/runtime.jiang#L531)。

```mermaid
flowchart TD
    A["请求一个结果"] --> B{"查询请求表"}
    B -->|"已有有效结果"| C["直接返回 ready"]
    B -->|"尚未计算"| D["认领 produce"]
    B -->|"其他任务正在计算"| E{"是否形成等待环"}
    E -->|"是"| F["返回 cycle"]
    E -->|"否"| G["订阅并挂起协程"]
    B -->|"待复核的注册规则"| V{"旧输入仍等价？"}
    V -->|"是"| R["沿用旧结果，签发新凭据"]
    R --> M
    V -->|"否"| H
    D --> H["锁外执行计算"]
    H --> I["记录实际读取的依赖"]
    I --> J{"提交时依赖仍有效？"}
    J -->|"是"| K["发布结果"]
    J -->|"否"| L["拒绝发布"]
    K --> M["唤醒等待者"]
    M --> N["复核版本并返回"]
    G --> N
```

[Claim](../../src/compiler/ir/request/runtime.jiang#L53) 区分六种响应。

| 响应 | 含义 |
|---|---|
| `produce` | 当前任务取得计算权 |
| `ready` | 已有有效结果 |
| `busy` | 非阻塞查询发现请求正在执行 |
| `missing` | 请求没有可用结果或生产规则 |
| `failed` | 本次请求失败或已失效 |
| `cycle` | 形成循环等待 |

普通异步请求遇到其他生产者时，会订阅结果并挂起当前协程。

### 两个任务同时请求一个函数会怎样？

```text
Task A                         Task B
  │                              │
  ├─ request Body(add)           │
  ├─ produce                     │
  │                              ├─ request Body(add)
  ├─ 开始类型检查                 ├─ subscribe
  │                              ├─ 挂起
  ├─ 所有权检查                   │
  ├─ publish                     │
  │                              ├─ 恢复
  │                              └─ ready
  └─ 完成
```

`Body(add)` 只计算一次。

并且 Task B 等待时可以让出执行资源，其他就绪任务可以继续运行。

## 5. 依赖是如何建立的

以检查下面的 `main` 为例。

```jiang
Int main() {
    return add(1, 2);
}
```

检查 `main` 时需要读取 `add` 的签名。

生产者在一次计算中登记自己实际读取的输入。

```text
开始计算 Body(main)

    读取 Syntax(main)
    读取 Signature(main)
    读取 Lookup(add)
    读取 Signature(add)

    执行类型检查
    执行所有权检查

发布 Body(main)
```

RequestManager 就可以建立以下关系。

```text
inputs

Body(main)
├── Syntax(main)
├── Signature(main)
├── Lookup(add)
└── Signature(add)
```

从同一批边也能查到使用者。

```text
users

Signature(add)
├── Body(main)
├── Body(foo)
└── Body(bar)
```

### 依赖在图区域中如何表示？

每张请求表拥有一个 [request.graph](../../src/compiler/ir/request/dialect.jiang) 根操作。
每个已提交请求对应一个节点，包括没有依赖的输入。节点属性保存键和结果，
`entries` 按键定位节点并记录可读状态、生产轮次和复核策略。用 `BlockIndices` 可以从区域重新构建键索引。

1. 计算时由生产者私下记录读到的版本。准备提交时，运行时持锁核对版本，按读取顺序连接操作数。
   锁外写入尚未结束时，输入的反向使用链已经能找到这个写入者，读者仍须等待。
2. 提交成功后开放读取。失败会断开本次输入、回滚并唤醒等待者。
   撤回沿普通 [UseDef](../../src/compiler/ir/use_def.jiang) 查找消费者，允许复核的间接消费者保留旧边。
3. 当节点不再被使用时，单块等宽叶操作可以用 [erase_leaf](../../src/compiler/ir/operation.jiang)
   移动表尾填补空位，保持块内次序并更换根身份。运行时只需修正搬迁节点的索引。
   外部用请求凭据核对版本，局部编号不跨临界区使用。

### 用普通 Pass 改写请求

调用 `ctx.shared.edit(ctx, keys, run)` 选择已发布的节点。锁内只取选区，跨边界输入变成块参数。
`run` 在锁外取得普通可变根操作，可以调用 `PassManager.run`，允许挂起。回调失败、通用 IR 验证失败、
键冲突或选区和输入的版本过期都会拒绝提交。成功时用既有更新流程撤回受影响的消费者，在同一临界区内
安装新边。改写提供的结果没有命中资格，下一次 `ask` 仍需通过规则或恢复路径验证。
图区域可以有结构环，等待环按活跃的生产轮次检测。

`inspect` 只在生产与订阅都结束时借出实际存储，可查看尚未复核的节点。回调不能重入请求表。
需要可交付结果时调用 `ask`，查看已发布部分用 `--dump-requests`。
[外部方言测试](../../test/compiler/ir/framework/run/request_validation.jiang)演示了改键、换边、插入、删除和过期提交。

### 依赖记录是自动的吗？

通过当前生产传入的 `ask(key)` 取得子请求时，运行时自动记录其确切版本。顶层 `ctx.ask(key)` 没有父请求。
[注册规则和恢复探测](../../src/compiler/ir/request/runtime.jiang#L1576)直接接收 `RequestInput`（`ask`）。
自行认领的宿主也能在[回调期间](../../src/compiler/ir/request/runtime.jiang#L1643)使用相同的入口。
`with_ask` 将栈上函数交给一次性回调。回调可以直接调用 `ask(key)`，传给接收 `RequestInput&` 的 Pass 时用 `ask$.ref()`。

```jiang
guard ctx.shared.try_start(key) is .some(work) else { return null; }
_ task! = work;
_ result = task.with_ask<ir.RequestClaim>(ctx, { [child] ask => ask(child) });
if result is .ready(value) { return task.publish(value); }
task.fail();
return null;
```

[`ir.request.Production`](../../src/compiler/ir/request/runtime.jiang#L1578) 持有一次认领及其读取，负责提交或放弃。
`ask` 只借用它来读子项。回调返回后，宿主仍能检查依赖、写入共享结果和处理提交失败。
取消或提前退出时，尚未完成的认领随 `ir.request.Production` 释放。

| 方法 | 用途 |
|---|---|
| `with_ask` | 向异步回调借出绑定本次认领的 `ask` |
| `read` | 读取已存在的结果并登记依赖 |
| `query` | 请求子计算并登记依赖 |
| `observe` | 登记已经取得的确切版本 |
| `include` | 合并其他任务读取的依赖 |
| `publish` | 验证依赖并发布结果 |
| `commit` | 协调共享数据写入与结果发布 |
| `temporary` | 校验原读取，可选写入本轮产物，交还认领且不发布长期结果 |
| `fail` | 明确通知等待者本次计算失败。取消时由析构交还生产权，允许等待中的请求者接手 |

从旧的 `RequestManager.commit` 迁移时，用 `production(ticket, reads.take())` 移交工作项的认领和读取。
持久结果调用生产者的 `commit`，临时结果调用 `temporary`，在释放外部写权限后调用 `after.send()`。
只借出读取切片的并行分支可先用 `include` 汇合。

直接调用 `RequestManager.read()` 只会读取结果，不会自动给当前任务添加依赖。

例如[流方言的 Pass](../../test/compiler/ir/framework/run/stream_pass.jiang#L31) 用 `ask(plan)` 请求实现，
[选择规则](../../test/compiler/ir/framework/run/stream_pass.jiang#L24)再依次请求选择器和被选中的配置。
阶段只登记 `plan` 这个直接子项。选择器换边后，旧配置不再影响该阶段。

### 可缓存计算怎样读取外部事实

**当前实现。** 命中、恢复、重算都只登记所问子项。自定义派发每次须交回一份仍有效的凭据，
键和结果必须与本次请求匹配。即使回调忽略失败，`publish` 和 `commit` 也会拒绝提交。
恢复探测遇到缺失或环时，先清除试读记录，再按本轮规则计算，避免留下旧分支的依赖。

[正文和布局要求](../../src/compiler/jiang/sema/tasks.jiang#L905)由工作项分步执行。
它们把已有认领借给 `dispatched`，由 `query_requirement` 将同一版本交给方言归档及工作项。
普通规则的 `ask` 则经 `Production.query`、`ir.request.Reads.query` 记录读取和失败。
一次认领同时只能等待一个子项。并行分支分别保存读取，汇合后通过 `include` 移交。
挂起和跨域返回时依赖仍归原尝试。

注册规则的首次计算、恢复、旧边复核及外部输入在发布后先登记本轮凭据，再发送通知。
外部输入在锁外采样，值与探针在同一临界区安装。会话的 `watching` 跳过从未采样的会话，
条目的 `watched` 只让复测遍历当前查询能到达的探针。订阅者可以在唤醒后立即撤回结果，
因此父项发布时仍须校验原版本。

**外部输入。** 用 [`ir.request.input`](../../src/compiler/ir/request/inputs.jiang#L37) 创建键，向当前计算的
`ask` 请求它。原始拼写和事实类别共同决定键。同一路径的存在性和内容可以有不同的读取者。

```jiang
_ key = ir.request.input(ctx, .file, path);
guard ask(key) is .ready(value) else { return .failed; }
if value == ir.request.optional(ctx, null) { return .ready(fallback); }
return .ready(value);
```

| 类别 | 成功结果和复核范围 |
|---|---|
| `.file` | `present(实际路径, 文件字节)`，复核路径及完整内容摘要。用于宿主资源，编辑器源码仍通过 SourceManager 读取覆盖与修订 |
| `.exists` | `present(实际路径)`，不读取内容。改写内容保留存在性结果，符号链接改指会撤回它 |
| `.directory` | `present(实际路径, 成员路径…)`，保留 `std.fs.list_dir` 的返回顺序，按长度和字节逐项核对 |
| `.environment` | `some(字节)`，空串有一个参数，未设置为 `absent` |
| `.tool` | `present(实际路径, 内容摘要)`，和[对象缓存](../../src/compiler/backend/object_cache.jiang#L52)共用工具查找与完整文件校验 |
| `.target` | 宿主用 `sync_input` 同步有效值，按字段建边。[构建常量](../../src/compiler/jiang/modules/build_constants.jiang)按实际构造的 `mode` 或 `target` 登记字段 |
| `.provider` | [插件实现](../../src/compiler/jiang/modules/extensions.jiang)由清单路径和所选入口标识，按版本发布。解析只记录所用实现，构建它的源码是实现的输入 |

表中的路径和字节存为属性参数，使用 `ctx.arguments` 和 `ctx.attribute_name` 读取。
路径解析明确报告不存在时，前三类返回 `absent`，可据此选择默认值。读取失败、非法键和找不到工具会使计算失败。
未登记的目标或提供者也不能产生可复用的空结果。名字查找、签名和布局沿用已有请求。

**复核时机。** [运行时](../../src/compiler/ir/request/runtime.jiang#L845)沿当前请求的输入边收集需要复读的叶子，
在锁外探测磁盘和环境。只有原凭据仍有效时才能撤回它。未使用这些输入的会话跳过遍历。
规则重算或恢复、宿主发布和共享写入提交前复核读取时的摘要，提交失败时回滚。
交付给原生链接的输入还会随 [SourceManager](../../src/compiler/ir/sources.jiang#L347) 在链接后复核。
这是按需复读，不能冻结整个文件系统。直接读请求表只检查会话版本，跨轮沿用已有根时先调用 `refresh_inputs`。

例如选择器从 A 切换到等值的 B，选择规则更新直接读取，下游可以继续复用。
下次检查沿 B 的依赖复读，不再访问 A。读取本次独占的根操作、局部变量或 SSA 边无需逐项发请求。
[转换阶段](ir-framework.md#转换阶段的请求边界)与注册规则共用这套读取和提交检查。原生回调可以绕开 `ask`，
无法证明输入完整时须[限制复用](incremental.md#含插件的构建如何复用)。

---

## 6. 修改源码后如何失效

以下两个文件分别定义和调用 `add`。

```jiang
// math.jiang
public Int add(Int a, Int b) {
    return a + b;
}
```

```jiang
// main.jiang
alias math = import "./math.jiang";
Int main() {
    return math.add(1, 2);
}
```

下图从输入变化追踪到最终产物。实线表示会话内的读取关系，虚线表示后端交付时需要的输入。
`Body(add)` 代表检查 `add` 的计算。对象与链接步骤由后端管理，图中没有把它们当成已发布的请求节点。
按文件跳过 LLVM 仍须单独验证[发射输入与对象](incremental.md#运行时引用与请求依赖)。

```mermaid
flowchart BT
    A["Syntax(add)"] --> B["Body(add)"]
    C["Signature(add)"] --> B
    C --> D["Body(main)"]
    E["Syntax(main)"] --> D
    B -.-> F["math.o"]
    D -.-> G["main.o"]
    F -.-> I["链接"]
    G -.-> I
```

### 只修改函数正文

```diff
- return a + b;
+ return a + b + 1;
```

假设查找、签名、契约和跨对象引用均未改变，预期的重算范围如下。

```text
Syntax(add)
    ↓
Body(add)
    ↓
math.o
    ↓
Link
```

`Body(main)` 对 `add` 的读取只涉及查找和接口。正式分组后，若对象输入仍匹配，可复用 `main.o`。
取 `add` 的地址同样要求实现可达。重放时保留取址用途，避免把间接调用误记成直接调用。
即使没有调用者，显式链接定义和独立库的公开实现仍可成为发射根。
[交付时](../../src/compiler/jiang/delivery.jiang)登记当前定义，按声明顺序启动用户的显式链接定义，
再按检查队列选择库内的链接定义，最后按当前包的公开路径选根。
显式链接名属于声明输入，改名后必须重新核对引用目标。包类型改变时，定义和跨文件引用都要重新核对链接可见性。
内联、编译期执行和协程降级可能额外依赖实现。

### 修改函数签名

```diff
- public Int add(Int a, Int b)
+ public Float add(Float a, Float b)
```

这次 `Signature(add)` 也发生了变化。

```text
Signature(add)
├── Body(add)
│   └── math.o
└── Body(main)
    └── main.o
```

调用者必须重新检查，也可能产生新的类型错误。

### 修改了实现，但计算结果相同

```diff
- const N = 4 + 4;
+ const N = 2 * 4;
```

依赖 `N` 的数组布局仍然可能完全一致。

**编辑时立即停止交付，下一次请求时才决定是否重算。** [更新](../../src/compiler/ir/request/runtime.jiang)沿图区域的使用链向下游传播。可复核的间接使用者保留上次的结果和依赖边。即使连续编辑两次，第二次仍能沿边找到挂起的复核任务并使其凭据失效。

| 条目字段 | 用途 |
|---|---|
| `generation` | 标识本次生产。即使结果相同，旧凭据也不能提交 |
| `verified_at` | 上次成功发布或复核时的修订号 |
| `changed_at` | 按值发布的结果上次变化时的修订号，连续按值等值重发时沿用 |

三者使用请求表的同一个单调计数器，边上只存依赖关系。只有 `ready` 允许交付。若旧边仍指向已撤回的输入，图中用 `missing` 占位，直到它重新发布或最后一个使用者断边。

### 方言需要实现复核吗？

普通注册规则只要用 `ask` 读取依赖，返回完整表达结果的属性即可。框架自动记录实际读取，在 [resolve](../../src/compiler/ir/request/runtime.jiang#L862) 中复核并复用。无需实现复核接口。

手动发布请求时，生产者决定下游怎样判断等价。策略随节点一次成功发布生效，读取方不用传参数，依赖边也不用存策略。

| 生产方式 | 下游复核条件 |
|---|---|
| 手动发布，默认 `.version` | 要求原生产轮次仍有效。即使重发的属性相同，也要重算读取者 |
| 手动发布，指定 `equivalence = .value` | 属性完整表示结果。上次验证后按值重发且属性一直相同，可以复用读取者 |
| 通过 `register` 注册的纯属性规则 | 自动按值处理 |

[统一复核](../../src/compiler/ir/request/runtime.jiang)沿图区域的旧边依次检查输入，撤回时无需复制输入清单。按版本发布的输入一旦撤回，原凭据就无法恢复，读取者需要重算。切换策略也会使旧判断失效。按值发布的输入尚未就绪时，框架先释放锁再求值，从原位置继续复核。子请求失败时直接传播失败，避免重复报告诊断。

输入全部通过后，注册规则可以在锁内直接复用结果。只有关联外部产物的请求需要带着本轮输入凭据离开锁，等待宿主确认。两种路径都沿用旧边并签发新凭据。重算时则用本次实际读取替换旧边。

例如选择器从 A 切到 B，两个分支都返回 8。选择器需要重算并把边改到 B。只读取其结果的两层下游都能复用。以后改 A 不再影响它们，改 B 仍能沿新边撤回。见[等值换边和并发编辑测试](../../test/compiler/ir/framework/run/request_validation.jiang)。

**外部产物的复用是可选的。** `equivalence` 说明其他节点能否按值使用本节点。`revalidate = true` 则表示本节点的旧产物可以保留，待宿主确认后恢复。两者独立。例如 Jiang 的签名和布局按值发布，正文按版本发布，但允许复核自身。

[正文调度](../../src/compiler/jiang/sema/revisions.jiang)从请求表取得保留版本，向 [revalidate](../../src/compiler/ir/request/runtime.jiang#L1086) 借出当前任务的求值入口和恢复操作。请求表负责遍历和比较。语义层在持有写权限时[确认正文、区域和证明](../../src/compiler/jiang/sema/bodies.jiang#L940)，再调用框架提供的 `publish()`。只有旧节点和本轮输入凭据仍然有效才能成功。拒绝恢复时不调用 `publish()`，其他任务仍不能读取旧结果。

## 7. 为什么需要 Attempt 和 Observation

并发编辑可能发生在生产者读取输入之后、提交之前。

```text
时间    Task A                  Task B

t1      开始检查 main
t2      读取 add 签名 v1
t3                              修改 add
t4                              发布 add 签名 v2
t5      完成 main 检查
t6      尝试发布 main
```

Task A 的计算基于已经过期的签名，不能发布。

所以当前实现引入了两个核心结构。

### Attempt 记录生产凭据

[Attempt](../../src/compiler/ir/request/runtime.jiang#L18) 包含管理器身份、请求键和生产轮次。

```text
Attempt {
    manager    = 1
    key        = Body(main)
    generation = 37
}
```

只有仍然有效的认领者才能发布结果。

### Observation 记录读取凭据

[Observation](../../src/compiler/ir/request/runtime.jiang#L29) 把生产凭据和读到的结果属性配对。

```text
Body(main) 的读取记录

Signature(add)    generation = 15
Syntax(main)      generation = 21
Layout(Int)       generation = 8
```

提交时核对每一项的生产轮次。

```text
Signature(add)    15 → 16    ✗
Syntax(main)      21 → 21    ✓
Layout(Int)        8 → 8     ✓

拒绝本次提交
```

即使第 16 代的签名恰好与第 15 代相同，旧凭据也已经过期，需要重新复核。

## 8. 为什么还有另外一张等待图

同一个请求可以长期依赖另一个事实，也可能暂时等待某次生产完成。两者的寿命不同。

### 依赖图

```text
Body(main) ──▶ Signature(add)
```

这里的箭头表示“读取了”。提交时已经登记的直接输入也在这张图里。

它用于增量编译和失效传播，可以跨多轮编辑保留。

### 等待图

```text
Task A ──▶ Task B ──▶ Task C
```

表示正在运行的任务等待谁。

如果 Task C 此时又请求 Task A 的结果，就会产生等待环。

```text
Task A ──▶ Task B
  ▲           │
  │           ▼
  └──────── Task C
```

RequestManager 在建立等待关系之前检测环，发现问题后返回 `.cycle`，由上层决定如何处理。

等待关系会随着任务完成、取消或放弃而删除。

这也意味着递归函数不一定产生循环等待。只要函数签名先准备好，两个函数正文可以相互读取对方的签名。

## 9. 并发计算和锁的边界

同一请求表由一个 `Mutex<Registry>` 保护。计算任务可以在锁外并行执行。

| 操作 | 请求表锁 |
|---|---|
| 查询已发布结果 | 持有 |
| 认领计算 | 持有 |
| 登记订阅 | 持有 |
| 更新依赖关系 | 持有 |
| 类型检查 | 不持有 |
| 所有权检查 | 不持有 |
| 执行 Pass | 不持有 |
| 生成 LLVM | 不持有 |
| 恢复等待协程 | 不持有 |

工作线程数量和批次划分由执行域和各阶段的任务组织决定。请求表的锁等待、高扇入和整组复核成本需要分开测量。
例如 [Observation.record](../../src/compiler/ir/request/runtime.jiang#L36) 线性检查已读版本，
[validate_types](../../src/compiler/jiang/sema/resolution/members.jiang#L743) 还在声明锁内汇集读取。
许多不同输入连续加入同一列表时，比较次数可能呈平方增长。优化前应对照小集合、高扇入和连续编辑，
分别统计比较次数、重验数量与持锁时间。同一版本可合并，同键等值的不同生产轮次仍须分别验证。

## 10. 如何扩展到跨进程增量编译

新会话不载入旧生产权和等待状态。宿主可以把可恢复的结果作为候选交给本次查询。
[缓存模块的设计边界](incremental.md#可选缓存模块的依赖方向)区分源码依赖和运行时回调。
当前请求方言入口仍导出记录与归档能力。宿主决定保存哪些结果、如何在新会话绑定，以及哪些事实足以证明等价。
Jiang 已支持部分定义的语义复核、按组恢复元数据和[已登记的方言请求](#恢复已登记的方言请求)。
原生构建可按[清单](incremental.md#构建清单如何对照)复用完整输出和有序对象。
[内建转换](incremental.md#运行时引用与请求依赖)已通过本轮 `ask` 取得直接读取时，可调用
[`expected_result`](../../src/compiler/ir/request/records.jiang) 核对证据校验和、键、规则及有序输入。
返回的摘要供宿主验证重绑后的结果，不能代替本轮生产的提交。
属性句柄、图槽号、`Attempt` 和 `Observation` 只在原 Context 中有效。

### 哪些复核规则应当共用

**先验证待恢复的请求，再按原顺序核对它的直接输入。** 请求自身的稳定键、规则版本和证据完整性必须通过检查。
每个子项由自己的生产者按当前规则重新证明。[Record.matches_input](../../src/compiler/ir/request/records.jiang#L20)
只比较子项的稳定键和本轮结果摘要。子规则升级后重算等值，父项仍可命中。相同结果来自另一个键时，直接读取者必须更新依赖。

| 消费者 | 怎样取得本轮输入 | 通过后能复用什么 |
|---|---|---|
| [已登记方言](../../src/compiler/ir/request/archive.jiang) | 按旧顺序重绑输入键，逐项调用本次尝试的 `ask` | 核对重绑值的结果摘要，凭本轮读取提交 |
| [正文转换阶段](../../src/compiler/jiang/conversion/summary.jiang#L279) | 已通过 `ask` 取得有序读取，用 [expected_result](../../src/compiler/ir/request/records.jiang) 直接核对 | 取得预期摘要，宿主仍需验证实际正文或执行阶段 |
| [普通名字查找](../../src/compiler/jiang/sema/cache.jiang#L873) | 用当前作用域和拼写取回声明表中的绑定，重新计算名字事实 | 支持复用调用者的检查结论。模板需要重新发布时另外取得当前读取凭据 |

**名字查询只反映被读到的那一层作用域。** [正常查找](../../src/compiler/jiang/sema/resolution/symbols.jiang#L1699)
分别记录模块别名、局部回退和转发目标。每次读取按稳定作用域及拼写定位，空查找也有键。
[请求导出](../../src/compiler/jiang/records.jiang#L170)和[检查证明](../../src/compiler/jiang/sema/cache.jiang#L653)
共用 [Identities.lookup](../../src/compiler/jiang/stable.jiang#L81)。它通过 `Symbols.direct` 取得首项，
沿原重载链记录本地可见性、实际目标、模块身份和候选参数。重查单项时再做一次命名空间回退会掩盖空查找。

例如 `value()` 与 `value(Int n)` 同名时，调用 `value()` 可以在请求第二份签名前排除它。
给 `n` 增加默认值后，两个声明键都没变，候选参数却变了。原调用必须重新求解，才能在调用位置报告歧义。
单独修改函数体不改变这个名字结果。实际读取的签名、布局和实现选择仍由各自的证据验证。

- **运行时**继续负责认领、等待、撤回和提交。`ir.request.Production` 在挂起和重试之间持有本次尝试与读取集。
  试读未通过时丢弃候选读取，交给原生产者。实际查询失败、依赖环或版本冲突仍按原规则处理。
- **生产者**定义稳定身份、真正影响结果的读取、结果等价条件及重绑方法。比如新重载加入时，
  由当前名字查找报告候选变化，由正常求解器重新选择。旧目标与新目标等值时，下游可以继续复用，直接读取者仍须发布新边。
- **持有结果的宿主**决定需要保存什么。检查结论、可执行正文和外部对象有不同的交付条件。
  只需要已验证事实时可以用摘要，消费者需要值时必须重绑、解码或重新计算。联合约束和可变正文仍按原归属整组验证或提交。

这种约定沿用[现有证据与提交过程](#在新会话发布)。不要求不同结果使用相同的字节布局，
不增加第二份在线依赖图，也不把所有编译步骤都改成独立请求。

### 导出成功结果

在仓库根目录对同一输入做两次完整检查，按请求键比较结果。条目遍历顺序可以变化。

```sh
jiangc --dump-request-records test/rebuild/run/const_param_relay.jiang -o build/before.requests
jiangc --dump-request-records test/rebuild/run/const_param_relay.jiang -o build/after.requests
diff <(sort build/before.requests) <(sort build/after.requests)
```

文本首行为 `jiang-request-records 1`。每条记录占一行，依次写出请求种类、键摘要、规则版本、
结果摘要、直接输入数量和对应数量的「输入键摘要、输入结果摘要」对。每个摘要由四个十六进制字组成。
排序只能调整行序，不能改变行内的读取顺序。并发任务汇总的输入即使集合相同，实际读取顺序也可能不同。
对照时应分别检查键、结果、输入内容和顺序，避免把整份文本当作缓存键。与 `--dump-requests` 一样，不能和 `--function` 合用。
该命令不会自动写入或加载构建缓存。

在原生清单里，[比较请求](../../src/compiler/backend/manifest.jiang#L66)同样按稳定键定位，再核对整行内容。
排查差异先区分缺行、规则或结果变化、输入变化和纯顺序变化。若整行缺失，沿生产者和消费者核实本轮是否确实省去了该计算，
以及哪份证明覆盖它的读取。若只有顺序不同，先检查生产者是否按并行完成顺序汇总。
只有规则本身允许交换时才适合由生产者确定稳定次序。选择器、候选顺序和重复使用等依赖仍按规则要求保留。
不能在通用导出层对行内输入统一排序。

[运行时](../../src/compiler/ir/request/runtime.jiang#L1150)一次加锁复制就绪凭据与有序边。
[request 方言](../../src/compiler/ir/request/records.jiang)按输入键回查同一批次中的生产者，
由 [Jiang](../../src/compiler/jiang/records.jiang) 在锁外核对声明、正文、证明和源码版本。
例如计算别名的临时正文可能已经移交，导出时沿反向使用链排除该项和依赖它的结果。
使用了不透明语法回调、重复稳定键、缺失输入或[整批复核](../../src/compiler/ir/request/runtime.jiang#L1167)失败会阻止交付。
整个过程不构造调试根操作。

组检查的成功标记只说明本轮通过。恢复时还须复核完整输入和宿主拥有的结果，不能仅凭标记相等复用。
当前清单额外记录签名引用和闭合标量值，其他结果仍需要宿主补齐可验证的数据。

| 保存的信息 | 用途 |
|---|---|
| 稳定请求键与规则版本 | 定位同一计算，拒绝不兼容的规则 |
| 结果指纹 | 判断消费者关心的事实是否变化 |
| 按读取顺序排列的输入键及各自的结果指纹 | 验证直接依赖，并在恢复时重建反向使用链 |
| 必要的结果值、接口或外部产物引用 | 由实际持有结果的方言或宿主重新绑定和校验 |

从就绪条目出发，核对输入版本，锁外编码，提交前再验证。明确记录零个输入，不能把读取失败写成空列表。
宿主未确认的外部产物、提交中的写入和待复核的旧值均不具有导出资格。等待者、回滚状态、函数指针和锁都随会话结束。

### 在新会话发布

[export_records](../../src/compiler/ir/request/records.jiang) 把同一批就绪结果交给文本转储或宿主。
已经取得直接读取的阶段可用 [evidence](../../src/compiler/ir/request/records.jiang) 保存 65 字节的比较证据。
其中包含版本、预期结果摘要和覆盖键、规则、结果、有序输入键值的 BLAKE3 摘要。实际值或产物引用由宿主提供。
比较证据和调试文本都无法重建依赖。需要重新请求输入的方言使用 [Archive](../../src/compiler/ir/request/archive.jiang)。

1. 调用 [resolve](../../src/compiler/ir/request/runtime.jiang) 时可借入 `ir.request.Restore`。
   注册规则首次认领空项后才查找候选。已就绪的请求直接交付，待复核的请求沿当前图验证。
2. `Archive.restore` 核对本轮保存策略、提供者、规则与分片校验和。
   [Reader.root](../../src/compiler/ir/serialization.jiang) 在当前 Context 重绑并验证区域，归档再核对目标键和边界。
3. 沿目标节点的有序操作数调用 `ask`，核对本轮结果摘要。子项重算等值时允许继续。
   缺项、损坏、无法重绑或事实变化时丢弃试读，执行原规则。实际求值失败仍向调用者报告。
4. 命中和重算共用[同一次提交](../../src/compiler/ir/request/runtime.jiang#L1439)。锁内复核生产资格与本轮全部读取，
   建立使用链并签发新凭据。复核期间撤回再等值重发的输入也会使提交失败。
   注册规则的属性必须完整表达结果。宿主另外持有可变正文时仍需走带写权限与回滚的提交路径。

### 恢复已登记的方言请求

静态宿主在当前 Context 注册规则，并把 [`ir.request.Archive`](../../src/compiler/ir/request/archive.jiang)
移入 [`semantic.Cache.archive`](../../src/compiler/jiang/sema/cache.jiang)。宿主需要确认规则只通过
`ask` 读取外部事实，结果属性完整表达计算结果，并能在新进程中重新构造。每次编译都要提供当前绑定。下面假设已配置缓存目录和要求选择器，
`provider` 覆盖规则及其辅助实现，`identity` 是该符号在不同进程中一致的声明摘要。

```jiang
_ archive! = ir.request.Archive(ctx);
assert(archive.bind(dialect, "mypkg/shape", 1, provider, 2));
assert(archive.bind_symbol(subject, identity));
cache.archive = archive;
```

| 宿主提供的信息 | 恢复时的用途 |
|---|---|
| `bind` 的包限定名和格式版本 | 与键的名称和递归参数共同定位计算。区分同名方言，不依赖注册序号 |
| 提供者实现摘要和规则版本 | 任一变化时重新运行本项。消费者只核对它本轮返回的结果 |
| `bind_symbol` 的稳定摘要 | 将参数中的符号一对一绑定到当前 Context。宿主必须包含足以区分包和主体的信息 |
| `bind_type` 和 `bind_attribute` | 按当前静态包装器重建参数。动态类别沿用通用 IR 编码 |
| `payload` | 默认保存结果属性。设为 `false` 时仅在消费者的输入中保留摘要，实际请求该值时重新执行 |

[语义任务](../../src/compiler/jiang/sema/tasks.jiang)按附加要求所属的正文或布局收集根凭据。
每个源文件沿已提交的直接读取导出可绑定的请求，文件内按键去重。每个分片用 [IR 序列化](../../src/compiler/ir/serialization.jiang)
保存一个 `request.graph`。首节点携带键和结果，操作数引用直接读取的边界节点。多次读取同一键时保留操作数顺序。
边界节点只保存结构化键与结果摘要，外部输入由运行时重新取值。外层保留版本、长度、定位和策略摘要及校验和。
宿主应避免把敏感数据放进持久化的键或结果。带会话版本的 `.provider`、未绑定的符号和不支持的类型均不能作为稳定事实。

载入时只建索引。首次请求才逐项解码，沿原读取顺序调用 `ask`。选择器变化时停止验证旧分支，
重新计算并发布新边。若选择器从 A 改指等值的 B，直接读取者重算，其消费者仍可命中。
[独立进程测试](../../test/compiler/jiang/ir/framework/run/dialect_restore.jiang)同时检查新边和两层规则的执行次数。

### Jiang 的语义记录

[本地语义记录](incremental.md#语义记录和原生交付)由检查和原生构建共用。每个源文件对应一份 `.jiangmodule`。
[解析请求](../../src/compiler/jiang/syntax/parse.jiang)取得生产资格后，在当前源码修订下解码已核实的文件接口，
或按原路径解析。两条路径都先观察当前源码输入，再由同一次提交签发本轮凭据。文件接口携带声明和正文范围，
模板实现存放在定义记录中。导入仍走本轮发现流程，普通延迟正文从相同修订读取，挂起恢复共用同一份语法。
并行预启动遇到繁忙签名时，[归还生产权](../../src/compiler/jiang/sema/tasks.jiang#L1056)。
[普通任务重试](../../src/compiler/jiang/sema/bodies.jiang#L627)仅接手同一声明、同一文件请求版本与相同源码修订的语法，
重新收集签名和语义读取。交接期间若源码改变，旧正文不能提交。
[检查证明](incremental.md#语义记录和原生交付)通过正常的声明查询核对签名、默认实参和可访问布局。
定义自身经 [resolve_item](../../src/compiler/jiang/sema/resolution/signatures.jiang#L2780) 检查重载，实际读取的其他声明经
[signature_read](../../src/compiler/jiang/sema/resolution/signatures.jiang#L4123) 取得本轮签名及凭据。
两条路径都用 [Declaration.observation](../../src/compiler/jiang/sema/resolution/signatures.jiang#L102) 验证请求结果与声明一致。
请求导出和检查复核共用[签名摘要](../../src/compiler/jiang/stable.jiang#L409)。导出只看已发布的类型绑定，
重查时可沿[声明解析](../../src/compiler/jiang/sema/resolution/signatures.jiang#L3001)补齐别名和布局。
检查证明记录本定义的语法摘要、实际读取的稳定声明键与签名摘要，以及[名字查询的输入和结果](#哪些复核规则应当共用)。
普通检查命中不发布正文。恢复模板时，[新取得的名字凭据](../../src/compiler/jiang/sema/cache.jiang#L832)暂存在当前模板内，
[整份证明通过](../../src/compiler/jiang/sema/cache.jiang#L1288)后才保留，随后仍经本轮提交检查。
链接声明重新经过当前 ABI 检查，共用一个链接符号的声明仍按各自的签名核对调用权限。
[按需装入](incremental.md#按需装入时检查哪些实现)时还要区分两类读取。查询重载的签名只影响候选选择，
要求实现的边决定哪些库函数也必须通过检查。检查从所有用户定义出发，运行时发射另从当前发射根出发。
[模板应用](../../src/compiler/jiang/sema/cache.jiang#L690)的检查边指向原始声明。具体实参和实例签名沿用现有应用证明。
模板转发的直接读取全部通过后，才可沿检查边跳过旧正文。若内层模板失效，
[同时撤回](../../src/compiler/jiang/sema/cache.jiang#L1319)对失效模板的已检查标记和待重放边，
让原队列从源码重新收集。泛型调用还按[具体参数](../../src/compiler/jiang/sema/bodies.jiang#L1845)补齐析构依赖，
使首次检查和跨进程重放看到同一组必需实现。
对于按需库内的 [`extern` 声明](incremental.md#按需装入时检查哪些实现)，实际使用仍触发当前的签名与链接检查。
这种声明没有正文，不为它保存单独的检查证明或对象。
库里的显式链接实现还须按[本轮队列](../../src/compiler/jiang/sema/tasks.jiang#L566)首次选中的顺序启动。
同一实现只入队一次，已验证但本轮未被选中的库函数不会仅凭旧证明成为根。
类型查找和签名与[导出请求](../../src/compiler/jiang/records.jiang)共用[事实编码](../../src/compiler/jiang/stable.jiang)。
[直接命名的类型](../../src/compiler/jiang/sema/resolution/type_names.jiang#L1988)与别名都记录 `type_lookup`。
若仅在局部使用，首次复核才需要取得声明布局。稳定模块身份用于反查声明，带编译上下文的文件键用于定位接口。
[隐式字段构造](../../src/compiler/jiang/sema/type_check/functions.jiang#L2802)还读取记录作用域内的 `init`。
重放这条 `name_lookup` 时须用[构造器求解器](../../src/compiler/jiang/sema/cache.jiang#L897)确认仍然选中字段构造，
因为可见的扩展也能改变选择。[后续构造器自身读取的重载链](../../src/compiler/jiang/sema/cache.jiang#L634)
在[重新解析声明](../../src/compiler/jiang/sema/cache.jiang#L1316)时核对，仍检查前置声明的签名冲突。
[显式构造调用](incremental.md#显式构造怎样复用)复用已有 `signature_request` 记录。调用者所在文件决定可见性，
只在正式查询返回唯一候选且可见性、签名和泛型声明均匹配时复用。存在多个候选就回到调用点重新求解。
若须按参数标签消除歧义、依赖借用来源或无法由声明重建实例，仍走正文检查。
[默认实参](../../src/compiler/jiang/sema/resolution/signatures.jiang#L2397)和字段初值按实际选中的默认函数记录签名读取。
只有[已独立提交](../../src/compiler/jiang/sema/bodies.jiang#L1242)的普通调用可据此省去正文检查。
嵌套默认值的判环、借用来源和待求解的联合约束继续由正常检查处理。
对带借用或调用契约的同步函数值，[实际签名读取](../../src/compiler/jiang/sema/cache.jiang#L633)保留解析结果的摘要。
在当前请求表取到同一声明的签名后还须[比较该结果](../../src/compiler/jiang/sema/cache.jiang#L750)。
仅由声明确定的 `@life` 可据此复核。需要从其他正文取得借用来源证明时，仍由所有权检查队列处理。
`Fn` 和 `FnOnce` 的不同签名共用各自的内建记录名。[类型身份](../../src/compiler/jiang/stable.jiang#L326)
同时编码环境和方法表，区分公开参数、返回值和调用契约。消费方的证明可以独立复核。
[同步闭包的入口和清理函数](incremental.md#哪些定义可以跳过正文)随创建者一起发布。
每个 Core 阶段[读取创建者的正文版本](../../src/compiler/jiang/conversion/passes.jiang#L198)，
同一创建者的嵌套正文共享检查证明，各自的转换结果按根区分。
[单元布局](incremental.md#哪些单元可以跳过-llvm)补充正文内部对其他文件中记录的读取。
存储选择和布局查询沿正式转换登记实际依赖。

[隐式析构](incremental.md#何时重新检查隐式析构)的选择来自类型的私有作用域。
检查证明沿实际读到的类型复核[析构声明的有无与身份](../../src/compiler/jiang/stable.jiang#L293)，
包括嵌套字段和具体实参。析构器本身另行复核接收者、正文和读取。
同一条 `init` 名字查找可能对应多个泛型记录实例。对非模板函数，沿[每次字段构造](../../src/compiler/jiang/sema/cache.jiang#L569)
补充有序实参和布局，再按当前调用方复核具体构造器。清理阶段追加的[析构应用](../../src/compiler/jiang/sema/cache.jiang#L773)
复用实例证明，核对接收者选中的析构器。引用摘要按顺序保留引用位置，实际目标从当前操作读取。
按需装入沿[清理依赖](../../src/compiler/jiang/ownership/cleanup.jiang#L480)检查实现，
运行期队列只重放实际产生的调用。这样既能诊断未发射的用户函数中的非法移动，也能撤掉不再需要的对象。

[静态数据](incremental.md#静态数据怎样参与复核)的读取按使用方和提供方分开复核。
语义阶段负责当前声明与类型，求值阶段取得真实初值，运行期按取址加入存储并验证元素布局、写权限和实际绑定。

参数和字段默认值沿用普通正文的按需解析。证明不填充 `function_body`，真正请求正文时仍由本轮转换发布。

[泛型调用与取址](incremental.md#源码项目怎样复用模板)的证明由模板定义和调用方分别持有。先在当前声明图中核对
模板自身的语法、签名和读取，再以有序的具体类型或带类型常量重绑每次应用。只有两端均通过才跳过调用方。
跨模板转发按依赖顺序复核。聚合实参需核对布局，协议实现由调用模块的选择逻辑重新确定。
新实例沿原有任务队列请求正文。若定义记录含有可用的[模板 JIR](../../src/compiler/jiang/sema/generics/template.jiang)，
加载时检查本轮读取凭据并重新绑定调用，由[通用 IR 层](ir-framework.md#操作树的跨会话表示)恢复正文，
再交由现有所有权和实例约束检查路径提交。缺失或失效时从源码重建。
请求记录保存依赖证据，宿主选择是否保存正文。只有证明时可以跳过重复检查，无法据此生成新实例。

同步实例的 Core 转换读取[模板的正文版本](../../src/compiler/jiang/conversion/passes.jiang#L197)。
语义复核核对[应用事实](../../src/compiler/jiang/stable.jiang#L433)，转换阶段按本轮实例签名及绑定后的正文验证独立的阶段键。
模板编码和检查证明共用[同一批请求读取](../../src/compiler/jiang/sema/cache.jiang#L552)。
普通函数的直调和取址按已复核的[签名读取](../../src/compiler/jiang/sema/cache.jiang#L750)顺序重绑。
[外部引用槽](../../src/compiler/jiang/sema/generics/template.jiang#L62)排在泛型应用之后，跳过泛型声明和协议要求。
如果模板复核已请求某个签名，后续声明查询可以直接使用该结果。每个定义仍须核对自己的签名摘要和正文证明。

跨模板转发按[用途](../../src/compiler/jiang/sema/generics/applications.jiang#L1238)和出现顺序重绑每个应用。
静态方法只用容器实参[还原接收类型](../../src/compiler/jiang/sema/cache.jiang#L656)，在调用方重查可见候选。
直调的[转发](../../src/compiler/jiang/sema/generics/applications.jiang#L1265)保留方法自己的类型和常量实参，
用完整应用核对签名和实现证据。多候选时重新求解。
[取址](../../src/compiler/jiang/sema/cache.jiang#L418)要求接收者能确定全部形参，沿原实例加入队列，不参与直接调用的合并。

[协议原型](../../src/compiler/jiang/sema/cache.jiang#L1063)没有待发射的正文。模板约束核对各原型的声明身份与语法。
遇到实际调用时，按稳定声明键[定位原型并请求本轮签名](../../src/compiler/jiang/sema/cache.jiang#L761)，
再核对[签名、布局和应用结果](../../src/compiler/jiang/sema/cache.jiang#L392)。

按需装入时，模板汇总[实际调用的协议应用](../../src/compiler/jiang/sema/generics/template.jiang#L126)。
[正常求解](../../src/compiler/jiang/sema/generics/applications.jiang#L733)和
[模板复核](../../src/compiler/jiang/sema/cache.jiang#L1155)都通过
[forward_method](../../src/compiler/jiang/sema/generics/applications.jiang#L1104)替换实参和实现证据。
接收者仍是形参时，继续向调用方转发。具体接收者使用同一个
[方法槽](../../src/compiler/jiang/sema/generics/applications.jiang#L1121)选择提供者和实例键。
复核只追加实际需要的库方法，无法闭合时回到正常检查。
完整检查还要核对[已绑定的方法签名](../../src/compiler/jiang/stable.jiang#L456)。
转发边在模板闭合后释放，临时协议应用在普通调用方复核后释放。磁盘上仍保留有序调用证明。

[正式特化](../../src/compiler/jiang/sema/generics/applications.jiang)按本轮实参和实现证据选择调用目标。
检查队列按声明装入模板，发射队列按具体实例区分调用。绑定后从实际操作读取引用，按首次使用顺序选择共享实例。
改指前的摘要验证引用位置，改指后的正文决定 LLVM 输入。未调用的用户函数仍是检查根。

一次性 `--check` 可以[整组交付](incremental.md#语义记录和原生交付)上次无诊断的检查结论。
它要求本轮重新发现导入、成功恢复全部接口并验证完整输入，仍经过当前修订的交付检查。
整组结论不签发单个模板、实例、借用或所有权请求的凭据。仅一个检查根文件变化时，
若旧整组摘要匹配、变化仅限[没有外部读取者的私有正文](../../src/compiler/jiang/sema/cache.jiang#L1339)，
且签名没有额外读取和契约，则在本轮重新检查这些函数。
[确认其仍无其他依赖](../../src/compiler/jiang/sema/cache.jiang#L1092)后才沿用其余结论，否则回到逐定义复核和正常求解。

联合求解的闭合值可以共用一组输入。[`.jiangmodule` 的元数据节](../../src/compiler/jiang/sema/cache.jiang)
以源文件为组，按顺序核对标签、结果布局和包输入。对能重绑的求值读取，按稳定身份核对已检查正文并登记本轮凭据，
其他情况核对完整源码和导入图。[解码](../../src/compiler/jiang/comptime/artifact.jiang)时按当前声明和类型构造值，
再由 [restore_group](../../src/compiler/ir/request/runtime.jiang#L1012) 在同一临界区检查输入和全部目标键。
已有结果、正在生产、重复键或过期输入都会阻止整组发布。成功时每项按版本登记这组读取。

[独立进程测试](../../test/compiler/ir/framework/run/request_restore.jiang)先保存选择 A 得到 8 的记录，
再改变驻留顺序。选择器可以在重启前或恢复后改选同值的 B。此时只重算选择规则，保留下游结果。
随后改 A 不触发撤回，改 B 为 9 才重算下游。

## 11. 发射和链接如何接入

当前[构建清单 `.jiangbuild`](../../src/compiler/backend/manifest.jiang)与文本转储共用方言导出。
整组编译输入可验证时，驱动能直接交付产物或取回有序对象重新链接。这两条路径都不创建语义图，也不向运行时发布旧凭据。
需要正常编译时，显式启用缓存的原生构建保留本轮定义，待转换和求值完成后编码请求。
转换记录绑定、帧依赖和实际引用，发射记录单元与符号。后端单独保存对象和链接条件，不向请求表写入临时文件名。

**当前原生构建分别消费三类记录。**

- [文件语义记录](incremental.md#语义记录和原生交付)提供声明、定义证明、可重绑的模板与方言结果。按实际读取复核，未覆盖项回到正常检查。
- [驱动](../../src/compiler/driver/cli.jiang#L284)把旧清单的 `stages` 交给转换路径，按当前定义、规则和输入复核 Core、引用及文件对象。
- [请求节](../../src/compiler/jiang/records.jiang#L151)保留稳定键、名称、有序证据摘要和签名附带的检查摘要。
  导出成功参与整组复用资格判定。旧请求节用于[交付对照](../../src/compiler/backend/manifest.jiang#L339)及[重新链接时转录](../../src/compiler/backend/manifest.jiang#L280)。
  显式转储会[直接打印请求方言的已发布节点](../../src/compiler/jiang/compile.jiang#L59)。

**导出资格与对照明细分开。** `records.collect` 检查生产者、重复稳定键、读取闭合和证明覆盖，
并在交付前核对整批版本。导出与常量恢复共用[已发布正文摘要](../../src/compiler/jiang/stable.jiang#L475)，
按同一凭据覆盖正文和局部函数。求值键由[求值器](../../src/compiler/jiang/comptime/constants.jiang#L23)核对方言、符号和类型。
无消费者、无需求值且已有独立检查证明的正文可以省去单独一行。
[独立选定的实现](../../src/compiler/jiang/sema/generics/applications.jiang#L777)按声明顺序汇入组约束与求值依赖。
调用点的候选读取和常量读取仍按实际顺序记录。

`JIANG_ARTIFACT_DETAILS=1` 让本轮重新计算的记录保留完整对照证据。直接复用的旧记录仍沿用原精度。
方言按需恢复使用文件模块中的 `Archive`，不依赖构建对照明细。未登记持久化的方言仍可通过 `ask` 追踪会话内读取。

发射消费[正常遍历得出的成员与引用](incremental.md#让缓存复用正常编译路径)、布局、实现和目标配置。
链接消费有序对象、库内容摘要和链接参数。独立验证这些输入即可直接交付或仅链接时，
驱动沿用现有短路径，无需先创建请求图。

## 附录　Attribute 驻留在哪里？

**Attribute 驻留在 IR Context 持有的 Interner 中。** 同一个 Context 内的所有操作、方言和 RequestManager 共享这张驻留表。

### 1. 存储结构

[Interner](../../src/compiler/ir/schema.jiang#L857) 分别管理类型表和属性表。
[Attribute](../../src/compiler/ir/schema.jiang#L97) 是两个机器字的句柄。

| 字段 | 内容 |
| --- | --- |
| `category` | 静态包装器的 TypeID 原值，或动态类别的描述地址 |
| `storage` | 指向本表已发布的 [Instance](../../src/compiler/ir/schema.jiang#L567) |

实例关联类别描述和参数存储。类别描述记录方言、名称以及可选的专用存储操作。
请求的键和结果都可以是 Attribute，二者都由 Context 管理。

### 2. 驻留过程

```jiang
_ a = ctx.attribute(dialect, "signature", args);
_ b = ctx.attribute(dialect, "signature", args);
```

同一张表内，以上两次调用使用相同的方言、名称和参数，因此返回的句柄指向同一个实例。
比较 `a == b` 只需比较存储指针。不同 Context 的同名请求各有独立存储，不能拿一张表中的位置构造另一张表的键。

### 3. 与 RequestManager 的关系

假设检查 `main` 的正文时读取了 `add` 的签名。用 `body` 和 `signature` 表示对应的请求键，
用 `result` 表示已经求出的签名属性。正文成功发布后，依赖关系如下。

```text
entries[signature] = ready(signature_op.index)
graph.attrs(signature_op) = [signature, result]
graph.input(body_op, 0) = graph.result(signature_op)
```

[请求条目](../../src/compiler/ir/request/runtime.jiang)记录节点号，图节点保存 Attribute 键与结果。
边只保存图内编号，沿边找到节点后即可取得键。认领和发布仍要独立核对管理器身份和版本。

### 4. 生命周期与并发

- **Context 级别共享**。不同编译会话拥有独立的驻留表。
- **不可变**。Attribute 驻留后，其名称和参数不会被修改。
- **分表加锁**。Type 与 Attribute 各有驻留锁。已发布的行可直接读取，[专用存储的参数投影](../../src/compiler/ir/schema.jiang#L843)仍可能取得索引锁。
- **分页分配**。实例表扩容时，已经发布的记录不会移动。
- **随 Context 统一释放**。目前没有单个 Attribute 的回收机制。

最后一点对长期运行的 LSP 尤其值得关注。即使 RequestManager 撤回了某个请求，该请求使用过的 Attribute 仍然驻留在 Context 中。持续编辑可能导致驻留表逐渐增长。

跨进程持久化只需保存有效结果实际引用的 Attribute 及其递归依赖，无需保存整个 Context 的驻留表。
