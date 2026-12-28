# RequestManager 的架构和原理

可以这么理解。**RequestManager 就是 Jiang 目前统一依赖图的管理核心。** 它已经具备按需计算、并发去重、依赖追踪、版本验证和增量失效的能力。

目前主要用于前端和语义分析。我们刚刚讨论的 `CompilationUnit`、`Artifact`、链接等请求，还没有接入这套机制。

我从最简单的情况开始，逐步解释它的架构。

## 1. 编译器中的一切计算都可以表达为 Request

假设有以下代码：

```jiang
Int add(Int a, Int b) {
    return a + b;
}

Int main() {
    return add(1, 2);
}
```

编译器需要回答很多问题。

| Request | Result |
|---|---|
| `Parse(main.jiang)` | 文件的语法结构 |
| `Signature(add)` | `(Int, Int) → Int` |
| `Body(add)` | 已检查的函数正文 |
| `Signature(main)` | `() → Int` |
| `Body(main)` | 已检查的函数正文 |
| `Layout(Int)` | 类型布局 |
| `Emit(main.jiang, arm64)` | `main.o` |
| `Link(app)` | 可执行文件 |

如果把这些计算全部表达为请求，就可以得到一张依赖图。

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
    BA --> E["Emit(main.jiang)"]
    BM --> E
    T["Target(arm64)"] --> E
    E --> L["Link(app)"]
```

图中箭头表示输入影响计算结果。这里为了便于理解，省略了声明、查找和类型等中间请求，发射和链接属于计划接入的部分。

当编译器请求 `Link(app)` 时，可以逐层请求它需要的结果。

已经完成的直接复用，尚未完成的按需计算。

这就是整个架构的基础。

---

## 2. RequestManager 在编译器中的位置

目前的实际实现位于 [requests.jiang](../../src/compiler/ir/requests.jiang)，共约 1000 行。

它由 [IR Context](../../src/compiler/ir/schema.jiang#L795) 持有。

```jiang
public requests.RequestManager shared! =
    requests.RequestManager();
```

整体架构可以简化为：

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
        ├── entries          请求状态与结果
        ├── inputs           正向依赖
        ├── users            反向依赖
        ├── waits            活跃等待关系
        ├── parents          父子尝试关系
        └── slots            协程订阅记录
```

同一个 Context 内的各个方言和编译任务共享一个 RequestManager。

它本身不需要理解函数、泛型、类型检查、LLVM 或 `.o` 的具体含义。

它关心的是：

- 谁需要这个结果？
- 谁正在计算？
- 这个结果依赖什么？
- 这些依赖还有效吗？
- 结果变化后，哪些计算受到影响？

## 3. Request 是如何表示的

这一点是当前架构中比较重要的设计。

RequestManager 没有定义一个包含所有编译任务的巨大枚举。它直接使用 IR 的 `Attribute` 作为请求键和结果表示。

概念上可以写成：

```text
#jiang.signature(@math.add)

#jiang.function_body(@math.add)

#jiang.layout(@Point)

#jiang.instance(@sort, Int)
```

未来也可以扩展成：

```text
#native.emit(@main.jiang, @arm64)

#native.link(@app, @arm64)
```

这些是示意性的属性表示。

同一 Context 会将结构相同的请求键驻留为同一个 Attribute。RequestManager 直接用句柄查表。
签名请求和正文请求的键不同，即使它们引用同一个声明，也能分别记录依赖和验证结果。

## 4. 每个请求是如何执行的

