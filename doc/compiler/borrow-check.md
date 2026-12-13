# Borrow Check 设计

borrow check 在 JIL 和 layout 之后运行。它消费 JIL 控制流、`TypeCheckStore` 类型事实和
`LayoutStore` 中的 concrete layout，不重新推导类型，不重新计算布局。

借用检查按函数及其依赖推进，不要求先生成整个程序的 JIL；本次检查所需的语义与布局事实必须完整。
最终检查补齐其余可达代码，并复用先前结果；代码或依赖事实变化后不能继续沿用旧的检查结论。

无环 CFG 按拓扑顺序检查，合流点先收齐所有前驱状态，处理后即可释放其输入状态。
含环 CFG 使用固定点迭代，保留后续迭代需要的输入状态；两种调度共用相同的转移与合流规则。

编译期表达式不能继承所在运行期函数的参数或局部变量值。编译期执行中的局部变量必须在该次
执行中完成初始化，其借用、移动和析构遵守与普通代码一致的安全规则。

Jiang 的 borrow check 处理所有权、move/use-after-move、引用逃逸、析构安全边界，以及
`T&!` 的唯一可变借用。共享引用可以共存；只要某个 `T&!` 仍会被使用，指向重叠 place 的
共享借用、另一个可变借用和对来源 place 的直接访问都会报错。借用活跃区间按 CFG 上的
后续使用计算，因此最后一次使用结束后，来源 place 可以恢复访问。

唯一借用只约束语言引用，不负责证明并发代码整体没有 data race。跨 domain 的可变引用另由
domain borrow 规则检查；同步共享状态仍应使用 mutex、atomic 等显式机制。
裸指针的创建、转换和显式释放由 sema 的 unsafe effect gate 检查；borrow check 不再重复做
unsafe/capability gate。`T*` / `T*!` 不参与 shared/mutable alias 冲突证明；borrow check 只在
裸指针操作影响 owner、lifetime 或 drop safety 时介入。

## 输入

- JIL locals、places、moves、borrows、assignments 和 CFG。
- `TypeCheckStore` 中的 expression/local/member 类型事实。
- `LayoutStore` 中的 copy/drop/layout 相关 concrete type 信息。
- source map，用于把诊断定位回源码。

## 职责

- 检查 move 后使用。
- 检查 owner 被 move/drop/free 后，依赖它的引用不能继续使用。
- 检查局部引用不能逃出来源 owner 的有效范围。
- 检查引用存入字段、返回值、闭包捕获等逃逸位置时满足 lifetime 约束。
- 检查 `T&!` 与仍活跃的共享/可变借用之间不存在重叠 place 冲突。
- 检查 `T&!` 存活期间不能直接读写其来源 place。
- 检查 `T&!` / `T[]&!` 的普通按值传播执行 move；调用参数位置可以建立临时 reborrow。
- 检查同一调用中多个 `T&!` 实参不能指向重叠 place。
- 检查可变 receiver 或可变引用参数的要求已经由函数签名中的 `T&!` 表达。
- 检查需要析构的值在所有 CFG 路径上至多析构一次。
- 为 drop 插入和后续 backend 提供约束结果。

borrow check 通过后，JIL provenance analysis 会复用已经合法的引用语义，按 CFG fixed point
追踪 parameter、当前栈、global、heap、coroutine frame 和 unknown 来源。这个 analysis 不替代
borrow check：前者汇总优化可消费的来源与 escape facts，后者仍负责证明源码所有权和借用合法。
projection 与 aggregate 当前使用 whole-local 保守摘要；未知调用、间接调用、外部存储和
coroutine capture 都按可能逃逸处理。

LLVM 参数属性也不直接等同于 borrow check 结论。唯一引用语义只用于独立证明 `noalias`；
`readonly` 还必须证明没有通过参数写入或传给未知效果调用；不捕获事实来自参数级 escape
analysis；`dereferenceable` 还要求安全引用指向有 concrete layout 的 sized pointee。
任何一项条件未知时只省略对应属性，不影响其他属性。

普通函数没有显式 `@life` 且返回 Shape 非空时，先应用 reference receiver 特例：
readonly `self` / `Self&! self` 的 Shape 非空时默认使用完整 receiver root。没有该特例时，
只有恰好一个用户可见参数 root 的 Shape 非空且与返回 Shape 兼容，才默认使用该完整 root。
`Self self` 按值 receiver 只参与普通唯一 root 规则，不享受 receiver 优先级。零个、两个或更多
非空 root，以及唯一 root 与返回 Shape 不兼容时，都必须显式声明；零 root 使用 `@life()`
确认返回值不携带参数 borrow。默认契约只由公开签名决定，不读取函数体。任意显式
`@life(...)` 都完全替换默认返回契约。`Fn` / `RawFn` 自身默认使用空返回契约；高阶接口允许
callback 返回参数 borrow 时，必须通过 callable 的 result/参数契约名显式声明来源关系。

