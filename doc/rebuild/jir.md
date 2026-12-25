# Jiang IR 的程序结构与交付条件

JIR 表示同一编译会话内由 Jiang 前端方言和适用的 Core 方言共同描述的程序。
程序查询借用同一会话的多份 Body。包发现、目标配置和源码修订是显式外部输入。

## 程序入口

[语义转储](../../src/compiler/pipeline/lowering.jiang) 依次读取绑定图、解析图和选中的函数正文。
用 [bound_paths](../../test/rebuild/run/bound_paths.jiang) 指定 `--function read --dump-sema-all`，
可以看到三个独立根。去掉选择条件后，同一对声明图可以服务多份正文。

| 已有根 | 内容 | 如何关联 |
| --- | --- | --- |
| `jiang.syntax.file` | 当前文件解析出的声明及源码位置 | 文件身份、修订、解析文法。可单独读取其声明子 Body |
| `jiang.sema.bindings` | 源文件模块、符号、导入、别名、重载链、声明头和形参 | 声明符号带有作用域。绑定记录所属模块，导入记录目标模块 |
| `jiang.sema.resolution` | 已解析签名、布局、实现选择和待复核的约束 | 按声明符号和实例实参关联，须区分定义与调用点 |
| `jiang.sema.func` | 某个函数的语义正文，可含 place、ownership 和 Core 操作 | 根签名引用函数符号，发布记录另存正文版本和依赖 |

[源码模块登记](../../src/compiler/dialect/jiang/sema/symbols.jiang) 中的 `source_module` 保存图内模块序号、
文件编号和可选的包根文件编号。这里的模块按源文件登记，语言中的目录模块另由
[包图](../../src/compiler/pipeline/package_graph.jiang) 解释。清单也占用文件编号，不能把模块序号当文件编号。
导入点和被导入的声明可以有不同的可见性。遍历时要保留这条边，不能先展开所有别名再检查访问权限。

**读取约定**　从一个入口及其有效的包图、绑定和解析结果进入程序。按模块列举声明，
按符号取得签名，再按需请求正文。名称查询返回可见的候选，调用表达式引用已选目标。
枚举声明不触发实例化。每次交付只依赖实际读取的结果，保留多 Body 和独立失效。
一个 Body 内的操作句柄不能直接索引另一份 Body，图重建后通过声明身份重新定位。

当前需求不要求实体包根。包图解释目录和清单，绑定图保存解释后的归属与边。
脱离会话传输整个包还需要符号重定位、源码修订匹配和正文加载协议，文本转储不承担这些职责。

```text
包图输入    入口包 ── 清单、配置和搜索路径 ── 目录模块 ── 入口文件及所选源文件
                                                  │ 文件身份、可选包根
绑定图      source_module ◀─────────────────────────┘
                ├─ 导入边 ──────────────────────────▶ 目标 source_module
                ├─ 模块别名 ── module_index ─────────▶ 目标 source_module
                ├─ 值别名 ── original ───────────────▶ 重载族首项 ── overload ──▶ 下一项
                └─ 声明 ── 父符号和嵌套区域 ────────▶ 成员、形参
解析图      声明符号 ──▶ 已解析签名、布局和约束       模板符号及实参 ──▶ 实例
语义正文    根签名 ──▶ 定义符号                       调用签名 ──▶ 选定定义或实例
```

入口源模块编号为 0。空文件也建模块。符号父链说明词法归属，绑定的 owner 说明声明文件，
两者都不能用调用点的位置替代。别名的可见性先于解引用检查，原重载族再按请求者逐项筛选。
上下文驻留符号和类型，当前图决定它们是否仍有定义。重建后从文件、作用域和名称重新查族，
再按当前声明头与实参选择。编辑可能改变重载顺序，旧符号即使仍能解码也不能证明旧结果有效。
同一 Body 内才可沿 Operation、Block 和 SSA Value 取值，改写后遵守该 Body 的失效规则。

### 跨根事实及有效期

下表省略操作的方言前缀。解析图的声明区域按命名空间组织，正文与声明分别发布。

| 权威位置 | 写入与验证 | 何时可读、何时重算 |
| --- | --- | --- |
| file 子 Body 的 alias、function、invoke、输入属性、Location 和表达式 SSA | [Parser](../../src/compiler/pipeline/parse.jiang) 或语言包构造，ir.verify | Parsed。文件、文法或展开输入变更时重取，原文另核修订 |
| bindings 的 source_module、extension_binding 上的 import_edge | 包图选文件，[Symbols](../../src/compiler/dialect/jiang/sema/symbols.jiang) 登记，重建核对模块与边 | 当前绑定完成后可枚举。清单或导入改绑须重验归属与查找 |
| symbol_binding、function_header、nominal_header、parameter 的 binding、声明属性及成员区域 | Symbols 写入，结构验证、解码和重建检查父子关系 | Resolved 查族。头、权限、别名或作用域变化撤回对应查找与签名 |
| resolution 的 declared、signature 键与 core.func.signature，obligation 的 generic_call、definition | [声明请求](../../src/compiler/dialect/jiang/sema/signatures.jiang) 和正文提交写入，按键复核签名符号及依赖 | 当前签名可独立读取。调用义务随所属正文撤回，签名相同不保证正文相同 |
| func 根和 call 的 core.func.signature、块参数、place 与 ownership 操作 | [函数转换与检查](../../src/compiler/pipeline/stages.jiang) 校验根、调用类型和所有权 | Typed 可检查，Checked 才交付检查结果。读取的签名、证明或正文版本失效时撤回相应结果 |
| core.generic.instance 的 declaration 和 arguments、特化后的独立正文 | 实例规划、替换与复核，Core 转换另查目标合法性 | Specialized 按模板与实参区分。模板或选择依据变化重算受影响实例，不改写模板 |

