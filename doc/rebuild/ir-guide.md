# 从一行 Jiang 到 LLVM IR

Jiang 0.7 编译器入门 · 十八课

本文用 `jiang` 表示主体方言。教学示例省略了部分信息。
如果你在旧版转储里看到 `jiang.syntax` 和 `jiang.sema`，可以对照 [JIR 设计与现状](jir.md)。

## 目录

- [第一课：编译器在做什么？](#lesson-01)
- [第二课：Operation，万物皆操作](#lesson-02)
- [第三课：Dialect（方言）](#lesson-03)
- [第四课：Pass 和 Rewrite](#lesson-04)
  - [补充答疑一：Rewriter、mul 和 add 由谁提供？](#qa-1)
  - [补充答疑二：Builder 和 Rewrite 有什么区别？](#qa-2)
- [第五课：Value、SSA 和 Use-Def Chain](#lesson-05)
  - [补充答疑三：用 SSA 做所有权检查方便吗？](#qa-3)
- [第六课：Block、Region 和 Block Argument](#lesson-06)
- [第七课：为什么 Jiang 需要独立的 Body？](#lesson-07)
- [第八课：Request 和统一请求调度器](#lesson-08)
- [第九课：Request Key、依赖追踪、版本和失效](#lesson-09)
- [第十课：Jiang 的多层 IR 设计](#lesson-10)
- [第十一课：编译期求值（comptime）](#lesson-11)
- [第十二课：泛型（Generic）和实例化（Specialization）](#lesson-12)
- [第十三课　Trait 和方法分派（Dispatch）](#lesson-13)
- [第十四课　闭包（Closure）](#lesson-14)
- [第十五课　生命周期（Lifetime）和 `@life` 契约](#lesson-15)
- [第十六课　`@region` 和结构体里的生命周期](#lesson-16)
- [第十七课　析构（Drop）和清理路径](#lesson-17)
- [第十八课　`defer` 和自动析构的执行顺序](#lesson-18)

---

<a id="lesson-01"></a>

我们从最基础的地方开始，每次只讲一个核心概念。先不涉及 MLIR 的专业术语，逐渐深入。

## 第一课：编译器在做什么？

假设我们写了一段 Jiang 代码：

```jiang
Int add(Int a, Int b) {
    return a + b;
}
```

编译器最终需要把它变成 CPU 能执行的机器指令。

但这中间有很多问题需要解决：

- `Int` 是什么类型？
- `a` 和 `b` 分别指向哪个变量？
- `+` 是整数加法，还是用户自定义的运算符？
- 返回值类型是否正确？
- 如何生成对应平台的机器指令？

Jiang 0.7 的理想设计是将这个过程分成多个层次，逐步解决这些问题。

```text
Jiang 源代码
    ↓ 解析
初始 JIR
    ↓ 名称解析、类型推导
已求解的 JIR
    ↓ 所有权检查、泛型实例化
已检查的 JIR
    ↓ 消除高级语言特性
公共 IR
    ↓ 面向目标平台转换
LLVM IR
    ↓
机器码
```

### 什么是 IR？

IR（Intermediate Representation），中文叫**中间表示**。

可以把它理解为编译器内部使用的语言。

例如上面的加法，在不同阶段可能表示为下面的形式，以下均为示意。

**初始 JIR**

```text
return
    add
        name("a")
        name("b")
```

此时已知道要返回一个加法表达式。名字指向谁、该用哪种加法，还可以稍后确定。

**已求解的 JIR**

```text
return
    integer_add
        parameter(0, Int)
        parameter(1, Int)
```

此时已经知道变量的身份、类型和加法的含义。

**公共 IR**

```text
%2 = arith.add %0, %1 : i64
func.return %2
```

此时已经可以脱离 Jiang 的语言语法来理解这段计算。

---

### Jiang 为什么需要多层 IR？

因为不同阶段关心的问题不同。

| 层次 | 关心的问题 |
|---|---|
| 初始 JIR | 已知哪些声明和表达式，还有哪些名字需要查找 |
| 已求解的 JIR | 用户写的是什么意思 |
| 已检查的 JIR | 程序是否合法、安全 |
| 公共 IR | 具体执行什么计算 |
| LLVM IR | 如何在目标机器上实现计算 |

初始、已求解和已检查描述同一份 [JIR](jir.md) 中信息的完整程度。不同函数可以同时处在不同进度。

**每一层都保留当前需要的信息，在适当的时机消除已经不需要的高级概念。**

这就是 MLIR 中 ML（Multi-Level，多层）的核心思想，也是 Jiang 0.7 重构的出发点。

下一课我们讲一个更有意思的问题：**既然每层 IR 都不一样，难道我们需要为每一层分别设计一套数据结构吗？**

这就会引出 MLIR 最核心的概念——Operation（操作）。

---

<a id="lesson-02"></a>

## 第二课：Operation，万物皆操作

继续使用上一课的例子：

```jiang
Int add(Int a, Int b) {
    return a + b;
}
```

传统的编译器可能会为不同阶段定义不同的数据结构。

```text
语法阶段
    FunctionDecl
    BinaryExpr
    ReturnStmt

语义阶段
    TypedFunction
    ResolvedBinaryExpr
    TypedReturnStmt

底层阶段
    Function
    AddInstruction
    ReturnInstruction
```

每个阶段都有自己的类型、遍历方式、打印方式和修改方式。

MLIR 提出了一个非常有意思的设计：

**所有这些东西，都可以用一种通用的数据结构表达，叫作 Operation（操作）。**

---

### 1. 什么是 Operation？

我们先设计一个简化版的数据结构，用 Jiang 伪代码表示：

```jiang
struct Operation {
    Name name;              // 操作名称
    Value[] inputs;         // 输入值
    Type[] results;         // 输出类型
    Attribute[] attrs;      // 附加属性
    Region[] regions;       // 内部区域
    Location location;     // 源码位置
}
```

暂时不用关心每个字段的具体实现。

我们看看它能表示什么。

#### 整数常量

```jiang
42
```

可以表示为：

```text
Operation
    name:    arith.constant
    inputs:  []
    results: [i64]
    attrs:   [value = 42]
```

#### 整数加法

```jiang
a + b
```

可以表示为：

```text
Operation
    name:    arith.add
    inputs:  [a, b]
    results: [i64]
    attrs:   []
```

#### 返回语句

```jiang
return x;
```

可以表示为：

```text
Operation
    name:    func.return
    inputs:  [x]
    results: []
    attrs:   []
```

它们使用完全相同的数据结构，只是名称和内容不同。

---

### 2. 函数本身也是 Operation

这是非常关键的一点。

函数、文件、模块、循环、条件语句，都可以是 Operation。

对于函数：

```text
Operation
    name:    func.func
    attrs:   [name = "add", signature = ...]
    regions:
        └── 函数体
            ├── arith.add
            └── func.return
```

对于文件：

```text
Operation
    name: jiang.file
    regions:
        ├── jiang.func
        ├── jiang.func
        └── jiang.record
```

Operation 可以通过 Region 容纳其他 Operation。

这样可以表示一个文件里的包含关系。跨文件引用通过声明身份连接。

```text
文件 Operation
├── 结构体 Operation
│   ├── 字段 Operation
│   └── 方法 Operation
└── 函数 Operation
    ├── 条件判断 Operation
    │   ├── 条件成立时的操作
    │   └── 条件不成立时的操作
    └── 返回 Operation
```

这里暂时省略了 Region 和 Block 的具体层次，后面会单独讲。

---

### 3. 不同层 IR 如何共用它？

还是看 `a + b`。

随着编译过程推进，它可以依次转换为不同的 Operation。

```text
初始 JIR
jiang.binary
    operator = "+"
    ↓ 确定为整数加法
公共层
core.arith.add
    type = i64
    ↓
目标层
llvm.add
    type = i64
```

这些操作名称是教学示意。

**整个过程中，Operation 的基础结构始终相同。**

变化的是操作的含义、输入、输出和属性。

这意味着很多基础能力只需要实现一次：

- 创建和销毁操作
- 遍历 IR
- 打印 IR
- 克隆 IR
- 替换操作
- 检查结构是否合法
- 维护值的使用关系

所有层次都可以复用。

---

### 4. Jiang 0.7 中的实际设计

Jiang 还会进一步考虑存储效率。

实际实现中，Operation 更接近一个轻量句柄：

```jiang
struct Operation {
    Int owner;
    Int index;
}
```

具体数据集中保存在 `Body` 中。

```text
Body
├── Operations
├── Values
├── Regions
├── Blocks
└── 其他内部存储
```

通过 Body 查询操作的信息：

```jiang
body.name(op)
body.attrs(op)
body.input(op, 0)
body.result(op)
body.location(op)
```

这样可以减少大量小对象分配，也便于独立管理一个函数的全部 IR 数据。

---

### 5. 一个很自然的问题

既然所有 Operation 的数据结构都一样，那么：

- 谁规定 `arith.add` 必须有两个输入？
- 谁规定两个输入的类型必须相同？
- 谁规定 `func.return` 可以出现在哪里？
- 谁知道某个操作代表整数加法还是字符串拼接？
- 用户自己定义的新操作，编译器怎么认识？

这些问题就引出了 MLIR 的另一个核心概念。

**Dialect（方言）负责赋予 Operation 具体的语义。**

下一课我们就讲方言，以及为什么 Jiang 有了方言之后，甚至可以支持用户自己定义一门语言。

---

<a id="lesson-03"></a>

## 第三课：Dialect（方言）

上一课我们知道，所有 IR 都可以用 Operation 表达。

但如果我给你一个操作：

```text
%2 = geometry.distance %0, %1
```

你可能猜得到它在计算两个点之间的距离。

编译器怎么知道呢？

- `geometry.distance` 是什么？
- 输入应该是两个点吗？
- 输出是什么类型？
- 如何计算距离？
- 如何生成机器码？

这些规则就由 Dialect 定义。

---

### 1. 什么是方言？

可以把方言理解为**编译器内部的一门小语言**。

每个方言都可以定义自己的操作、类型、属性和语义规则。

例如 Jiang 理想中的方言体系：

| 方言 | 负责的内容 |
|---|---|
| `jiang` | 声明、表达式、类型、引用与约束 |
| `jiang.place` | 存储位置与字段访问 |
| `jiang.ownership` | 所有权、移动、借用 |
| `core.generic` | 泛型参数、实例化 |
| `core.func` | 函数、调用、返回 |
| `core.arith` | 算术运算 |
| `core.cf` | 控制流 |
| `core.mem` | 内存访问 |
| `llvm` | LLVM 操作 |

每个方言都使用上一课讲的通用 Operation 数据结构。

---

### 2. 方言如何赋予 Operation 语义？

假设我们要定义一个整数加法操作。

使用教学伪代码：

```jiang
_ arith = ctx.dialect<Arith>();

_ add = arith.define_operation(
    name = "add",
    inputs = [i64, i64],
    results = [i64],
    effects = .pure
);
```

这里规定了：

- 操作名称是 `core.arith.add`。
- 接受两个 `i64`。
- 产生一个 `i64`。
- 没有副作用。

于是下面的操作合法：

```text
%2 = core.arith.add %0, %1 : i64
```

下面的操作就不合法：

```text
%2 = core.arith.add %0
```

因为少了一个参数。

框架可以根据注册信息自动验证这些基本规则。

对于更加复杂的规则，方言还可以提供自己的验证函数。

```jiang
Bool verify_add(Operation op) {
    return op.input_type(0) == op.input_type(1);
}
```

例如矩阵乘法还需要检查矩阵的维度是否匹配，这种规则就适合由对应方言自己验证。

当然，定义输入输出还不足以让编译器真正执行加法。方言还需要提供相应的分析、求值或转换规则。

---

### 3. 用户如何定义自己的方言？

假设我是一个 Jiang 用户，想开发一个几何计算库。

我希望编译器能够理解「二维向量」和「向量点积」。

可以定义一个自己的方言：

```text
geometry
├── 类型
│   └── vec2
└── 操作
    ├── create
    ├── add
    ├── dot
    └── length_squared
```

使用教学伪代码：

```jiang
_ geometry = ctx.dialect<Geometry>();

_ vec2 = geometry.define_type("vec2");

_ dot = geometry.define_operation(
    name = "dot",
    inputs = [vec2, vec2],
    results = [f64],
    effects = .pure
);
```

这样就可以构造自己的 IR：

```text
%a = geometry.create 1.0, 2.0
%b = geometry.create 3.0, 4.0
%c = geometry.dot %a, %b
```

点积的数学定义是：

```text
a.x * b.x + a.y * b.y
```

因此用户可以再提供一条转换规则，把 `geometry.dot` 展开为已有的算术操作。

```text
%0 = core.arith.mul %ax, %bx
%1 = core.arith.mul %ay, %by
%2 = core.arith.add %0, %1
```

之后就可以复用编译器已有的优化和代码生成能力。

用户无需自己实现 LLVM 后端。

#### Jiang 0.7 里实际怎么写？

上面的几何 API 是教学伪代码。现在有两个入口，取决于谁负责加载方言。

| 场景 | 入口 | 可运行示例 |
|---|---|---|
| 给编译器提供方言包 | 在 `.lang` 包根文件中用 `@entry(dialect)` 和 `std.ir.Registry` 声明操作和替换规则 | [纯方言包](../../test/rebuild/fixtures/dialect_only/root.jiang) · [宿主加载及转换](../../test/compiler/jiang/ir/framework/run/dialect_libraries.jiang) |
| 在宿主内直接使用 IR 框架 | 依赖 `src/compiler/ir`，用 `Context` 创建类型、属性和操作，也可定义专用存储 | [流方言](../../test/compiler/ir/framework/stream.jiang) · [建图、验证和转换](../../test/compiler/ir/framework/run/dialect.jiang) |

例如在方言包的 `package.jiang` 中声明 `#package { type = .lang; root = "root.jiang"; }`，
然后在 `root.jiang` 中注册一个延时操作。

```jiang
import std;

@entry(dialect)
struct Signal: std.ir.Dialect {
    @life()
    public UInt8[]& name() { "signal" }

    public Void register(std.ir.Registry& registry) {
        registry.unary("delay", "stream", "ticks", 1);
        registry.replace("small", "delay", "register_bank");
    }
}
```

`delay` 接收并返回同一种流，整数属性 `ticks` 至少为 1。选择 `small` 规则时，
目标方言需要提供 `register_bank`。纯方言包由宿主显式激活。若还需要 `#signal` 语法，
应另行定义 `@entry(syntax)`。详见[宿主注册与转换](language-extensions.md#宿主注册与转换)。

直接使用 IR 框架时，可以用 `ctx.dialect<Signal>()` 取得宿主方言身份，用 `ctx.intern_type` 和
`ctx.attribute` 驻留数据，用 `ctx.define` 注册操作及验证器。下面的类型和存储接口属于这个入口。

#### 如何识别方言里的类型和属性？

在同一个 `Context` 里，`Int[2]` 和 `Int[3]` 都是数组，长度不同就会得到两个实例。用当前的
[数组实现](../../src/compiler/dialect/core/aggregate/aggregate.jiang)可以分别回答三个问题。

| 问题 | 写法 | 判断依据 |
|---|---|---|
| 属于数组类别吗？ | `ctx.is_type<aggregate.ArrayType>(t)` | 包装器的宿主类型身份 |
| 能读出合法数组吗？ | `aggregate.ArrayType.decode(ctx, t)` | 类别匹配，元素、长度和可选哨兵都合法 |
| 是同一个驻留实例吗？ | `a == b` | 指向同一份驻留存储 |

[`Type`](../../src/compiler/ir/schema.jiang#L65) 和 [`Attribute`](../../src/compiler/ir/schema.jiang#L88)
各占两个机器字。第一个字是类别，静态包装器使用 `T$.type_id()` 的原值，动态类别使用本表的类别描述地址。
第二个字指向已发布的实例。调用 `t.kind()` 或 `attr.kind()` 可直接读取类别，无需访问驻留表。
读取参数和专用字段时由所属 `Context` 核对存储范围并提供借用。

散列表可以直接用句柄作键。需要组合整数键时，`local_key()` 仅在本次会话中有效。
它不能用作连续下标、排序依据或持久化身份。跨进程恢复时，应在新上下文重新驻留。

方言可以让包装器实现 `ir.TypeWrapper`，提供所属方言和显示名，用 `ctx.intern_type<T>(args)` 构造实例。
属性对应 `ir.AttributeWrapper`、`ctx.attribute<T>(args)` 和 `ir.AttributeKind.of<T>()`。类型和属性的类别不能混用。
两者都可以继续使用 `Parameter[]`。只查询类别不会登记方言或创建实例。

通过 `ctx.intern_type(dialect, name, args)` 动态声明的类别由方言和名称共同确定。
即使名字也叫 `array` 或 `ptr`，它也有独立的身份。构造核心方言的类型时，使用方言提供的
`aggregate.tuple`、`mem.Pointer.type_of`、`generic.type_parameter` 等入口。

前向声明使用 `ctx.declare_type<T>(args)`。两个具名记录可以属于同一类别，且拥有完全一样的参数，
每次声明仍会分配独立的身份，以便分别发布递归定义。
`ctx.with_parameters(t, args)` 只换外层参数，保留静态或动态类别和原声明身份。
例如，堆分配操作从方言提供的位置类型构造存放拥有者的位置类型，无需知道该方言的具体包装器。
要递归替换嵌套类型及其定义，使用下文的 `Substitution`。

#### 自定义方言需要编写多少存储代码？

| 需求 | 方言提供的内容 |
|---|---|
| 按名称和参数驻留 | 直接传入方言、名称和参数切片 |
| 按宿主类型判断类别 | 包装器给出方言和名称，仍可使用通用参数存储 |
| 直接读取结构体字段 | 包装器实现 `ir.InternedStorage`，提供构造和逐项读取，返回对应的 `InternedStorageOps` |

以[初值请求键](../../src/compiler/jiang/sema/resolution/type_bindings.jiang)为例，键里只有一个符号。
查询时借用调用者的参数切片，命中即可复用已有实例。未命中才调用 `from_key`，把符号存进
`InitializerKey`。取回时用 `ctx.dyn_cast<InitializerKey>(key)`，成功后直接读 `symbol`。

[指针和切片](../../src/compiler/dialect/core/mem/mem.jiang)也使用专用存储。
`dyn_cast` 先比较句柄的类别，匹配后再读取存储。键的形状有误时仍保留原参数供诊断，转换返回空值。
需要读取其他实例的检查放在驻留锁之外，例如切片的哨兵校验由方言的解码入口完成。

#### 哪些结果能用类型句柄作缓存键？

同一类型在不同分析路径或目标上可能得到不同结果。可以让保存结果的对象限定复用范围。

| 使用方 | 可以复用 | 需要单独处理 |
|---|---|---|
| [借用检查](../../src/compiler/jiang/ownership/loans.jiang) | 一次函数分析中，从根类型开始、计入泛型形参的完整借用位置数 | 递归路径中截断的回边、排除形参的查询、模板局部推导的数组长度 |
| [LLVM 发射](../../src/compiler/backend/emit.jiang) | 同一目标输出中已完整写出的类型文本 | 目标布局、指针宽度、每个文件的符号和声明 |

例如，同一个递归记录在两个并列字段中各出现一次，两份借用位置都要计算。
同一个切片在 32 位目标上写作 `{ ptr, i32 }`，在 64 位目标上写作 `{ ptr, i64 }`。
不同目标各自创建输出对象，类型文本不跨目标共享。

#### 如何遍历和替换嵌套参数？

对类型或属性调用 `ctx.parameters(item)` 可以借用参数视图。它支持 `length`、`get(i)` 和顺序遍历。
通用存储直接读取对应下标，专用存储调用方言的 `parameter(i)`，每次只返回一个字段。
只有显式调用 `ctx.arguments(item)` 才需要连续切片，专用存储会在首次请求时生成并复用它。

例如，给定嵌套了类型 `t` 的属性 `attr`，可以把所有引用 `t` 的位置换成 `word`，再读取结果。

```jiang
ir.Replacement[1] replacements = [.type_ref(t, word)];
_ mapping! = ir.Substitution(replacements[..]);
_ updated = mapping.apply(ctx, attr);
_ fields = ctx.parameters(updated);
assert(fields.length == ctx.parameters(attr).length);
```

遍历只访问直接参数。`Substitution` 递归处理嵌套类型和属性，遇到第一个变化才构造新的参数序列。
未变的实例沿用原句柄，显式绑定的目标不会被同一轮规则再次替换。
处理递归记录时，先登记新的声明实例，再替换定义中的回边。

默认按参数序列计算哈希并逐项比较。方言可以覆盖 `key_hash` 和 `matches_key`。
长度参与身份，相等的键必须有相同的哈希，读取出的参数重新驻留应得到原实例。
哈希冲突只会增加比较次数。[自定义属性测试](../../test/compiler/ir/framework/run/interning.jiang)展示了所有键共用同一哈希的情况。

`is_type` 和 `is_attribute` 只判断类别。`dyn_cast` 检查实际存储，返回字段的副本。
如果 `from_key` 拒绝参数形状，框架保留原参数供诊断，转换返回 `null`。
需要上下文的语义检查由方言负责，例如数组还需要检查哨兵是否适用于元素类型。

**生命周期和并发**　专用存储要求 `Copyable` 和 `Sendable`，不能借用临时查找键。
驻留和生成兼容切片时持有驻留锁，回调不能重入驻留表。直接遍历时多个读者可在锁外调用
`parameter(i)`，它只能读取已发布的字段。实例初始化完成后才发布，参数视图和切片都借用所属上下文。
名义定义单独发布。实例编号只在所属 `Context` 内有意义，跨上下文使用前要重新驻留。
销毁上下文会释放存储并使旧句柄失效。静态类别使用 `T$.type_id()`，有效期限于当前加载的映像。
持久化数据不能依赖这些本地身份。

---

### 4. 不同方言可以混合存在

这是 MLIR 非常重要的设计。

同一个函数中可以同时存在多个方言：

```text
core.func.func @calculate {
    %a = geometry.create 1.0, 2.0
    %b = geometry.create 3.0, 4.0
    %c = geometry.dot %a, %b
    %d = core.arith.mul %c, 2.0

    core.func.return %d
}
```

这里同时使用了三个方言：

- `core.func`
- `geometry`
- `core.arith`

编译器可以只转换其中的 `geometry` 操作，其他操作保留不动。

所以，**IR 的层次和方言是两个独立的概念。**

一个方言可以跨越多个编译阶段，一个编译阶段也可以包含多个方言。

---

### 5. 这对 Jiang 意味着什么？

理想情况下，Jiang 自己也是建立在通用 IR 框架上的一组方言。

```text
       Jiang 语言          用户自定义语言
           │                    │
     Jiang 方言集合          用户方言集合
           │                    │
           └─────────┬──────────┘
                     ↓
                 公共方言
                     ↓
                 LLVM 方言
                     ↓
                   机器码
```

用户甚至可以复用 Jiang 的泛型、所有权检查、编译期求值等能力，设计自己的语言或者 DSL。

这也是 Jiang 0.7 希望实现通用 IR Framework 的重要原因。

---

现在我们已经认识了两个核心概念：

| 概念 | 职责 |
|---|---|
| Operation | 表达一件事情 |
| Dialect | 定义这件事情的含义和规则 |

那么，谁来实际执行 `geometry.dot` 到 `core.arith.mul` 和 `core.arith.add` 的转换？

这就是下一课的内容：**Pass（编译遍）与 Rewrite（重写规则）**。

---

<a id="lesson-04"></a>

## 第四课：Pass 和 Rewrite

上一课我们定义了一个几何方言 `geometry`。

现在有一段 IR：

```text
%a = geometry.create 1.0, 2.0
%b = geometry.create 3.0, 4.0
%c = geometry.dot %a, %b
```

我们希望把它转换成更基础的算术运算。

这就需要 Pass 和 Rewrite。

---

### 1. 什么是 Rewrite？

Rewrite（重写规则）描述**如何把一种 IR 形式替换为另一种 IR 形式**。

例如向量点积：

```text
geometry.dot(a, b)
```

可以展开为：

```text
a.x * b.x + a.y * b.y
```

写成教学伪代码：

```jiang
Bool rewrite_dot(Operation op, Rewriter rewriter) {
    if op.name != geometry.dot {
        return false;
    }

    _ a = op.input(0);
    _ b = op.input(1);

    _ x = rewriter.mul(a.x, b.x);
    _ y = rewriter.mul(a.y, b.y);
    _ result = rewriter.add(x, y);

    rewriter.replace(op, result);
    return true;
}
```

转换过程如下：

```text
转换前

    geometry.dot
       /     \
      a       b

转换后

       arith.add
       /       \
  arith.mul   arith.mul
    /   \       /   \
  a.x   b.x   a.y   b.y
```

重写器还负责维护操作之间的引用关系。

假设原来的 `%c` 被其他操作使用，替换后，这些操作会自动引用新的计算结果。

---

### 2. 什么是 Pass？

Pass 可以理解为**对一段 IR 执行一次特定任务**。

例如：

- 类型检查
- 所有权检查
- 常量折叠
- 删除无用代码
- 展开泛型实例
- 将几何方言转换为公共方言

这些都可以通过 Pass 完成。

假设我们定义一个几何方言的下降 Pass：

```jiang
struct LowerGeometryPass {
    Void run(Body&! body) {
        // 将几何操作转换为基础操作
    }
}
```

这个 Pass 可以使用很多条 Rewrite 规则。

```text
LowerGeometryPass
├── Rewrite geometry.create
├── Rewrite geometry.add
├── Rewrite geometry.dot
└── Rewrite geometry.length_squared
```

两者的职责可以这样理解：

| 概念 | 职责 |
|---|---|
| Pass | 这一次要完成什么任务 |
| Rewrite | 某种具体操作应该如何改写 |

一个 Pass 可以使用多条 Rewrite，一条 Rewrite 也可以被多个 Pass 复用。

---

### 3. 如何实现方言之间的转换？

这里还需要一个重要概念。

**ConversionTarget（转换目标）。**

它描述转换完成后，哪些操作允许存在，哪些操作必须消除。

例如：

```jiang
_ target = ConversionTarget();

target.legal(core.arith);
target.legal(core.func);
target.legal(core.aggregate);

target.illegal(geometry);

target.add_rule(rewrite_create);
target.add_rule(rewrite_add);
target.add_rule(rewrite_dot);
target.add_rule(rewrite_length_squared);
```

这段教学伪代码表达的意思是：

- 公共算术操作可以保留。
- 公共函数操作可以保留。
- 公共聚合操作可以保留。
- 所有几何操作都必须完成转换。

框架就可以自动执行以下过程：

```text
寻找不合法操作
       ↓
寻找匹配的 Rewrite
       ↓
执行重写
       ↓
检查新生成的操作
       ↓
继续转换，直到满足目标
```

如果某个必须消除的操作没有对应转换规则，编译器就可以在该操作的源码位置报告错误。

---

### 4. 最有意思的地方：不同方言可以逐级转换

假设有两个用户分别开发了两个方言。

用户 A 开发几何方言：

```text
geometry.length_squared
```

用户 B 开发向量方言：

```text
vector.dot
```

用户 A 可以这样定义自己的转换：

```text
geometry.length_squared(v)
          ↓
     vector.dot(v, v)
```

用户 B 则提供：

```text
vector.dot(a, b)
          ↓
  arith.mul + arith.add
```

最后由编译器提供：

```text
core.arith
    ↓
   llvm
```

组合起来就是：

```mermaid
flowchart TD
    A["geometry.length_squared"] -->|用户 A 的 Rewrite| B["vector.dot"]
    B -->|用户 B 的 Rewrite| C["core.arith.mul × 2"]
    C --> D["core.arith.add"]
    D -->|公共转换规则| E["LLVM IR"]
    E --> F["机器码"]
```

用户 A 不需要了解 LLVM，甚至不需要自己实现点积。

只要各个方言之间的转换规则能够衔接，就可以复用整个编译体系。

这也是 Jiang 当前 IR Framework 已经在测试的能力之一。

---

### 5. Rewrite 也可以用于优化

重写规则不一定要改变方言。

例如整数运算：

```text
%0 = arith.add %x, 0
```

可以直接替换成：

```text
%x
```

或者：

```text
%0 = arith.mul %x, 1
```

也可以替换成：

```text
%x
```

再例如常量折叠：

```text
%0 = arith.constant 20
%1 = arith.constant 22
%2 = arith.add %0, %1
```

优化后：

```text
%2 = arith.constant 42
```

这些都属于 Rewrite。

当然，重写规则必须保证对应操作的语义成立，包括副作用、溢出规则和浮点行为等。

---

### 6. 谁来安排这些 Pass？

由 **PassManager** 负责。

在 Jiang 的理想架构中，一条编译流水线可能包含：

```text
Parser → Parsed JIR
               ↓
PassManager
│
├── ResolvePass            名称解析
├── TypeCheckPass          类型检查
├── OwnershipPass          所有权检查
├── InstantiatePass        泛型实例化
├── LowerToCorePass        下降到公共方言
├── CanonicalizePass       规范化与简化
└── LowerToLLVMPass        下降到 LLVM 方言
```

这里只是概念示例。实际执行时，某些 Pass 可以按需启动、嵌套执行或等待其他任务。

---

### 目前我们已经认识的核心概念

| 概念 | 通俗理解 |
|---|---|
| Operation | 编译器内部的一条操作 |
| Dialect | 定义操作含义的一门小语言 |
| Rewrite | 一条具体的改写规则 |
| Pass | 一次分析或转换任务 |
| ConversionTarget | 转换完成后必须满足的条件 |
| PassManager | 组织和执行 Pass |

现在还有一个很重要的问题。

我们一直在写：

```text
%0 = arith.constant 20
%1 = arith.constant 22
%2 = arith.add %0, %1
```

这里的 `%0`、`%1`、`%2` 究竟是什么？为什么重写一个操作之后，其他地方的引用可以自动更新？

这就涉及下一课的内容：**Value、SSA 和 Use-Def Chain（使用与定义关系）**。

---

<a id="qa-1"></a>

## 补充答疑一：Rewriter、mul 和 add 由谁提供？

上一课的 `Rewriter` 是教学伪代码。实际上，这里需要区分两个职责。

- **IR 框架**提供通用的重写能力。
- **算术方言**提供 `mul`、`add` 等具体操作的定义。

我们直接看 Jiang 0.7 当前的真实实现。

### 1. 谁定义 mul 和 add？

由 `core.arith` 方言定义。

[arith.jiang:189–191](../../src/compiler/dialect/core/arith/arith.jiang#L189)

```jiang
addi = binary(ctx, d, "addi", t),
subi = binary(ctx, d, "subi", t),
muli = binary(ctx, d, "muli", t),
```

它们是注册好的 `OperationName`，相当于操作的身份标识。

通用 IR 框架并不知道加法和乘法的数学含义。

### 2. 谁提供重写能力？

由 IR 框架提供。

Jiang 当前使用的是 [RewritePattern](../../src/compiler/ir/pattern.jiang#L38)，它提供一个通用方法：

```jiang
public Void emit(
    Self&! self,
    OperationName name,
    Int[]& arguments
)
```

这个方法可以描述任意方言的操作。

因此框架不需要为每个方言分别实现 `mul()`、`add()`、`dot()` 等方法。

### 3. 用户方言怎么使用它？

下面就是 Jiang 仓库里真实的向量方言测试代码。

[vector.jiang:18–24](../../test/compiler/ir/framework/vector/vector.jiang#L18)

```jiang
public ir.RewritePattern scalarize(
    ir.OperationName dot,
    ir.OperationName mul,
    ir.OperationName add
) {
    ir.RewritePattern pattern! = ir.RewritePattern(dot);

    pattern.emit(mul, spec.first[..]);
    pattern.emit(mul, spec.second[..]);
    pattern.emit(add, spec.products[..]);

    return pattern;
}
```

其中 [spec.jiang](../../test/compiler/ir/framework/vector/spec.jiang#L7) 定义了：

```jiang
public const Int[2] first = [0, 2];
public const Int[2] second = [1, 3];
public const Int[2] products = [4, 5];
```

假设原始操作是：

```text
vec.dot2(x, y, u, v)
```

那么每个编号的含义如下：

| 编号 | 值 |
|---|---|
| 0 | x |
| 1 | y |
| 2 | u |
| 3 | v |
| 4 | x × u |
| 5 | y × v |
| 6 | 第 4 项 + 第 5 项 |

最终生成的计算就是：

```text
%4 = core.arith.muli %0, %2
%5 = core.arith.muli %1, %3
%6 = core.arith.addi %4, %5
```

### 4. 谁把它们组装起来？

同一个向量方言中还有这段真实代码：

```jiang
arith.IntegerOps ops =
    arith.IntegerOps.define(ctx, arithmetic, t);

target.add(scalarize(dot, ops.muli, ops.addi));
```

向量方言直接导入算术方言，取得它定义的操作，然后构造重写规则。

```text
IR Framework
    提供 RewritePattern.emit()
             ↑
             │ 使用
             │
向量方言 ──────────── 算术方言
    定义 dot           定义 muli、addi
    定义展开规则        提供操作身份
```

最后由 `ConversionTarget` 匹配规则，调用 [Body.rewrite](../../src/compiler/ir/body.jiang#L1203) 完成实际的 IR 改写。

---

所以，如果以后希望支持上一课那种更方便的写法：

```jiang
rewriter.mul(x, y)
rewriter.add(a, b)
```

也可以由算术方言提供这样的便捷方法，内部依然调用框架的通用操作构造接口。

**框架提供机制，方言提供语义，方言之间可以互相复用。** 这正是 Jiang 0.7 希望坚持的架构原则。

---

<a id="qa-2"></a>

## 补充答疑二：Builder 和 Rewrite 有什么区别？

基本理解对了，不过需要区分 **Builder（构造器）** 和 **Rewrite（重写规则）**。

假设有一个 `arith` 方言。

### 1. Builder：如何创建当前方言的操作

由 `arith` 方言提供一些便捷方法：

```jiang
arith.add(builder, a, b)
arith.mul(builder, a, b)
arith.constant(builder, 42)
```

它们负责创建 `arith` 方言的 Operation。

其他方言需要生成算术操作时，就可以复用这些方法。

### 2. Rewrite：如何将一种操作转换成另一种操作

例如 `geometry` 方言提供一条规则：

```jiang
rewrite_dot(op, builder) {
    _ x = arith.mul(builder, op.ax, op.bx);
    _ y = arith.mul(builder, op.ay, op.by);

    return arith.add(builder, x, y);
}
```

这条规则描述如何将 `geometry.dot` 转换成 `arith` 操作。

类似地，`arith` 方言也可以提供转换到 LLVM 的规则。

```text
geometry 方言
    ├── Builder：创建 geometry 操作
    └── Rewrite：geometry → arith

arith 方言
    ├── Builder：创建 arith 操作
    └── Rewrite：arith → llvm

llvm 方言
    └── Builder：创建 llvm 操作
```

以上是概念伪代码。

### 3. 转换规则应该属于谁？

原则上三种方式都可以存在：

| 归属 | 示例 |
|---|---|
| 源方言提供 | geometry 定义如何下降到 arith |
| 目标方言提供 | llvm 定义如何接收 arith |
| 独立转换模块提供 | geometry_to_arith 同时依赖两个方言 |

我更推荐 Jiang 支持第三种方式，同时允许前两种方式。

这样两个方言可以完全独立开发，由第三方提供它们之间的转换规则，两个方言自身都不需要修改。

**Builder 解决如何表达，Rewrite 解决如何转换。**

---

<a id="lesson-05"></a>

## 第五课：Value、SSA 和 Use-Def Chain

前面我们讲过，Operation 是 IR 的基本单位。

那么，一个 Operation 的计算结果，怎么传给另一个 Operation 呢？

### 1. Value 是什么？

假设有一段代码：

```jiang
Int a = x + y;
Int b = a * a;
return b;
```

转换成 IR，大致是：

```mlir
%0 = arith.addi %x, %y
%1 = arith.muli %0, %0
return %1
```

这里的 `%0`、`%1` 就是 **Value（值）**。

```text
   %x      %y
    │       │
    └───┬───┘
       addi       ← Operation
        │
        %0        ← Value
       ╱  ╲
      ╱    ╲
       muli       ← Operation
        │
        %1        ← Value
        │
      return
```

Operation 负责计算，Value 负责连接计算。

一个 Operation 可以产生零个、一个或多个 Value。

### 2. SSA 是什么？

SSA 全称 Static Single Assignment，静态单赋值。

它有一个非常重要的规则：

**每个 Value 只能被定义一次，但可以被使用任意多次。**

例如源代码中允许变量重新赋值：

```jiang
Int a! = 1;
a = a + 2;
a = a * 3;
```

转换为 SSA 后：

```mlir
%0 = constant 1
%1 = add %0, 2
%2 = mul %1, 3
```

每次计算都产生一个新的 Value。

这样编译器看到 `%1`，就能立刻确定它来自哪次计算，无需分析这个变量之前被修改过多少次。

### 3. Use-Def Chain 是什么？

回到刚才的例子：

```mlir
%0 = arith.addi %x, %y
%1 = arith.muli %0, %0
return %1
```

对于 `%0`，编译器维护两种关系。

- **Def（定义）**，谁产生了我？
- **Use（使用）**，谁正在使用我？

```text
Value %0
 ├── Definition
 │    └── addi 的第 0 个结果
 │
 └── Uses
      ├── muli 的第 0 个输入
      └── muli 的第 1 个输入
```

注意，虽然只有一个乘法操作使用 `%0`，但它使用了两次，所以有两个 Use。

每个 [Body](../../src/compiler/ir/body.jiang#L104) 独占一份 [UseDef](../../src/compiler/ir/use_def.jiang)。
Body 记录值的定义和每个操作的输入范围。UseDef 按值编号保存链头，负责维护使用边。两者共用局部下标。

```jiang
struct ValueData {
    Type value_type;
    Int producer;
    Int position;
}

struct UseDef {
    ArrayList<Int> heads;
    ArrayList<UseData> edges;
    Int unused;
}

struct UseData {
    Int user;
    Int value;
    Int next;
    Int previous;
}
```

从 `heads[value.index]` 可以找到这个值的第一条使用边。使用边组成双向链表，空链和链的两端用 `-1` 表示。
`producer` 非负时指向定义结果的操作，负数 `-1 - block` 表示块参数。
`position` 记录它是第几个结果或参数。

同一个操作的输入边连续存放，操作用 `OperandRange` 保存起点和数量。[use_at](../../src/compiler/ir/body.jiang#L754) 读取一条边时，
用边下标减去操作的输入起点，得到它是第几个操作数，再给操作和值补上所属 Body 的身份。
改变操作数数量时，UseDef 可能整理整张边表，Body 同步更新各操作的输入起点。
继续遍历前要调用 `first_use` 重新取得链头。

### 4. 重写后，引用怎么自动更新？

假设有一个优化规则，消除加零操作。

优化前：

```mlir
%0 = arith.addi %x, 0
%1 = arith.muli %0, %0
return %1
```

因为 `x + 0` 等于 `x`，我们可以直接执行：

```jiang
body.replace_uses(v0, x);
```

框架沿着 `%0` 的 Uses 链表，找到所有使用位置，逐个替换成 `%x`。

```diff
  %0 = arith.addi %x, 0
- %1 = arith.muli %0, %0
+ %1 = arith.muli %x, %x
  return %1
```

此时 `%0` 已经没有使用者了，可以安全删除这条无副作用的加法操作。

最终得到：

```mlir
%1 = arith.muli %x, %x
return %1
```

整个过程无需扫描全部 IR。

具体实现见 [Body.replace_uses](../../src/compiler/ir/body.jiang#L921)。

### 5. 还有一种更简单的重写方式

还记得上一课的点积吗？

```mlir
%r = vec.dot2 %x, %y, %u, %v
return %r
```

重写后：

```mlir
%a = arith.muli %x, %u
%b = arith.muli %y, %v
%r = arith.addi %a, %b
return %r
```

Jiang 当前的 `Body.rewrite()` 会插入两个乘法操作，并将原来的 `dot2` 操作原地修改为 `addi`。

**原来的 `%r` 保留了身份。**

因此，所有使用 `%r` 的地方完全不用修改。

这两种方式都很有用。

| 重写方式 | 引用如何处理 |
|---|---|
| 原地修改 Operation | 保留原 Value，引用不变 |
| 用其他 Value 替代结果 | 通过 `replace_uses` 更新所有引用 |

框架负责维护这些关系，Rewrite 规则负责决定什么转换在语义上成立。

---

### 6. 到这里，我们已经理解了 IR 的基本骨架

| 概念 | 职责 |
|---|---|
| Operation | 做什么计算 |
| Value | 计算产生的值 |
| Type | 值是什么类型 |
| SSA | 每个值只有一个定义 |
| Use-Def Chain | 维护值与操作之间的引用关系 |
| Dialect | 定义操作的语义 |
| Rewrite | 定义如何改写操作 |
| Pass | 组织和执行转换 |

不过，我们目前讲的都是直线执行的代码。

如果遇到 `if`、`for`、`while`，不同分支可能给同一个变量赋不同的值，这时候 SSA 怎么保证每个值只有一个定义？

下一课就可以讲 **Block、Region 和 Block Argument**，它们是理解控制流的关键。

---

<a id="qa-3"></a>

## 补充答疑三：用 SSA 做所有权检查方便吗？

是的，目前 Jiang 的 `jiang.ownership` 使用 SSA 形式的 IR。不过，**它同时引入了 Place（存储位置）的概念**，这正好解决了你担心的问题。

### 1. 为什么纯粹依靠 SSA 不方便？

假设有这样一段代码：

```jiang
String a! = create();

if condition {
    consume(a);
}

print(a);
```

假设 `consume` 会移动 `a`，且 `String` 不可复制。

那么 `print(a)` 就应该报错，因为 `a` 可能已经被移动。

如果只看 SSA：

```mlir
%0 = create()
if %condition {
    consume %0
}
print %0
```

从 SSA 的角度来看，完全合法。`%0` 只定义了一次，使用了两次。

但从所有权的角度来看，存在问题。

**SSA 保证定义唯一，所有权检查还需要判断每个执行位置上的值是否可用。**

### 2. Jiang 是怎么解决的？

Jiang 引入了两个方言。

| 方言 | 职责 |
|---|---|
| `jiang.place` | 表达变量的存储位置、字段、下标等 |
| `jiang.ownership` | 表达移动、复制、借用等操作 |

上面的代码可以表示为下面的简化 IR：

```mlir
%0 = create()
%a = place.local %0

if %condition {
    %1 = ownership.move %a
    consume %1
}

%2 = ownership.borrow %a
print %2
```

这里非常关键的一点是：

**`%a` 代表一个存储位置，这个位置里面的内容可以变化。**

```text
             %a
              │
              ▼
        ┌──────────┐
        │  String  │  已初始化
        └──────────┘
              │
             move
              ▼
        ┌──────────┐
        │   空     │  已移动
        └──────────┘
```

`%a` 本身始终满足 SSA，只定义一次。它所代表的位置却可以经历初始化、移动、重新赋值等变化。

### 3. 所有权检查怎么做？

编译器沿着控制流传播每个位置的状态。

```text
           a 已初始化
                │
             condition
             ╱       ╲
          true       false
           │           │
        move a         │
           │           │
        已移动       已初始化
           ╲           ╱
            ╲         ╱
             可能已移动
                 │
              print(a)
                 │
               报错
```

这叫做 **数据流分析（Dataflow Analysis）**。

Jiang 当前已经实现了这种机制。

- [initialization.jiang](../../src/compiler/jiang/ownership/initialization.jiang#L25) 记录未初始化、已移动、已写入状态。
- [initialization.jiang 第 310 行](../../src/compiler/jiang/ownership/initialization.jiang#L310) 合并不同控制流分支的状态。
- [liveness.jiang](../../src/compiler/jiang/ownership/liveness.jiang) 分析借用在哪些程序位置仍然活跃。
- [loans.jiang](../../src/compiler/jiang/ownership/loans.jiang) 检查借用冲突和引用来源。

### 4. 那 SSA 对所有权检查还有帮助吗？

有，而且很大。

例如：

```jiang
String a! = create();
String& b = a;

print(b);
consume(a);
```

借用 `b` 在 `print(b)` 之后就不再使用了。

通过 SSA 的 Use-Def Chain，编译器可以快速找到 `b` 的所有使用位置，再结合控制流分析确定借用何时结束，从而允许后面的移动。

### 5. 我的判断

我认为 Jiang 目前这个架构方向是合理的。

```text
SSA          → 追踪值的定义和使用
Place        → 追踪存储位置及其投影
Ownership    → 定义移动、复制、借用语义
Dataflow     → 分析不同执行路径上的状态
```

它们各自解决不同的问题。

如果强行把每一次所有权状态变化也编码成新的 SSA Value，遇到部分字段移动、重新赋值、分支合并、循环和别名时，IR 的构造就会复杂很多。

**我倾向于保留现在的设计，让 IR 使用 SSA，让所有权状态由分析算法维护。**

---

<a id="lesson-06"></a>

## 第六课：Block、Region 和 Block Argument

前面我们讲的 IR 都是顺序执行的。

```mlir
%0 = add %a, %b
%1 = mul %0, %c
return %1
```

但实际程序还有分支、循环、跳转。我们需要一些新的结构来表达它们。

### 1. Block 是什么？

Block（基本块）是一组顺序执行的 Operation。

一个基本块从入口开始执行，直到最后一个操作决定接下来去哪里。

```mlir
^entry:
    %0 = add %a, %b
    %1 = mul %0, %c
    return %1
```

这里的 `^entry` 就是一个 Block 的名字。

Block 最后一个操作叫作 **Terminator（终结操作）**，例如：

| 操作 | 含义 |
|---|---|
| `return` | 返回 |
| `br` | 无条件跳转 |
| `cond_br` | 条件跳转 |

### 2. if 怎么表示？

假设 Jiang 源代码如下：

```jiang
if a > b {
    print(a);
} else {
    print(b);
}

finish();
```

可以转换为下面的简化 IR：

```mlir
^entry:
    %cond = gt %a, %b
    cond_br %cond, ^then, ^else

^then:
    print %a
    br ^end

^else:
    print %b
    br ^end

^end:
    finish
    return
```

画出来就是：

```text
           ^entry
          a > b ?
          ╱     ╲
       true     false
        ╱         ╲
     ^then       ^else
    print(a)    print(b)
        ╲         ╱
         ╲       ╱
           ^end
          finish()
```

这些 Block 以及它们之间的跳转关系，就构成了 **CFG（Control Flow Graph，控制流图）**。

上一课讲的所有权数据流分析，就是沿着这张图进行的。

### 3. Region 是什么？

Region（区域）是用来容纳 Block 的结构。

在 MLIR 中，Operation 可以拥有 Region，Region 可以拥有多个 Block，Block 又可以拥有多个 Operation。

```text
Operation
 └── Region
      ├── Block
      │    ├── Operation
      │    └── Operation
      └── Block
           ├── Operation
           └── Operation
                └── Region
                     └── Block
                          └── Operation
```

这个结构可以递归嵌套。

例如一个函数：

```mlir
func @max(%a, %b) {
    ^entry:
        %cond = gt %a, %b
        cond_br %cond, ^then, ^else

    ^then:
        return %a

    ^else:
        return %b
}
```

它的结构就是：

```text
func @max                 Operation
 └── 函数体                Region
      ├── ^entry          Block
      │    ├── gt         Operation
      │    └── cond_br    Operation
      ├── ^then           Block
      │    └── return     Operation
      └── ^else           Block
           └── return     Operation
```

所以 `func` 自己也是一个 Operation，只是它还拥有一个 Region。

### 4. Block Argument 是什么？

现在遇到一个真正涉及 SSA 的问题。

```jiang
Int x!;

if condition {
    x = 10;
} else {
    x = 20;
}

print(x);
```

如果直接转换：

```mlir
^then:
    %x = constant 10
    br ^end

^else:
    %x = constant 20
    br ^end
```

`%x` 被定义了两次，违反了 SSA。

怎么办？

**让 Block 也可以像函数一样接收参数。**

```mlir
^entry:
    cond_br %condition, ^then, ^else

^then:
    %0 = constant 10
    br ^end(%0)

^else:
    %1 = constant 20
    br ^end(%1)

^end(%x: Int):
    print %x
    return
```

注意这里：

```mlir
^end(%x: Int):
```

`%x` 就是 **Block Argument（基本块参数）**。

```text
       ^then         ^else
       %0 = 10       %1 = 20
          │             │
          │ 传入 %0      │ 传入 %1
          ╲             ╱
           ╲           ╱
            ^end(%x)
                │
             print %x
```

无论从哪个分支进入，`%x` 都只有一个静态定义。

这就是 MLIR 解决 SSA 分支合并问题的方式，对应 LLVM IR 中的 Phi 节点。

### 5. while 怎么表示？

来看一个循环。

```jiang
Int i! = 0;

while i < 10 {
    print(i);
    i = i + 1;
}
```

转换成 SSA：

```mlir
^entry:
    %zero = constant 0
    br ^loop(%zero)

^loop(%i: Int):
    %cond = lt %i, 10
    cond_br %cond, ^body, ^end

^body:
    print %i
    %next = add %i, 1
    br ^loop(%next)

^end:
    return
```

画出来：

```text
          ^entry
             │
             │ 传入 0
             ▼
       ┌──► ^loop(%i)
       │       │
       │    i < 10 ?
       │     ╱     ╲
       │   true    false
       │    │        │
       │  ^body     ^end
       │    │        │
       │  print(i)  return
       │    │
       │  next = i + 1
       │    │
       └────┘
        传入 next
```

这里有一个很容易产生疑问的地方。

**每次循环 `%i` 的值都不同，为什么还符合 SSA？**

因为 SSA 中的第一个 S 是 Static（静态）。

`%i` 在 IR 中只有一个定义位置，也就是 `^loop` 的参数。运行时可以多次进入这个 Block，每次传入不同的值。

就像函数参数一样，每次调用函数也可以传入不同的值。

### 6. MLIR 还可以直接保留 if 和 while

前面讲的是将控制流展开为 Block 和跳转。

但 MLIR 的多层 IR 设计允许我们在高层直接保留结构化控制流。

例如：

```mlir
%x = scf.if %condition -> Int {
    %0 = constant 10
    scf.yield %0
} else {
    %1 = constant 20
    scf.yield %1
}
```

这里 `scf.if` 自己就是一个 Operation，拥有两个 Region。

```text
scf.if                    Operation
 ├── Then Region
 │    └── Block
 │         ├── constant 10
 │         └── scf.yield
 └── Else Region
      └── Block
           ├── constant 20
           └── scf.yield
```

之后再通过 Pass 转换成前面讲的 CFG。

```text
高级结构化控制流
    if / while / for
           │
           │ Lowering Pass
           ▼
基础控制流
    Block / br / cond_br
           │
           ▼
        LLVM IR
```

这也是多层 IR 的价值。不同阶段可以选择最方便分析和转换的表达形式。

---

### 7. 到这里，IR 的核心数据结构基本齐了

```text
Operation
 ├── Name           操作名称
 ├── Operands       输入 Value
 ├── Results        输出 Value
 ├── Attributes     静态属性
 ├── Regions        内部区域
 │    └── Blocks
 │         ├── Arguments
 │         └── Operations
 └── Successors     跳转目标
```

仅靠这些通用结构，就可以表达函数、变量、表达式、条件、循环，甚至用户自己定义的语言结构。

接下来就可以回到 Jiang 特有的一个架构问题了。

**既然 Operation 已经可以通过 Region 无限嵌套，为什么 Jiang 还要设计独立的 Body？为什么不把整个程序放在一棵巨大的 IR 树里？**

这和增量编译、并行编译、按需编译有直接关系。

---

<a id="lesson-07"></a>

## 第七课：为什么 Jiang 需要独立的 Body？

上一课我们已经知道，Operation、Region 和 Block 可以递归嵌套，理论上足以表达整个程序。

那么为什么还要引入 Body？

这里涉及两个不同的问题。

- **Region** 解决 IR 如何组织和嵌套。
- **Body** 解决 IR 由谁持有、存储、修改和释放。

### 1. 假设整个程序只有一个 Body

例如有三个函数：

```jiang
Int add(Int a, Int b) {
    return a + b;
}

Int mul(Int a, Int b) {
    return a * b;
}

Int main() {
    return add(1, 2);
}
```

我们完全可以把它表示成一棵 IR 树。

```text
Body
└── module
    └── Region
        └── Block
            ├── func @add
            │   └── Region
            ├── func @mul
            │   └── Region
            └── func @main
                └── Region
```

所有 Operation、Block、Value、Use 都存储在同一个 Body 里面。

简化后的数据结构大致如下：

```jiang
struct Body {
    ArrayList<OpData> ops;
    ArrayList<RegionData> regions;
    ArrayList<BlockData> blocks;
    ArrayList<ValueData> values;
    UseDef uses;
}
```

这种设计很简单，但随着程序规模增长，会遇到一些问题。

### 2. Jiang 的独立 Body 设计

Jiang 允许某些 Operation 成为独立 Body 的根。

```text
文件 Body
└── file
    └── Region
        └── Block
            ├── Body A
            │   └── func @add
            │       └── Region ...
            │
            ├── Body B
            │   └── func @mul
            │       └── Region ...
            │
            └── Body C
                └── func @main
                    └── Region ...
```

每个 Body 都有自己的存储空间。

```text
Body A            Body B            Body C
──────────        ──────────        ──────────
Operations        Operations        Operations
Regions           Regions           Regions
Blocks            Blocks            Blocks
Values            Values            Values
Uses              Uses              Uses
```

但从逻辑上看，它们依然组成一棵完整的 IR 树，可以统一遍历、打印和验证。

这就是 Jiang 当前采用的设计，见 [body.jiang](../../src/compiler/ir/body.jiang#L104)。

### 3. 它如何帮助并行编译？

假设现在有三个线程，同时对三个函数执行 Pass。

如果所有数据都存储在同一个 Body 中，三个线程可能同时向同一个 Operations 数组追加数据，需要额外的同步机制。

独立 Body 就简单多了。

```text
                调度器
            ╱      │      ╲
           ╱       │       ╲
       线程 1    线程 2    线程 3
          │        │        │
       Body A   Body B   Body C
          │        │        │
       类型检查  类型检查  类型检查
          │        │        │
       所有权    所有权    所有权
          │        │        │
        完成      完成      完成
```

每个任务独占自己的输出 Body，可以自由地增加、删除和重写 Operation。

共享的类型、符号、签名和请求表仍然需要相应的并发管理。

### 4. 它如何帮助增量编译？

假设我只修改了 `add` 函数。

```diff
Int add(Int a, Int b) {
-   return a + b;
+   return a + b + 1;
}
```

那么就可以单独替换它的 Body。

```text
修改前                 修改后

Body A  @add           Body A' @add  重新生成
Body B  @mul           Body B  @mul  复用
Body C  @main          Body C  @main  复用检查结果
```

这里还有一个关键问题。

`main` 明明调用了 `add`，为什么它的检查结果还能复用？

因为普通调用的类型检查通常只依赖 `add` 的签名。

```text
add 的签名
(Int, Int) -> Int
```

只要签名和相关契约没有变化，`main` 的原有类型检查结果就仍然可能有效。

当然，如果某个编译期求值实际执行了 `add`，或者优化阶段内联了 `add`，就需要重新处理相应的结果。

这就引出了一个非常重要的设计原则。

**增量编译的失效范围由实际读取的依赖决定。**

### 5. 它如何帮助按需编译？

假设一个项目有一万个函数，而 IDE 现在只想知道 `main` 中某个表达式的类型。

```jiang
Int main() {
    return add(1, 2);
}
```

理想情况下，编译器可以这样工作：

```text
请求检查 main
    │
    ├── 获取 main 的 Body
    │
    ├── 遇到 add(1, 2)
    │       │
    │       └── 请求 add 的签名
    │               │
    │               └── (Int, Int) -> Int
    │
    └── 完成检查
```

此时：

| 函数 | 签名 | 正文检查 |
|---|---|---|
| main | 已获取 | 已完成 |
| add | 已获取 | 暂不需要 |
| mul | 暂不需要 | 暂不需要 |

有了独立的 Body，编译器就可以按需检查和保留各个函数的 JIR。

如果目标是完整检查整个项目，调度器依然可以请求所有需要检查的函数。

### 6. 不同 Body 之间怎么互相引用？

这也是独立 Body 必须解决的问题。

**SSA Value 只能在所属 Body 内部使用**。即使两个 Context 都刚创建了第一份 Body，
它们的第一个参数也有不同的所属编号。传入其他正文的值时，
[`set_input`](../../src/compiler/ir/body.jiang#L908) 返回 `false`，原来的使用边保持不变。
克隆后和批量删除压紧表后，需要重新取得操作、区域、块和值的句柄。

跨 Body 的函数调用通过 Symbol（符号）表达。

```mlir
// Body A
func @add(%a, %b) {
    %0 = arith.addi %a, %b
    return %0
}
```

```mlir
// Body C
func @main() {
    %0 = constant 1
    %1 = constant 2
    %2 = call @add(%0, %1)
    return %2
}
```

这里的 `@add` 是符号引用。

即使我们释放旧的 Body A，重新生成一个 Body A'，只要符号身份保持稳定，Body C 里的引用就依然成立。

这也是独立替换能够实现的基础。

### 7. 是不是所有 Region 都应该独立成 Body？

不需要。

例如：

```jiang
Int foo(Int a) {
    if a > 0 {
        return a;
    }
    return -a;
}
```

这里的 `if` 可以直接使用普通 Region，和 `foo` 共享同一个 Body。

| 结构 | 通常是否独立 Body |
|---|---|
| 文件 | 是 |
| 普通函数 | 是 |
| 闭包 | 可以 |
| 泛型实例 | 可以 |
| 编译期求值区域 | 可以 |
| if 分支 | 否 |
| while 循环 | 否 |
| 普通表达式 | 否 |

另外，独立 Body 也不意味着一定要独立调度。比如一个函数和它内部的闭包，可以各自拥有 Body，同时作为一个整体检查和发布。

---

### 8. 总结

现在可以把 Jiang 的架构分成几个概念来看。

| 概念 | 解决的问题 |
|---|---|
| Operation | 表达计算 |
| Region | 组织嵌套结构 |
| Block | 表达控制流 |
| Value | 表达数据流 |
| Body | 隔离 IR 的存储和生命周期 |
| Symbol | 跨 Body 引用 |
| Pass | 分析和转换 IR |
| Request | 决定何时计算、等待、复用和失效 |

其中，**Body 提供独立处理的能力，Request 负责决定如何利用这种能力。**

这也正是 Jiang 0.7 架构中非常核心的两个部分。

下一课我们可以讲 **Request（请求）和统一请求调度器**，尤其是为什么有了 Pass 还需要 Request，以及编译器如何做到在检查一个函数的过程中，动态请求另一个文件、甚至另一个方言的计算结果。

---

<a id="lesson-08"></a>

## 第八课：Request 和统一请求调度器

假设我们现在已经有了 Pass，可以完成各种 IR 转换。

```text
初始 JIR
    │
    ├── 名称解析 Pass
    ├── 类型检查 Pass
    ├── 所有权检查 Pass
    ├── 优化 Pass
    ▼
LLVM IR
```

看起来已经很完整了，为什么还需要 Request？

### 1. Pass 执行到一半，发现缺少信息怎么办？

假设有两个文件。

**main.jiang**

```jiang
alias math = import "math.jiang";

Int main() {
    return math.add(1, 2);
}
```

**math.jiang**

```jiang
public Int add(Int a, Int b) {
    return a + b;
}
```

当类型检查 Pass 处理 `main` 时，遇到了 `math.add`。

它需要知道：

- `add` 是否存在？
- 参数类型是什么？
- 返回类型是什么？
- 有没有相关的借用契约？

但此时 `math.jiang` 可能还没有完成语义分析。

一种办法是提前处理所有文件的声明和签名，再统一检查所有函数体。

但如果签名本身又依赖其他函数的执行结果呢？

```text
检查 A 的正文
    ↓
需要 B 的签名
    ↓
需要常量 C 的值
    ↓
需要执行函数 D
    ↓
需要检查 D 的正文
```

这时候，固定的阶段顺序就很难安排了。

### 2. Request 是什么？

Request 就是向编译器提出一个计算需求。

例如：

```text
Signature(add)       获取 add 的签名
CheckBody(main)      获取 main 的正文检查结果
Evaluate(N)          获取常量 N 的值
Layout(Point)        获取 Point 的内存布局
```

每个 Request 都有一个可以识别它的 Key，以及负责生产结果的规则。

用简化伪代码表示：

```jiang
Signature signature = request(
    SignatureKey(add)
);
```

类型检查 Pass 只需要表达自己需要什么结果。

至于这个结果是否已经存在、由谁计算、是否需要等待，都交给请求调度器处理。

### 3. Pass 和 Request 有什么区别？

| | Pass | Request |
|---|---|---|
| 主要职责 | 执行分析或转换 | 获取某个计算结果 |
| 关注什么 | 如何计算 | 需要什么 |
| 典型例子 | 所有权检查 | 获取某个函数的检查结果 |
| 结果复用 | 由外层机制管理 | 可以统一管理 |
| 并发等待 | 可以发出请求并挂起 | 协调生产者和等待者 |
| 增量失效 | 提供实际计算 | 记录结果之间的依赖 |

它们可以相互嵌套。

```text
Request: CheckBody(main)
    │
    └── 执行类型检查 Pass
            │
            ├── Request: Signature(add)
            │
            └── 继续类型检查
    │
    └── 执行所有权检查 Pass
    │
    └── 发布检查结果
```

**一个 Request 可以执行多个 Pass，一个 Pass 也可以发出多个 Request。**

[流方言的 Pass](../../test/compiler/ir/framework/run/stream_pass.jiang#L31) 就是一个例子。
宿主按独立 Body 认领[转换阶段](ir-framework.md#转换阶段的请求边界)，把 `RequestInput& ask` 传给回调。
回调通过 `ask(key)` 查询时钟配置所选的实现。两个根可以共享查询结果，同时保留各自的提交条件。
简单的局部 Rewrite 可以直接执行，每次改写无需单独发出请求。

### 4. 统一请求调度器怎么工作？

假设编译器内部有一张共享请求表。

| Request Key | 状态 | 结果 |
|---|---|---|
| Signature(add) | 已完成 | `(Int, Int) -> Int` |
| CheckBody(main) | 计算中 | — |
| CheckBody(add) | 未计算 | — |
| Evaluate(N) | 计算中 | — |

当某个 Pass 发出请求时，调度器执行下面的逻辑。

```text
               收到请求
                  │
           是否有有效结果？
             ╱         ╲
            是          否
            │           │
         直接返回    是否正在计算？
                     ╱         ╲
                    是          否
                    │           │
                 订阅等待     认领请求
                    │           │
                    │        执行生产规则
                    │           │
                    └─────┬─────┘
                          │
                       发布结果
                          │
                       恢复等待者
```

假设三个线程同时请求 `Signature(add)`。

```text
线程 A ──┐
线程 B ──┼──► Signature(add) ──► 一次计算
线程 C ──┘                         │
          ◄────────────────────────┘
```

只需要一个生产者，其他任务共享它的结果。

`request` 是 IR 内建方言。[运行时](../../src/compiler/ir/request/runtime.jiang)管理认领、等待和提交。
导入 `ir` 后，通过 [`ir.request`](../../src/compiler/ir/request.jiang) 投影请求图、导出记录或恢复结果。

### 5. 跨文件动态请求

回到刚才那个复杂一点的例子。

```text
文件 A                  文件 B
────────────────────────────────────
函数 main               函数 foo
                        参数类型依赖 N

文件 C                  文件 D
────────────────────────────────────
常量 N                  函数 calculate
N = calculate()
```

假设 `main` 调用了 `foo`。

执行过程可能是这样的：

```text
CheckBody(main)                  文件 A
  │
  └── Signature(foo)             文件 B
        │
        └── Evaluate(N)          文件 C
              │
              └── CheckBody(calculate)  文件 D
                    │
                    └── 完成检查
              │
              └── 执行 calculate
        │
        └── 得到 N，完成签名
  │
  └── 继续检查 main
```

这个过程叫作**动态请求**。

因为在开始检查 `main` 之前，编译器可能根本不知道自己最终需要检查 `calculate`。

依赖是在实际计算过程中逐步发现的。

而且等待期间，异步任务可以挂起，让其他任务继续执行。

### 6. 跨方言动态请求

这才是 Jiang 0.7 设计里更有意思的部分。

假设用户定义了两个方言：

- `shape`，负责计算形状和维度。
- `contract`，负责验证某些约束。

现在 Jiang 类型检查需要一个 `shape` 方言提供的结果，而 `shape` 又需要查询 Jiang 函数的签名。

```text
jiang
    │
    │ 请求 shape 的结果
    ▼
shape
    │
    │ 请求 Jiang 函数签名
    ▼
jiang
    │
    │ 请求 contract 的验证结果
    ▼
contract
    │
    │ 请求另一个 Jiang 函数的检查结果
    ▼
jiang
```

注意，执行过程可以多次进入同一个方言。

这就是**跨方言动态重入**。

#### 用户方言怎么接入？

用户方言可以注册自己的请求生产规则。

下面是简化伪代码：

```jiang
ctx.shared.register(shape, compute_shape);
```

然后实现规则：

```jiang
async Result compute_shape(
    Context ctx,
    Key key,
    RequestInput ask
) {
    _ signature = ask(signature_key);

    _ shape = calculate_shape(signature);

    return ready(shape);
}
```

这里最关键的是 `ask`。

它允许用户方言在计算过程中，继续向统一请求调度器提出新的需求。

甚至可以根据上一次请求的结果，动态决定下一次请求什么。

```jiang
_ source = ask(source_key);

if source == A {
    return ask(key_a);
}

return ask(key_b);
```

Jiang 当前已经有类似的真实测试。

[function_tasks.jiang 第 2157 行](../../test/compiler/jiang/ir/framework/run/function_tasks.jiang) 注册了 `shape` 和 `contract` 两个测试方言，形成下面的依赖。

```text
检查函数 a
    ↓
shape 方言规则
    ↓
检查函数 b
    ↓
contract 方言规则
    ↓
检查另一文件的函数 d
```

特别有意思的是，源码中的 `a` 根本没有调用 `b`，`b` 也没有调用 `d`。

这些依赖完全由方言规则动态产生。

### 7. 如果请求形成环怎么办？

假设发生了这样的依赖：

```text
Request A
    ↓
Request B
    ↓
Request C
    ↓
Request A
```

如果大家都在等待，就会死锁。

因此，调度器需要维护一张当前正在等待的关系图，发现无法完成的循环依赖时报告错误。

不过，普通函数递归完全可以是合法的。

```jiang
Int foo() {
    return bar();
}

Int bar() {
    return foo();
}
```

它们的检查依赖可能只是：

```text
CheckBody(foo) ──► Signature(bar)

CheckBody(bar) ──► Signature(foo)
```

两个签名都可以独立完成，所以没有等待环。

**函数调用关系和编译器计算依赖关系是两张不同的图。**

### 8. Request 如何实现增量编译？

假设第一次编译时，调度器记录了以下实际读取关系。

```text
CheckBody(main)
       │
       ▼
Signature(foo)
       │
       ▼
Evaluate(N)
       │
       ▼
CheckBody(calculate)
```

现在用户修改了 `calculate` 的正文。

调度器就可以沿着反向依赖找到需要重新计算或复核的结果。

```text
CheckBody(calculate)    已改变
       │
       ▼
Evaluate(N)             重新求值
       │
       ▼
Signature(foo)          重新计算或复核
       │
       ▼
CheckBody(main)         必要时重新检查
```

如果最终 `foo` 的签名和契约没有变化，经过验证后，`main` 的检查结果仍然可能复用。

更重要的是，冷编译和增量编译可以共享同一套请求入口。

```text
              请求某个结果
                    │
          ┌─────────┴─────────┐
          │                   │
       冷编译               增量编译
       没有结果             部分结果有效
          │                   │
          └─────────┬─────────┘
                    │
             统一请求调度器
                    │
              执行必要的 Pass
```

这也是 Jiang 0.7 应当持续收敛的架构方向。

---

### 9. 到这里，整个架构就串起来了

```text
               Compiler Driver
                      │
                      ▼
              Request Scheduler
               ╱      │       ╲
              ╱       │        ╲
       Jiang 方言   公共方言   用户方言
             │        │         │
             └────────┼─────────┘
                      │
                 Pass / Rewrite
                      │
                      ▼
                 IR Framework
               ╱      │       ╲
            Body    Context    Symbol
              │
         Operation
              │
           Region
              │
            Block
              │
         Value / SSA
```

我认为理解 Jiang 理想架构，最重要的是记住这四句话。

- **IR 负责表达程序。**
- **Dialect 负责定义语义。**
- **Pass 负责执行计算和转换。**
- **Request 负责组织计算之间的依赖。**

而增量编译、并行编译、按需编译和跨方言重入，都可以建立在这套共同机制之上。

下一课我们可以专门讲 **Request Key、依赖追踪、版本和失效机制**。这是理解 Jiang 为什么需要区分签名、正文、求值结果，以及如何真正做到细粒度增量编译的关键。

---

<a id="lesson-09"></a>

## 第九课：Request Key、依赖追踪、版本和失效

假设一个项目有 10 万个函数，你修改了其中一个函数的一行代码。

编译器怎么知道哪些函数需要重新编译，哪些可以继续使用之前的结果？

这就是细粒度增量编译要解决的问题。

### 1. Request Key 是什么？

假设有一个函数：

```jiang
Int add(Int a, Int b) {
    return a + b;
}
```

编译器可以针对这个函数提出很多不同的请求。

| Request Key | 请求的内容 |
|---|---|
| `Syntax(add)` | 语法结构 |
| `Signature(add)` | 函数签名 |
| `CheckBody(add)` | 正文检查结果 |
| `OwnershipProof(add)` | 对外提供的所有权证明 |

虽然它们都属于同一个函数，但可以独立计算、缓存和失效。

Jiang 中的 Request Key 在概念上由三部分组成：

```text
Request Key
├── Dialect    哪个方言
├── Kind       请求什么结果
└── Arguments  针对哪个对象及必要参数
```

例如：

```text
jiang.signature_request(@add)
jiang.function_body(@add)
```

Jiang 实际上复用了 IR 框架的 Attribute 来表示这些 Key，见 [declarations.jiang](../../src/compiler/jiang/sema/resolution/declarations.jiang#L190)。

这也意味着用户方言可以定义自己的请求类型。

### 2. 什么是依赖追踪？

假设有三个函数：

```jiang
Int add(Int a, Int b) {
    return a + b;
}

Int main() {
    return add(1, 2);
}

Int other() {
    return 42;
}
```

检查 `main` 时，编译器执行了类似这样的逻辑：

```jiang
check_body(main) {
    _ syntax = request(Syntax(main));
    _ signature = request(Signature(main));
    _ add_signature = request(Signature(add));

    // 完成类型检查和所有权检查
}
```

每当一个请求读取另一个请求的结果，框架就记录一条依赖。

最终得到一张依赖图。这里省略名称查找等其他依赖。

```text
CheckBody(main)
    ├── Syntax(main)
    ├── Signature(main)
    └── Signature(add)

CheckBody(add)
    ├── Syntax(add)
    └── Signature(add)

CheckBody(other)
    ├── Syntax(other)
    └── Signature(other)
```

注意一个非常重要的细节。

**`CheckBody(main)` 依赖 `Signature(add)`，却没有直接依赖 `CheckBody(add)`。**

因为检查普通调用时，并不需要知道 `add` 内部是如何实现的。

### 3. 什么是版本？

假设第一次编译完成后，请求表如下。版本号仅作示意。

| Request Key | Version | Result |
|---|---|---|
| `Signature(add)` | V1 | `(Int, Int) -> Int` |
| `CheckBody(add)` | V2 | 检查通过 |
| `Signature(main)` | V3 | `() -> Int` |
| `CheckBody(main)` | V4 | 检查通过 |
| `CheckBody(other)` | V5 | 检查通过 |

当 `main` 读取 `add` 的签名时，框架同时记录：

```text
我读取了 Signature(add)
读取时的版本是 V1
```

于是它的依赖可以表示为：

```text
CheckBody(main) V4
    ├── Signature(main) V3
    └── Signature(add)  V1
```

以后框架就可以判断，之前计算时使用的输入是否仍然有效。

Jiang 当前用 `Observation` 表示这种读取凭据，包含请求表身份、Key、生产代次和读取到的值。

见 [runtime.jiang](../../src/compiler/ir/request/runtime.jiang#L26)。

### 4. 修改函数正文会发生什么？

现在修改 `add`：

```diff
Int add(Int a, Int b) {
-   return a + b;
+   return a + b + 1;
}
```

函数签名没有变化。

那么，在这个简单例子中：

```text
Syntax(add)         已变化
    │
    ▼
CheckBody(add)      失效，需要重新检查

Signature(add)      保持有效
    │
    ▼
CheckBody(main)     保持有效

CheckBody(other)    保持有效
```

重新检查后，请求表可能变成：

| Request Key | 修改前 | 修改后 |
|---|---|---|
| `Signature(add)` | V1 | V1 |
| `CheckBody(add)` | V2 | **V6** |
| `Signature(main)` | V3 | V3 |
| `CheckBody(main)` | V4 | V4 |
| `CheckBody(other)` | V5 | V5 |

只有 `add` 的正文需要重新检查。

这里讨论的是语义检查阶段。后续如果发生了内联，相关优化结果还需要按照自己的依赖处理。

### 5. 修改函数签名又会怎样？

假设修改为：

```diff
- Int add(Int a, Int b)
+ Int add(Int a, Int b, Int c)
```

这次 `Signature(add)` 发生了变化。

```text
           Signature(add)
              已失效
             ╱      ╲
            ╱        ╲
  CheckBody(add)   CheckBody(main)
       失效              失效

                   CheckBody(other)
                       不受影响
```

重新检查 `main` 时，就会发现：

```jiang
return add(1, 2);  // 缺少一个参数
```

编译器需要报告错误。

为了高效地找到受影响的请求，框架还维护了**反向依赖关系**。

```text
正向依赖：我依赖谁
反向依赖：谁依赖我
```

当某个结果失效时，沿反向依赖传播即可。

实际上，Jiang 的 [function_tasks.jiang 增量测试](../../test/compiler/jiang/ir/framework/run/function_tasks.jiang) 已经覆盖了类似场景。

### 6. 结果失效了，就一定要重新计算吗？

这是一个更有意思的问题。

假设有代码：

```jiang
const Int N = 1 + 1;

Int first(Int[N] values) {
    return values[0];
}
```

现在修改：

```diff
- const Int N = 1 + 1;
+ const Int N = 2 + 0;
```

表达式变化了，但结果仍然是 `2`。

依赖关系如下：

```text
Evaluate(N)
    ↓
Signature(first)
    ↓
CheckBody(first)
```

如果每次都无条件重新计算所有下游结果，就会产生很多无用工作。

更好的处理方式是：

1. 重新求值 `N`，得到 `2`。
2. 重新确定 `first` 的签名。
3. 发现新旧签名在语义上等价。
4. 复核其他依赖仍然有效。
5. 保留原来已经检查好的 Body，更新它的依赖记录。

这个过程可以称为**复核（Revalidation）**。

Jiang 当前已经有相关实现和[等值签名复核测试](../../test/compiler/jiang/ir/framework/run/file_inputs.jiang)。

#### 为什么结果相同，还需要更新版本？

因为结果相同和计算过程相同是两回事。

```text
旧计算：1 + 1 = 2    V1
新计算：2 + 0 = 2    V2
```

虽然结果相同，但输入以及它所依赖的其他结果可能已经发生变化。

因此，旧版本的读取凭据不能直接当作新版本使用。经过复核后，可以保留原有计算成果，并登记当前有效的依赖。

### 7. 为什么必须动态追踪依赖？

假设有一个用户方言的计算规则。

```jiang
compute() {
    _ enabled = request(Enabled);

    if enabled {
        return request(A);
    }

    return request(B);
}
```

当 `enabled` 为 `true`：

```text
Compute
  ├── Enabled
  └── A
```

修改 B 不会影响 Compute。

后来 `enabled` 变成了 `false`，重新计算后：

```text
Compute
  ├── Enabled
  └── B
```

此时旧的 A 依赖应该被移除。

如果以后修改 A，也不应该再影响 Compute。

**每次成功发布结果时，都要按照本次实际读取的输入更新依赖关系。**

这个能力对于编译期求值、条件导入、泛型实例化和用户方言尤其重要。

### 8. 并行编译时，版本还有一个重要作用

假设出现这样的情况：

```text
时间       任务 A                  编辑更新
──────────────────────────────────────────
T1        读取 add 签名 V1
T2        开始检查 main
T3                               修改 add 签名
T4                               发布新签名 V2
T5        完成 main 的检查
T6        尝试发布结果
```

此时任务 A 的检查结果可能已经过期了。

因此，在发布之前，框架还需要验证：

```text
我之前读取的 Signature(add) V1
现在是否仍然有效？
```

如果已经失效，就拒绝提交这次计算结果。

这可以避免旧任务在完成时覆盖新一轮编译的正确状态。

---

### 9. 增量编译的完整过程

现在可以把整个过程串起来了。

```text
              用户修改源码
                    │
                    ▼
              识别变化的输入
                    │
                    ▼
            沿反向依赖传播失效
                    │
                    ▼
               请求目标结果
                    │
             结果仍然有效？
              ╱          ╲
             是           否
             │            │
          直接复用      能否复核？
                       ╱        ╲
                      是         否
                      │          │
                  复用原成果   重新计算
                      │          │
                      └────┬─────┘
                           │
                     验证输入版本
                           │
                     发布新的结果
                     更新依赖关系
```

最后总结一下这几个概念。

| 概念 | 解决的问题 |
|---|---|
| Request Key | 我需要哪个结果？ |
| Result | 计算得到了什么？ |
| Version | 这是哪一次生产的结果？ |
| Observation | 我实际读取了哪个版本？ |
| Dependency | 我的结果依赖谁？ |
| Reverse Dependency | 谁会受到我的变化影响？ |
| Invalidation | 哪些结果已经失去有效性？ |
| Revalidation | 哪些失效结果仍然可以复用？ |

需要说明的是，Jiang 0.7 当前仍处于架构重建阶段。上述核心机制已经存在，但部分联合检查、声明集合变化和无法独立验证的场景仍然会保守地重建整组，尚未做到所有场景都按最小范围重新计算。

---

到这里，我们已经了解了 Jiang 编译器的通用基础设施。

接下来，可以开始讲 **Jiang 自己的多层 IR 设计**。

例如，编译器什么时候能把 `+` 确定为整数加法？什么时候需要检查借用？哪些信息要一直保留到生成 LLVM IR？

---

<a id="lesson-10"></a>

## 第十课：Jiang 的多层 IR 设计

前面我们已经讲完了 IR 框架、方言、Pass 和请求调度器。

现在把它们串起来，看看一段代码是怎么一步步变成机器能够执行的程序的。

### 1. 整体架构

Jiang 0.7 的多层 IR 可以大致理解为：

```text
     Parser 或 std.jiang.Builder
               │ 构造 JIR
               ▼
    ┌────────────────────┐
    │ jiang              │
    │ jiang.place        │
    │ jiang.ownership    │
    │ core.generic       │
    └────────────────────┘
               │ 检查、实例化、下降
               ▼
    ┌────────────────────┐
    │ core.func          │
    │ core.cf            │
    │ core.arith         │
    │ core.mem           │
    │ core.aggregate     │
    └────────────────────┘
               │ 目标转换
               ▼
          llvm 方言
               │ 导出
               ▼
           LLVM IR
               │
               ▼
            机器码
```

这里有一个特别重要的概念。

**一个 IR 层可以同时包含多个方言。**

不同操作可以在不同时间完成转换，无须让整个程序在每个阶段都只包含一种方言。

### 2. 从一段简单的代码开始

我们采用 Jiang 现有[测试用例](../../test/rebuild/run/calls.jiang)中的函数：

```jiang
Int add(Int x, Int y) {
    x + y
}
```

下面用简化的 IR 说明目标设计，省略属性、位置和部分类型。现有编译器的输出见[当前实现映射](jir.md#当前实现映射)。

### 3. 构造初始 JIR

经过解析器之后：

```mlir
jiang.func @add(x: "Int", y: "Int") -> "Int" {
    %0 = jiang.reference "x"
    %1 = jiang.reference "y"
    %2 = jiang.binary "+" %0, %1
    jiang.yield %2
}
```

这里的 `"Int"`、`"x"` 和 `"y"` 表示还需要查找的名字。

编译器已经知道：

- 有一个名为 `add` 的函数。
- 存在两个名称引用 `x` 和 `y`。
- 它们之间有一个 `+` 运算。
- 最后一个表达式是函数的尾表达式。

但还有很多问题没有解决：

- `x` 指向哪个声明？
- `Int` 对应什么类型？
- `+` 是整数加法、浮点数加法，还是用户定义的运算？
- 返回值类型是否合法？

如果 DSL 构造相同的函数，也可以把这些问题留给编译器。生成器若已经拿到某个参数的定义，就可以直接引用它。

### 4. 求解名字和类型

经过名称解析、类型推导和语义检查后：

```mlir
jiang.func @add(%x: Int, %y: Int) -> Int {
    %0 = core.arith.addi %x, %y
    jiang.return %0
}
```

发生了几个重要变化。

| 转换前 | 转换后 |
|---|---|
| 字符串 `"x"` | 参数对应的 SSA Value `%x` |
| 字符串 `"y"` | 参数对应的 SSA Value `%y` |
| 未确定含义的 `+` | 明确的整数加法 `addi` |
| 类型名称 `Int` | 已解析的 IR Type |
| 尾表达式 | 函数返回操作 |

注意，这里已经出现了 `core.arith.addi`。

Jiang 当前的[数值语义转换](../../src/compiler/jiang/sema/body/numeric.jiang#L161)可以在确定操作含义之后，直接生成公共算术方言的操作。

这体现了多方言混合 IR 的优势。

### 5. 用 jiang.place 和 jiang.ownership 描述访问

刚才的例子过于简单。两个参数都是只读、可复制的整数，可以直接使用 SSA Value。

我们稍微修改一下例子：

```jiang
Int add(Int x, Int y) {
    Int result! = x;
    result = result + y;
    return result;
}
```

这时候涉及可变变量和存储位置。

简化后的 IR 可能是：

```mlir
jiang.func @add(%x: Int, %y: Int) -> Int {
    %p = jiang.place.local %x

    %0 = jiang.ownership.copy %p
    %1 = core.arith.addi %0, %y

    jiang.place.store %p, %1

    %2 = jiang.ownership.copy %p
    jiang.return %2
}
```

这里出现了两个新方言。

#### jiang.place

负责表达存储位置。

```mlir
%p = jiang.place.local %x
jiang.place.store %p, %1
```

它还可以表达：

```mlir
jiang.place.field     // 字段位置
jiang.place.index     // 下标位置
```

#### jiang.ownership

负责表达访问位置时的所有权语义。

```mlir
jiang.ownership.copy    // 复制
jiang.ownership.move    // 移动
jiang.ownership.borrow  // 借用
```

在这一层，编译器可以检查：

- 是否读取了未初始化的变量。
- 是否使用了已移动的值。
- 是否存在冲突的借用。
- 是否需要插入析构和清理操作。

这些信息在后面的低层 IR 中会逐渐消失。

### 6. 转换到公共 Core IR

完成 Jiang 特有的语义检查后，就可以将这些操作转换成公共方言。

```mlir
core.func.func @add(%x: i64, %y: i64) -> i64 {
    %p = core.mem.alloc_init %x

    %0 = core.mem.load %p
    %1 = core.arith.addi %0, %y

    core.mem.store %p, %1

    %2 = core.mem.load %p
    core.func.return %2
}
```

这里假设目标平台的 `Int` 是 64 位。

对应的转换关系如下：

| Jiang 方言 | 公共方言 |
|---|---|
| `jiang.func` | `core.func.func` |
| `jiang.call` | `core.func.call` |
| `jiang.return` | `core.func.return` |
| `jiang.place.local` | `core.mem.alloc_init` |
| `jiang.place.store` | `core.mem.store` |
| `jiang.ownership.copy` | `core.mem.load` |
| `jiang.ownership.move` | `core.mem.take` |

当前编译器中对应的转换规则见 [转换上下文](../../src/compiler/jiang/conversion/context.jiang)。

#### 为什么需要公共方言？

假设以后 Jiang 支持用户自己定义语言。

```text
 Jiang       用户语言 A      用户语言 B
   │             │              │
   └─────────────┼──────────────┘
                 ▼
              Core IR
             ╱       ╲
       编译期求值     LLVM 后端
```

只要用户语言能够下降到公共方言，就有机会复用已有的：

- 算术运算
- 控制流
- 内存操作
- 编译期求值器
- 优化 Pass
- LLVM 后端

这也是公共 IR 层非常重要的价值。

### 7. 转换到 llvm 方言

接下来，公共方言继续下降到 LLVM 目标方言。

```mlir
llvm.func @add(%x: i64, %y: i64) -> i64 {
    %p = llvm.alloc_init %x

    %0 = llvm.load %p
    %1 = llvm.add %0, %y

    llvm.store %p, %1

    %2 = llvm.load %p
    llvm.return %2
}
```

这一层仍然使用 Jiang 自己的 Operation、Value、Block 和 Region 数据结构。

只是操作的语义已经接近 LLVM。

例如：

```text
core.arith.addi   → llvm.add

core.mem.load     → llvm.load
core.mem.take     → llvm.load
```

注意，`load` 和 `take` 到这里都可以转换成 `llvm.load`。

因为所有权检查已经完成，普通运行期的机器加载指令无须再区分复制和移动。编译期求值器则仍然需要区分它们，以维护被移动位置的状态。

### 8. 导出 LLVM IR

最后，导出器将 LLVM 方言转换成 LLVM 能够直接处理的格式。

```llvm
define i64 @add(i64 %x, i64 %y) {
entry:
    %p = alloca i64
    store i64 %x, ptr %p

    %0 = load i64, ptr %p
    %1 = add i64 %0, %y

    store i64 %1, ptr %p

    %2 = load i64, ptr %p
    ret i64 %2
}
```

LLVM 优化后，这段代码有可能被简化为：

```llvm
define i64 @add(i64 %x, i64 %y) {
    %result = add i64 %x, %y
    ret i64 %result
}
```

最终生成目标平台的机器码。

例如在 ARM64 上，可能只需要：

```asm
add x0, x0, x1
ret
```

### 9. 回顾整个转换过程

我们单独观察一个加法表达式的演变。

```text
源代码
    x + y
      │
      ▼
初始 JIR
    jiang.binary "+" %x, %y
      │
      ▼
语义分析完成
    core.arith.addi %x, %y
      │
      ▼
llvm 方言
    llvm.add %x, %y
      │
      ▼
LLVM IR
    add i64 %x, %y
      │
      ▼
ARM64
    add x0, x0, x1
```

每下降一层，都会解决一些之前尚未确定的问题。

| 层次 | 主要解决的问题 |
|---|---|
| `jiang` | 定义了什么？引用指向谁？表达式具有什么类型？ |
| `jiang.place` | 数据存放在哪里？ |
| `jiang.ownership` | 数据能否被合法访问？ |
| `core.generic` | 类型和常量参数如何绑定？ |
| `core.*` | 如何用通用计算操作表达？ |
| `llvm` | 如何映射到 LLVM？ |
| LLVM IR | 如何优化并生成机器码？ |

---

### 10. 多层 IR 最核心的设计思想

**每一层都应该保留当前仍然有用的语义，在完成相应检查和转换之后，再消除这些语义。**

例如：

- 名称解析完成后，局部变量引用可以转换成 SSA Value。
- 所有权检查完成后，可以消除部分所有权操作。
- 泛型实例化完成后，可以消除对应的抽象类型参数。
- 内存布局确定后，可以将字段访问转换成具体地址计算。

而整个过程中，Jiang 都可以复用同一套 IR 基础设施。

---

接下来我觉得非常值得讲的是 **编译期求值（comptime）**。

因为它会打破我们目前看到的从上向下的单向转换流程。Jiang 在进行高层语义分析时，可能需要先把另一段代码下降到 Core IR，执行它，再把计算结果交还给高层继续分析。

这也是多层 IR 和统一请求调度真正结合起来的地方。

---

<a id="lesson-11"></a>

## 第十一课：编译期求值（comptime）

先回顾一下上一课的编译流程。

```text
初始 JIR
     ↓
求解中的 JIR
     ↓
   Core IR
     ↓
   LLVM IR
     ↓
   机器码
```

如果加入 `comptime`，这个流程就变得有意思了。

```text
初始 JIR
     ↓
求解中的 JIR ◄────────┐
     │                │
     │            返回计算结果
     ↓                │
   Core IR ──► 编译期解释器
     │
     ↓
   LLVM IR
     ↓
   机器码
```

**Jiang 的编译器内部有一个能够执行 Core IR 的解释器。**

这使得编译器在语义分析期间就能执行用户编写的代码。

### 1. 一个最简单的例子

这是 Jiang 当前已有的[测试用例](../../test/rebuild/run/comptime_pass_call.jiang)。

```jiang
Int add(Int a, Int b) {
    a + b
}

const Int x = comptime {
    add(20, 22)
};

Int main() {
    x
}
```

我们希望最终生成的程序等价于：

```jiang
Int main() {
    42
}
```

整个 `add(20, 22)` 调用在编译期间就完成了。

### 2. 将 comptime 转换成 IR

经过语义分析后，可以将它理解为一个独立的求值区域。

下面继续使用简化的教学 IR。

```mlir
jiang.comptime @x {
    %0 = constant 20
    %1 = constant 22
    %2 = jiang.call @add(%0, %1)
    return %2
}
```

而 `main` 暂时保留一个对常量的引用。

```mlir
jiang.func @main() {
    %0 = core.func.constant_ref @x
    jiang.return %0
}
```

此时编译器知道 `x` 是一个 `Int` 类型的编译期常量，但还需要计算它的值。

于是产生一个求值请求。

```text
Evaluate(x)
```

### 3. 将需要执行的代码下降到 Core IR

编译器先将求值区域下降到公共方言。

```mlir
core.func.initializer @x {
    %0 = core.arith.constant 20
    %1 = core.arith.constant 22
    %2 = core.func.call @add(%0, %1)
    core.func.return %2
}
```

当解释器实际执行到 `call @add` 时，再准备 `add` 的 Core IR。

```mlir
core.func.func @add(%a: Int, %b: Int) {
    %0 = core.arith.addi %a, %b
    core.func.return %0
}
```

这个过程复用了普通编译的类型检查、所有权检查、泛型实例化和 Core IR 转换规则。

当前实现见 [bodies.jiang](../../src/compiler/jiang/sema/bodies.jiang)。

### 4. Core IR 解释器是怎么工作的？

实际上，最简单的 SSA 解释器非常容易理解。

我们只需要维护一个表，记录每个 Value 当前对应的计算结果。

```text
Value       实际数值
────────────────────
%0             20
%1             22
%2             ?
```

然后逐条执行 Operation。

伪代码如下：

```jiang
for op in block.operations {
    switch op.kind {
        case constant:
            values[op.result] = op.value;

        case addi:
            _ a = values[op.input(0)];
            _ b = values[op.input(1)];

            values[op.result] = a + b;

        case ret:
            return values[op.input(0)];
    }
}
```

当遇到函数调用时，建立一个新的执行帧。

```text
求值帧 @x
    %0 = 20
    %1 = 22
    %2 = call @add
           │
           ▼
       调用帧 @add
           %a = 20
           %b = 22
           %0 = 42
           return 42
           │
           ▼
    %2 = 42
    return 42
```

这和普通虚拟机执行函数的原理非常类似。

Jiang 当前的解释器还支持：

- 函数调用和递归
- 条件分支和循环
- 局部存储和内存读写
- 结构体、数组等聚合值
- 编译期内存生命周期检查
- 执行步数和递归深度限制

实际实现见 [编译期解释器](../../src/compiler/jiang/comptime/interpreter.jiang)。

### 5. 计算结果怎么返回给高层？

解释器执行完成，得到：

```text
42
```

编译器接下来需要把这个结果转换成可以由 IR 长期持有的常量数据。

这个过程可以称为 **Freeze（冻结）**。

```text
解释器中的临时数值
        │
        ▼
      Freeze
        │
        ▼
   IR 常量属性 42
        │
        ▼
  发布 Evaluate(x) 的结果
```

为什么需要 Freeze？

因为解释器执行过程中可能存在局部变量、临时地址、调用栈等数据。求值结束后，这些存储会被释放。

求值结果需要能够脱离这次执行环境独立存在。

例如，一个指向已经销毁的局部变量的指针就不能作为普通常量带出去。

然后，编译器可以通过 Rewrite 将原来的常量引用替换掉。

```diff
jiang.func @main() {
-   %0 = core.func.constant_ref @x
+   %0 = core.arith.constant 42
    jiang.return %0
}
```

这里甚至可以保持 `%0` 原来的 SSA 身份。

最终生成的 LLVM IR 可以简化为：

```llvm
define i64 @main() {
    ret i64 42
}
```

相关实现见 [evaluations.jiang 的结果发布](../../src/compiler/jiang/comptime/evaluations.jiang)和[常量替换](../../src/compiler/jiang/comptime/evaluations.jiang)。

### 6. 更有意思的情况：类型检查依赖编译期求值

假设有这样一段代码：

```jiang
Int calculate() {
    return 2 + 1;
}

const Int N = comptime {
    calculate()
};

Int last(Int[N] values) {
    return values[N - 1];
}
```

现在编译器要确定 `last` 的函数签名。

但是它遇到了一个问题：

```jiang
Int[N]
```

`N` 是多少？

如果不知道 `N`，就无法确定这个数组的完整类型。

于是发生了下面的过程：

```text
请求 Signature(last)
    │
    ├── 解析参数类型 Int[N]
    │
    └── 请求 N 的布局常量
            │
            └── 请求 Evaluate(N)
                    │
                    ├── 准备 calculate 的已检查正文
                    ├── 下降到 Core IR
                    ├── 解释执行
                    └── 返回 3
            │
            └── 登记 N = 3
    │
    └── 继续解析参数类型 Int[3]
    │
    └── 完成 Signature(last)
```

最终确定：

```text
last : (Int[3]) -> Int
```

这里就体现出了统一请求调度器的作用。

语义分析执行到一半，可以等待编译期求值。求值过程中，又可以继续请求其他函数的语义分析。

Jiang 现有实现中，[resolve_layout](../../src/compiler/jiang/sema/tasks.jiang) 负责协调这类布局需求。

### 7. comptime 遇到 if 和 while 怎么办？

既然执行的是 Core IR，那么上一课讲的 Block、Block Argument 和控制流都可以直接复用。

例如：

```jiang
const Int result = comptime {
    Int sum! = 0;
    Int i! = 0;

    while i < 10 {
        sum += i;
        i += 1;
    }

    sum
};
```

解释器只需要按照控制流执行。

```text
      初始化
         │
         ▼
    ┌─► i < 10 ?
    │    ╱    ╲
    │  true   false
    │   │       │
    │ sum += i  return 45
    │ i += 1
    └───┘
```

这也是为什么执行 Core IR 很方便。解释器可以只理解相对基础的算术、跳转、调用和内存操作，高层语法已经由各个方言完成了转换。

### 8. comptime 和增量编译的关系

回到最初的 `add` 示例。

```jiang
const Int x = comptime {
    add(20, 22)
};
```

之前讲过，普通调用的类型检查通常只依赖函数签名。

但是这里发生了真实的编译期执行，所以依赖关系发生了变化。

```text
普通调用检查

CheckBody(main)
    └── Signature(add)
```

```text
编译期求值

Evaluate(x)
    └── CheckBody(add)
```

如果我们修改：

```diff
Int add(Int a, Int b) {
-   a + b
+   a * b
}
```

即使签名完全没有变化，`Evaluate(x)` 也必须失效。

因为结果已经从 `42` 变成了 `440`。

而且求值器只需要记录实际执行路径上的正文依赖。例如：

```jiang
const Int x = comptime {
    if true {
        add(20, 22)
    } else {
        other()
    }
};
```

`other` 的调用仍然需要通过语义检查，但修改它的函数实现不一定需要重新计算 `x`，因为解释器没有执行它。

---

### 9. 总结

Jiang 的编译期求值可以拆成四个核心部分。

| 组件 | 职责 |
|---|---|
| Request Scheduler | 协调求值需求、等待和结果复用 |
| Lowering Pass | 将已检查的定义转换成 Core IR |
| Core IR Interpreter | 执行程序，管理调用栈和临时内存 |
| Freeze / Materialize | 将执行结果转换为可复用、可写回的 IR 常量 |

最终，运行期编译和编译期求值共享了大量基础设施。

```text
              Jiang 源代码
                   │
               语义分析
                   │
               所有权检查
                   │
                 Core IR
                ╱       ╲
               ╱         ╲
        编译期解释器      LLVM 后端
              │              │
           编译期值         机器码
              │
              └──► 返回语义分析
```

**同一份函数定义，既可以在编译期间执行，也可以被编译成运行期机器码。**

这也是 Jiang 架构中 Core IR 非常重要的价值。

---

下一课可以讲 **泛型（Generic）和实例化（Specialization）**。

尤其是一个值得深入理解的问题。假设我们定义了 `add<T>`，编译器在不知道 `T` 是什么类型时，怎么完成类型检查和所有权检查？等到用户传入具体类型之后，又有哪些检查需要重新进行？

---

<a id="lesson-12"></a>

## 第十二课：泛型（Generic）和实例化（Specialization）

假设有一个泛型函数：

```jiang
T id<T>(T x) {
    return x;
}
```

编译器在检查这个函数时，根本不知道 `T` 是什么类型。

它可能是 `Int`、`String`，也可能是用户定义的结构体。

那么，类型检查和所有权检查怎么完成呢？

### 1. 把 T 当作一个抽象类型

虽然编译器不知道 `T` 的具体类型，但它已经知道：

- 参数 `x` 的类型是 `T`。
- 返回值类型也是 `T`。
- 参数类型和返回类型相同。

所以 `return x` 在类型上是合法的。

在 IR 中，可以把它理解为：

```mlir
func @id<T>(%x: T) -> T {
    return %x
}
```

这里的 `T` 本身就是一种合法的 IR Type，只是尚未绑定具体类型。

### 2. 如果要调用 T 的方法怎么办？

例如：

```jiang
Int read<T>(T value) {
    return value.get();
}
```

编译器不知道 `T` 有没有 `get()` 方法，也不知道返回类型。

这时候就需要 Trait 约束。

```jiang
trait Value {
    Int get(self);
}

Int read<T: Value>(T value) {
    return value.get();
}
```

现在，编译器已经可以完成类型检查。

```text
T 实现了 Value
       │
       ▼
T 拥有 get() 方法
       │
       ▼
get() 返回 Int
       │
       ▼
符合函数返回类型
```

具体的 `get()` 实现可以留到实例化时确定。

**泛型定义通过约束获得检查所需要的信息。**

### 3. 泛型怎么进行所有权检查？

这是更有意思的问题。

看看下面的代码：

```jiang
T dup<T>(T x) {
    T y = x;
    return x;
}

Int main() {
    return dup(3);
}
```

这个程序合法吗？

虽然 `Int` 可以复制，但 Jiang 仍然会报错：

```text
use_after_move
```

因为检查泛型定义时，`T` 没有承诺自己是 `Copyable`。

```text
T y = x;
      │
      └── 按移动处理，x 已移出

return x;
       │
       └── 错误，使用了已移动的值
```

甚至这个泛型函数从未被调用，定义本身也会被拒绝。

这已经有[实际测试覆盖](../../test/rebuild/fail/direct_ir_generic_move.jiang)。

正确的写法是：

```jiang
T dup<T: Copyable>(T x) {
    T y = x;
    return x;
}
```

现在编译器知道 `x` 可以被隐式复制了。

| 泛型声明 | 可以依赖的能力 |
|---|---|
| `<T>` | 没有隐式复制保证 |
| `<T: Movable>` | 可以移动 |
| `<T: Copyable>` | 可以隐式复制 |
| `<T: Value>` | 可以使用 Value 协议提供的方法 |

### 4. 什么是实例化？

假设有两个具体类型：

```jiang
struct Left: Value {
    Int get(self) { 19 }
}

struct Right: Value {
    Int get(self) { 23 }
}
```

调用前面的泛型函数：

```jiang
Int main() {
    read(Left()) + read(Right())
}
```

此时编译器拥有一个已经检查过的参数化定义。

```text
              read<T: Value>
                    │
          ┌─────────┴─────────┐
          ▼                   ▼
      read<Left>          read<Right>
          │                   │
      Left.get()          Right.get()
          │                   │
          19                  23
```

把具体实参绑定到泛型形参，并生成相应具体版本的过程，就叫作实例化。

可以将其理解为对 IR 进行替换。

实例化前：

```mlir
func @read<T>(%value: T) -> Int {
    %0 = trait.call @Value.get(%value)
    return %0
}
```

实例化后：

```mlir
func @read_Left(%value: Left) -> Int {
    %0 = call @Left.get(%value)
    return %0
}
```

类型、属性和调用目标都可以在这个过程中被替换。

### 5. 已经检查过了，为什么实例化时还要检查？

因为有些信息必须得到具体类型之后才能确定。

例如：

```jiang
Int edit<T: Movable>(T x!) {
    x$.mut_ref();
    42
}
```

如果 `T` 是普通 `Int`，可以对可变变量取得独占引用。

但如果这样调用：

```jiang
Int main() {
    Int n = 21;
    edit<Int&>(n$.ref())
}
```

此时 `T` 是一个共享引用。

虽然 `x!` 本身可以重新赋值，但它所引用的对象只有共享访问权限。

因此，实例化时会发现这个操作无法合法完成。

```text
immutable_borrow_source
```

这是 Jiang 已有的[泛型借用测试](../../test/rebuild/fail/specialization_reborrow_write.jiang)。

还有其他类似情况。

| 检查内容 | 定义时 | 实例化时 |
|---|---|---|
| 参数与返回类型一致 | 可以检查 | 替换具体类型 |
| 隐式复制是否合法 | 根据约束检查 | 验证实参满足约束 |
| Trait 方法是否存在 | 根据协议检查 | 确定具体实现 |
| `T$.size()` | 保留布局查询 | 计算具体大小 |
| 借用权限与来源 | 检查已知条件 | 复核受绑定影响的部分 |
| 析构与清理 | 分析所有权转移 | 根据具体类型确定清理行为 |

### 6. Jiang 理想的泛型编译流程

```text
           泛型源代码
                │
                ▼
          解析泛型参数
                │
                ▼
          建立声明约束
                │
                ▼
        类型检查、所有权检查
                │
                ▼
       已检查的参数化 IR
       保留依赖实参的条件
                │
          实际调用出现
                │
                ▼
           绑定具体实参
                │
                ▼
         替换类型和调用目标
                │
                ▼
         复核受影响的条件
                │
                ▼
           具体实例 IR
                │
                ▼
             Core IR
```

例如，一个泛型函数有 1000 行代码，被实例化了 100 次。

我们希望尽量共享这 1000 行代码已经完成的语义分析和所有权检查，只对具体绑定产生的变化进行额外处理。

这也是 Jiang 0.7 当前的设计方向。

### 7. 和上一课的 Request 有什么关系？

泛型实例也可以拥有独立的请求身份。

概念上可以表示为：

```text
Specialize(read, Left)
Specialize(read, Right)
Specialize(id, Int)
Specialize(id, Bool)
```

多个调用点需要同一个实例时，就可以共享已经生成的结果。

而编译期求值和运行期代码生成，也可以复用相同的实例化规则。

---

### 8. 总结

泛型编译最核心的原则是：

**在定义时，尽可能证明所有符合约束的类型都成立的性质。在实例化时，解决只有具体类型才能确定的问题。**

这样既能提前发现泛型定义中的错误，又能尽量避免重复分析。

---

下一课可以讲 **Trait 和方法分派（Dispatch）**。特别是泛型调用如何找到具体实现，静态分派和动态分派有什么区别，以及为什么有些调用可以完全消除运行期开销。

---

<a id="lesson-13"></a>

## 第十三课　Trait 和方法分派（Dispatch）

上一课，两个类型都实现了 `get()`。

```jiang
trait Value { Int get(self); }

struct Left: Value {
    Int get(self) { 19 }
}

struct Right: Value {
    Int get(self) { 23 }
}
```

现在假设你是编译器，只看到这一行。

```jiang
value.get()
```

你怎么知道该调用 `Left.get()`，还是 `Right.get()`？

**为一次方法调用确定具体实现的过程，就叫作方法分派。**

### 1. Trait 告诉了编译器什么？

先看上一课的泛型函数。

```jiang
Int read<T: Value>(T value) {
    value.get()
}
```

这里的 `Value` 是我们自己定义的 Trait，中文也叫协议。

读到 `T: Value`，编译器就知道，`T` 必须提供一个接收 `self`、返回 `Int` 的 `get` 方法。

所以，哪怕暂时不知道 `T` 是谁，编译器也能确定 `value.get()` 的结果可以作为 `read` 的返回值。

它已经知道**要调用协议里的哪个方法**。接下来还要确定**由谁实现这个方法**。

### 2. 有一个同名方法就够了吗？

假设我又定义了一个类型。

```jiang
struct Box { Int n; }

extend Box {
    Int get(self) { self.n }
}
```

现在可以直接调用 `box.get()`。那能把 `box` 传给 `read<T: Value>` 吗？

还不行。这个扩展只给 `Box` 增加了一个普通方法。要让它满足 `Value` 约束，可以把上面的扩展改成这样。

```jiang
extend Box: Value {
    Int get(self) { self.n }
}
```

Jiang 会检查声明的实现是否满足协议要求，包括接收者、参数和返回类型。如果协议提供了默认方法，具体类型也可以沿用它。

当调用 `read(box)` 时，编译器推断出 `T = Box`，查找当前作用域可见的 `Value` 实现，核对约束，把选中的实现随实例一起保存。

还记得上一课说的，为什么实例身份里要记录选中的实现吗？因为不同模块可能为同一个类型提供各自可见的扩展。只记住 `T = Box`，有时还不够。

### 3. 静态分派

回到 `Left` 和 `Right`。

```jiang
Int main() {
    read(Left()) + read(Right())
}
```

检查泛型定义时，Jiang 可以先在 IR 里保留对协议方法的引用。下面省略了签名和属性。

```text
jiang.call @read::@T::@get(%value)
```

等到实例化，就可以把这个引用换成具体的方法。

```text
read<Left>                     read<Right>
    │                              │
    ▼                              ▼
直接调用 Left.get              直接调用 Right.get
    │                              │
    19                             23
```

在 Core IR 里，两个实例中的调用分别类似这样。

```text
core.func.call @Left::@get(%value)
core.func.call @Right::@get(%value)
```

**编译时已经确定了调用目标，这就是静态分派。**

还有一个好处。假如优化器把这几个短函数内联，看到的就可能只剩下 `19 + 23`，甚至直接得到 `42`。

静态分派省去了运行时选择方法的步骤。能否连函数调用本身也省掉，还要看优化结果。

### 4. 如果希望同一个函数接收不同的实现呢？

我们换一种写法。

```jiang
Int read_any(Value.Any& value) {
    value.get()
}

Int main() {
    Left a = Left();
    Right b = Right();

    read_any(Value$.ref(a)) + read_any(Value$.ref(b))
}
```

注意，`read_any` 没有类型参数 `T`。两次调用传入的参数类型都是 `Value.Any&`。

`Value$.ref(a)` 创建了一个借用视图。通过这个视图，`read_any` 可以使用 `Value` 规定的能力，同时借用原来的对象。

可是，既然两次进入的是同一份函数正文，参数类型也一样，第一次怎么得到 19，第二次又怎么得到 23 呢？

### 5. 方法表（VTable）

可以把这个视图想象成随身带着两样东西。

```text
Value.Any&
├── receiver    这次操作的是哪个对象
└── vtable      这个对象使用哪张方法表
```

这里把调用方法的对象叫作接收者（Receiver）。只画出我们关心的 `get` 这一项，两次调用传进去的内容大致如下。

```text
第一次调用                       第二次调用

receiver ──► 对象 a              receiver ──► 对象 b
vtable   ──► Left 的方法表        vtable   ──► Right 的方法表
             └── get 入口                     └── get 入口
                   ↓                               ↓
               Left.get                        Right.get
```

解释一下最容易误会的地方。程序每调用一次 `get()`，都要拿字符串 `"get"` 去查一遍方法名吗？

不用。**编译器已经知道 `get` 在表中的位置。** 这个位置叫作槽位（Slot）。

用伪代码写出 `read_any` 内部的调用过程，大致只有两步。

```text
method = value.vtable[get 对应的槽位]
result = method(value.receiver)
```

第一步取得函数入口，第二步把原对象作为接收者传进去。这就是间接调用，在 Core IR 里可以用 `core.func.call_indirect` 表达。

**调用时通过传入的视图取得具体方法，这就是动态分派。**

### 6. 为什么接收者和方法表要分开？

想象两个同类型的对象。

```jiang
Box a = Box(n = 19);
Box b = Box(n = 23);
```

它们执行的是同一份 `Box.get` 代码，读取的却是各自的 `n`。

```text
视图 A ──► 对象 a，n = 19
      ╲
       ╲
        ├──► 共享的 Box 方法表 ──► Box.get
       ╱
      ╱
视图 B ──► 对象 b，n = 23
```

方法表决定执行哪段代码，接收者决定这段代码访问哪份数据。同一种实现的多个视图可以共享一张只读方法表。

### 7. 静态分派和动态分派怎么选？

| | 静态分派 | 动态分派 |
|---|---|---|
| 本课的写法 | `read<T: Value>(T value)` | `read_any(Value.Any& value)` |
| 编译时知道什么 | 具体实例调用哪个实现 | 调用哪个协议方法、读取哪个槽位 |
| 典型调用 | 直接调用 | 通过方法表间接调用 |
| 代码复用 | 不同实参可能生成多份正文 | 多种实现可共用调用方正文 |
| 适用场景 | 按具体类型生成和优化代码 | 用统一接口处理不同类型的对象 |

这里还有一个细节。泛型也能写成 `read<T: Value>(T& value)`，通过借用接收对象，依然可以静态分派。

所以，判断分派方式时，光看有没有 `&` 是不够的。要看这个调用点怎样取得具体的方法入口。

### 8. 动态分派能在编译期执行吗？

可以。还记得上一课的 Core IR 解释器吗？

当它执行到间接调用时，也可以根据当前视图找到方法入口，再进入对应的函数。Jiang 的动态视图测试就让同一段代码在编译期和运行期各执行一次。

这里有两个独立的问题。

- **静态分派还是动态分派**，问的是方法入口如何确定。
- **编译期还是运行期**，问的是这段代码什么时候执行。

所以，`comptime` 里面也可以发生动态分派。

---

最后再看一眼最开始的那行代码。

```jiang
value.get()
```

如果 `value` 来自已经绑定具体类型的泛型实例，编译器可以直接写出目标方法。如果它来自 `Value.Any&`，编译器可以写出从哪个槽位取方法，再把哪个接收者传进去。

同样一行 Jiang 代码，最后可以得到两种不同的调用指令。

下一课可以继续讲 **闭包（Closure）**。一个函数返回以后，它里面定义的另一个函数，为什么还能记住外层函数的局部变量？

---

<a id="lesson-14"></a>

## 第十四课　闭包（Closure）

假设我们写了一个函数，它返回另一个函数。

```jiang
@life()
Fn<Int>^ make_answer(Int value) {
    return new { [value] => value };
}

Int main() {
    Fn<Int>^ answer = make_answer(42);
    return answer();
}
```

先别急着看那些符号。想一想这两行代码的执行顺序。

```jiang
Fn<Int>^ answer = make_answer(42);
return answer();
```

执行到第二行时，`make_answer` 已经返回了。它的参数 `value` 也已经离开了作用域。

那 `answer()` 是从哪里读到 42 的？

### 1. 闭包究竟带走了什么？

先把 `make_answer` 调用两次。

```jiang
Fn<Int>^ a = make_answer(19);
Fn<Int>^ b = make_answer(23);
```

两个闭包执行的代码完全一样，为什么 `a()` 返回 19，`b()` 却返回 23？

因为每次创建闭包时，都会为这次捕获保存一份数据。这份数据叫作**环境（Environment）**。

```text
闭包 a ──► 环境 A  { value = 19 }
      ╲
       ╲
        ├──► 同一段代码  return env.value
       ╱
      ╱
闭包 b ──► 环境 B  { value = 23 }
```

可以先记住一个简单的公式。

**闭包 = 可以执行的代码 + 这段代码需要的外部数据。**

再回头看最开始的写法。

| 写法 | 含义 |
|---|---|
| `Fn<Int>` | 不接收参数，返回一个 `Int`，可以重复调用 |
| `^` | 这里表示调用者拿到闭包的所有权 |
| `new` | 为这个拥有型闭包创建堆环境 |
| `[value]` | 按值捕获。这里的 `Int` 可以复制，于是把整数复制进环境 |
| `@life()` | 声明返回的闭包没有从参数带出借用 |

所以，`make_answer` 返回后，原来的参数可以消失。**闭包读的是自己环境里保存的那份 42。**

### 2. 闭包记住的是创建时的值，还是后来修改的值？

先猜一下，这段代码会返回多少？

```jiang
Int calculate() {
    Int x! = 10;
    Int n = 1;

    Fn<Int, Int> read = { n => x + n };
    Fn<Int> saved = { [x] => x };

    x = 31;
    read(n) + saved()
}
```

两个闭包都用到了 `x`，区别只有捕获方式。

```text
创建时

read  ──► 借用外层的 x ──► 10
saved ──► 环境里保存的副本   10

执行 x = 31 以后

read  ──► 借用外层的 x ──► 31
saved ──► 环境里保存的副本   10
```

所以 `read(1)` 得到 32，`saved()` 得到 10，最终结果是 **42**。

这里还有一个小细节。外层有个 `n`，为什么 `read` 没有捕获它？

因为 `{ n => x + n }` 里的 `n` 是闭包自己的参数。直到执行 `read(n)` 时，外层的 1 才作为实参传进去。

**判断捕获时，编译器要弄清楚每个名字究竟指向哪一处声明。**

### 3. Jiang 怎么把捕获变成 IR？

还记得第七课的独立 Body 吗？闭包的函数体有自己的 Body，不能直接拿外层 Body 的 SSA Value 来用。

那两个 Body 怎么传递数据？

我们把刚才的 `read` 拆开。下面是教学伪代码。

第一步，创建闭包时，把需要的外部数据装进环境。

```text
env = { x_ref = 借用外层的 x }
```

第二步，给闭包生成一个独立函数，悄悄在参数列表前面加上环境。

```text
原来看到的参数     read(n)
实际入口的参数     read_entry(env, n)

read_entry(env, n) {
    x = 读取 env.x_ref 指向的位置
    return x + n
}
```

第三步，调用 `read(1)` 时，编译器把这个隐藏参数一起传进去。

```text
entry = read.table.call
result = entry(read.env, 1)
```

是不是很像上一课的动态分派？

```text
Trait 方法调用      method(receiver, 参数...)
闭包调用            entry(environment, 参数...)
```

上一课传入接收者，让方法知道操作哪个对象。这一课传入环境，让闭包知道去哪里找捕获的数据。

Jiang 0.7 的同步栈闭包实现会先收集显式捕获，再按首次使用顺序补上隐式捕获。创建处按这个顺序打包字段，闭包入口按同一顺序取出字段。调用方只需要知道公开的 `Fn` 签名。

### 4. 如果想修改外层变量呢？

对于这里的普通局部变量，Jiang 提供了几种捕获方式。

| 写法 | 闭包获得什么 |
|---|---|
| `{ => x }` | 默认共享借用，直接读取外层的 `x` |
| `{ [x] => x }` | 按值捕获，捕获可复制的整数时保存副本 |
| `{ [ref x] => x$.get() }` | 显式取得共享引用 |
| `{ [ref! x] => ... }` | 显式取得独占引用，可以写回外层位置 |

例如，我们做一个计数器。

```jiang
Int main() {
    Int n! = 19;

    Fn<Int> step = { [ref! n] =>
        n$.set(n$.get() + 1);
        n$.get()
    };

    step();
    step();
    return n;
}
```

第一次调用把外层的 `n` 改成 20，第二次改成 21。两次调用都结束后，外层就能读到 21。

如果在两次调用之间，又从外面取得一个与它冲突的独占借用呢？

第二次调用还要使用环境里保存的引用，所以第一次调用结束时，这份借用仍然有效。所有权检查必须把这段时间也算进去。

### 5. 放到堆上就一定安全吗？

现在把第一节的例子稍微改一下。

```jiang
@life()
Fn<Int>^ make_bad() {
    Int value = 41;
    return new { => value + 1 };
}
```

这里明明也用了 `new`，为什么 Jiang 仍然要报 `borrowed_value_escape`？

看看函数返回时发生了什么。

```text
返回前

堆上的闭包环境 ──借用──► make_bad 里的 value = 41

返回后

堆上的闭包环境 ──借用──► 原来的位置已经失效
```

**堆环境可以活得更久，它借用的对象却有自己的生命周期。**

这个例子只需要把整数带出去，因此可以改成按值捕获。

```jiang
return new { [value] => value + 1 };
```

还要留意，如果 `value` 本身就是一个引用，复制引用也只会得到另一份引用。编译器仍然需要追踪它最终指向的对象。

### 6. 捕获的东西需要析构怎么办？

假设闭包按值接收了一个不可复制的资源。按照 Jiang 的语言设计，资源的所有权会移入闭包环境，外层就不能再使用原来的值。

现在又有一个问题。闭包第一次被调用时，能把资源从环境里移走吗？

```text
第一次调用    从环境中移走资源
第二次调用    环境里的资源已经没了
```

这就是 `Fn` 和 `FnOnce` 的区别。

- **Fn** 可以重复调用。闭包体不能直接移走下一次调用仍然需要的捕获字段。
- **FnOnce** 调用时会消费闭包，因此可以把按值捕获的资源移出去。即使一次也没调用，丢弃闭包时仍要清理它拥有的资源。

这里有两个独立的问题。能不能把闭包带出当前作用域，要看环境由谁持有、里面的借用能活多久。能不能再调用一次，要看调用是否消费闭包。

**当前实现有个边界。** 0.7 重构中的同步栈闭包路径目前只接受可复制值的按值捕获，遇到不可复制值会报 `unsupported_capture`。上面关于资源转移的部分讲的是语言规则，拥有型和一次性闭包还需要在这条重构路径上分别验收。

---

最后再回到最初的问题。

一个函数返回以后，它里面定义的另一个函数为什么还能记住外层变量？

因为创建闭包时，编译器已经把它需要的数据放进了环境。以后每次调用，这份环境都会作为隐藏参数传进去。

理解闭包时，可以顺着三个问题往下看。

1. **捕获了谁？** 找到外层的具体声明。
2. **带走了什么？** 一个值、一份共享借用，还是一份独占借用？
3. **谁负责让它活着？** 检查环境的所有者、借用来源和最后一次使用。

下一课可以继续讲 **生命周期（Lifetime）和 `@life` 契约**。如果闭包借用的是调用者传进来的对象，外层函数返回后，这份借用能不能跟着闭包一起返回？

---

<a id="lesson-15"></a>

## 第十五课　生命周期（Lifetime）和 `@life` 契约

上一课，闭包借用了外层函数的局部变量。函数一返回，局部变量就消失了，所以这份借用不能跟着闭包一起返回。

现在把变量往外挪一层，放到调用者那里。

```jiang
@life(return: input)
Fn<Int>^ make_reader(Int& input) {
    return new { [ref input] => input$.get() };
}

Int main() {
    Int x = 42;
    Fn<Int>^ read = make_reader(x$.ref());
    return read();
}
```

执行 `read()` 时，`make_reader` 明明已经返回了。为什么这次可以读到 42？

**因为闭包借用的是 `main` 里的 `x`。只要这份借用仍然有效，闭包就可以带着它离开 `make_reader`。**

这是按 Jiang 语言规则写的教学示例。0.7 重构中的拥有型闭包仍在分项验收，这个例子没有实际编译验证。

### 1. 到底是谁的生命周期？

把上面的程序按执行顺序画出来。

```text
main 开始
│
├── 创建 x = 42                         ┐
│                                       │
├── 调用 make_reader                    │
│   ├── input 指向 x                    │ x 仍然存活
│   ├── 闭包环境保存对 x 的借用          │
│   └── 返回闭包，形参 input 离开作用域   │
│                                       │
├── 调用 read()，读到 x 的值 42          │
├── 清理闭包                            │
└── x 离开作用域                        ┘
```

这里有两个容易混淆的东西。

- `input` 是 `make_reader` 函数里的一个参数。
- `x` 是这个参数指向的对象，属于 `main`。

`input` 已经是引用了。`[ref input]` 沿用它指向的对象，闭包不用保存形参 `input` 自己的地址。

所以，即使中间经过好几次函数调用，编译器始终要追问一句话。

**这份借用最终指向哪里的存储？**

### 2. `@life(return: input)` 怎么读？

先把闭包拿掉，看一个最简单的函数。

```jiang
@life(return: input)
Int& identity(Int& input) {
    return input;
}
```

把冒号读成“可以借用自”，就很好理解了。

```text
return   ←   input
返回值        允许的借用来源
```

这个契约对函数两边都有用。

**检查函数体时**，编译器要验证每条返回路径，确保返回的借用符合声明。

**检查调用者时**，假设看到下面这行代码。

```jiang
Int& r = identity(x$.ref());
```

编译器只要读取签名上的契约，就能把 `r` 的来源追到 `x`。即使 `identity` 定义在另一个文件里，也不必为了这次调用重新分析它的正文。

还记得第九课吗？这就是为什么普通调用的所有权检查也可以只依赖对方公开的签名和契约。

### 3. 写了 `@life`，就能让局部变量活得更久吗？

试着把参数里的 `&` 去掉。

```jiang
@life(return: input)
Int& bad(Int input) {
    return input$.ref();
}
```

这次调用者传进来的是一个整数值。假设调用者写了 `bad(x)`，函数得到的是一份自己的整数副本。

```text
identity(x$.ref())     返回的引用 ──► 调用者的 x

bad(x)                 返回的引用 ──► 函数里的 input 副本
                                      函数返回时失效
```

哪怕两个整数都是 42，它们占据的也是两个不同的位置。

`@life(return: input)` 只能传播 `input` 已经携带进来的借用。普通 `Int` 没有携带任何借用，因此上面的写法仍然会被拒绝。

**契约可以描述借用关系，不能延长对象的寿命。**

### 4. Jiang 怎么追踪借用来源？

先猜一下，这个函数的返回值可能来自 `left` 吗？

```jiang
@life(return: right)
Int& last(Int& left, Int& right) {
    Int& value! = left;
    value = right;
    return value;
}
```

虽然 `value` 一开始指向 `left`，但走到返回语句之前，它一定已经被改成指向 `right`。

```text
第一次写入    value ──► left
第二次写入    value ──► right
返回时        结果  ──► right
```

所以只声明 `right` 就够了。

现在把第二次写入放进一个条件分支。

```jiang
@life(return: left & right)
Int& choose(Int& left, Int& right, Bool change) {
    Int& value! = left;
    if change {
        value = right;
    }
    return value;
}
```

这次情况就不同了。

```text
            value 指向 left
                   │
                change
               ╱      ╲
            true      false
             │          │
          改为 right   保留 left
             ╲          ╱
              返回 value
```

运行时只会返回其中一个引用。调用者通过这份契约看到两种可能，所以使用返回值时，两个来源都要保持有效。这里的 `&` 表示两份寿命约束都要满足。

Jiang 0.7 把这件事拆成两项分析。

| 分析 | 要回答的问题 |
|---|---|
| 来源分析 | 从这个引用往回追，可能到达哪些参数、局部变量或字段？ |
| 活跃性分析 | 从当前执行位置往后看，还有哪些路径会用到这份借用？ |

来源图按 **SSA Value 和其中的借用字段**记录关系。同一个结构体里的两个引用字段，可以分别指向不同的对象。遇到分支汇合时，编译器还要考虑各条路径传来的来源。

把两项分析结合起来，编译器才能判断，在某个位置移动、销毁或独占借用一个对象，会不会影响后面还要使用的引用。

### 5. 闭包已经成功返回，还会出问题吗？

假设我们再包一层函数。

```jiang
@life()
Fn<Int>^ bad_reader() {
    Int x = 42;
    return make_reader(x$.ref());
}
```

这次 `make_reader` 还是原来那个正确的函数。问题出在哪里？

```text
返回的闭包
    ↓ 环境里保存的借用
make_reader 的 input
    ↓ 对应这次调用的实参
bad_reader 里的 x
    ↓
bad_reader 返回时失效
```

闭包可以安全地离开 `make_reader`，却不能继续带着这份借用离开 `bad_reader`。

这里的 `@life()` 声明返回值不从函数参数带出借用。编译器仍然会检查局部变量有没有逃逸。

若闭包只需要记住数字 42，就可以像上一课那样按值捕获 `[x]`。如果它必须读取原对象，就需要让原对象的所有者活得足够久。

### 6. 闭包其实有两次返回

这是我觉得最容易混淆的地方。

第一次是调用工厂函数，得到一个闭包。第二次是调用这个闭包，得到它的计算结果。

```text
make_reader(input) ──► 返回一个闭包
                              │
                           read()
                              │
                              ▼
                          返回一个整数
```

第一节里的 `read()` 返回的是普通整数。即使随后销毁闭包和原来的 `x`，已经读出来的 42 仍然可以使用。

那如果第二次返回的也是引用呢？

```jiang
@life(return.r: return.v)
Fn<Int& r, Int& v>^ make_identity() {
    return new { value => value };
}
```

这里的 `r` 和 `v` 是给闭包的返回值和参数起的名字。

- `return` 指 `make_identity` 返回的那个闭包。
- `return.v` 指将来调用闭包时传入的参数。
- `return.r` 指那次调用返回的引用。

因此，`@life(return.r: return.v)` 的意思是，将来调用这个闭包时，结果 `r` 可以借用自参数 `v`。

```jiang
Int x = 42;
_ f = make_identity();
Int& result = f(x$.ref());
```

想想看，创建 `f` 的时候，`make_identity` 根本没有收到 `x`。直到执行 `f(x$.ref())`，这份借用才传进去。

这和第一节创建闭包时就捕获 `x`，是两种不同的来源关系。

---

以后看到一个带 `@life` 的函数，可以先问自己两个问题。

1. **借用是什么时候传进来的？** 创建闭包时，还是调用闭包时？
2. **最后一次使用这份借用时，原来的对象还在吗？**

只要把这两件事分清楚，就容易理解为什么有的闭包可以安全返回，有的闭包即使放在堆上也会被拒绝。

下一课可以继续讲 **`@region` 和结构体里的生命周期**。如果一个结构体同时借用了两个对象，我们只取出其中一个字段，另一个对象能不能提前销毁？

---

<a id="lesson-16"></a>

## 第十六课　`@region` 和结构体里的生命周期

上一课，一个函数返回了一份借用，我们用 `@life` 说明它来自哪里。

现在，假设函数一次返回两份借用，把它们装进同一个结构体。

```text
pair
├── left  ──► x = 42    一直活到函数结束
└── right ──► y = 2     离开内层作用域就销毁
```

如果以后只用 `pair.left`，能不能让 `y` 先销毁？

**可以。只要后续操作只需要 `left`，而且它的借用不依赖 `right` 的来源，`y` 就可以先离开作用域。**

更有意思的是，哪怕 `pair` 这个变量还在，你也可以等 `y` 销毁之后，再去读 `pair.left`。

### 1. 一个结构体可以有几份生命周期？

先定义一个结构体。

```jiang
@region(a, b)
struct Pair {
    @life(a)
    Int& left;

    @life(b)
    Int& right;
}
```

这里有三行标注，分开看就很简单。

- `@region(a, b)` 给 `Pair` 声明了两个公开的借用位置，分别叫作 `a` 和 `b`。
- `@life(a)` 把字段 `left` 携带的借用绑定到 `a`。
- `@life(b)` 把字段 `right` 携带的借用绑定到 `b`。

```text
字段名          公开位置          这次借用的对象

left  ───────►    a    ───────►  x
right ───────►    b    ───────►  y
```

这里的 `a` 和 `b` 可以分别追踪。至于它们具体指向谁，要看这一次怎么构造 `Pair`。

还记得第六课的 Region 吗？那个 Region 容纳的是 IR 里的 Block。这里的 `@region` 描述的是类型携带的借用，两者恰好用了同一个词。

### 2. 两份借用怎么穿过函数调用？

我们写一个函数，把两个引用装进 `Pair`。

```jiang
@life(return: (x, y))
Pair make(Int& x, Int& y) {
    return Pair(left = x, right = y);
}
```

上一课我们见过 `@life(return: x & y)`。现在把 `&` 换成逗号，加上一对括号，含义就变了。

| 写法 | 含义 |
|---|---|
| `@life(return: x & y)` | 对于一个返回引用，使用它时要同时满足 `x` 和 `y` 的寿命约束 |
| `@life(return: (x, y))` | 对于这里的 `Pair`，第一个位置 `a` 对应 `x`，第二个位置 `b` 对应 `y` |

接下来，我们只取左边的引用。

```jiang
@life(return: pair.a)
Int& pick(Pair pair) {
    return pair.left;
}
```

注意这两行为什么写得不一样。

```text
函数体里     pair.left    读取实际字段
契约里       pair.a       说明返回的借用来自哪个公开位置
```

这样，即使调用者看不到 `pick` 的函数体，也能知道返回值只依赖 `pair` 的第一个位置。

### 3. 另一个对象现在可以销毁了吗？

把刚才的两个函数连起来。

```jiang
Int exercise() {
    Int stable = 42;
    Int& answer;

    {
        Int other = 5;
        answer = pick(make(stable$.ref(), other$.ref()));
    }

    return answer$.get();
}
```

先看 `make`，再看 `pick`。

```text
stable ──► make 的 x ──► pair.a ──► pick 的返回值 ──► answer
other  ──► make 的 y ──► pair.b
```

沿着 `answer` 往回追，只能追到 `stable`。

所以离开内层作用域时，`other` 可以销毁。临时的 `Pair` 也已经用完了。最后执行 `answer$.get()`，读到的仍然是 42。

这里取出的是一份指向 `stable` 的引用。它没有指向临时结构体里存放这份引用的那个字段本身。

### 4. 晚一点再取字段，结果一样吗？

我们把 `Pair` 留到内层作用域结束以后。

```jiang
Int exercise() {
    Int stable = 42;
    Pair pair;

    {
        Int other = 5;
        pair = make(stable$.ref(), other$.ref());
    }

    return pair.left$.get();
}
```

这次 `other` 已经销毁了，`pair` 却还在。

```text
pair
├── left  ──► stable    仍然有效
└── right ──► other     已经失效
```

直接读取 `pair.left` 可以通过检查。读取 `pair.right` 则会报 `borrowed_value_escape`。

现在来猜一道题。如果把最后一行换成下面两行呢？

```jiang
Pair another = pair;
return another.left$.get();
```

最终读的明明还是 `left`，为什么这次会报错？

因为第一行已经**按值使用了整个 `pair`**。把整个结构体交给 `another` 时，两个引用字段都要一起交过去，编译器必须检查两份借用。此时 `right` 的来源已经失效了。

这也解释了为什么上一节要在内层作用域里调用 `pick`。它的参数是 `Pair pair`，传参时要交出整个结构体。等 `pick` 返回以后，才只剩下返回引用所需的那份约束。

### 5. Jiang 在 IR 里怎么区分两个字段？

还记得第五课的 SSA Value 吗？一个 `Pair` 可以是一个 SSA Value，但它里面有两份借用。

如果编译器只记录“`%pair` 借用了 `stable` 和 `other`”，等到读取左边时，就不知道该保留哪一份了。

所以 Jiang 0.7 的来源分析还会记录值里面的借用位置。对于这个简单的 `Pair`，可以把来源图画成这样。

```text
(%pair, 0) ──► stable
(%pair, 1) ──► other

%answer ──► (%pair, 0) ──► stable
```

这里的编号按值内部的借用位置排列。遇到嵌套结构体时，一个字段里面还可能有好几份借用。

如果两条分支分别把不同的引用放进 `left`，编译器就要把两条路径都考虑进去。哪怕只有一条路径让 `left` 指向了即将销毁的 `other`，离开作用域后直接读取 `left` 也不再安全。

### 6. 两个位置一定互相独立吗？

还可以给它们加上一条关系。

```jiang
@region(a, b: a)
```

这里的 `b: a` 可以读成，**使用 `b` 时，`a` 也必须仍然有效。**

假设沿用最开始的字段绑定，但这次把两个对象的位置交换一下。

```text
left  ──► a ──► other     先销毁
right ──► b ──► stable    后销毁
```

现在 `other` 已经销毁了，还能读 `right` 吗？

- 声明为 `@region(a, b)` 时，可以。`right` 自己的来源仍然有效。
- 声明为 `@region(a, b: a)` 时，不可以。使用 `b` 还要求 `a` 有效。

这条约束有方向。反过来，只使用 `a` 时，单凭 `b: a` 这一条关系，并不要求 `b` 仍然有效。

如果还要通过 `make` 构造这个带约束的 `Pair`，它的契约也要跟着改成 `@life(return: (x, x & y))`。第一个位置来自 `x`，第二个位置要同时满足 `x` 和 `y` 的寿命约束。

---

回到最初的问题。一个结构体同时借用了两个对象，只使用其中一个字段，另一个对象能不能先销毁？

判断时可以按顺序问三个问题。

1. **这一行代码用到了什么？** 单独一个字段，还是整个结构体？
2. **这个字段可能借用了谁？** 沿着赋值、分支和函数契约往回追。
3. **它还依赖其他位置吗？** 看 `@region` 有没有声明额外的寿命约束。

只要后续操作都不再需要那个对象，借用检查就允许它先结束生命周期。至于对象实际什么时候析构，还要看它的所有者和作用域。

下一课可以继续讲 **析构（Drop）和清理路径**。假设一个结构体里有两个需要释放的资源，我们只移走了其中一个，函数返回时，编译器怎么知道还要销毁哪一个？

---

<a id="lesson-17"></a>

## 第十七课　析构（Drop）和清理路径

上一课，我们的 `Pair` 借用了两个整数。这次把 `&` 换成 `^`，让它真正拥有两个堆上的对象。

```jiang
struct Pair {
    Int^ left;
    Int^ right;
}

Int^ take_left() {
    Pair p = Pair(left = new 40, right = new 2);
    return p.left;
}
```

现在假设你是编译器。执行到 `return p.left` 时，你会怎么处理 `p`？

- 如果把两个对象都释放，调用者拿到的 `left` 就已经失效了。
- 如果两个都不释放，`right` 又没人管了。

Jiang 要做的是**把左边的所有权交给调用者，在函数返回前清理右边**。

问题是，编译器怎么知道一个结构体只剩下了一半？

### 1. 移动一个字段，谁来负责释放？

我们把函数调用补完整。

```jiang
Int main() {
    Int^ result = take_left();
    return result$.get() + 2;
}
```

先看 `take_left` 刚创建好 `p` 的时候。

```text
p.left  ──拥有──► 40
p.right ──拥有──► 2
```

然后执行 `return p.left`。因为 `Int^` 是不可复制的拥有者，按值返回会发生移动。

```text
p.left      已移出
返回值  ──拥有──► 40

p.right ──拥有──► 2
```

接下来，`take_left` 清理仍由自己持有的 2，再把返回值交给 `main`。

```text
main 里的 result ──拥有──► 40
```

最后，`main` 先算出整数 42，再清理 `result` 拥有的 40，最后返回 42。

注意，**移动 `p.left` 的时候，40 还活得好好的。变化的是谁负责在将来释放它。**

### 2. 编译器怎么记录一个结构体只剩一半？

这种操作叫作**部分移动（Partial Move）**。

还记得前面讲过的 Place 吗？`p` 是一个存储位置，`p.left` 和 `p.right` 是从它出发的两条字段路径。

对于这个例子，可以把编译器分析出来的状态列成一张表。

| 执行位置 | `p.left` | `p.right` | 能否把 `p` 当成完整值使用 |
|---|---|---|---|
| 初始化完成 | 有值 | 有值 | 可以 |
| 移走 `p.left` | 已移出 | 有值 | 不可以 |
| 给 `p.left` 重新写入一个值 | 有值 | 有值 | 可以 |

最后一行假设我们把相应的变量和字段声明为可写。

这里有个容易误会的地方。“已移出”描述的是编译器认定的所有权状态。即使原来那几个字节还留在内存里，程序也不能再通过旧位置使用这个值。

如果把开头的函数展开成教学伪代码，清理过程大致是这样。

```text
%result = move p.left
drop p.right
return %result
```

这条路径上，编译器已经知道左边一定被移走了，直接省略左边的清理就行。

### 3. 如果只有一个分支移走了字段呢？

现在给程序加一个条件。

```jiang
Void consume(Int^ value) {}

Void example(Bool take) {
    Pair p = Pair(left = new 40, right = new 2);

    if take {
        consume(p.left);
    }
}
```

`consume` 的函数体是空的，它还会做什么？

它按值接收了一个拥有者。函数结束时，参数 `value` 也要清理。所以走进这个分支，40 就会在 `consume` 返回前被释放。

```text
                p 拥有 40 和 2
                       │
                     take
                   ╱      ╲
                true      false
                 │          │
          移走 p.left       │
          consume 释放 40   │
                 │          │
              只剩 2     仍有 40 和 2
                   ╲      ╱
                   退出函数
```

到了汇合点，编译器遇到了两个不同的问题。

**第一个问题，能不能再读 `p.left`？**

不能。只要有一条可能到达这里的路径移走了它，就不能直接假定它还有值。

**第二个问题，退出时要不要清理 `p.left`？**

这就得看实际走了哪条路径。永远清理会导致重复释放，永远跳过又会导致泄漏。

### 4. Drop Flag 是什么？

Jiang 0.7 的清理代码可以为这种位置生成一个布尔标志，通常叫作 **Drop Flag（析构标志）**。

你可以把它理解为一个问题，当前位置还欠着一次清理吗？

用伪代码展开刚才的函数。

```text
left_live = true

if take {
    left_live = false
    consume(move p.left)
}

drop p.right

if left_live {
    drop p.left
}
```

为什么 `right` 先清理？因为 Jiang 对结构体字段按声明的逆序执行自动析构。这里先声明 `left`，后声明 `right`。

现在两条路径都可以算清楚了。

| 条件 | 在 `consume` 里释放 | 在 `example` 退出时释放 |
|---|---|---|
| `take = true` | 40 | 2 |
| `take = false` | 无 | 先 2，后 40 |

两次执行中，每个对象都恰好释放一次。

这个例子里的 `right` 始终有效，无需根据 `take` 再做判断。也不用给每个 `Pair` 永久增加两个布尔字段。编译器可以在需要区分执行路径的函数里生成标志和条件跳转。

### 5. 什么叫清理路径？

假设我们在函数中间写了一条提前返回。

```jiang
Int^ choose(Bool first) {
    Pair p = Pair(left = new 40, right = new 2);

    if first {
        return p.left;
    }

    return p.right;
}
```

这次两个分支各自返回，编译器可以在每个出口直接安排好清理动作。

```text
                 创建 p
                   │
                 first
               ╱       ╲
            true       false
             │           │
        移出 left     移出 right
             │           │
        清理 right    清理 left
             │           │
        返回 40 的    返回 2 的
          所有权        所有权
```

从准备离开作用域，到清理完仍由这个作用域负责的值，再到真正跳转或返回，这一段控制流就是这里说的**清理路径**。

还记得第六课的 Block 吗？编译器可以把清理动作插入原来的块，也可以生成新的块和条件跳转。

| 遇到的操作 | 需要考虑哪些清理 |
|---|---|
| 正常走到 `}` | 当前作用域仍持有的值 |
| `return` | 先算好返回值，再清理沿途退出的各层作用域 |
| `continue` | 清理本轮离开的作用域，保留下一轮还要使用的外层变量 |
| `break` | 清理退出循环时离开的作用域 |

还有一种情况容易漏掉。即使没有离开作用域，**覆盖一个已有的值，也可能触发清理**。

### 6. 如果移走以后又写回去呢？

把 `Pair` 的左字段声明改为 `Int^ left!;`，再看下面几行。

```jiang
Pair p! = Pair(left = new 40, right = new 2);
Int^ old = p.left;
p.left = new 100;
```

写入 100 的时候，需要先释放 40 吗？

不用。40 已经归 `old` 所有，`p.left` 在写入前是空的。

```text
old     ──拥有──► 40
p.left  ──拥有──► 100
p.right ──拥有──► 2
```

现在 `p` 又完整了，左字段也重新有了清理责任。

如果再执行一次 `p.left = new 200`，情况就不同了。这次左字段还持有 100。编译器要先算好右边的新值，再清理旧的 100，最后写入 200。

### 7. 为什么有些结构体禁止部分移动？

假设我们给最开始的 `Pair` 增加一个自定义析构方法。

```jiang
struct Pair {
    Int^ left;
    Int^ right;

    deinit(self) {
        // 清理时可能需要同时访问 left 和 right
    }
}
```

现在如果允许提前移走 `left`，等到执行 `deinit(self)` 时，传进去的 `self` 就可能缺了一个字段。

因此，Jiang 禁止从自身定义了 `deinit` 的结构体中单独移出字段。即使这个方法暂时是空的，也适用这条规则。

这里要区分两种情况。

- **字段自己的类型有 `deinit`**，可以把整个字段移走，由新所有者负责将来的清理。
- **外层 `Pair` 自己有 `deinit`**，外层析构需要一个完整的 `self`，因此禁止这种部分移动。

正常销毁一个完整的 `Pair` 时，先执行它自己的 `deinit`，再按声明逆序自动清理字段。

这也说明了为什么 Drop 和 `deinit` 要分开理解。Drop 是整个清理过程，用户写的 `deinit` 是其中可能出现的一步。

---

最后再回到最初的问题。移走一个字段后，编译器怎么知道还要销毁哪一个？

**它沿着控制流，按存储位置追踪每一份清理责任。**

能在编译时确定的，就直接生成相应的清理动作。到了汇合点仍然需要区分实际路径的，就可以用析构标志保留这份信息。

下一课可以继续讲 **`defer` 和自动析构的执行顺序**。如果一个函数里既有局部资源，又有几条 `defer`，中途还执行了 `return`，究竟谁先执行？

---

<a id="lesson-18"></a>

## 第十八课　`defer` 和自动析构的执行顺序

上一课，我们知道了编译器会在函数返回前清理仍然持有的资源。

现在，假设你自己也写了几条 `defer`，而且它们和资源声明交错在一起。

先猜猜下面这段代码会按什么顺序输出。为了方便观察，我们用教学伪代码，假设 `Resource("A")` 在析构时打印 `A`，`mark(1)` 在执行时打印 `1`。

```jiang
Int example(Bool early) {
    defer mark(1);
    Resource a = Resource("A");

    defer mark(2);
    Resource b = Resource("B");

    if early {
        defer mark(3);
        return 42;
    }

    defer mark(4);
    return 7;
}
```

调用 `example(true)`，你觉得会打印哪一种？

```text
①  3 B 2 A 1
②  3 2 1 B A
③  B A 3 2 1
```

答案是 **②，先打印 3、2、1，再打印 B、A，最后调用者拿到 42。**

为什么资源 `b` 明明比 `defer mark(2)` 更晚创建，却排在它后面清理？

### 1. 把两类清理分开看

对于这个例子，可以想象编译器在维护两张清单。

```text
已经登记的 defer          已经创建的局部资源

    mark(1)                      a
    mark(2)                      b
    mark(3)
```

遇到提前返回时，执行顺序如下。

```text
算出返回值 42
      ↓
执行 mark(3)
执行 mark(2)
执行 mark(1)
      ↓
析构 b
析构 a
      ↓
把 42 交给调用者
```

两张清单各自倒着处理。如果把所有语句混在一起，按照源码顺序从下往上读，就会误选第一种答案。

还有一个细节。为什么没有 `mark(4)`？

因为程序走到 `return 42` 就离开了函数，根本没有执行到登记第四条 `defer` 的地方。

| 调用 | 执行的 `defer` | 自动析构 | 返回值 |
|---|---|---|---|
| `example(true)` | 3 → 2 → 1 | B → A | 42 |
| `example(false)` | 4 → 2 → 1 | B → A | 7 |

### 2. `return` 到底在 `defer` 前面还是后面？

看一个更小的例子。

```jiang
Int answer() {
    Int n! = 42;
    defer { n = 0; }
    return n;
}
```

这个函数返回 42 还是 0？

答案是 **42**。

一条 `return n` 可以拆成两个动作。先读取 `n`，得到要返回的整数。等清理结束，再把这个整数交给调用者。

用上一课的 IR 写法来表示，大致是这样。

```text
%result = load n       // 读到 42
store n, 0             // 执行 defer
return %result         // 返回之前读到的 42
```

还记得 SSA 吗？`n` 所在位置的内容可以改变，已经得到的整数 `%result` 仍然是 42。

如果返回的是引用，就要多想一步。提前确定了引用指向谁，并不等于复制了它指向的全部数据。

### 3. `defer` 记住的是当时的值吗？

我们再改一下例子。

```jiang
Int x! = 1;
defer trace.add(x);
x = 2;
```

假设 `trace.add` 会记录一个数字。退出这个块时，记录的是 1 还是 2？

答案是 **2**。

执行到 `defer trace.add(x)` 时，编译器知道这里的 `x` 指向哪一个变量。真正读取 `x`、调用 `trace.add`，要等到退出时。

如果想记录登记那一刻的 1，可以自己留一份副本。

```jiang
Int x! = 1;
Int saved = x;
defer trace.add(saved);
x = 2;
```

这也解释了为什么下面的写法有问题。

```jiang
defer trace.add(later);
Int later = 42;
```

虽然清理时 `later` 已经创建了，但登记这条语句时，这个名字还不可见。

可以记成一句话。**登记时确定用哪个变量，退出时才执行表达式。**

### 4. 内层的 `defer` 要等函数返回吗？

不需要。它等的是自己所在的块退出。

```jiang
defer mark(1);

{
    defer mark(2);
    defer mark(3);
    mark(4);
}

mark(5);
```

我们顺着代码走一遍。

```text
进入外层，登记 1
    │
    ├── 进入内层，登记 2、3
    │   执行 4
    │   离开内层，执行 3、2
    │
    ├── 执行 5
    │
    └── 离开外层，执行 1
```

所以输出顺序是 `4 → 3 → 2 → 5 → 1`。

如果内层还有一个局部资源，它也会在正常离开内层时完成清理，接着才会执行 `mark(5)`。这就是为什么第一节的两张清单要结合**这次究竟退出了哪些作用域**来理解。

| 遇到的情况 | 哪些 `defer` 会执行 |
|---|---|
| 正常走到 `}` | 当前块已经登记的 `defer` |
| `continue` | 离开本轮迭代所经过的各层块 |
| `break` | 跳出循环所经过的各层块 |
| `return` | 从当前位置一直退出到函数边界所经过的各层块 |

所以把 `defer` 写在循环体里，每一轮执行到它都会登记一次。即使这一轮中途 `continue`，该做的清理也会在下一轮开始前完成。

### 5. 既然 `defer` 在自动析构之前，里面就一定能使用资源吗？

看看这个例子。

```jiang
struct Item: Movable {
    Int value;
}

Int main() {
    Item item = Item(value = 1);
    defer { assert(item.value == 1); }

    Item moved = item;
    moved.value
}
```

登记 `defer` 的时候，`item` 明明还好好的。为什么 Jiang 会报 `use_after_move`？

把延迟的操作放到真正执行的位置，就很容易看出来。

```text
创建 item
登记 defer
把 item 移给 moved
算出返回值 moved.value
执行 defer，读取 item.value    ← 原位置已经移出
```

这里甚至还没开始自动析构，`item` 就已经不能用了。

同样的道理，如果 `return` 表达式本身移走了一个资源，后面的 `defer` 也不能再通过原位置读取它。

### 6. 编译器怎么实现这个顺序？

还记得第六课的控制流图吗？回到最开始的例子，编译器可以把两个返回出口展开成下面的样子。

```text
                  early
                 ╱     ╲
              true     false
               │         │
           准备 42     准备 7
           执行 3      执行 4
               ╲         ╱
                ╲       ╱
              ^exit(%result)
                执行 2
                执行 1
                析构 B
                析构 A
                返回 %result
```

这里为了方便阅读，把相同的清理步骤画成了一个共享的 Block。编译器也可以在两个出口分别生成这些操作。

这样就能理解，为什么普通的 `defer` 不一定需要在运行时维护一个存放回调的栈。只要编译时知道每个出口经过了哪些登记点，就能把相应的操作安排到控制流里。

Jiang 现有的 JIL 路径在处理带值的 `return` 时，先准备返回值，再逆序展开当前有效的 `defer`，然后为局部变量生成存储结束标记。后续处理会在这些位置插入实际的析构操作。

0.7 重构目录里也有一个很直观的测试。它先登记 `defer { n = 4; }`，再创建一个资源。这个资源析构时会执行相当于 `n = n * 10 + 2` 的操作。

```text
开始时         n = 0
执行 defer     n = 4
自动析构       n = 4 × 10 + 2 = 42
```

如果顺序反过来，最后只能得到 4。这个测试用一个整数就把两种顺序区分开了。

---

最后再回到最开始的问题。一个函数里既有局部资源，又有几条 `defer`，中途执行了 `return`，究竟谁先执行？

对于本课这样的普通局部资源，可以记住四步。

1. **先算好返回值。** 如果这一步移动了资源，原位置就失去了所有权。
2. **逆序执行这次退出需要处理的 `defer`。** 没走到的登记点不参与。
3. **逆序清理仍由这些作用域持有的局部资源。** 已经移走的值跳过。
4. **把准备好的结果交给调用者。**

下一课可以继续讲 **错误处理和清理路径**。如果函数执行到一半遇到错误，调用者又用 `try` 和 `catch` 接住了它，沿途的返回值、`defer` 和资源析构会发生什么？

---

## 延伸阅读

[IR 框架与方言扩展](ir-framework.md) · [Jiang 0.7 架构与实现边界](README.md) · [语言设计](../language-design.md)