binding/place 的基本可写性由 type check 阶段检查：`T name!` 表示该存储位置可写，但不改变
`TypeId`。字段、tuple 元素、enum payload 和数组元素的写能力沿 place 传播；共享引用 `T&`
不会授予写能力。borrow check 再处理需要 CFG 与 lifetime 信息的唯一借用冲突。

构造器与普通函数共用显式 `T&!` 形参的判定。构造调用的第一个操作数是待初始化的目标，
后续操作数按显式形参排序。独占访问直接取自已求值的操作数，检查具名实参时也只求值一次。
初始化接收者的权限只用于写入该对象，其他参数仍受签名和活跃借用约束。

## 数据结构

当前实现使用以下核心结构：

```text
MovePath
  place: jil.Place
  parent: MovePathId?
  children: MovePathId[]

Loan
  kind: shared_reference | mutable_reference | raw_pointer
  source: MovePathId
  target: MovePathId
  domain_type: DefId?

ActiveLoanFact
  target: MovePathId
  loan_id: LoanId

BorrowCheckStore
  ok
  loans

TypeCheckStore
  LifetimeShapeStore
  LifetimeShapeId[TypeId]
  LifetimeContract[FunctionType]
```

`MovePath` 按 JIL place tree 建模。`x`、`x.field`、`x.field.inner` 是同一棵 move path tree
里的不同节点。移动父 path 会使子 path 不可用；重新赋值父 path 会重新初始化整棵子树。

moved/live dataflow 以 `MovePathId` 为下标存入 bitset。父 path 的清理通过 move-path child table
遍历真实子树，不扫描整个函数的全部 path，也不为每个候选 path 重走祖先链。consumed Task 与 active
loan 仍是稀疏事实列表；StorageDead 清理先探测是否存在匹配事实，无匹配时不重建列表。这样顺序创建
大量 scoped Task 时，清理成本与当前 local 的子树和实际事实数量相关，而不是与全函数 MovePath 数量
相乘。

`Loan` 表示某个 JIL location 产生的引用或指针视图。当前实现区分普通 shared reference、从
`T&!` 降级得到的 frozen shared reborrow、mutable reference 和 raw pointer view，并同时记录来源与
承载该 view 的目标 place。普通 shared view 不禁止 owner 更新 source；frozen shared reborrow 允许
继续只读使用原 `T&!`，但在 reborrow 最后一次使用前禁止经原唯一 capability 写入。引用 loan 既用于
lifetime/逃逸检查，也用于 shared/mutable 冲突检查；raw pointer view 不参与别名排他性判断。

重借用还记录直接父位置。例如 `child = share(parent)` 把可变切片转为共享视图。
借用的最终来源可能是局部数组，`parent[i]` 的投影却从切片变量开始。写入检查既比较最终来源，
又沿父位置追溯解引用与索引。复制共享视图后，副本继续保留这条关系。父引用来自函数形参时，
即使函数内尚无它的借用记录，也要保存父位置。后续使用由 CFG 决定，最后一次使用结束后可恢复写入。

嵌套块没有尾表达式时，`StorageDead` 使用块的源码范围。这样局部存储结束导致的引用逃逸
可定位到该词法块，异步调用返回的字段借用也遵守同一规则。

当聚合中的共享引用字段被复制到另一个同类型的引用槽时，副本沿用所指对象的生命周期。
持有副本不会独占原引用槽。直接借用字段槽、借用普通值字段和从可变引用重借用仍要检查冲突。
裸指针转成聚合引用后，追溯到同一指针可能丢失字段信息。仅当两个实参来自同一有类型的局部视图，
且投影能证明互不重叠时，才允许它们同时作为独占实参。

`LifetimeShape` 是按具体 `TypeId` 缓存并 intern 的派生属性，描述值可公开携带的 lifetime slot
结构。当前节点包括 empty、slot、reference、product、repeated element、tagged alternative、
symbolic 和 recursive。查询状态显式区分 computing/complete；递归 nominal 在 computing 回边上
使用 interned recursive 节点，不重新扫描字段。generic 和 associated type 未解析时保留
symbolic 节点。
需要旧式 empty/non-empty/unknown 结论的消费者统一从 shape 派生，不维护第二套递归类型扫描。
具体值是否实际携带 borrow 仍由 Loan 和 path dataflow 决定。

