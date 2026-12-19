# IR Framework 与跨语言方言复用

**方言划分语义职责，层次说明已经验证了什么。** 同一函数可以混用多种方言，
同一方言也可以跨层保留。以下是目标架构，[实现进度与限制](ir-implementation.md)单独记录。

## 编译器全景

[框架架构](#框架架构)说明职责归属，[方言体系](#方言体系)说明 IR 如何转换，
[并发执行](#并发执行)说明任务如何协作。三张图描述同一目标。
[当前实现对照](ir-implementation.md#当前架构核对)记录已接入的路径和剩余差距。

### 框架架构

```text
Driver
├── Parser → jiang.syntax
└── IR Framework
    ├── Context
    │   ├── DialectRegistry
    │   ├── SymbolInterner
    │   ├── TypeInterner
    │   └── AttributeInterner
    ├── IR Storage
    │   ├── Operations / Regions / Blocks
    │   ├── Values / Uses
    │   ├── Declaration Graph
    │   └── Function Bodies
    ├── AnalysisManager
    │   ├── SymbolTableCollection
    │   ├── Type Matching Index
    │   └── Derived Analyses
    ├── RequestManager
    │   ├── Dependency Graph
    │   ├── In-flight Requests
    │   ├── Result Publication
    │   └── Invalidation
    └── PassManager
        ├── Async Passes
        ├── Dialect Conversion
        └── Verification
```

树形层次表示职责分组。各 IR 单元或任务可分别持有对应的存储和分析结果。

### 方言体系

```mermaid
flowchart TD
    P["Jiang Parser"] --> S["jiang.syntax"] --> F["jiang.sema"]
    F --> M["参数化定义<br/>core.generic · jiang.place · jiang.ownership<br/>与公共操作混用"]
    F -->|非泛型定义验证| D["已检查的具体定义"]
    X["自定义语言前端"] -->|按需复用| M
    X --> C["公共方言<br/>core.func · core.cf · core.arith<br/>core.aggregate · core.mem"]
    M -->|泛型优化、按需单态化和验证| D
    D --> C
    C --> E["编译期求值"]
    E -.->|常量或诊断| F
    C --> L["llvm"] --> O["LLVM IR"] --> B["目标文件或可执行文件"]
```

PassManager 组织转换。图中按已验证的语义划分层次，同一函数可混用多个方言。
编译期求值只下降被请求的依赖，结果返回请求方。虚线举例说明 Jiang 前端如何取得常量。
自定义语言可直接使用公共操作，按需选择泛型、位置和所有权规则。

### 并发执行

```mermaid
flowchart TD
    D["Driver · 配置执行域和资源"] --> P["PassManager · 调度异步 Pass"]
    P --> A["函数 A<br/>局部 IR、分析、待提交结果"]
    P --> B["函数 B<br/>局部 IR、分析、待提交结果"]
    P --> C["函数 C<br/>局部 IR、分析、待提交结果"]
    A <--> R["RequestManager<br/>认领、订阅、提交、唤醒"]
    B <--> R
    C <--> R
    R -->|协调发布| I["IR Storage · 已发布的声明、签名和契约"]
    I -->|按版本派生| M["AnalysisManager · 可重建索引和分析"]
    T["Context · 共享身份与驻留"] --> I
    I -.->|共享只读| A
    I -.->|共享只读| B
    I -.->|共享只读| C
```

各函数独占可变 IR、局部分析和待提交结果，可直接读取已发布事实。缺少依赖时，任务订阅请求并挂起。
生产者在锁外计算，提交时短暂同步，解锁后唤醒等待者。Pass 沿用调用方的执行域。
声明图和请求表分别用短锁。协调域持有的函数集合通过 `Isolated<T>` 原地访问。域切换由存储入口封装，Pass 无需指定域。
详见[执行域与共享状态](incremental.md#执行域与共享状态)和[存储架构](storage.md)。

## 框架与语言的职责

[IR Framework](../../src/compiler/ir/ir.jiang) 提供通用设施。语言包通过方言定义语义，Driver 选择编译目标。

| 组件 | 职责 |
| --- | --- |
| `ir.Context` | 管理会话内的身份、方言与操作注册，提供符号身份分配、类型和属性驻留 |
| Dialect | 定义操作、类型、属性、验证规则及接口 |
| Operation | 表达声明、作用域、待解问题和已确定的语义事实 |
| AnalysisManager | 按 IR 单元缓存可重算的分析结果，跟踪依赖并在改写后使受影响的结果失效 |
| PassManager | 按根操作组织和执行异步 Pass，检查输入、输出及 IR 结构 |
| RequestManager | 合并相同请求，跟踪跨任务依赖，协调结果发布、唤醒与增量失效 |
| Driver | 管理编译会话、输入、目标选择、执行资源与产物 |

Driver 只选择编译目标、组装流程和交付产物。PassManager 在每个 IR 单元上运行并验证有序的 Pass。
当一个 Pass 需要另一个单元的签名、布局或常量时，由方言发起请求，RequestManager 合并计算并唤醒等待者。
Driver 无需检查方言的等待状态或重新调用失败的 Pass。

方言无需向 `Context` 注册通用的 `DialectState`。同一方言可以表达多个检查状态。

### IR 结构

沿用 [MLIR 的核心模型](https://mlir.llvm.org/docs/LangRef/)，包含关系与数据流分开表达。

- **Operation** 表达一次计算、声明或控制流，可以拥有多个 **Region**。
- **Region** 包含有序的 **Block**。所属操作决定区域采用控制流图还是图语义。
- **Block** 定义块参数并容纳有序的操作。Region 和 Block 均独立于 Operation。
- **Value** 是操作结果或块参数定义的 SSA 值。**Symbol** 用于跨作用域引用声明。
- **Type** 描述值的类型，**Attribute** 携带静态信息，**Location** 记录来源。

具名类型可先由声明符号确定身份，再一次性发布定义。间接引用只需类型身份，按值布局需要完整定义。

### 符号与作用域

沿用 [MLIR 的符号表模型](https://mlir.llvm.org/docs/SymbolsAndSymbolTables/)。
带 `SymbolTable` Trait 的操作形成符号作用域，直接包含的符号操作提供定义。
例如模块定义 `@math`，内部函数定义 `@add`，其他操作用 `SymbolRefAttr` 路径 `@math::@add` 引用它。
查找从最近的符号表开始，逐段进入嵌套符号表。Jiang 的可见性、转发和重载关系由 `jiang.sema` 的绑定操作表达。
名称可见时即可参与候选选择，签名按需解析。

`SymbolTableCollection` 按作用域操作缓存可从 IR 重建的索引，用修订号判断是否失效。
只改函数体时可以复用模块的名称索引。移动或改名时更新受影响的作用域，并重新验证相关引用。

方言也可以为操作声明块内唯一的结构化键，例如协议要求与实现方的符号对。
`AnalysisManager` 从操作派生索引。此类键只用于查询事实，不进入名称解析。
`SymbolInterner` 只驻留会话内身份。Jiang 从当前声明图查找定义，再根据绑定操作检查可见性。
同一 Context 内重建索引时，未变定义沿用原有符号身份。
方言可用不可变属性区分生成身份，生成符号不参与源码名称查找。

### 方言分工

| 方言 | 负责的语义 |
| --- | --- |
| `jiang.syntax` | 源码中的声明、未解析路径和位置，不依赖解析器节点或语义结果 |
| `jiang.sema` | 前端名称解析、类型推导、约束、重载选择和编译期求值请求 |
| `jiang.place` | 存储位置的身份与投影，包括字段、下标和解引用 |
| `jiang.ownership` | 初始化、复制、移动、借用来源、生命周期契约与析构 |
| `core.generic` | 形参、实参绑定、实例键和布局查询 |
| `core.func`、`core.cf` | 函数、调用、返回与控制流 |
| `core.arith`、`core.aggregate`、`core.mem` | 数值、聚合值和内存访问 |
| `llvm` | 可导出为 LLVM IR 的目标操作 |

同一方言的操作定义、分析和转换可以分模块实现。生命周期契约由所有权方言提供共享表示，
`jiang.sema` 按源码推导契约，`jiang.ownership` 根据契约检查调用。只有需要独立表达和验证的语义才引入新方言。

## 按需语义分析与下降

Pass 从选定操作出发分析或改写 IR。Trait 声明操作的静态性质，Interface 提供可查询的行为。
例如借用检查沿控制流追踪位置投影、借用和调用契约。未知访问效果必须先补充规则或下降为已知操作。

| 层次 | 可以依赖的结果 |
| --- | --- |
| 高层查询 | 声明有稳定的符号身份。缺少依赖时保留查询和源码位置，依赖就绪后继续解析 |
| 已检查的中层定义 | 名称和重载已确定，调用绑定到声明或 Trait 要求。在形参约束下完成类型、初始化和所有权检查，显式保留依赖实参的条件 |
| 具体实例 | 补全具体调用目标、布局和常量。所有会影响代码生成的条件均已验证，清理路径完整 |
| 公共与目标 IR | 目标可解释剩余的操作、类型和属性。消去位置和借用前，须保留必要的访问权限、清理和来源信息 |

例如 `jiang.sema.member` 可先解析为 `jiang.sema.member_set`，等实参类型就绪再选择重载。
请求函数签名时，`jiang.sema.declaration` 在依赖就绪后原地改写为 `jiang.sema.declared`。
重复请求通过符号定位同一操作，读取签名即可，无需检查函数体。完整检查仍覆盖不可达定义。

### 并发与增量

- 所有 Pass 统一提供不绑定执行域的 `async` 入口。局部改写与验证保持同步。需要等待外部结果时，
  依赖发布后从挂起处继续。方言定义请求的语义，框架负责共享计算结果。
- 调度器选择执行域，协调任务也可参与转换。工作任务独占正在改写的 IR 单元，
  共享可变数据只存一份，不维护并发读写快照。默认用短锁，要求固定执行域的状态由 `Isolated<T>` 托管。
  锁内不挂起，借用不得逃出临界区。第三方方言遵循相同规则。
- 改写后，按实际变化的语义事实确定哪些分析需要重算。只改函数体且公开契约未变时，只读取签名的调用方可复用原结果。
  读取了函数体的编译期求值则需要重新验证。

详见[增量编译与并发调度](incremental.md)，包括作用域更新、跨版本校验和协程执行。

### 已检查的中层 IR

`jiang.sema` 在前端保留候选和推导过程。解析完成后，函数体直接引用已选定的声明，
保留形参、约束和控制流。后续转换直接改写这份由多种方言组成的 IR。

仍保留形参的定义称为**参数化 IR**。在声明约束下通过验证、显式保留待绑定条件的定义称为**已检查的参数化 IR**。
它与具体实例共用一套 IR 结构。例如 `empty<T>` 中，`core.mem` 表达空指针，
`core.generic` 表达尚未绑定的元素类型 `T`。绑定为 `Int` 后，空指针操作仍属于 `core.mem`。
自定义语言可以直接生成含 `core.generic` 的 IR，使用自己的类型规则和调用约定，无需经过 `jiang.sema`。

以 `Pair<T>` 的 `left` 字段为例，`jiang.place` 保留从根位置到字段的路径及符号类型 `T`，
字段偏移可以稍后确定。两次投影产生不同的 SSA 值，仍可能指向同一位置。
`jiang.ownership` 按约束判断字段能否复制或移动，并记录借用来源和退出时的清理责任。
跨包调用只依赖签名中的公开契约。实现必须证明写回和返回的借用来源符合契约。

### 泛型与按需下降

解析器直接生成 `jiang.syntax`，正常编译无需构建完整 AST。泛型定义完成语义转换后，实例化只依赖已检查的 IR。
待确定的语义由方言显式表示，中层和后端不得回读 AST 重建函数体。

声明、有序实参和选定的 Trait 实现共同确定语义实例。实例化（Elaboration）按需复用已检查定义，
统一替换各方言中的类型和属性，再由相应方言验证受影响的操作。依赖尚未解决时保留请求，
只有具体实例通过验证后才发布。

- 仅查询 `T` 的布局时，验证布局并替换结果，无需为 `T` 构造存储或析构路径。
- 若 `T` 携带借用或需要析构，须重新核对来源、移动与清理。影响控制流时重新验证受影响的 IR 区域。

共享代码须证明调用效果、有效替换和清理行为一致，保留诊断位置与可观察的函数身份。详见[借用与存储寿命](ownership.md)。

### 编译期求值

`const` 与 `comptime` 请求一个值。求值和运行期发射遵守相同的实例化与所有权规则。
例如 `comptime { add(20, 22) }` 先确定调用目标，再把调用与整数加法降为
`core.func.call` 和 `core.arith.addi`。求值 Pass 将结果 `42` 写回请求处。

## 跨语言复用

语言包显式依赖公开方言。方言身份由包和方言名共同决定，依赖别名只影响本地引用。
宿主按包依赖注册方言、转换规则和可选的 Pass。注册只提供能力，Driver 按目标选择执行流程。
方言的注册和查找属于 Context。PassManager 接收已组装的 Pass 或转换目标，按根操作执行。
一个 Pass 可以处理多个方言的操作，同一方言也可以参与多个 Pass。方言无需自行启动下一步转换。

转换 Pass 可以组合多个包提供的规则。例如[几何包](../../test/compiler/ir/framework/geometry)
将 `geom.length_sq` 转成 `vec.dot2`，[向量包](../../test/compiler/ir/framework/vector)提供点积展开规则。
[转换目标](../../test/compiler/ir/framework/run/conversion.jiang)允许点积时保留它，仅允许标量算术时继续展开为乘加。
对于保持结构的一对一转换，目标可以允许具体签名沿用操作原型的规则。具体签名的显式规则优先。
跨语言传递借用时必须保留访问效果和来源契约。

自定义语言可以直接生成公共操作，也可以复用 Jiang 的语义规则。能降到已有求值规则支持的操作时，
无需自定义求值逻辑。目标无法接受剩余操作时，应在原始位置报告缺失的转换。
