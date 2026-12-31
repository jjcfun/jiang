# Jiang 语言扩展与自定义方言

本文是 0.7 的迁移提案。沿用[语言设计](../language-design.md#L108)的公开语法能力和
[统一编译流程](README.md#统一主流程)。内建文档、汇编和清单使用静态目录模块，用户语法包由宿主按需编译并装载。

如果 DSL 只需要生成 Jiang 的结构体、函数或表达式，可以直接使用 [JIR 的共享构造方式](jir.md#谁来构造-jir)。
目标接口只涉及语言语义。下文的 `Syntax`、`Ast` 和解析辅助接口描述现有语言包协议，
迁移时由宿主衔接，DSL 作者无需学习内部方言。0.7 不新增插件 ABI。

## 从一个方言开始

先定义需要表达的语义、合法性条件和目标允许保留的操作。语言包可提供语法入口、方言定义、
分析或转换规则，三者可以独立使用。没有源语法的方言也能被 Pass 生成。
一个语言前端可以用多个方言，同一方言也可以被多个前端复用。

例如[流方言](../../test/compiler/ir/framework/stream.jiang)用元素类型和时钟描述流，
用 `signal.delay` 表示有状态的延迟。以下三步可以分别验证。

1. **定义和验证。** 宿主调用 [Context](../../src/compiler/ir/schema.jiang) 的 `dialect<stream.Signal>()` 取得方言句柄。
   方言定义类型、属性、操作、效果及局部验证器。`delay` 的输入和输出具有相同的流类型，
   延迟步数必须为正。该步只需要 IR，见[已有测试](../../test/compiler/ir/framework/run/dialect.jiang)。
2. **选择目标。** 图检查可以保留 `signal.delay`。执行目标需要有保持时钟和状态语义的实现。
   需要跨操作分析、查询定义或改变区域时用 [Pass](../../src/compiler/ir/pass.jiang)。
   局部替换交给 [ConversionTarget](../../src/compiler/ir/conversion.jiang)。
   未提供下降规则时可导出已验证的图，拒绝交付可执行文件。不能把延迟直接改写成恒等操作。
3. **选择来源。** 独立文件前端可以直接构造流图，已有 Pass 也可以生成同一种图。
   若需要 `#signal` 嵌入 Jiang，再定义它如何接收 Jiang 值、返回什么类型、有哪些副作用。
   可以先展开为有明确签名的普通调用。确需保留独立操作时，语义阶段在宿主检查过的边界内接入方言。

## 语法入口与方言的职责

| 层次 | 负责内容 | 流图中的例子 |
| --- | --- | --- |
| 语法入口 | 识别边界、解释源文本、把操作定位到源码 | 直接建图时可以省略 |
| 方言 | 定义类型、效果和局部验证规则 | `delay` 特化前后都要求端口的元素类型和时钟一致，步数为正 |
| 宿主 | 分配包身份、注册生产者、组装 Pass 并选择允许交付的操作 | 按时钟配置选择寄存器组或环形缓冲区 |
| 通用 IR | 管理结构、使用关系、验证回调、转换提交与请求版本 | 缺少规则或存在歧义时保留原图，失效时沿已记录的读取边撤回结果 |

[图与执行目标](../../test/compiler/ir/framework/run/dialect.jiang)使用同一份带反馈的流图。
图目标可以保留整个源方言。执行目标只允许保留图容器，并将延迟改写成有状态的目标操作。
转换沿用时钟、步数和反馈边，不能用纯恒等操作替代。这里验证到目标 IR，未实现设备执行器。

**静态组装和动态加载的能力范围不同。** 静态宿主可以组合计算规则、异步 Pass 和任意合法的操作树。
0.7 的动态方言[注册接口](../../src/std/ir.jiang#L30)提供 `unary` 和 `replace`，分别声明一元操作约束和按配置选择的替换。
[宿主](../../src/compiler/ir/extension.jiang)保存声明并组装转换。动态包不能通过该接口直接注册查询生产者、
安装任意异步 Pass 或持有可变 Region。下例的查询回调由静态宿主组装。

[可挂起的目标选择](../../test/compiler/ir/framework/run/stream_pass.jiang)从时钟配置读取选择器，
再按返回的键请求实际实现。配置可以引用其他配置，同一生产规则可重入。两次转换各自持有输出图，
通过宿主请求表共享一次计算。等待期间若选择器被改写，已完成的子请求仍可有效，
外层发布必须重新校验读取版本。切换分支后，编辑旧分支不会撤回新结果。
局部验证器只查看现有签名和属性，需要等待的事实由 Pass 或请求规则取得。

[流方言回调](../../test/compiler/ir/framework/run/stream_pass.jiang#L31)直接调用 `ask(key)`。
[宿主](ir-framework.md#转换阶段的请求边界)按独立根提供输入、目标和规则版本，保管读取列表并提交结果。
若选择目标时就要查询外部事实，宿主在选择之前认领阶段，通过
[`with_ask`](request-manager.md#依赖记录是自动的吗) 把同一个入口交给选择逻辑和后续 Pass。
一次性改写可以不发起查询。参与查询的方言描述计算并通过传入的 `ask` 读取外部事实。
只有需要跨进程取回结果时，宿主才需提供[稳定绑定](ir-framework.md#操作树的跨会话表示)。
静态宿主可以为附加语义要求[登记可恢复的请求](request-manager.md#恢复已登记的方言请求)，
更新实现时必须同步提供新的实现摘要。直接读取时钟、文件或其他隐式状态的规则应保持未登记。
原生后端的[转换阶段恢复](incremental.md#运行时引用与请求依赖)目前限于内建流程，登记语义请求不会自动启用插件 Pass 的跨进程复用。
声明式动态包仍由宿主执行规则，新增可执行回调的 ABI 不属于这项改动。

## 宿主如何组合扩展

注册以实际包身份为准，源码中的别名只选择入口。同一包的两个别名共享方言身份。
宿主负责装载与版本、分配身份、选择目标和组装规则。每条规则声明适用的输入与输出，
由宿主检查缺失、重复和歧义。先用普通模块静态组装，验证无需给
[Jiang 转换流程](../../src/compiler/jiang/conversion/context.jiang)追加按语言名称判断的分支。
首版动态装载接受声明式操作和替换规则。跨动态库的接口只交付有作用域的句柄和约定的操作，
不把编译器内部内存布局固定为公共 ABI。

方言的局部验证器同步检查已有结构。需要请求外部定义、布局或求值时，
由可挂起的 Pass 通过宿主提供的查询读取对应事实，保留实际读取的版本和源码位置。
生产者照常认领、等待、验证与发布。语言包不直接改写别人的根操作，也不维护独立请求表。
目标选择哪些操作可以保留，最终复核所有必需结果。自定义操作进入 Jiang 函数时，
必须在相应检查前说明类型、控制流、借用、移动和效果，或先降为已有检查能理解的操作。
没有相应契约时拒绝混用。

动态包目前可以声明同型一元操作、整数属性下界和一对一替换。任意验证函数、异步 Pass
和请求生产者仍由宿主静态组装。自定义操作进入 Jiang 函数的混合语义边界尚未开放。

## Conversion 与构造权限

宿主决定转换目标，规则声明输入、输出根和目标类型。Parser 持有正在构造的文件根，
嵌入块只在当前文件内转换。首个用例是内建 `#package`。当前实现把源码块展开为
`jiang` 声明序列，普通导入和包发现共享字段语法。扫描块边界与生成操作分开。

| 约束 | 负责方 |
| --- | --- |
| `Conversion` 的 Input 和 Output | 规定转换前后的根类型。输出根可以包含多个方言 |
| `Builder<Target>` 与 `Allows<D>` | 宿主传入目标，类型化构造方法要求目标支持其所属方言 D |
| `ConversionTarget` 和 IR 验证 | 复核最终保留的操作、结构、类型和属性，拒绝非法交付 |

语法目标只授予语法操作的构造权限。公共 IR 目标可以同时实现
`Allows<Func>`、`Allows<Arith>`、`Allows<Mem>`。同一 Trait 的实参必须参与匹配，
只声明前两项不能取得第三项，也不能在转发泛型约束时丢失参数。
有类型的构造方法共享插入点和任务所有权，不向规则暴露可变根操作或任意操作名的构造入口。
现有 `ConversionTarget` 继续负责运行时合法性，不能由一次静态类型检查替代。

文档扫描独立成包。汇编和包清单需要直接读取 Jiang 表达式，和解析器一起放在 Jiang 包里。
它们在加载用户依赖前就能使用，生成的操作仍由现有方言验证。

- [文档](../../src/lang/doc/doc.jiang)扫描原始字节，保存正文范围。读取时按文件修订去掉公共缩进并合并相邻文档。
- [汇编](../../src/compiler/jiang/syntax/asm/asm.jiang)借用宿主解析器读取类型和表达式。输出、输入、破坏寄存器各有独立属性列表，
  `volatile`、`memory`、`noreturn` 分别记录。语义层按目标检查寄存器，公共函数方言核对签名与属性结构，
  [LLVM 发射](../../src/compiler/backend/emit.jiang)按模板编号拼接约束文本。
- [清单](../../src/compiler/jiang/syntax/manifest/manifest.jiang)按字段解析，子表达式直接写入所属常量区域，
  [转换](../../src/compiler/jiang/syntax/manifest/convert.jiang)负责构造调用、数组、引用和常量声明。

内建清单入口借用文件解析器，接收宿主指定的
`Builder<jiang.ParseTarget>`，返回本次生成的声明。它复用普通表达式解析，在交付根操作时
由 [emit](../../src/compiler/ir/conversion.jiang) 检查 `Allows<D>`，核对根操作方言并验证整棵 IR。
目前编译器内部仍可用 `Operation` 构造子操作。该接口只供可信内建转换使用，尚未向用户包开放。
包图从[求值后的包信息](../../src/compiler/jiang/sema/type_check/package_info.jiang)读取根路径、包类型与依赖。
0.7 不接受生成器配置。

## 用户语法转换的位置

| 使用场景 | 扩展交付什么 | 谁验证 |
| --- | --- | --- |
| Jiang 中的 `#name` 或按扩展名导入的 Lang 文件 | 带原始位置的 Jiang 声明、成员、表达式、语句、类型、模式或属性 | 宿主核对角色和结构，随后进行普通 Jiang 语义检查 |
| 需要独立类型、操作、合法性规则或转换阶段的前端 | 宿主注册的方言操作及转换规则 | 相应方言和 Pass，最终按目标复核 |

目前第三方语法通过 [std.jiang](../../src/std/jiang/jiang.jiang) 交付语法句柄。宿主将结果写入 JIR，语言包无需了解内部方言。
[宿主入口](../../src/std/jiang/host.jiang) 仅导出回调表、默认扫描和根提交。跨库传递的大型聚合值通过地址读写。
D3.2.1 中上下文提供扫描、游标创建和诊断。Parser 读取片段，Builder 构造节点并接收切片，宿主负责提交。内建包语言复用通用 Conversion。
它不持有整个编译会话，不能修改别的文件或直接发布定义。
第二种扩展沿用[方言机制](ir-framework.md#方言体系)。需要查询布局、定义或求值的操作，
由语义阶段通过已有请求完成。解析时构造的导入只表示语法，未选分支中的导入不触发文件读取。

### 生成声明与输出文件

如果输入块已经给出了完整信息，可以在 `Syntax.convert` 中构造声明。
例如 [包描述转换](../../src/compiler/jiang/syntax/manifest/convert.jiang) 生成导入、私有数组和公开常量，
名字查找和类型检查沿用普通声明的流程。此时还没有解析完其他声明，不能枚举整个模块的已解析类型。

若转换取决于类型或布局，先保留表达意图的操作，在语义阶段取得所需事实，再按目标转换 IR。
下文的 `PassManager.convert` 处理已注册的操作和规则。它不提供旧版的模块反射接口。
生成文档或绑定文件需要明确的输入、输出和失败处理，0.7 建议使用独立工具。
编译器可以重复执行或复用转换结果，不能依赖 `convert` 恰好执行一次来写文件。

### 生成任务的依赖

**后续版本设想。** 0.7 继续拒绝公开 `reflect`、`@entry(generate)` 和清单中的 `generate` 配置。
将来恢复生成器时，由生成器选择任务粒度和输出名，宿主把反射查询和资源读取转交给
[当前任务的 `ask`](request-manager.md#可缓存计算怎样读取外部事实)。生成器无需手工组合输入指纹。

以生成文档为例，入口负责枚举声明并确定本轮输出集合。每页按生成器身份、用途和声明稳定身份定位，
宿主自动登记生成器实现及规则版本。各页只读取自己的签名、文档和用到的资源。

| 修改 | 需要重新处理的工作 |
|---|---|
| 只改 Foo 的实现，页面未读正文 | 复用 Foo 页面 |
| 改 Foo 的文档 | 重算 Foo 页面及其他实际读取这份文档的任务 |
| 增删声明 | 更新枚举和索引，生成新页或移除过期页，未受影响的页面可复用 |
| 新增可选样式文件 | 复核先前读到文件不存在的任务 |
| 修改生成器辅助函数 | 复核使用该实现的任务，等值输出允许下游继续复用 |

命中时仍须验证产物内容。新旧输出先组成完整的暂存集合，复核输入并确认全部成功后再统一发布。
失败保留上次成功输出。生成文件不在同一轮重新成为源码输入，转换回调也不直接写文件。

### 当前实现范围

D3.1 在包根识别 `@entry(syntax)`、`@entry(syntax, name)` 和 `@entry(dialect)`。
语义入口记录保留模块、符号和语法键。宿主仅按根文件显式语法键选择工厂，同一实现的多个键共享上下文，
独立文件只选择默认键。方言按声明符号登记，不能作为语法名调用。
用户工厂按 `Input`、`Output`、`Target` 和 `Construction` 检查 [Conversion](../../src/std/ir.jiang)。
同一 Trait 的 Context 和 Construction 由调用环境提供。内建清单使用内部 IR 上下文和构造器，
用户包只收到本次调用的 `std.jiang.Context<L>` 和非泛型 `std.jiang.Builder`。无状态[最小入口](../../test/rebuild/fixtures/syntax_named/root.jiang)
可以省略扫描和上下文工厂。

D3.3 在语法工厂所在的库内通过泛型约束检查根文件的各个 `@entry(dialect)` 声明。
宿主从规范化的清单路径、根文件路径和类型声明名逐级驻留符号，按符号取得 `ir.DialectId`。
显示名在动态库仍加载时复制到 Context。重复加载、切换语法入口和依赖别名不改变身份。
[跨库用例](../../test/compiler/jiang/ir/framework/run/dialect_libraries.jiang)对比同包不同入口和跨包同名声明。

### 宿主注册与转换

D3.4 将发现、激活、执行分开。包图记录依赖，宿主在 `Graph.load` 后调用
`Graph.activate(ctx, files, root, alias_name, diagnostics)` 显式选择纯方言包。
这里 `root` 是使用方的根文件，`alias_name` 是使用方绑定的语言名。混合包在构建语法工厂时也会激活。
纯方言包没有语法工厂，`#model.Signal` 仍按语法入口缺失处理。

[加载器](../../src/compiler/jiang/syntax/extensions.jiang)先检查 `jiang_host_version` 和 `jiang_registry_abi`，
缺少或不匹配时分别报 `lang_host_version_mismatch` 和 `lang_registry_abi_mismatch`。
两个版本来自 [std.ir](../../src/std/ir.jiang)。工具链宿主契约变化时更新前者，跨库接口变化时更新后者。
仅接受非空 UTF-8 显示名。`@life()` 排除参数借用，无法延长动态库常量区的寿命。

[纯方言示例](../../test/rebuild/fixtures/dialect_only/root.jiang)通过以下方法声明流操作和规则。

```jiang
public Void register(std.ir.Registry& registry) {
    registry.unary("delay", "stream", "ticks", 1);
    registry.replace("small", "delay", "register_bank");
    registry.replace("large", "delay", "ring_buffer");
}
```

`register` 默认空实现。Registry 仅在回调期间有效。宿主复制声明并检查同批操作重名和规则来源，
无效声明报 `lang_dialect_registration_failed`。同一 Context 按声明身份跳过已注册方言，修改声明需新建 Context。
纯方言库在激活返回前关闭，混合包的库随语法实例保留。宿主持有验证器，规则中只保留宿主句柄。

目标用 `ConversionTarget.include` 选择源方言、配置和目标方言，再交给 `PassManager.convert`。
上例要求输入输出为同一个流类型，且唯一的 `ticks` 属性含一个至少为 1 的整数。
目标方言提供 `register_bank` 和 `ring_buffer` 原型。规则沿用具体签名需要开启 `specialize_replacements`。
使用时缺少规则、规则歧义和属性不合法分别报告 `missing_rule`、`ambiguous_rule` 和 `dialect_constraint`。
[跨库测试](../../test/compiler/jiang/ir/framework/run/dialect_libraries.jiang)在库关闭后执行转换并核对失败时的原始 IR。
注册与转换发生在宿主，语言库不加入目标链接输入。

[包图](../../src/compiler/jiang/modules/graph.jiang)按清单身份保存别名和扩展名。同一语言包经两个别名
调用时共享上下文。显式映射替换默认短名，使用方提供的扩展名列表整组覆盖提供方的默认值。
[选择逻辑](../../src/compiler/jiang/syntax/extensions.jiang)保留清单和显式内建名。三斜线始终表示内建文档。
只有实际选中用户实现才会构建它。编译包含这类调用的源码会在宿主进程执行语言包代码，依赖必须可信。

[宿主构建](../../src/compiler/jiang/modules/extensions.jiang)在子会话中解析根文件的私有入口，
在内存里为具体类型追加工厂。入口所在文件需导入 `std`。宿主链接临时动态库，取得各个函数后移除临时文件。
大型聚合参数与结果通过地址传递。此接口面向同一工具链，不承诺跨版本二进制兼容。
编辑会话复用库前检查源文件、传递输入和构建模式。映射、调用源码或实现依赖变化时保守重建，
尚未实现按每个别名精确失效或跨进程缓存。

### 从旧语法入口迁移

1. 把语言实现放进 `type = .lang` 的包，在根文件 `import std;`，用 `@entry(syntax)` 标记默认入口。
   `@entry(syntax, query)` 增加具名入口。旧 Provider、`std.syntax` 和清单中的工厂名都已移除。
2. 实现 `std.jiang.Syntax`，用 `convert` 的参数 `Context&`、`Input&!`、`Construction&!` 访问当前块。
   [calc](../../test/rebuild/fixtures/calc/calc.jiang) 展示默认扫描和尾部检查。
   需要共享状态时实现 `Syntax<State>` 和 `@life() public State create_context(Session& session)`。
   同一实现的别名共享状态，每个块的扫描和转换使用同一实例。见[双别名入口](../../test/rebuild/fixtures/language/model.jiang)。
3. 将节点构造迁到 `builder`。单个类型化节点由 `builder.ast(value)` 提交，序列传入数组的 `[..]`
   或 `Vector.slice()`。普通语言包无需构造回调表。测试宿主时，大型聚合通过地址读写，
   见[转换回调](../../test/lang/lang_syntax/run/syntax_conversion.jiang)和[上下文](../../test/lang/lang_syntax/run/lang_context.jiang)。
4. 用当前工具链从源码重建动态库。旧库的版本拒绝由[跨库测试](../../test/compiler/jiang/ir/framework/run/dialect_libraries.jiang)检查。

### 构造和提交范围

[Builder](../../src/std/jiang/builder.jiang) 负责构造和封装，[宿主](../../src/compiler/jiang/syntax/blocks.jiang)
核对句柄来源、位置、子项和类别，[解析器](../../src/compiler/jiang/syntax/parse.jiang)检查插入点。

| 公开操作 | 宿主行为 | 行为用例 |
| --- | --- | --- |
| `integer`、`int_literal`、`name` | 十进制整数、变量引用，保留来源 | [别名和局部变量](../../test/rebuild/run/language_aliases/main.jiang) |
| `ast` 的九个重载 | 表达式、语句、声明、类型、模式、属性、成员、声明序列、成员序列 | [角色组合](../../test/rebuild/run/language_roles/main.jiang) |
| `identifier`、`named_type`、`method` | 标识符、简单名称类型、无参静态方法 | [方法构造](../../test/rebuild/fixtures/roles/roles.jiang) |
| `declarations`、`members`，两种序列的 `len` 和 `at` | 按原顺序读取、组合、提交，独立文件只接受声明或声明序列 | [包根](../../test/rebuild/run/language_root/entry.schema)、[组合示例](../../example/parser_composition/methods/methods.jiang) |
| `with_attributes` | 文档附着到成员，保留原句柄 | [嵌套成员](../../example/parser_composition/app/main.jiang) |

`builder.fragment`只消费本次片段。外层分隔符交给语言包，调用者应检查剩余 token。
括号内的逗号属于表达式。`builder.expand` 可取出嵌套语言和内建文档的结果；
`#jiang.asm` 交给原生语句解析。回退恢复试探诊断和构造结果，语言包自行管理输入位置和普通容器。
[编辑回归](../../test/compiler/jiang/ir/framework/run/language_edits.jiang)逐轮对照冷编译结果和诊断。

从仓库根目录运行 `python3 script/language_regression.py build/bin/jiangc`。脚本先核对
[语言包源码摘要](../../test/profile/language-packages.sha256)，用空缓存编译，再核对根文件的声明类别、
程序退出值以及失败输入的诊断代码、文件、行和列。比较两个宿主时分别运行同一命令，保持输入不变。

## Jiang 语法入口从源码到发布的目标

1. 文件解析任务根据调用位置和所属包选择语言。保留 `#package`、`#jiang.package` 和显式内建名。
   `#doc`、`#asm` 允许包内语言别名覆盖，`///` 直接选择内建文档。独立文件按包内扩展名映射选择，
   保留原文件和偏移。内建实现可直接链接，用户实现可动态加载，两者遵循相同的调用契约。
2. 同一语言实现按编译周期持有只读语言上下文，每个块独占一次调用的状态。
   `scan` 确定边界并保留必要的 token，`convert` 在同一实例上按位置构造结果。
   扫描器必须在语言正文之前交还控制权，避免把 Markdown 或用户文本按 Jiang 词法报错。
3. Parser 和 `std.jiang.Builder` 按相同规则构造 JIR。扩展可以按名字引用尚未解析的类型，
   也可以使用已取得的定义。宿主只接收返回结果用到的片段。例如两个分支即使都已构造，
   也各自属于 `if` 的一个分支。无需拼接 Jiang 源码或再维护一份 AST。
4. 嵌套块与 Jiang 片段共享本次解析的源码、块身份及保存点。显式回溯恢复语法修改、
   子项和试探诊断，废弃旧句柄。调用失败撤销未提交结果，保留实际错误。取消后丢弃候选，
   先释放块，再释放语言上下文及动态库。转换实例自身的外部副作用不在回溯范围内。
5. 文件任务完成角色、位置和 IR 验证，根据提交的 JIR 建立声明和隐式候选，再由现有解析请求发布。
   用户代码生成的名字可能从未出现在原始 token 中，文档正文中的名字也不应变成依赖。
   单个嵌套块没有独立的发布、缓存或调度队列。

## 包信息与插件发现

[内建转换](../../src/compiler/jiang/syntax/manifest/convert.jiang)把字段、依赖和具名块展开为普通导入、
构造表达式及公开常量 `info`。类型和默认值以 [PackageInfo](../../src/std/package_info.jiang) 为准。
隐式导入直接指向这个标准库模块，与用户通过 `std.jiang` 访问的类型共享定义身份。
依赖、语言和扩展名列表各自由文件私有常量持有数组，`info` 借用对应的切片。
语法保留包声明来源，不能凭名为 `info` 的普通常量认定包边界。

| 请求目标 | 所需结果 |
| --- | --- |
| 导出语法 | 展开后的声明。无需加载所声明的插件 |
| 普通导入 | 对 `package.info` 做正常名称解析、类型检查和按需求值 |
| 发现包依赖 | 请求同一常量的值，验证路径、包归属与依赖环，建立语言映射 |

首次读取包声明时内建语言可用。不能为了解析配置先加载该配置才会发现的用户语言。
若配置求值反过来需要该语言，报告实际依赖边。边界探测只区分普通文件、包和目录模块，不执行配置表达式。
清单使用独立的声明环境。普通文件与清单使用同一转换和常量请求，包图只在检查成功后读取冻结的配置值。

## 编辑、等待与失效

[文件请求](../../src/compiler/jiang/syntax/parse.jiang)记录源码修订。包里有语言映射时，文件还会读取整份映射，
包括别名、扩展名、提供方和构建模式。只有[实际调用插件](../../src/compiler/jiang/syntax/blocks.jiang#L507)的文件才登记实现版本。
实现的键由提供方清单路径和所选入口组成。宿主编译插件后核对全部源码修订，辅助函数也在其中。
因此文件只需读取实现本身，同包只写普通 Jiang 的文件可以继续复用。修改语言映射时需重新核对短名选择。

现有动态库的原生回调能直接访问宿主状态。即使源码没变，编辑会话也会撤回上轮用过的实现，
在本轮首次实际调用时重新加载并执行。受控的注册规则可以通过
[`ask`](request-manager.md#可缓存计算怎样读取外部事实) 读取资源、环境、目标配置和工具身份。
这项能力没有改变现有插件 ABI。

同一文件内的嵌套解析直接使用当前调用栈。需要构建其他包时由宿主请求对应产物，
在等待前释放共享写权限。依赖环、取消、接管和重试服从现有请求管理器。
上述编辑规则适用于同一会话。跨进程复用另需[核对插件实际输入](incremental.md#含插件的构建如何复用)。

## 迁移的判据

- 先对照手写普通常量和内建展开，验证整值传参、默认字段、数组与切片、源码位置和无效字段。
  普通导入和包发现共用常量求值，已移除清单专用字段操作和字面量提取。
  保留配置合法性、边界检查和包图。
- 用一个真实用户语言验证相同入口，覆盖嵌套、回溯、角色错误、独立文件及生成的隐式引用。
  更换别名、升级实现、修复构建失败均不改使用方源码，比较编辑和空会话的结果。
- `#doc` 生成模块或声明属性。`#asm` 生成带操作数及约束的语法表达式，目标合法性和副作用归后续检查。
  只有需要跨阶段保留且独立验证的语义才引入新方言。