`reference(value)` 保留外层 borrow slot 和完整 pointee shape；`T&` 与 `T&!` 的 shape 相同。
raw pointer 不提供 slot，owner pointer 保留 pointee shape。tuple/struct 使用 product，
array/slice value 使用 repeated element，optional/error union/payload enum 使用有序
alternative。slice handle 由自身 slot 与 repeated element 组成；Task 使用 pending empty/completed
result alternative。RawFn 为空 shape，Fn 的 slot 表示 capture environment lifetime。

闭包构造在 borrow check 输入中保留 typed environment 与 capture operands，不预先擦成 `Void*`。
构造 `Fn` / `Fn^` 时，全部 capture loans 绑定到 callable 根 slot；后续 move、参数、optional、
tuple、array 和 struct 传播都复用普通值的 active-loan dataflow。stack/heap 只决定 backend 的
环境存储位置，不改变 borrow 合法性；栈环境 place 还会参与 coroutine frame rewrite。

`LifetimeContract` 是 intern 后的 path-to-path flow：root 是函数参数或返回值，源码中的
public region、tuple 元素和 callable 位置名称会解析为稳定 projection。内部 projection
可以使用字段 `DefId` 或 tuple/callable 位置，但这些内部索引不作为 `[0]` 用户语法暴露。
`LifetimeShape` 描述类型结构，contract path 保存解析后的稳定投影；不再保存只能描述整个
返回值的 `result_sources`。

## 分析流程

```text
build move paths from JIL places
  -> compute copy/drop category from TypeCheckStore + LayoutStore
  -> forward dataflow: maybe-uninitialized / maybe-moved
  -> forward dataflow: active loans
  -> query future uses to shorten loan activity after the last use
  -> validate returns, stores, calls and drops
  -> emit BorrowCheckStore
```

JIL basic block 是 borrow check 的 CFG 单元。每条 statement/terminator 内部的位置用
`jil.Location { block, statement_or_terminator_index }` 表达。

## Layout 的作用

layout 不决定 borrow 语义，但它会影响以下分类：

- 类型是否零大小。
- 类型是否有 concrete runtime drop category。
- Copyable/Movable 事实由 sema 提供；layout 不自行推导复制或移动语义。
- packed/alignment 规则是否限制对字段取引用。

borrow check 通过 sema drop query 判断所有权/drop 语义，通过 `LayoutStore` 查询 field offset
或 ABI layout；不能从 JIL 自己推导 ABI layout。

## Drop 插入

drop elaboration 不在 type check 或 layout 中完成，也不由 backend 临时推导。长期顺序固定为：

```text
JIL lowering
  -> borrow check 验证已有 drop/隐式 drop 候选是否合法
  -> drop elaboration 改写 JIL，插入具体 drop/deinit CFG
  -> backend
```

第一轮 borrow check 只处理语义合法性：一个需要 drop 的 place 在所有 CFG 路径上至多
drop 一次，并且 drop 时不会使仍然活跃的 loan 悬垂。它不展开自定义 `deinit` body，
也不生成字段析构 CFG。

drop elaboration 先读取 sema drop query。是否需要 runtime drop 由 ownership、字段与自定义 `deinit`
决定，不由 Movable 标记替代；`!Movable` 值仍在固定 place 的生命周期末尾正常析构。
`T*` / `T*!` 派生 place 是 raw memory，不做隐式 drop。确认需要 drop 后，再读取 layout
的 drop category 决定具体展开方式：

- `no_drop`：不插入 drop。
- `trivial_drop` / `recursive_drop`：插入字段/owner pointer 的自动 drop 路径。
- `custom_drop`：先调用 nominal type 的 `deinit`，再按语言规则插入自动递归字段析构。

`custom_drop` 的事实来自 Semantic Model owner 上的 `custom_deinit_def`。resolve 只记录该 fact；
layout 根据 fact 返回 `custom_drop`；真正调用哪个 deinit body 由 drop elaboration 在 JIL 层展开。

## 诊断

诊断必须通过 source map 回到 Semantic Model/source 位置：

- move 发生的位置。
- use-after-move 的使用位置。
- 引用来源 owner 的定义/最后有效位置。
- 引用逃逸的位置。

JIL 不保存 AST id；需要源码定位时通过 lowering 写入的 `SourceMap` 查询。

## 边界

- borrow check 不回读 AST。
- borrow check 不重新做 name resolution。
- borrow check 不重新 type check。
- borrow check 不自己计算 field offset 或 ABI layout。
- borrow check 的诊断通过 Semantic Model/source map 定位，不要求 JIL 保存 AST id。

## 待设计

- 更精确的 region/lifetime 推导，以及复杂循环和聚合 reborrow 的诊断质量。
- packed/alignment 对 borrow 的限制。
- 与 `@life(...)` attribute 的集成。
- 闭包捕获和 async/generator 状态机中跨挂起点借用的完整规则。