[overload_module](../../test/rebuild/run/overload_module.jiang) 的两个 invoke 分别写作
`dep.read(20)` 和 `read(22)`。绑定图中 dep 指向模块 1，入口 read 转发到该模块私有的
Bool 族首，下一项公开。解析图含两份 declared，main 的两个 call 都引用公开的 Int 签名。
完整转储还可能包含私有正文，不能用正文是否出现判断可见性。

## 阶段由前端定义

交付条件作用于某个定义、正文或实例的一次有效结果。一个程序中不同单元可以同时处在不同进度。
[Stage](../../src/compiler/pipeline/stages.jiang) 选择驱动输出，不能用来证明某个定义已经完成检查。

| 条件 | 消费者可以依赖什么 | 验证边界 |
| --- | --- | --- |
| Parsed | 有效结构、参数标签、来源及作用域边界 | Parser 生成文件根后调用 `ir.verify`，未绑定名字仍合法 |
| Resolved | 声明、候选集或可说明依据的依赖引用 | 名称查找检查作用域和可见性。重载仍可等待实参类型 |
| Typed | 类型、约束及可确定的调用目标 | 直接调用核对目标签名、参数和结果。普通未解析引用及歧义不得交付 |
| Checked | 当前单元所需的初始化、所有权、生命周期及相关约束检查成功 | 核对检查结果和输入版本。模板仍可记录必须由具体实参复核的条件 |
| Specialized | 一个指定实例已完成替换、选择及必要复核 | 实例关联模板及实参。只构造出实例 Body 尚不足以证明复核通过 |

[PassManager](../../src/compiler/ir/pass.jiang) 调用前端提供的转换和检查逻辑。
例如函数转换以语法根为输入，生成语义函数。所有权检查的输入和输出均为
`jiang.sema.func`。两者都能通过结构验证，检查结果还要经过发布流程。
[ConversionTarget](../../src/compiler/ir/conversion.jiang) 规定转换可以保留哪些操作、方言和重写规则。
[请求管理器](../../src/compiler/ir/requests.jiang) 记录生产、依赖、等待和撤回。等待中的任务尚无可交付结果。

**失效约定**　用查询要求的事实描述阶段。允许一次 Pass 同时完成名称绑定和类型推导，
允许只检查而不改写操作。若依赖失效，先撤回读取该版本的结果。语法仍有效时可重新使用原文件和声明，
无需从已经改写的操作反推拼写，也无需为每个阶段复制全部正文。

解析时 invoke 保留路径、位置和操作数，函数转换在调用点作用域结合参数及预期类型选解。
普通未绑定或歧义会诊断并终止交付。模板调用可引用外层形参，仍须有目标和约束依据。
请求等待只保存任务进度与依赖，恢复后继续检查，不产生表示「等待」的调用操作。
取消、诊断失败和版本过期都不能发布成功值。检查函数可依赖另一函数的签名而不读取其正文，
常量求值若必须读取对方的值，则由请求图检测实际依赖环。

## 一个模板与两个实例

```jiang
T identity<T>(T x) { x }
Int main() {
    assert(identity(true));
    identity(42)
}
```

将上面的代码存为 `example.jiang`，用同一个编译器分别观察以下输出。

| 命令选项 | 已验证的结果 |
| --- | --- |
| `--dump-syntax` | 两个函数声明。该命令输出文件中的子根 |
| `--dump-sema-all` | 一份 identity 模板正文、两条 generic_call 事实和两个带具体签名的调用 |
| `--dump-core` | main 和两份具体的 identity 正文，分别操作布尔类型与整数类型 |

[实例化计划](../../src/compiler/dialect/jiang/sema/specialization.jiang) 从模板和绑定构造替换，
[实例化入口](../../src/compiler/pipeline/convert.jiang) 还要处理依赖实参的借用、移动和操作数。
同一模板可以对应多个独立实例。调用已经选中目标时，实例正文未必已生成。
[外层泛型示例](../../test/rebuild/run/typed_call_boundary.jiang) 还展示了选中目标后实参仍依赖外层形参的情况。

因此可以将前四个条件视作定义上的渐进保证，用 Specialized 描述特定实例的交付条件。
这一解释保留五项验收要求，不要求为模板写入一个覆盖全部实例的最终阶段。