核心逻辑在 [Registry.claim](../../src/compiler/ir/requests.jiang#L245)。

```mermaid
flowchart TD
    A["请求一个结果"] --> B{"查询请求表"}
    B -->|"已有有效结果"| C["直接返回 ready"]
    B -->|"尚未计算"| D["认领 produce"]
    B -->|"其他任务正在计算"| E{"是否形成等待环"}
    E -->|"是"| F["返回 cycle"]
    E -->|"否"| G["订阅并挂起协程"]
    D --> H["锁外执行计算"]
    H --> I["记录实际读取的依赖"]
    I --> J{"提交时依赖仍有效？"}
    J -->|"是"| K["发布结果"]
    J -->|"否"| L["拒绝发布"]
    K --> M["唤醒等待者"]
    M --> N["复核版本并返回"]
    G --> N
```

当前代码中定义了六种请求响应：

```jiang
public enum Claim {
    produce(Attempt attempt),
    missing,
    busy,
    ready(Attribute value),
    failed,
    cycle,
}
```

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

这是增量编译最核心的部分。

假设编译器正在检查：

```jiang
Int main() {
    return add(1, 2);
}
```

检查 `main` 时需要读取 `add` 的签名。

概念上的计算过程如下：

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

同时维护反向关系：

```text
users

Signature(add)
├── Body(main)
├── Body(foo)
└── Body(bar)
```

当前实现中确实存在这两张表，见 [Registry](../../src/compiler/ir/requests.jiang#L121)。

```jiang
map.WyHashMap<s.Attribute, list.ArrayList<Link>> inputs;
map.WyHashMap<s.Attribute, list.ArrayList<Link>> users;
```

这两张表共同构成跨轮次的依赖图。

### 为什么需要双向边？

| 操作 | 使用的关系 |
|---|---|
| 查询一个结果依赖什么 | `inputs` |
| 查询一个变化影响谁 | `users` |
| 验证旧结果能否复用 | `inputs` |
| 撤回失效结果 | `users` |
| 删除旧依赖关系 | 两者 |

目前 `Link` 还记录了对端数组中的下标，删除边时可以直接定位，避免扫描全部使用者。

### 能直接换成 Graph Body 的 use-def 吗？

对于一组已发布的请求，可以用操作表示请求，用 Attribute 保存键，让消费者引用生产者的结果。
沿操作数查定义就能得到 `inputs`，沿结果查使用者就能得到 `users`。两者是同一组依赖的两个方向。

在线编辑还需要处理**已经开始提交、结果尚不可读**的请求。以 `Body(main)` 读取 `Signature(add)` 为例。

1. 计算时先把读到的版本记在本次尝试里。
2. [准备提交](../../src/compiler/ir/requests.jiang#L213)时在锁内核对版本并登记依赖，随后可以在锁外写入共享数据。此时查询 `users[Signature(add)]` 已经能找到 `Body(main)`。
3. 如果这时修改了 `add` 的签名，[撤回](../../src/compiler/ir/requests.jiang#L343)必须能找到这个写入者，阻止旧结果发布，并等待它退出。只收录已发布结果的图会漏掉这一步。

**可行的替换方案**是让 RequestManager 在请求表锁内直接维护一个私有的 Graph Body。当前实现仍使用 `inputs/users`。如果改用 request IR，可以同时移除这两张边表。

| 运行时动作 | request IR 中的操作 |
|---|---|
| 定位请求 | 用原有的 `entries[key]` 查条目。条目只需增加一个私有操作槽号，第一次连边时分配 |
| 准备提交 | 核对本轮实际读取，令消费者的操作数指向各输入的结果。结果只表示依赖关系，可读性由条目状态决定 |
| 发布或失败 | 成功时开放读取，保留原边。失败时断开本次输入，按原协议回滚并唤醒等待者 |
| 撤回 | 先沿使用链求出受影响闭包，保存需要复核的旧读取，再统一断边。仍在写入的请求要等写入者退出 |
| 回收 | 条目移除且已无输入与用户时，将空槽交还给图。下次分配覆盖旧键，外部仍用管理器身份、请求键和生产轮次核对版本 |

[Body.erase](../../src/compiler/ir/body.jiang#L361) 会压紧整张表并更换 Body 身份。在线更新用原位改写和空槽复用，不能让操作、值或使用边的下标逃出临界区。这样可以避免增删请求时重排整张图，代价是需要为峰值节点数保留空间。

这种替换只涉及实际读取边。等待关系仍按生产轮次判环，计算中的临时读取仍由生产者私有。持久化只能导出已完成且可验证的记录，跳过提交中的请求和空槽，跨进程用稳定键和指纹恢复依赖。即使复用 JIR 编解码，也要另行定义如何保存和恢复请求的实际结果。

### 依赖记录是自动的吗？

目前采用显式记录的方式。

[RequestProduction](../../src/compiler/ir/requests.jiang#L939) 封装了一次请求计算。

| 方法 | 用途 |
|---|---|
| `read` | 读取已存在的结果并登记依赖 |
| `query` | 请求子计算并登记依赖 |
| `observe` | 登记已经取得的确切版本 |
| `include` | 合并其他任务读取的依赖 |
| `publish` | 验证依赖并发布结果 |
| `commit` | 协调共享数据写入与结果发布 |

直接调用 `RequestManager.read()` 只会读取结果，不会自动给当前任务添加依赖。

因此，生产者必须正确地通过 `RequestProduction` 或相应的读取记录接口登记实际输入。

这也是将来实现跨进程增量编译时需要重点审计的地方。

---

## 6. 修改源码后如何失效

假设有三个文件：

```text
main.jiang
math.jiang
config.jiang
```

其中：

```jiang
// math.jiang
public Int add(Int a, Int b) {
    return a + b;
}
```

```jiang
// main.jiang
Int main() {
    return math.add(1, 2);
}
```

理想情况下，包含未来后端请求的依赖图如下。

```mermaid
flowchart BT
    A["Syntax(add)"] --> B["Body(add)"]
    C["Signature(add)"] --> B
    C --> D["Body(main)"]
    E["Syntax(main)"] --> D
    B --> F["math.o"]
    D --> G["main.o"]
    H["config.o"] --> I["Link"]
    F --> I
    G --> I
```

### 情况一：只修改函数正文

```diff
- return a + b;
+ return a + b + 1;
```

如果声明和签名仍然有效，需要重新计算的路径就是：

```text
Syntax(add)
    ↓
Body(add)
    ↓
math.o
    ↓
Link
```

`Body(main)` 只依赖 `Signature(add)`，因此有机会直接复用。

### 情况二：修改函数签名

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

### 情况三：修改了实现，但计算结果相同

例如：

```diff
- const N = 4 + 4;
+ const N = 2 * 4;
```

依赖 `N` 的数组布局仍然可能完全一致。

当前 RequestManager 支持撤回间接依赖时保留旧结果及其输入，交给具体方言进行等价性复核。

如果方言证明新结果相同，就可以重新发布有效版本，避免重新计算昂贵的下游结果。

这里有一个重要细节：**RequestManager 负责传播失效，结果是否等价由具体计算规则判断。**

它不会自动理解两个 JIR 函数是否语义等价。

现有实现见 [begin_update](../../src/compiler/ir/requests.jiang#L343) 和 [update](../../src/compiler/ir/requests.jiang#L596)。

## 7. 为什么需要 Attempt 和 Observation

如果只考虑单线程编译，简单的缓存表就可以解决很多问题。

但 Jiang 还需要支持并发计算和编译过程中修改源码。

假设出现以下情况：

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

### Attempt：生产凭据

```jiang
public struct Attempt {
    Int manager;
    Attribute key;
    Int generation;
}
```

它表示某个请求的某一次具体计算。

```text
Attempt {
    manager    = 1
    key        = Body(main)
    generation = 37
}
```

只有仍然有效的认领者才能发布结果。

### Observation：读取凭据

```jiang
public struct Observation {
    Attempt source;
    Attribute value;
}
```

它记录读取了哪一个版本的结果。

```text
Body(main) 的读取记录

Signature(add)    generation = 15
Syntax(main)      generation = 21
Layout(Int)       generation = 8
```

提交时逐项验证：

```text
Signature(add)    15 → 16    ✗
Syntax(main)      21 → 21    ✓
Layout(Int)        8 → 8     ✓

拒绝本次提交
```

即使第 16 代的签名恰好与第 15 代相同，旧凭据也已经过期，需要重新复核。

这个机制与数据库中的乐观并发控制很相似。

## 8. 为什么还有另外一张等待图

RequestManager 实际上维护了两类不同用途的图。

### 依赖图

```text
Body(main) ──▶ Signature(add)
```

表示已经取得的计算结果依赖什么。

它用于增量编译和失效传播，可以跨多轮编辑保留。

### 等待图

```text
Task A ──▶ Task B ──▶ Task C
```

表示正在运行的任务等待谁。

假设此时 Task C 又请求 Task A 的结果：

```text
Task A ──▶ Task B
  ▲           │
  │           ▼
  └──────── Task C
```

就会发生循环等待。

RequestManager 在建立等待关系之前检测环，发现问题后返回 `.cycle`，由上层决定如何处理。

等待关系会随着任务完成、取消或放弃而删除。

这也意味着递归函数不一定产生循环等待。只要函数签名先准备好，两个函数正文可以相互读取对方的签名。

## 9. RequestManager 如何保证并发性能

当前实现的请求表由一个互斥锁保护：

```jiang
Mutex<Registry>^ registry
```

但它只在维护请求状态时加锁。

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

因此不同请求可以并行计算。

不过全局请求表锁仍然可能成为高并发下的性能瓶颈，尤其是大量细粒度查询同时发生时，需要通过性能数据确认。

另外，RequestManager 并不负责决定开多少线程、如何分配 CPU 或如何安排工作批次。

这些由执行域、协程调度器和具体任务组织逻辑负责。

---

## 10. 如何扩展到跨进程增量编译

这就是接下来我们要解决的核心问题。

目前 RequestManager 的请求表只存在于内存中。

```text
第一次启动 jiangc
    ├── 创建 Context
    ├── 创建 RequestManager
    ├── 建立依赖图
    ├── 完成编译
    └── 进程退出，依赖图消失

第二次启动 jiangc
    └── 重新建立依赖图
```

现有 `.o` 缓存虽然保留了机器码，但缺少前端计算结果及其依赖证明，因此仍需要完成大量前端工作和 LLVM 生成。

未来可以持久化以下内容。

| RequestManager 数据 | 是否持久化 |
|---|---|
| 请求的稳定身份 | 是 |
| 已完成的结果指纹 | 是 |
| 已完成的结果或存储引用 | 按需 |
| 实际读取的依赖 | 是 |
| 每个输入的事实指纹 | 是 |
| 正向依赖 `inputs` | 是 |
| 反向依赖 `users` | 可以从正向依赖重建 |
| `Attempt` | 否 |
| `generation` | 否 |
| 等待关系 | 否 |
| 订阅协程 | 否 |
| 生产者函数指针 | 否 |

第二次启动时，通过稳定身份恢复请求，验证依赖，给仍然有效的结果分配当前会话的新版本。

## 11. 最终我建议的统一架构

```text
                       Driver
                          │
                     Build Request
                          │
              ┌───────────▼───────────┐
              │    RequestManager     │
              │                       │
              │  请求去重、依赖追踪    │
              │  版本验证、失效传播    │
              │  订阅等待、循环检测    │
              └───────────┬───────────┘
                          │
       ┌──────────┬───────┴───────┬──────────┐
       ▼          ▼               ▼          ▼
    Frontend    Semantic        Backend     Link
       │          │               │          │
     Parse     Signature         Emit      Package
     Import    Body               │          │
     Resolve   Layout             │          │
               Instance           │          │
       │          │               │          │
       └──────────┴───────┬───────┴──────────┘
                          ▼
                  Persistent Cache
                  ├── 请求与依赖记录
                  ├── 声明接口
                  ├── 可选 JIR 正文
                  └── Artifact
```

其中各层职责明确：

| 组件 | 职责 |
|---|---|
| RequestManager | 请求生命周期、依赖、并发和失效 |
| IR Context | 类型、属性、符号及操作身份 |
| Jiang 语义层 | 定义请求含义、执行计算、判断结果等价性 |
| PassManager | 执行 IR 转换和分析 |
| Backend | 划分编译单元、生成产物 |
| Persistent Cache | 跨进程存储与恢复 |
| Driver | 选择构建目标并发起请求 |

**我认为我们不需要再设计一套独立的增量编译依赖图。**

现有 RequestManager 已经具备了相当完整的基础机制。接下来真正需要补充的是三个能力：

1. **稳定身份**，让不同进程认出同一个请求。
2. **持久化与恢复**，让已验证的计算结果能够跨进程复用。
3. **后端接入**，让 CompilationUnit、Artifact 和 Link 参与同一套请求依赖管理。

这样，增量编译就成为整个编译器请求系统自然具备的能力。

---

## 附录　Attribute 驻留在哪里？

**Attribute 驻留在 IR Context 持有的 Interner 中。** 同一个 Context 内的所有 Body、Operation、方言和 RequestManager 共享这张驻留表。

### 1. 存储结构

[Interner](../../src/compiler/ir/schema.jiang#L846) 分别管理类型表和属性表。
[Attribute](../../src/compiler/ir/schema.jiang#L88) 是两个机器字的句柄。

| 字段 | 内容 |
| --- | --- |
| `category` | 静态包装器的 TypeID 原值，或动态类别的描述地址 |
| `storage` | 指向本表已发布的 [Instance](../../src/compiler/ir/schema.jiang#L558) |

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
entries[signature] = ready(result)
inputs[body]       = [signature]
users[signature]   = [body]
```

[请求表和依赖边](../../src/compiler/ir/requests.jiang#L115)直接保存 Attribute 句柄。
撤回和遍历依赖时无需从整数反查属性。认领和发布仍要独立核对管理器身份和版本。

### 4. 生命周期与并发

当前实现有几个值得注意的特点：

- **Context 级别共享**。不同编译会话拥有独立的驻留表。
- **不可变**。Attribute 驻留后，其名称和参数不会被修改。
- **写入加锁，已发布记录可无锁读取**。Type 和 Attribute 各自拥有独立的驻留锁。
- **分页分配**。实例表扩容时，已经发布的记录不会移动。
- **随 Context 统一释放**。目前没有单个 Attribute 的回收机制。

最后一点对长期运行的 LSP 尤其值得关注。即使 RequestManager 撤回了某个请求，该请求使用过的 Attribute 仍然驻留在 Context 中。持续编辑可能导致驻留表逐渐增长。

这也是为什么将来做跨进程持久化时，应该只保存有效结果实际引用的 Attribute 及其递归依赖，避免直接保存整个 Context 的驻留表。
