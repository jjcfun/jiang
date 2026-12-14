# IR Framework 与跨语言方言复用

## 0.7 独立编译入口

[重建入口](../../src/compiler/rebuild.jiang) 复用词法、语法、源码位置和诊断存储。前端从 AST
按模块收集声明，调用通过签名引用被调函数，函数体拥有各自的 SSA 值。操作按目标逐级转换，
通过验证后由 LLVM 方言发射器生成 LLVM IR，再交给 Clang 链接。用户函数体不经过旧语义分析、
旧借用检查或 JIL。不支持的输入直接诊断。下文涉及 JIL 的实现记录描述对照编译器。

[驱动](../../src/compiler/rebuild/driver.jiang)创建独立的 [syntax.session.Session](../../src/compiler/syntax/session.jiang)。
它持有源码、符号、诊断和语言对象，保留语法回调需要的 IR 上下文。启动时只预登记关键字和内建语言名，
不创建 `CompilerStore`，也不向旧语义模型登记类型。各文件在本次解析期间借用 `Inputs`，
语言对象初始化时的驻留回调只访问符号表。见[会话隔离测试](../../test/compiler/syntax/run/session.jiang)。

对照编译器把自己的资源借给同一解析器，另外提供[只读的包数据](../../src/compiler/lang/provider_data.jiang)
供已加载的语言扩展查询。缓存仍由对照编译器的上下文管理。共享语法模块仍引用旧包索引和常量表的类型。
新入口能解析内建文档、汇编和包配置，尚未接入动态语言包的构建与加载。

### 重建入口的预置方言

[编译管线](../../src/compiler/rebuild/convert.jiang)登记九个方言。函数可以同时使用不同方言的操作，
例如用 `core.cf` 表示分支，在分支内使用 `jiang.place` 投影字段、用 `jiang.ownership` 转移所有权。

`jiang.lang` 是从 AST 构造高层 IR 时使用的 Jiang 语义方言。它保留需要按 Jiang 规则处理的操作，
例如函数调用、构造和强制求值。方言名标识操作的语义归属，同一阶段可以混用多种方言。
在 `comptime { add(20, 22) }` 中，已确定为 `Int` 的实参可以直接用 `core.arith.constant` 表示，
调用仍是 `jiang.lang.call`。被调函数体单独下降，只有函数体里的整数加法会变成 `core.arith.addi`。

| 层级 | 注册名 | 当前职责 |
| --- | --- | --- |
| Jiang | [`jiang.lang`](../../src/compiler/dialect/jiang/lang/lang.jiang) | 声明、符号、调用、强制求值、类型形参、实例、约束与寿命契约 |
| Jiang | [`jiang.place`](../../src/compiler/dialect/jiang/place/place.jiang) | 存储位置、字段和下标投影、解引用 |
| Jiang | [`jiang.ownership`](../../src/compiler/dialect/jiang/ownership/ownership.jiang) | 初始化、复制、移动、借用、来源传播、析构 |
| 公共 | [`core.func`](../../src/compiler/dialect/core/func/func.jiang) | 签名、函数、调用、返回、初始化区域 |
| 公共 | [`core.cf`](../../src/compiler/dialect/core/cf/cf.jiang) | 基本块间的跳转、条件分支和后继实参 |
| 公共 | [`core.arith`](../../src/compiler/dialect/core/arith/arith.jiang) | 数值类型、常量、运算、比较与转换 |
| 公共 | [`core.aggregate`](../../src/compiler/dialect/core/aggregate/aggregate.jiang) | 数组、元组、记录、枚举与可选值的结构和操作 |
| 公共 | [`core.mem`](../../src/compiler/dialect/core/mem/mem.jiang) | 存储、指针、切片、读写、分配和释放 |
| 目标 | [`llvm`](../../src/compiler/dialect/llvm/llvm.jiang) | 供 LLVM IR 发射器消费的目标操作 |

`builtin` 是框架基础构造的保留名称。闭包与异步是否拆分为独立方言尚待确立。
[外部语言方言示例](#一个语言包如何使用另一个包的方言)由各自的包提供，另行登记。

### 方言与编译期解释执行

方言负责定义操作、类型与验证规则。两条路径共享公共 IR，运行期路径再转换到 `llvm` 目标方言。

```text
公共 IR（core.*）
├─ 强制求值 Pass → 编译期值 → 在调用处物化
└─ 方言转换 → llvm 方言 → 发射器 → LLVM IR → Clang 编译链接
```

`llvm` 操作仍由本项目的 IR 框架表示。以[泛型方法](../../test/rebuild/run/nominal_comptime.jiang)为例，
编译期执行得到 42。运行期调用从 `core.func.call` 转换成 `llvm.call`，再由
[发射器](../../src/compiler/rebuild/emit.jiang)输出 LLVM IR 的 `call i64`。
该分层参考 MLIR 的[目标方言与导出流程](https://mlir.llvm.org/docs/TargetLLVMIR/)，
项目自有的方言与 MLIR 上游的操作集可以不同。

例如 `core.mem.buffer_alloc` 的解释语义创建逻辑存储，运行期实现使用目标布局计算字节数并调用分配器。
`jiang.lang.comptime` 表示独立的强制求值请求，下降到匿名的 `core.func.initializer` 后执行。
普通函数不必再生成一套编译期专用指令。

当前[驱动](../../src/compiler/rebuild/frontend.jiang)处理常量依赖、按需加载被调函数、静态地址与诊断。
[求值 Pass](../../src/compiler/rebuild/evaluate.jiang)内部按基本块执行操作。每次调用有独立的
SSA 值表和续接位置，一次求值共享逻辑地址空间、字段池和步数额度。帧仅记录被调函数体的索引，
查询可能扩容的缓存时重新取得借用。返回到静态常量池的内容必须可以重新物化。
[框架测试](../../test/compiler/ir/framework/run/rebuild.jiang)展示了外部方言降到公共操作后复用求值 Pass 和 LLVM 转换的路径。

#### 解释型语言的运行时边界

上图描述 Jiang 当前的编译路径。自定义语言可以选择在某层停止下降，由语言运行时执行这一层的
操作。只要每条可能执行的操作都有实现，就可以混合已支持的方言，无需引入统一的解释器方言。
比如动态加法在编译时可以保留为一个操作，执行时根据对象的实际类型分派。

- 直接执行 IR 时，解释器读取操作和区域，保存实参、当前块、局部值和调用帧。
  [StableHLO 参考解释器](https://openxla.org/stablehlo/reference)展示了这条路径。
- 需要独立运行时或紧凑指令格式时，可以继续转换到虚拟机方言，再导出字节码。
  [IREE 的虚拟机](https://iree.dev/developers/design-docs/vm/)在运行时加载模块并解释字节码。

转换规则决定程序的表示。执行器根据具体输入推进程序状态，同一个循环体可以执行多次。
编译期求值 Pass 可以复用执行器，单独限定可用资源、允许的效果和可带回程序的结果。
这两种运行时接入方式是扩展设计，当前独立入口只提供编译期执行和 LLVM 代码生成。

#### 求值请求、操作接口与静态性质

IR 框架沿用 Operation、Region、Block、Value 和 Attribute。源语言可用带区域的普通操作标记
必须求值的表达式，或直接向编译器发起查询。无需新增通用 IR 节点种类。

以 `comptime { f(3) }` 为例，下降可以把函数调用变成公共方言调用。即使转换完全成功，
结果仍可能是一次调用。求值服务根据输入执行函数，得到具体结果后，改写规则才能将原表达式
替换为常量。若已有折叠结果，可直接复用。转换规则可以调用求值服务，框架无需自行解释源语言。

执行算法封装在求值 Pass 内。单个操作有多种实现需要共享时，再考虑使用已有的操作接口机制。

| 层次 | 回答的问题 | 责任 |
| --- | --- | --- |
| 语言层的 `const` 和 `comptime` | 此处必须得到编译期值吗 | 发起查询，检查结果能否带回程序，失败时报告诊断 |
| 求值 Pass | 给定操作数和当前执行环境，这一步怎样执行 | Pass 管理帧、控制流、内存和预算，操作实现提供结果、控制转移或失败原因 |
| Trait 与效果声明 | 该操作有哪些静态性质 | 供验证与优化使用，例如纯操作不读写外部状态 |

只需为求值 Pass 最终遇到的操作提供执行语义。
纯操作可能缺少执行实现，整数除法也会因除数为零而失败。反过来，循环中写入求值帧内的局部变量
可以合法执行。整个表达式能否求值还取决于输入、实际控制流、允许的效果和最终结果，
因此不以单个 `Comptime` Trait 判定。常量折叠无法简化一项操作时，强制求值仍可继续下降和解释。

#### 自定义方言何时需要求值规则

默认只提供正常下降规则。判断能否在编译期执行时，沿转换链检查最终要执行的操作。
中间方言无需逐层实现解释器。以 `money.add → decimal.add → core.arith` 为例。

- 如果最后的整数运算和检查已经可执行，转换保留了精度、舍入、溢出等语义，就能复用现有执行器。
- 若 `decimal.add` 只会发射目标指令或调用运行库，先考虑为它增加到可执行公共操作的转换。
  运行期可以继续走原有优化路径。若展开代价过大或无法表达，可由 `decimal` 提供专门求值规则，
  供所有使用它的上层方言复用。两条路径需测试相同的边界值和失败行为。
- 若操作需要源语言独有的信息，例如根据类型查询币种名称，应在信息丢失前向宿主查询并改写为常量。
  只有语义必须保留到执行时，且下层无法表达时，才需要源方言自己的求值规则。
- 若操作只能访问运行期资源，例如读取实时汇率，则不承诺它可在编译期执行。
  强制求值实际需要该操作时应在源码位置诊断，普通运行期代码仍可发射。

这里的专门求值规则是可选的扩展方向。当前执行器通过重建入口的 `Pipeline` 识别操作，
尚无按方言注册解释回调或自动寻找备用下降路径的机制。现有测试把 `test.answer` 改写为
`core.arith.constant`，再分别解释和发射 LLVM。常量折叠可以减少执行工作，不承担完整的求值语义。

#### 常量与显式编译期求值

0.6.1 的 `const` 初始化由 `ComptimeEvaluator.ensure_const_value` 发起，按声明查询并缓存结果。
最外层 `comptime` 块在类型就绪后由 `check_comptime_block_value` 发起。
两者通过 `analysis.evaluate_checked_expression` 请求表达式 JIL，准备实例、借用和析构，
经验证后由 JIL 解释器执行。依赖形参的表达式推迟到实例就绪。具名常量可以供后续类型检查查询，
实例内的求值结果可以重新物化到调用点。

重建入口在需要值的位置构造独立的 `jiang.lang.comptime` 区域，用普通表达式规则生成内部操作。
通过类型、初始化和借用检查后，区域与内部操作一起下降。转换前后都检查入口无参数、正常出口
的返回值类型一致，陷阱出口无需返回值。求值 Pass 按实际控制流请求被调函数体。
显式块嵌入已经执行的求值区域时，
它使用当前帧的局部绑定。单独发起的请求只能捕获外部常量，运行时名字仍保留遮蔽关系。
字面量实参直接按目标类型解码，具名常量读取已求出的值，未绑定的泛型常量保留符号。
例如[局部常量与显式块](../../test/rebuild/run/const_param_evaluate.jiang)在实例确定后才执行。

使用[调用示例](../../test/rebuild/run/comptime_pass_call.jiang)检查各阶段。普通的 `--dump-lang`
在使用点看到已经物化的常量。新增的 `--dump-comptime` 单独输出求值期间实际下降的区域和函数体，
每份先输出源 IR，再输出公共 IR。已缓存的函数体不会因重复调用再次打印。
求值失败时不写出部分产物。打印的是转换记录，循环不逐次展开。

```bash
c=build/rebuild-0.7/dev/bin/jiangc
src=test/rebuild/run/comptime_pass_call.jiang
"$c" --dump-comptime "$src"
"$c" --function main --dump-core "$src"
```

| 位置 | 源 IR | 公共 IR |
| --- | --- | --- |
| 求值请求 | `jiang.lang.comptime` | `core.func.initializer` |
| 已定型的 20 和 22 | `core.arith.constant` | 沿用相同常量 |
| 对 add 的调用 | `jiang.lang.call` | `core.func.call` |
| add 中的加法 | `jiang.lang.add` | `core.arith.addi` |
| 正常返回 | `jiang.lang.return` | `core.func.return` |

求值后 main 只需返回常量 42。当前请求使用独立的 IR Body，通过返回值将计算结果写回调用方。
后续继续迁移以下职责。

- `jiang.lang` 在声明和显式块上记录必须求值的位置、预期类型和可捕获的绑定。模板保留待求值区域。
  普通表达式可以由优化器折叠。强制求值失败必须在源位置诊断。
- 查询层按声明或表达式、泛型实例、编译期环境和目标布局区分请求，跟踪依赖和循环。
  缺少实例绑定时等待实际请求，已有诊断的失败不再重复执行。缓存只保存可跨求值复用的内容。
- 反射等依赖宿主的操作通过语言方言请求，按需响应。沿用已有的结果导出规则，
  并扩展可生成的常量、聚合或静态路径。
- 编译期调用和运行期调用共享函数体与实例身份。分别跟踪求值依赖和运行期可达性，
  仅由编译期调用触及的私有函数无需作为 LLVM 发射根。

### 构建与验证

在仓库根目录用 0.6.1 stable 构建并验证独立入口。

```bash
BOOTSTRAP_RELEASE_VERSION=0.6.1 BOOTSTRAP_BIN="$HOME/.jiang/versions/0.6.1/bin/jiangc" bash script/build_rebuild.sh
bash script/test_rebuild.sh
c=build/rebuild-0.7/dev/bin/jiangc
"$c" --dump-signatures test/rebuild/run/range.jiang
"$c" --function sum --dump-core test/rebuild/run/range.jiang
for stage in ast lang core llvm; do
  "$c" "--dump-$stage" test/rebuild/run/calls.jiang
done
"$c" --emit-llvm test/rebuild/run/scalars.jiang
"$c" --function api.left.value --dump-core test/rebuild/run/module_calls.jiang
"$c" --function Box.update --dump-lang test/rebuild/run/method_update.jiang
"$c" --function bridge.read --dump-core test/rebuild/run/package_versions
```

`--dump-llvm` 输出方言操作，`--emit-llvm` 输出 LLVM 文本。独立入口目前处理多文件函数、
标量和记录值、字面量、算术、比较、位置实参直接调用和返回。仅做 `--check` 时可检查无入口的库文件。

- `--dump-signatures` 输出已登记的签名属性，仅在计算条件导入时按需构造函数体。`--function 名称` 可限定签名打印、
  `--check` 或方言打印的范围。仍会解析整个文件、收集全部声明。检查调用时只取被调函数的签名。
  发射 LLVM 文本和生成可执行文件时必须检查所有函数。
- [文件加载器](../../src/compiler/rebuild/modules.jiang)按导入方所在目录解析文件，按规范路径去重。
  每批先收集静态导入图，再登记新增模块的声明和签名，因此文件导入环可以调用彼此的函数。
  [模块名称空间](../../src/compiler/rebuild/names.jiang)使用 IR 符号作用域。限定路径逐段检查可见性，
  支持默认文件名、显式别名、声明别名、公开转导出和通配导入。转导出保留原声明身份，
  通配路径重复引用同一声明时去重，同名不同声明报错。见[模块调用](../../test/rebuild/run/module_calls.jiang)
  和[文件环](../../test/rebuild/run/module_cycle.jiang)。
- [条件导入](../../test/rebuild/run/module_conditional.jiang)复用常量求值的控制流、局部存储和函数调用。
  `jiang.lang.module_candidate` 产生 `!jiang.lang.namespace`，记录当前文件里的候选表达式。
  两侧分支均须通过类型检查。编译期求值器返回选中的候选后，加载器才解析对应路径或展开已有模块。
  该操作没有 LLVM 转换规则。新增模块可以继续选择依赖，具名和通配转导出沿用相同的可见性检查。
  [前向依赖](../../test/rebuild/run/module_conditional_forward.jiang)在其他选择完成后重试，
  整轮没有进展则报告缺失的名字。
- `--function` 可以从入口按公开路径选择函数。`--dump-ast` 仅解析入口文件。
  其他模式每次重新加载所有可达文件，签名变化会重新检查调用方。尚未接入持久化缓存。
  `main` 必须直接声明在入口文件内。
- 传入目录时，[配置读取](../../src/compiler/rebuild/manifest.jiang)遍历内置 `#package` 或
  `#jiang.package` 生成的 AST，读取静态包名、版本、类型、入口及具名依赖。
  [包加载器](../../src/compiler/rebuild/packages.jiang)按规范目录登记包，在加载配置时检查依赖环，
  源码使用依赖时才读取其入口。裸名字仅查所属包显式声明的依赖。不同目录里的同名包可以用别名区分，
  多个别名指向同一目录时共享声明及存储。版本字段用于记录和校验，依赖由本地路径指定。
  见[多版本共存测试](../../test/rebuild/run/package_versions/main.jiang)。
- 字符串目录导入要求相对路径和 `.module` 配置。[目录模块](../../test/rebuild/run/package_directory.jiang)
  可以引用宿主包的普通文件。外部文件只能通过入口访问目录模块，不能越过中间包直接导入内部源码。
  同时检查规范化的书写路径与符号链接指向的实际路径。配置和入口不能互相替代。
  尚未支持计算配置字段、读取 `package.info`、加载语言提供器及生成任务。
- [结构体声明](../../src/compiler/rebuild/records.jiang)先登记符号再按值解析字段，拒绝递归布局。
  条件导入可以提供签名和字段所需的类型。每轮先发布已知签名供条件求值，导入后再补齐其余声明。
  [公共聚合方言](../../src/compiler/dialect/core/aggregate/aggregate.jiang)以声明符号和有序字段类型
  标识记录，验证构造实参、字段索引和结果类型。字段名、默认值及可见性由 Jiang 解析。
- [元组](../../test/rebuild/run/tuple_storage.jiang)按元素类型和顺序得到 `!core.aggregate.tuple<元素类型...>`。
  `jiang.lang` 将空元组归入单元类型，单元素括号沿用内部类型。构造元组时按位置传递类型提示。
  整数字面量下标在构图时检查范围，读取时复用记录的提取操作，可写位置沿用
  [字段地址](../../test/rebuild/run/tuple_address.jiang)和确定赋值检查。元素中的引用、裸指针及单元值待接入。
- [定长数组](../../test/rebuild/run/array_storage.jiang)用 `!core.aggregate.array<元素类型, 长度>` 表示。
  长度与元素类型共同参与类型驻留。数组由 `pack` 构造，LLVM 使用 `[N x T]`，包括长度为零的情况。
  `T[_]` 的长度取自初始化字面量，空数组需已知元素类型。解构模式可以从右值补齐长度或元素类型。
  已知合法的字面量下标沿用静态提取或字段位置。其余下标按源码顺序求值一次，转换为无符号字长与长度比较。
  越界时编译期报告 `comptime_invalid_projection`，运行时进入陷阱块。合法路径经
  [动态位置](../../test/rebuild/run/array_index.jiang) `jiang.place.index → core.mem.index → llvm.index`
  得到元素地址，复合赋值和可变方法调用复用该位置。数组位置的可写性由根存储和沿途字段共同决定。
  [数组遍历](../../test/rebuild/run/array_loop.jiang)在循环前取得数组位置，复用半开区间的循环头和退出目标。
- [具名长度](../../test/rebuild/run/extent_names.jiang)按词法作用域解析。局部运行期绑定也遮蔽同名全局常量。
  布局需要的常量复用公共方言求值器，由 `jiang.lang` 检查整数范围。函数签名与布局可能相互依赖，
  每轮发布可用的声明，再重试缺失名字的项。签名查询只执行布局依赖的函数体和常量。
  `$.size()`、`$.align()` 和 `$.max_align()` 使用当前宿主目标布局。
- [整数和布尔哨兵](../../test/rebuild/run/extent_sentinel.jiang)作为第三个类型参数参与数组身份。
  `pack`、下标和遍历只处理逻辑元素，LLVM 发射时为 `[N + 1 x T]` 写入末尾常量。
  [静态枚举载荷](../../test/rebuild/run/extent_payload.jiang)与直接构造的数组使用相同布局。
  [字符哨兵](../../test/rebuild/run/literal_sentinel.jiang)复用同一存储规则。聚合哨兵待接入。
- [Char](../../test/rebuild/run/literal_scalar.jiang) 使用 `core.aggregate.tag` 保留名义类型和 UInt32 表示。
  语法层检查转义及 Unicode 标量个数，Jiang 前端约束字节上下文、比较、模式与转换。
  `core.aggregate` 和 `core.mem` 只按底层整数位宽验证标签哨兵。
- [字符串字面量](../../test/rebuild/run/literal_pool.jiang)按解码后的驻留符号共享只读静态字节数组。
  数组布局补一个末尾零，内容中原有的零仍计入长度。切片和裸指针复用该数组的地址。
  [推断长度](../../test/rebuild/run/literal_infer.jiang)和[显式零哨兵](../../test/rebuild/run/literal_terminated.jiang)
  两种按值初始化通过常量池构造独立的数组值。
- [借用切片](../../test/rebuild/run/view_values.jiang)用 `!core.mem.slice<元素类型, 写权限[, 哨兵]>` 表示。
  `jiang.ownership` 在数组位置上生成 `borrow_slice`，用 `reborrow_slice` 表示同一视图的重借用。
  直接绑定已有可写切片用 `move_slice` 转移能力。所有权检查通过后，它和重借用共享运行时表示。
  `subslice` 生成普通切片。`suffix` 只接收起点，保留[原末尾的哨兵](../../test/rebuild/run/owned_slice_tail.jiang)。
  [指定终点的截取](../../test/rebuild/fail/owned_slice_cut.jiang)不能凭原序列的哨兵为新末尾作保证。
  `slice_length` 取逻辑长度，`slice_index` 返回元素位置。各操作依次转为
  `core.mem` 和 `llvm` 的同名操作。宿主 LLVM 使用 `{ ptr, i64 }`，编译期求值保存存储单元、偏移和长度。
  [编译会话的常量池](../../src/compiler/rebuild/constants.jiang)在导出只读切片时把求值器地址换成静态路径。
  再次构图复用取址、数组借用和截取操作。[元素借用](ownership.md#切片元素中的借用)的来源关系由所有权方言保存。
  对区间按无符号数检查 `起点 ≤ 终点 ≤ 长度`。数组与切片允许在下标等于长度时读取已声明的哨兵。
  写入、安全借用和遍历只涉及逻辑元素。取裸地址可以到达尾后。
- [裸指针下标](../../test/rebuild/run/literal_offset.jiang)在 `unsafe` 中通过 `core.mem.pointer_index`
  得到元素位置，沿用指针的写权限。LLVM 按元素步长发射 `getelementptr`。编译期求值保留分配根、
  偏移和只读位，从类型读取末尾哨兵，拒绝越界、失效地址和对静态字符串的写入。
  运行时裸指针不携带边界。与旧版的差异见[字面量兼容性](literals.md)。
- [按程序点检查借用](ownership.md)使用 SSA 使用链和控制流计算活跃集合，规则归属 `jiang.ownership`。
- [借用分析](../../src/compiler/dialect/jiang/ownership/loans.jiang)对普通引用和切片共用一张来源图。
  直接调用按签名查找返回来源，普通函数可推断唯一的借用参数，方法优先关联引用接收者。
  多个来源可用 `@life(return: left & right)` 指定。局部存储不能随借用返回给调用方。
- [普通引用](../../test/rebuild/run/loan_call.jiang)使用 `jiang.ownership.shared` 和
  `jiang.ownership.exclusive`，借用和解引用沿用方法接收者的操作。已有独占引用直接绑定到另一个局部名时，
  `move_ref` 转移访问权限。传参可临时重借用。编译期返回的字段引用跟随底层根存储的寿命。
  共享引用允许通过原位置直接更新值，但仍会阻止新的独占借用。经父引用写入需等待子引用的最后一次使用。
- [共享引用位置](../../test/rebuild/run/loan_slot.jiang)和[独占引用位置](../../test/rebuild/run/origin_exclusive.jiang)
  按控制流连接读取点可达的写入版本。`reborrow_slot` 临时使用独占权限，转交绑定用 `move`。
  整值覆盖截断旧来源，循环重新执行定义也结束上一轮的值。来源唯一时可区分不同静态字段，动态下标与切片区间按可能重叠处理。
- [词法作用域](../../test/rebuild/run/capture_scope.jiang)在首次转换前检查。前端记录每个块构图时产生的操作范围
  和所属存储。不可变绑定需要取址时，物化位置跟随原绑定。借用分析沿使用链检查来源是否已离开作用域。
  引用槽的版本活跃性检查是否越过作用域边界，避免[下一轮循环](../../test/rebuild/fail/capture_iteration.jiang)
  继续读取上一轮的局部借用。
- [契约解析](../../src/compiler/rebuild/lifetimes.jiang)在声明上查找[元组位置名](../../test/rebuild/run/product_named.jiang)，
  输出按公开位置绑定的来源。定长数组对外使用元素的生命周期形状，函数体内为各个下标分别跟踪写入。
  [多维下标](../../test/rebuild/run/product_grid.jiang)只合并动态维度对应的候选来源。
- [结构体借用契约](../../src/compiler/dialect/jiang/ownership/regions.jiang)将公开 region 解析为借用字段间的关系。
  直接调用根据签名逐位置传播来源，记录的打包、投影和整值移动沿用同一组字段编号。
  [嵌套记录](../../test/rebuild/run/region_nested.jiang)可以按名称重排公开位置。
- [引用与所指对象](ownership.md#引用与所指对象)分别记录地址和内部来源。独占字段传参时临时重借用，
  经共享路径访问时限制为只读。经引用写回借用字段和间接调用契约待接入。
- [可选值和枚举](ownership.md#可选值与枚举载荷)按活动载荷传播借用。各变体独立编号，整值写入更新所有位置。
  [布局计算](../../src/compiler/dialect/llvm/layout.jiang)递归使用调用方提供的地址类型判定，LLVM 方言无需依赖 Jiang 方言。
- [整值移动](../../test/rebuild/run/loan_reinit.jiang)使用位置的初始化数据流，记录每条路径是否可能已移出。
  移动时检查是否仍有活跃借用，重新初始化后恢复读取权限。枚举判别值转换只读标签。
- [部分移动](../../test/rebuild/run/path_nested.jiang)按局部根位置和静态字段路径跟踪。记录字段、元组元素和数组
  字面量下标共享规则。只为移出的路径及其祖先建树，按 64 个节点一批在控制流上求解。
  读取要求祖先和当前子树完整，移出只标记当前节点，写回只恢复被覆盖的子树。动态下标保守检查整组元素。
  [循环回边](../../test/rebuild/fail/path_continue.jiang)与分支合流均保留可能已移出的路径。
- 按值传递和 [Self self 方法](../../test/rebuild/run/path_method.jiang)按类型选择复制或移动。
  `!Movable` 沿按值存储的字段与载荷传播。`$.move()` 可以消费可复制绑定。
  `unsafe` 内的 `$.forget()` 放弃清理义务，`$.drop()` 立即执行清理，两者都使源位置失效。
- [析构](../../src/compiler/rebuild/cleanup.jiang)为含有自定义析构的每个位置保留存活标志。按值参数在入口即存活。
  [移动和覆盖](../../test/rebuild/run/drop_overwrite.jiang)按静态路径更新标志，覆盖先完成右值求值再清理旧值。
  退出作用域时逆序处理局部绑定，[循环退出](../../test/rebuild/run/drop_loop.jiang)只清理本轮值。
  自定义 `deinit(self)` 在清理子字段前执行，要求完整的记录。记录和数组逆序清理，元组从左到右清理。
  [枚举和可选值](../../test/rebuild/run/drop_variants.jiang)仅在存活的分支通过 `jiang.ownership.load_tag`
  逐层判断活动成员。`jiang.ownership.drop` 验证原位置所属的记录与析构签名，经 `core.func.call` 降到 `llvm.call`。
  编译期与原生代码共享这些分支。标量裸指针字段保持指针布局，不允许编译期局部地址随聚合进入静态存储。
  需要析构的静态值、异常及异步退出仍待接入。
- [堆所有者](../../test/rebuild/run/heap_transfer.jiang)使用 `!core.mem.box<T>` 表示 `T^`。
  `jiang.ownership` 的 `heap_alloc`、`pointee` 和 `heap_free` 逐级转到 `core.mem` 和 `llvm`。
  推导绑定保留所有权，明确需要可复制的元素时读取堆位置。移动转交清理义务，释放前递归析构。
  清理分支仅在位置存活时读取当前句柄，覆盖和重新初始化后不复用旧指针。
  编译期分配独立于调用帧。原生分配遇到空指针时终止。递归记录布局待接入。
- [拥有型切片](../../test/rebuild/run/owned_slice_transfer.jiang)对应 `!core.mem.owned_slice<元素类型, 写权限[, 哨兵]>`。
  从数组或字符串字面量构造时，`heap_alloc` 接收完整数组并返回地址与逻辑长度。堆上只保存一份元素和可选哨兵。
  借用操作从持有位置读取视图，移动交接清理义务。源方言通过 `cleanup_slice` 在存活分支取回视图，
  按[逆序循环](../../test/rebuild/run/owned_slice_nested.jiang)递归析构各元素，最后释放缓冲区。
  [临时迭代源](../../test/rebuild/run/owned_slice_loop_drop.jiang)由整个循环持有，单次迭代退出不会释放它。
  拥有者和视图不能互相冒充，只有全局静态地址才能导出为常量。暂限可移动且不携带借用来源的元素。
  0.6.1 的 `x$.mut_ref()` 对拥有型切片尝试借用句柄，不能直接得到可写元素视图。
  新入口与单对象拥有者保持一致，可写位置可借出 [`T[]&!`](../../test/rebuild/run/owned_slice_mutable.jiang)。
  使用共享视图期间禁止[覆盖所有者](../../test/rebuild/fail/owned_slice_replace.jiang)或[原地写入](../../test/rebuild/fail/owned_slice_read.jiang)，
  [移动拥有者](../../test/rebuild/fail/owned_slice_live.jiang)沿用当前单对象拥有者的保守检查。
- [带标签的默认构造](../../test/rebuild/run/record_order.jiang)按源码顺序求值一次，再按声明顺序组装。
  这与对照编译器按字段顺序求值的行为有差异。写作 `Pair(y = visit(2), x = visit(1))` 时，
  新入口依次调用 `visit(2)`、`visit(1)`。省略的字段按声明顺序在声明模块的名字作用域中求值。
  允许有预期类型时写 `.(...)`。构造和读取由 `jiang.lang.pack/extract` 转为
  `core.aggregate.pack/extract`，再由 `llvm.pack/extract` 发射 `insertvalue`、`extractvalue`。
- [嵌套记录](../../test/rebuild/run/record_values.jiang)可按值传参、返回和合流。
  [局部与全局存储](../../test/rebuild/run/record_storage.jiang)支持整值读写。全局记录需要显式初值。
  检查 `Copyable` 字段约束及常量、全局和临时值的字段移出限制。可失败构造器和完整借用检查尚未接入。
- [无载荷枚举](../../test/rebuild/run/enum_storage.jiang)使用 `!core.aggregate.tag<声明符号, 整数类型>`。
  `jiang.lang.tag/discriminant` 经 `core.aggregate` 降到 `llvm`。各层验证底层整数的宽度与符号性，
  发射时只使用该整数。默认底层类型为 `Int32`，支持显式整数类型、成员简写、相等比较和 `is .case`。
  [模块别名](../../test/rebuild/run/enum_modules.jiang)保留原枚举的身份，判别值在声明模块中求值。
- 查询成员时从最近的显式值或已缓存值开始，按声明顺序填充连续隐式值。显式表达式复用编译期求值器，
  `jiang.lang` 按原值的符号和位宽检查[目标范围](../../test/rebuild/run/enum_limits.jiang)及递增溢出。
  全量检查按声明顺序检查重复值。签名查询和单函数检查不强制求值未依赖的成员。
  枚举全局变量要求显式初值。枚举方法和由整数构造可选值仍待接入。
- [带载荷的枚举](../../test/rebuild/run/payload_storage.jiang)使用 `!core.aggregate.sum<标签类型, 成员记录...>`。
  每个成员拥有独立的记录符号。声明次序确定布局索引，底层整数保存显式或隐式判别值。
  `inject` 和 `payload` 在三个方言中校验索引和对应的记录类型。构造时按位置求值，按源顺序执行一次。
  编译期值保存判别值、活动成员索引和该成员的字段。投影时校验活动成员。
- LLVM 发射使用标签和一段按最大载荷尺寸与对齐要求分配的共享空间。函数入口为构造和按值投影分配暂存位置，
  [嵌套静态初值](../../test/rebuild/run/payload_nested.jiang)按当前小端宿主的字段偏移写入。
  该布局用于当前支持的标量、结构体和枚举，跨目标布局和外部 ABI 仍待验证。
- [显式构造器](../../test/rebuild/run/constructor_flow.jiang)复用函数签名和按需构图。调用者分配目标位置，
  `jiang.lang.init` 验证第一个参数是所属记录的位置且结果为单元，构造完成后由 `jiang.ownership.move`
  移出结果。公共方言和 LLVM 分别使用普通调用及指针参数。支持无名和具名构造器，暂不支持堆构造。
- [构造器入口](../../test/rebuild/run/constructor_nested.jiang)先写入字段默认值。确定赋值分析按声明索引
  合并同一字段的不同投影。读取、取址和嵌套写入要先初始化对应字段。使用完整的 `self` 或正常返回时，
  所有必填字段都须已写入。不可变字段在任意路径上最多写入一次。
- 普通函数、方法和构造器共用[实参绑定规则](../../test/rebuild/run/constructor_order.jiang)。
  显式实参按源码顺序求值，之后按形参顺序补齐缺省值。默认表达式在声明模块中解析，显式传参时不执行。
  [跨模块调用](../../test/rebuild/run/constructor_module.jiang)可经类型别名选择公开构造器。
- [实例方法和类型函数](../../test/rebuild/run/method_type.jiang)在记录符号下登记，和普通函数共用签名、调用、
  按需构图和编译期求值。类型别名保留原方法作用域。通配导入只展开模块成员。
  可通过 `--function dep.Gauge.read` 单独请求[跨模块方法](../../test/rebuild/run/method_module.jiang)。
- [接收者](../../test/rebuild/run/method_update.jiang)在显式实参之前求值一次。`self` 和 `Self& self` 使用共享借用，
  `Self&! self` 要求可写位置。共享借用允许临时值。调用点用 `jiang.ownership.borrow` 借用已初始化的位置，
  方法体用 `jiang.ownership.deref` 取得原位置，两者都降为 `core.mem.alias` 和 `llvm.alias`。
  原生调用以指针传递接收者。直接调用检查接收者与其余实参的借用冲突。按值接收者和重载待接入。
- [嵌套字段写入](../../test/rebuild/run/field_update.jiang)要求绑定和路径中每个字段都可写。
  有存储的字段使用 `jiang.place.field → core.mem.field → llvm.field`，最终发射 `getelementptr`。
  纯值字段仍使用 `extract`。两条路径由公共聚合方言验证相同的布局、字段索引及结果类型。
  [复合赋值](../../test/rebuild/run/field_order.jiang)只解析一次左侧位置，在执行右侧前读取旧值，
  之后只写目标字段。取标量字段的裸指针也沿用这条位置链。
- [编译期字段地址](../../test/rebuild/run/field_alias.jiang)保留父位置和字段索引，始终从根位置访问最新的值。
  写入时只复制路径上的记录，其他副本仍指向原来的不可变字段序列。调用帧退出时字段地址随根位置失效。
- `Bool`、`Int`、`UInt` 和 8、16、32、64 位整数共用函数与运算的转换规则。字长整数与同宽
  定长整数有各自的类型。字面量按上下文确定类型，已定型的值不做隐式提升。
- `Float16`、`Float32`（`Float`）、`Float64`（`Double`）使用 `core.arith.f`。
  无上下文的浮点字面量默认双精度，十进制文本先解析为双精度，再按目标精度舍入。
  方言属性保留位模式。负号生成 `fneg`，六种比较沿用有序语义，含 NaN 的 `!=` 也返回假。
  整数直接转换为目标浮点精度。[浮点转整数](../../src/compiler/rebuild/floating.jiang)向零截断，
  运行时对 NaN、无穷及截断后越界的输入生成陷阱。常量求值时报告 `comptime_invalid_cast`。
- 数值间的 `$.as(T)` 沿用对应的数值转换，要求 `unsafe`。内建浮点的 `to_bits()` 生成
  `core.arith.bitcast`，只允许相同位宽的算术标量。求值器直接保留位模式，LLVM 生成
  `bitcast`。见[负零与 NaN 载荷测试](../../test/rebuild/run/float_bits.jiang)。
- 整数转换保留同宽位模式，扩展时按源类型选择符号扩展或零扩展，缩窄时保留低位。
  `UInt8(256)` 显式缩窄得到 0，`UInt8 n = 256` 则在构造字面量时报告越界。
- 普通运算和复合赋值共用[整数运算检查](../../src/compiler/rebuild/integer.jiang)。移位量可与左值
  不同宽，检查原始值后才转换。当前新入口对除零、有符号最小值除以或取余于 -1、负位移和
  超出位宽的移位生成显式陷阱。检查位于实际求值路径，短路跳过的操作数不会触发检查。
  这一运行时策略仍待语言层确认。
- `Void` 和 `()` 在方言中使用 `core.func.unit` 类型。LLVM 发射时略去零大小实参及结果，
  保留具有副作用的调用。`Void main()` 执行后宿主入口返回 0。
- 带值的 `if/else`、`&&` 和 `||` 使用 `core.cf` 分支，操作数按源码顺序求值。
  短路时只进入所选分支。嵌套分支从实际出口传值，LLVM 发射器按前驱将块参数写成 `phi`。
- [模式匹配](../../src/compiler/dialect/jiang/lang/control.jiang)复用 `core.cf` 分支。被匹配值只求一次，
  枚举判别值只提取一次。多个备选模式共享[分支入口](../../test/rebuild/run/switch_enum.jiang)。
  `switch` 与 `is` 支持枚举、布尔、整数及浮点字面量。穷尽检查按枚举成员身份去重。
  [提前退出](../../test/rebuild/run/switch_exit.jiang)的路径不向结果块传值。
  标量未匹配且没有 `else` 时走显式陷阱。
- [可选值](../../test/rebuild/run/optional_storage.jiang)用一位无符号判别值和两个匿名元组构成
  `core.aggregate.sum`。空值携带空元组，有值时元组中只有一个元素。每层 `T?` 保留自己的判别位。
  Jiang 方言识别该结构，普通枚举仍用声明符号确定身份。目标类型决定自动装入的层数。
  [可选模式](../../test/rebuild/run/optional_patterns.jiang)在匹配成功后展开一层元组载荷。
- [空值合并](../../test/rebuild/run/optional_coalesce.jiang)只在空值路径执行备用表达式。
  [可选链](../../test/rebuild/run/optional_chain.jiang)只在有值路径读取字段、计算数组下标、提取元组元素或调用只读方法。
  强制解包失败时执行陷阱，编译期报告 `comptime_inactive_payload`。
  可选值目前支持标量和无载荷枚举的逐层相等比较。聚合相等、指针及引用载荷仍待接入。
- [元组匹配](../../test/rebuild/run/tuple_pattern.jiang)与枚举载荷递归组合。元组本身只检查类型与元素数量，
  其中的字面量和枚举模式按顺序测试。[局部按值解构](../../test/rebuild/run/tuple_destructure.jiang)
  只计算一次右值，所有子模式检查完成后引入绑定。语法树区分空元组模式和通配符。
- [局部借用解构](../../test/rebuild/run/capture_nested.jiang)由 `ref` 和 `ref!` 分别引入共享及独占借用。
  类型标注检查元素类型。嵌套元组按原位置逐层投影，按值绑定读取可复制元素，独占借用保留原字段的写权限。
  [数组和切片循环](../../test/rebuild/run/capture_loop.jiang)在每次迭代中借用元素，继续使用同一套冲突检查。
- [载荷模式](../../test/rebuild/run/payload_alternatives.jiang)沿标签匹配的成功边读取字段，
  子模式失败时转到下一个备选模式。含字面量或嵌套成员筛选的模式不能单独覆盖整个外层成员。
  同一分支的备选模式必须绑定同名、同类型、可变性相同的值，按第一个模式的名字顺序传入块参数。
  [条件绑定](../../test/rebuild/run/payload_conditions.jiang)仅在成功路径可见，
  包括 `&&` 的右侧、`if` 的真分支、循环体及 `guard` 后续语句。载荷模式中的部分移动仍待接入。
- [载荷借用](../../test/rebuild/run/variant_nested.jiang)保留被匹配位置，`jiang.place.load_tag` 只读取判别值。
  成功边的 `jiang.place.payload_address` 按成员编号校验载荷类型。两项操作经 `core.mem` 降到 `llvm`。
  编译期沿路径检查活动成员并在写入时复制经过的聚合。原生代码按标签之后的共享存储取址。
  `ref!` 要求被匹配位置可写，名字后的 `!` 只允许重新赋值给绑定。借用模式里的 `x$.get()` 保留引用所指位置。
- [备选模式合流](../../test/rebuild/run/variant_pair.jiang)按同一条前驱边配对比较借用来源，支持跨分支重排字段。
  整体替换会使活动载荷引用失效，需等待最后使用点。跨调用的返回契约只记录根来源，
  因而对[包含枚举或可选值的聚合替换](../../test/rebuild/fail/variant_call.jiang)保守检查。
- `if`、`guard`、`while` 和 `for i in start..end` 共享分支操作。`return`、`break`、
  `continue` 终止当前块，只有仍能继续的路径参加合流。区间端点为 `Int`，进入循环前各求值一次。
  循环头用块参数接收初值和回边索引。`while` 回到完整条件的入口，`continue` 的目标随嵌套层次恢复。
- 有初值的不可变绑定直接引用 SSA 值。已初始化的可变形参和局部变量使用 `jiang.place.parameter`
  与 `jiang.place.local`，读写使用 `jiang.ownership.copy` 与 `jiang.place.store`。
  离开块后恢复外层绑定，对外层位置的写入仍然可见。
- 无初值的显式类型声明使用 `jiang.place.uninit` 或 `jiang.place.uninit_mut`。
  [确定赋值分析](../../src/compiler/dialect/jiang/ownership/initialization.jiang)在函数体通过结构验证后、
  位置操作转换前运行。同一个位置在所有到达路径上都已写入时才能读取。对不可变位置，
  任何到达路径上已有写入时都禁止再次赋值。复合赋值必须先读后写。声明位于循环内时每次重新开始。
  [单独写入字段](../../test/rebuild/run/field_deferred.jiang)不算作整值初始化。沿用位置的 SSA 使用链，
  在字段读取、指针取址和复合赋值的隐含读取处检查根位置。对照编译器漏检了最后一种读取。
  分析沿实际后继合并状态，不推断条件恒真、循环次数或不同条件间的逻辑关系。
  见[分支合流](../../test/rebuild/run/deferred.jiang)和[循环回边](../../test/rebuild/fail/deferred_continue.jiang)。
- 存储操作经 `core.mem` 降到 `llvm`，保持地址类型及其元素参数，发射时将地址表示为 `ptr`。
  `alloc` 只分配空间，`alloc_init` 还会存入初值，`load` 和 `store` 按元素类型访问。操作保留副作用顺序。
  栈空间按函数调用分配一次，循环中的初值仍按迭代重新计算并写入。
  见[存储测试](../../test/rebuild/run/storage.jiang)和[短路测试](../../test/rebuild/run/short_circuit.jiang)。
- 单层裸指针使用 `core.mem.ptr<元素类型, 写权限>`。`$.addr()`、`$.ptr()`、`$.mut_ptr()`、
  `$.as(T)` 和调用 `unsafe` 函数需要不安全上下文。取址要求已初始化，`$.mut_ptr()` 还要求可写。
  `$.get()` 和 `$.set(value)` 分别生成 `core.mem.read` 和 `core.mem.write`，写入要求可写视图。
  `core.mem.pointer` 取得位置的地址，`core.mem.view` 改变视图，发射到 LLVM 时两者复用原地址。
  运行期地址可以经机器字与整数互转。见[跨调用写入](../../test/rebuild/run/pointer_view.jiang)和
  [运行期整数地址](../../test/rebuild/run/pointer_number.jiang)。
- 标量和记录的 `const` 与 `comptime` 通过匿名的 `core.func.initializer` 区域求值。
  记录以不可变字段序列保存在当前编译会话中，跨调用返回时不依赖被调函数的局部存储。
  [求值器](../../src/compiler/rebuild/evaluate.jiang)执行经过类型、控制流和确定赋值验证的公共方言，
  只在实际调用时请求被调函数体。递归调用共享已验证的函数体，各自维护 SSA 值和存储。
  运行时使用已求出的常量，后端只改写函数体副本。见[递归与前向引用](../../test/rebuild/run/const_calls.jiang)。
- 全文件检查会验证全部常量和顶层 `comptime`。仅查看签名时只求值条件导入所需的依赖。
  运行期变量不能被单独的初始化器捕获。嵌套 `comptime` 共享外层求值中的变量，`return` 只退出当前块。
  每次独立求值当前限制为 10,000 个操作和 128 层函数调用，常量依赖深度上限为 128。
  支持单个布尔参数的 `assert`。尚未接入编译期反射。
- 同一求值中的各个调用帧共享存储编号。视图经过 `Void*` 仍保留实际元素类型和原始只读限制，
  只支持同类型或同位宽的数值访问。帧退出时作废本帧存储，后续读取报告 `comptime_invalid_pointer`。
  求值时拒绝将指针与整数互转，禁止将本地指针物化为静态结果。运行期裸指针的有效性由调用方保证。
  完整的词法生命周期检查仍待补齐。引用与堆位置的现状见[所有权分析](ownership.md)。
- [动态序列](../../test/rebuild/run/buffer_across.jiang)通过 `core.mem.buffer_alloc` 分配未初始化的元素，
  通过 `buffer_free` 释放。计数使用机器字，元素布局来自结果指针的类型。编译期检查数量和乘法范围，
  LLVM 使用 `llvm.umul.with.overflow`，分配失败时立即终止。零字节请求在宿主后端保留一个可释放的地址。
  `pointer_equal` 忽略写权限，`pointer_range` 接收显式结束下标，生成不携带哨兵的视图。
  `null` 只允许构造[空切片](../../test/rebuild/run/buffer_null_view.jiang)。
- [共享逻辑内存](../../src/compiler/rebuild/storage.jiang)为每次分配建立根，按根和偏移驻留实际访问的元素。
  释放根会使所有派生指针和视图失效。可形成尾后地址，不能借用、读写或释放非零偏移的尾后地址。
  当数组行本身作为元素时，行间步长和[行内下标](../../test/rebuild/run/buffer_row.jiang)分开处理。
  从独立栈标量的地址构造切片仍沿用旧求值器的限制，要求底层是数组或动态序列。
- `jiang.ownership.move` 转为 `core.mem.take`。求值器取走整个局部值后更新绑定的存储身份，
  [旧地址](../../test/rebuild/fail/buffer_stale_move.jiang)不会因重新赋值而恢复。LLVM 在验证后降为普通读取。
  编译期不模拟宿主分配器的资源耗尽。运行时裸指针的释放、有效区间和初始化责任由调用方承担。
- 非 `const` 的文件级标量在编译期计算初值，省略初值时使用零值。全局定义和取址操作共享
  `core.mem.binding`，记录符号、地址类型和写权限。初始化区域只返回物化后的值。
  文件级常量按需建立只读存储。普通全局共享引用的初值可以保存全局符号与字段、数组下标路径，
  由 LLVM 常量表达式计算地址。编译期不能读取或修改普通全局的内容，未选中的分支不触发访问。
  静态存储的生命周期和编译期地址边界见[静态引用](ownership.md#静态引用)。
  见[静态初值和写入](../../test/rebuild/run/static_init.jiang)及[前向引用](../../test/rebuild/run/static_forward.jiang)。
  多个源文件合并发射为同一 LLVM 模块，函数和全局变量使用唯一的内部符号。尚未支持分包链接。
- 宿主入口把整数结果转成 32 位退出码，较窄的结果按符号性扩展，较宽的结果截断。

## 对照编译器

**原有编译入口默认启用方言下降。** 编译器从 Jiang AST 和已检查的语义事实构造高层操作，
按目标下降到 JIL。词法块、整数运算、条件分支、循环、字段与索引投影以及调用契约已接入。
借用检查、单态化、析构、编译期求值和后端继续消费 JIL。未接管的部分保留宿主语义。
[Language Provider](dsl.md) 的 `parse` 仍可返回宿主管理的 Jiang AST。
成员访问和生命周期签名已接入宿主语义查询。几何示例通过标准语法工厂向宿主提交跨包的
纯整数操作和转换规则。下文区分已实现的整数表达式接口和仍在设计中的通用方言接口。

## 核心决策

**框架沿用 MLIR 的通用结构和扩展机制。每个方言自行定义高级概念、合法性规则与下降方式。**
方言之间按公开接口组合，没有要求所有语言经过的统一高层语义。Jiang 的预置方言遵守相同规则。

Jiang 和自定义语言各自负责从源码生成 AST，随后通过同一套 IR 接口定义操作、请求语义事实、
验证结果和执行下降。语言包可以公开多个方言，也可以直接使用依赖包公开的方言。
使用另一个语言包的方言无需解析该语言的源码，也无需把自己的 AST 翻译成 Jiang AST。

例如，几何语言可以把向量长度的平方下降为另一个语言包的点积操作。
几何语言只需知道点积的公开语义。点积在目标平台上如何实现，由选定的转换规则决定。

```mermaid
flowchart LR
    J["Jiang AST"] --> Jiang["jiang.lang.*"]
    X["扩展语言 AST"] --> XOps["扩展方言"]
    XOps --> Jiang
    XOps --> Places["jiang.place.* 和 jiang.ownership.*"]
    Jiang --> Places
    Places --> Check["借用检查与析构处理"] --> Common["公共计算方言"]
    Jiang --> Common
    G["几何 AST"] --> Geom["geom.*"] --> Vec["vec.*"]
    V["向量 AST"] --> Vec
    Vec --> Common
    Common --> LLVM["llvm 方言"] --> Export["导出 LLVM IR"]
    Common --> Eval["编译期求值 Pass"] --> Value["常量或静态路径"]
```

箭头表示可选的转换关系。一个函数中可以同时出现多个方言。每个请求选择要分析的范围和
目标允许的操作，框架只推进所需的依赖。图中省略了各语言各自要求的检查。

目标侧沿用方言、转换规则和 Pass。LLVM 文本导出只消费已经合法的目标操作。
强制求值只消费已经验证的求值区域。两者都无需向框架注册独立的 Backend 或 Interpreter。

## 框架与语言的职责

| 层次 | 负责的内容 |
| --- | --- |
| IR Framework | IR 存储、SSA 使用关系、方言注册、通用验证、查询依赖、重写、转换与诊断定位 |
| 基础与公共方言 | `builtin.module` 等基础结构，以及 `core.arith`、`core.cf` 中的可复用操作 |
| 编译器预置的高层方言 | 声明与调用、泛型引用、存储位置、所有权，以及后续的闭包与异步语义 |
| Jiang 前端 | 将 Jiang AST 映射为预置方言，提供作用域、名称解析、重载选择与类型约束规则 |
| 自定义语言 | 自身的语法、方言、分析规则、公开接口和转换，也可以只复用已有方言 |
| 目标后端 | 声明可接收的 IR，处理目标布局、调用约定和代码生成 |

框架不依赖 Jiang AST、`DefId`、借用检查器或 LLVM。Jiang 的方言实现可以通过语言内部的
事实表引用这些数据。内建语言和第三方语言共享方言接口，静态链接和动态加载只影响注册方式。

### 对齐 MLIR 的结构

沿用 [MLIR 的核心 IR 模型](https://mlir.llvm.org/docs/LangRef/)，将包含关系和 SSA 数据流分开。

```text
Operation  builtin.module
└─ Region
   └─ Block
      └─ Operation  func.func
         └─ Region
            └─ Block(%x, %y)
               ├─ Operation  geom.length_sq
               └─ Operation  func.return
```

- `Operation` 表达语义，拥有零个或多个 Region，可以使用操作数、定义结果并引用后继 Block。
- `Region` 和 `Block` 是独立的结构实体。Region 包含有序的 Block，所属操作规定其
  SSACFG 或 Graph 语义。Block 定义块参数并包含有序的 Operation。
- `Value` 由操作结果或块参数定义。源级类型尚未确定时，语言方言可使用显式的待推导类型。
  要求具体类型的目标必须拒绝残留的待推导类型。
- `Type`、`Attribute` 和 `Location` 分别表达类型、附加信息和来源。强类型操作视图复用底层
  Operation。缓存恢复或合成的操作允许缺少源文件身份，保留可用的区间信息。
  框架的存储布局、句柄和生命周期由 Jiang 实现自行选择。

### 通用结构与方言语义如何分工

| 框架提供 | 方言决定 |
| --- | --- |
| Operation、Region、Block、Value 与使用链 | 操作如何执行、区域如何进入和退出、输入值与结果的含义 |
| Type、Attribute 的身份和驻留机制 | 类型参数、等价规则、推导约束和属性内容 |
| Symbol 与作用域内的符号表 | 源语言名称查找、可见性、重载和泛型选择 |
| Trait、Interface 与验证入口 | 操作承诺哪些性质、如何报告效果、需要哪些专用检查 |
| 查询依赖、重写和转换目标 | 何时需要某项语义事实、转换的前提、可生成哪些目标操作 |

例如关系代数方言可以用自己的表类型、列引用和 `rel.join` 表达连接，
由该方言验证列名、可空性和输出模式。它可以保留连接操作做重排，再下降成循环，
也可以交给能直接消费关系代数的执行器。框架只验证通用结构并调用方言声明的接口。
增加这种语言无需修改框架的操作枚举，也无需引入 Jiang 的 Trait 或单态化规则。

同样的原则适用于 SSA。只有操作结果和块参数定义 SSA 值。声明关系可以使用符号，
可变状态可以用方言定义的存储位置表达。区域种类由所属操作指定，框架按该种类验证结构。
通用优化只能基于已声明的性质行动，未知效果须保守处理。

### 模块边界

[`src/compiler/ir/`](../../src/compiler/ir/package.jiang) 声明为 `.module`，随编译器一起构建。
[公开入口](../../src/compiler/ir/ir.jiang) 显式列出方言可用的类型和函数。
宿主内的普通源码可以按目录导入。外部代码不能直接导入入口文件或实现文件。
模块内部可以共享辅助函数，新增辅助函数不会自动扩大公开接口。

### 方言命名空间

操作名的最后一段是操作，其余部分是方言的完整名称。例如 `core.arith.addi` 属于
`core.arith`。类型和属性沿用同一限定名，例如 `!jiang.place.ref<T>` 和 `#jiang.lang.life`。
`builtin` 用于框架基础构造，`core.*` 用于语言无关的公共方言，`jiang.*` 用于 Jiang 语义。
命名空间只组织名称和导入路径，身份仍由包和完整方言名共同确定，无需额外的命名空间对象。
IR 框架不依赖任何预置方言。

每个方言均为独立的 `.module`。`core.arith`、`core.aggregate`、`core.cf`、`jiang.lang`、`jiang.place` 和
`jiang.ownership` 都依赖 `ir`。`jiang.lang` 通过 `core.cf`、`core.func`、`core.aggregate` 和 `jiang.place`
验证控制流和构造调用。`core.aggregate` 与 `jiang.lang` 均依赖 `core.arith` 提供的整数类型。
`jiang.place`、`jiang.ownership` 和 `core.mem` 依赖 `core.aggregate`。
通过聚合入口可用 `dialect.core.arith` 或 `dialect.jiang.place` 引用相同模块。
[`jiang.ownership` 的包配置](../../src/compiler/dialect/jiang/ownership/package.jiang) 同时声明
`ir = "../../../ir"` 和 `place = "../place"`，源码通过 `import ir;` 和 `import place;` 使用它们。
模块不会继承宿主的依赖别名，也不能用相对路径直接进入同级模块。
宿主可以独立导入所需方言，也可以从[聚合入口](../../src/compiler/dialect.jiang) 使用同一份定义。

目录模块允许访问宿主源码，因此另用[依赖测试](../../test/compiler/ir/framework/run/dependencies.jiang)
检查 IR 的直接导入，只允许模块内部文件、`src/compiler/support/` 和 `std`。
预置方言、前端和后端通过入口使用 IR。需要宿主语义的规则由调用方登记。

### 当前实现范围

IR 框架提供会话内的方言登记与函数体构造。
声明和实例可以共享只读的签名及类型，每份函数体独占局部值、基本块和使用链。
所有句柄仅在所属 Context 中有效。跨函数传递定义身份时使用符号。

- **区域**。操作定义为所属区域选定一种语义。当前同一操作的所有区域使用相同种类。
  SSACFG 验证支配关系、终止操作和后继实参。Graph 最多有一个块，允许反馈边，
  不要求终止操作。两者都禁止隐式跨区域捕获。
- **参数与身份**。类型和属性分别按方言、名称及有序参数驻留。参数可以是整数、
  类型、符号或已驻留的属性。符号表按直接作用域查找，由语言决定是否继续向外搜索。
- **方言约束**。同一操作可以登记不同的具体输入输出类型，保留原定义的效果和验证入口。
  通用结构检查通过后，回调读取签名及属性并返回方言诊断编号。
  [流方言示例](../../test/compiler/ir/framework/stream.jiang) 通过类型参数标识时钟，
  自行验证延迟步数。框架只验证图的结构和边。
- **转换**。`ConversionTarget.replace` 在操作签名、效果和区域结构一致时保留属性、SSA 身份、
  嵌套区域和后继边，转换前逐步验证每个目标能接受现有属性。一对多展开支持无属性、单结果、
  无嵌套区域的纯操作。规则选择失败时调用方
  可取得从源操作到失败点的操作名序列。副作用操作可以保留为输入值的定义。

## Jiang 预置的高层方言

设计目标是随 Jiang 编译器提供一组高层方言。Jiang 前端和其他语言可以
按需要选用公开的部分。`builtin` 只表示 IR 的基础构造。方言是否随编译器安装、是否允许
第三方构造、是否参与某次下降，是三个独立的决定。

| 首批方言 | 在 IR 中保留的语义 | 由谁消费 |
| --- | --- | --- |
| `jiang.lang` | 函数、名义类型、Trait 与实现声明，类型和常量参数、生命周期契约、约束、符号引用与调用 | 名称和类型查询、重载选择、可达实例分析 |
| `jiang.place` | 局部或全局存储身份，字段、索引和解引用投影 | 初始化检查、重叠判断、借用检查、布局与内存下降 |
| `jiang.ownership` | 初始化、复制、移动、共享或独占借用、来源传播、重借用、显式析构及放弃所有权 | 借用检查、隐式析构插入、编译期执行与运行期下降 |

当前预置方言已定义泛型函数声明、直接类型形参、待解析的成员访问、
带元素类型的存储引用、解引用、字段投影、移动、复制和借用。实例按声明符号识别直接类型形参，
同名的其他声明保持原样。字段验证使用解析方提供的逻辑签名。移动、复制与借用均保留为有副作用的访问。
字段可见性、复制资格、移动后的可用性和析构义务还需由宿主语义分析和借用检查确认。

闭包捕获、挂起与恢复先保留源级语义。等有独立的分析或复用需求时，再拆出
`closure` 和 `async` 方言。泛型参数首先由 `jiang.lang` 的类型和声明表达。
借用检查是分析，单态化是按实例解释和下降的策略，两者都可以跨多个方言工作。

### 生命周期契约与借用范围

生命周期涉及函数接口和函数体两个层面。以返回某个参数的字段引用为例，调用方通过签名就能
知道引用可能来自哪个参数，函数体检查还需要证明每条返回路径都满足该约定。

- **接口契约**由语言方言解释。Jiang 的 `@region`、`@life` 和签名默认规则描述参数、字段与
  返回值的来源关系。宿主按声明准备契约，`jiang.lang` 方言用结构化属性表示查询结果。
  其他语言可用自己的语法提供等价事实。
- **借用来源与权限**由 `jiang.place` 和 `jiang.ownership` 表达。`jiang.ownership.borrow` 接收一个位置，
  返回 `!jiang.ownership.shared<T>` 或 `!jiang.ownership.exclusive<T>`。输入可沿投影追溯到根存储。
  重借用还需保留父借用关系，跨调用时依据签名传播。扩展提供的借用结束点也必须经过验证。
- **有效范围**由[借用检查](borrow-check.md)结合控制流、后续使用和逃逸关系计算。最后一次使用
  之后可恢复对来源位置的访问。分支合流和循环需考虑所有可达路径，不能按文本顺序截断借用。
  IR 的 `Region` 表示操作拥有的结构区域，与引用能在哪些程序点使用是两件事。

调用处的每条来源关系有两个 SSA 输入，依次为来源和目标。`jiang.ownership.propagate` 传递一般关系。
当整个可变引用或切片参数通过返回值产生可变借用时，`jiang.ownership.reborrow` 明确指定父子关系。
每个端点携带输入类型和由源语言解释的路径属性。`jiang.ownership` 核对类型与权限标记，语言方言
核对路径与签名。即使两个参数类型相同，也要检查 SSA 输入身份，避免将借用归给另一个参数。

例如[重借用样例](../../test/compiler/ir/framework/ownership_program.jiang)中的
`child = forward(forward(parent))` 保留逐层父位置。通过 `child` 可以写入原存储，最后一次使用后
可以再次使用 `parent`。提前写入父引用或把 `parent` 与 `forward(parent)` 同时传给两个独占形参
仍会冲突。投影路径、未确定的泛型类型和构造器的父借用仍由宿主判断。宿主结合 CFG 检查
活跃范围、逃逸和析构安全。

### 自定义语言从哪一层接入

- 需要 Jiang 的重载和泛型规则时，生成 `jiang.lang` 的调用操作，提交可见符号、实参及约束。
  宿主查询负责确定候选和实例参数。扩展不能自行标记某次调用已通过检查。
- 自己已完成类型推导、需要访问 Jiang 存储时，生成 `jiang.place` 和 `jiang.ownership` 操作，
  进入相同的借用与析构流程。跨边界传入的存储身份和借用来源必须可追踪。
- 只消费无所有权义务的标量值时，可以直接生成算术方言。是否可以跳过某项分析，
  取决于可验证的输入和效果，不能仅凭操作所属的方言名判断。

### 示例：扩展语言取走结构体的一个字段

假设宿主显式传入已初始化的 `User` 存储，字段 `name` 允许独立移动，`age` 可以复制。
扩展自己的 `record.take_name` 可以展开成下列操作。示例中的最后一行是需要拒绝的使用。

```mlir
%name = jiang.place.field %user, @User::name
%age  = jiang.place.field %user, @User::age
%s    = jiang.ownership.move %name
%n    = jiang.ownership.copy %age
%bad  = jiang.ownership.move %name
```

`%name` 本身是 SSA 值。第一次移动后，这个值仍能标识同一位置，但该位置已失去初始化状态。
即使扩展再次构造同一字段的投影并得到新 SSA 值，第二次移动仍须报错。检查器按根存储和
投影路径识别位置，沿控制流合并状态。若两个分支中只有一个移走了 `name`，合流后也不能
无条件再次移动。析构处理须保留其余已初始化字段的清理义务。诊断同时指向两次移动的来源。

### 泛型与按需下降

沿用 [现有实例化设计](monomorph.md) 的单份泛型函数体。声明和调用目标用符号引用，
计算结果用 SSA 值，未替换的类型参数保持其声明身份。两个调用点可以引用同一函数，
同时携带不同的类型或常量实参。

1. 请求签名或悬停信息时，按需解析声明及约束。已能确定返回类型时无需实例化函数体。
2. 请求函数体时，把涉及存储和所有权的操作展开到可检查的控制流，在声明约束下完成
   [通用借用检查](borrow-check.md)。泛型体只记录逻辑字段，具体布局留到实例使用点。
3. 可达调用按 `InstanceKey` 请求实例。读取视图解释具体类型、常量和被调函数，
   补齐依赖实例的检查、析构与布局。只有需要实例专属改写时才物化独立结果。
   编译期执行和运行期发射都要满足相同的所有权义务。

0.7 重建入口已支持[独立泛型函数](../../src/compiler/rebuild/generics.jiang)的显式类型与常量实参、
从值实参和返回上下文推导、内建移动与复制约束。形参符号隶属于声明。
`Instance.key` 驻留声明和有序实参，类型槽存类型，常量槽存类型和完整位模式。
跨模块别名、编译期调用和运行期调用共享实例身份。
检查[模板](../../test/rebuild/run/generic_function_demand.jiang)时只查询被调函数签名。
具体调用第一次到达某个实例时才把函数体加入队列，[互递归](../../test/rebuild/run/generic_function_recursive.jiang)
只引用已有签名。当前限制为连续 64 层新实例，用于终止实参类型不断增长的递归。

`--function left --dump-lang` 可查看形参仍为 `!jiang.lang.param` 的声明体。
依赖形参的[布局查询](../../test/rebuild/run/generic_function_layout.jiang)保留为 `jiang.lang.layout`。
声明体在 Jiang 层验证后缓存。读取实例时用绑定替换每个调用的有序实参，重新查询被调声明。
即使值参数和结果完全相同，[不同类型的布局查询](../../test/rebuild/run/where_nested_layout.jiang)
也能绑定到不同实例。模板中的移动语义由声明约束决定，整数实例保留相同的移动操作。

内联类型约束和 `@where` 共用 [`jiang.lang` 的内建约束](../../src/compiler/dialect/jiang/lang/constraints.jiang)。
`Movable` 为默认能力，`Copyable` 蕴含 `Movable`。`Mutable` 查询实参类型的顶层写入权限，
局部变量是否可以重新赋值不影响结果。已知相反的能力在声明时报告。
无约束形参转发给 `!Copyable` 时保留检查义务，绑定为[拥有者](../../test/rebuild/run/where_negative_owner.jiang)
可通过，绑定为[整数](../../test/rebuild/fail/where_negative_int.jiang)拒绝。

`N: const Int` 与 `@where(N: const Int)` 共用 `#jiang.lang.const_param`。常量只进入值名字空间。
形参类型还可以来自[同一声明的类型槽](../../test/rebuild/run/const_param_order.jiang)。
先绑定类型，再按相应类型检查字面量或解析具名常量。模板内的 `jiang.lang.const_read` 保留形参符号，
在[嵌套转发](../../test/lang/generic/run/const_generic_forwarding.jiang)的每个调用点同时代入全部实参。
具体实例把读取操作改写为 `core.arith.constant`，字符和无载荷枚举保留标签类型。
枚举常量在模块和别名解析后绑定，判别值使用声明的整数位宽。
[同一枚举的具名常量与限定成员](../../test/rebuild/run/enum_arg_identity.jiang)共用实例，
[其他枚举的同值成员](../../test/rebuild/fail/enum_arg_wrong.jiang)不能代入。
显式实参写作 `Kind.high`，约束右侧也可以从左侧推导 `.high` 的枚举类型。
常量等式和不等式在绑定后检查，
[具名量](../../test/rebuild/fail/const_param_equal.jiang)保留原始类型，
[整数字面量](../../test/rebuild/fail/const_param_truncate.jiang)须能由实际类型表示。

长度或哨兵依赖未绑定常量时，`!jiang.lang.array` 保留元素类型及常量符号。
[模板下标](../../test/rebuild/run/const_param_array.jiang)用 `jiang.place.index` 记录容器和元素的关系。
实例化后重新计算长度、哨兵及布局，检查目标地址空间上限，构造 `!core.aggregate.array`，
再按实际长度生成边界检查、投影和清理。符号长度目前要求 `Int`，调用者显式给出常量实参。

结构体、枚举和函数共享实例键。记录的字段、生命周期位置、方法签名与析构责任按绑定重新解析。
[字段相同的两个实例](../../test/rebuild/run/nominal_method.jiang)保留不同符号。
[编译期和运行期调用](../../test/rebuild/run/nominal_comptime.jiang)共享具体方法。
函数推导按同一记录声明的类型实参匹配，即使形参只在[方法签名](../../test/rebuild/run/nominal_signature.jiang)
中出现也可推导。构造时可以从目标记录补齐实参。方法签名引用自身时复用已完成的字段布局，
按值递归和连续生成新实例分别报告诊断。

[泛型枚举](../../test/rebuild/run/generic_sum_context.jiang)按声明与实参生成独立的标签符号。
每个载荷记录都在所属实例下登记。限定名 `Choice.one` 与简写 `.one` 可以使用目标枚举类型，
限定名还须与目标的模板声明一致。调用推导先匹配同一声明，再按形参顺序匹配类型实参，
[嵌套调用](../../test/rebuild/run/generic_sum_nested.jiang)保留返回实例的名义身份。

判别式可以读取[常量形参](../../test/rebuild/run/generic_sum_deferred.jiang)或查询
[类型布局](../../test/rebuild/run/generic_sum_layout.jiang)。模板先检查表达式和已知值。
依赖符号的判别式及随后的隐式递增成员保留到实例化时求值，构造、模式和
[清理](../../test/rebuild/run/generic_sum_drop.jiang)通过 `jiang.lang.const_read` 读取成员符号。
绑定后重新检查范围与重复值，包含仅在函数体中出现的实例。具体操作复用公共方言的整数和聚合表示。
引用载荷按实际借用位置绑定，类型形参实例化为[无借用的值](../../test/rebuild/run/generic_sum_region.jiang)
时可以保留声明上的来源约束。

当前读取视图用于不改变借用位置、析构责任和地址稳定性的类型替换。无借用的 `--check` 查询只需核对
依赖实例与布局。需要重新检查借用或改写操作时，物化副本并保留基本块、值编号和词法作用域顺序。
涉及额外清理、借用实参、裸指针、固定地址、默认参数、局部常量、编译期块或依赖实参的数组布局时，
当前仍从共享 AST 构造具体操作。常量实参目前支持整数、布尔、字符和无载荷枚举。依赖常量的
切片哨兵、方法自身的泛型参数及用户 Trait 约束仍待接入。

同一函数可混合以上方言。只要某项改写改变了访问位置、控制流或所有权效果，就要重新验证
相关事实。不同实例可以共享已验证的只读泛型体，各自持有替换环境和局部改写结果。

需要改写类型参数化的 `jiang.lang.func` 时，`Instance.materialize` 核对模板的声明和验证结果，
在独立的 Body 上把根属性改为 `#jiang.lang.instance<声明, 类型实参>`，再次验证后交给转换目标。
实例根不能再次当作模板。日常的 JIL 实例查询仍以只读视图执行，常量实参沿用宿主的实例键。

框架层的 `Body.clone_with` 接收同时生效的类型和属性替换。直接命中的目标不做二次替换，
其他结构化参数递归重建。操作保留原型、验证规则和源码位置，签名与值使用同一组替换。
局部编号保留，句柄改用新函数体身份，使用链、控制流后继和 Graph 反馈边只指向新存储。
直接使用此接口的方言应在发布结果前调用 `ir.verify`，检查具体类型和属性是否仍满足操作约束。

## 一个语言包如何使用另一个包的方言

### 导出与依赖

设计目标是让语言包分别声明语法入口、公开方言及可用的转换规则。一个包可以只提供方言和转换，
无需为了被复用而提供 Lexer 或 Parser。下表示意三个包的依赖关系。

| 包 | 对外提供 | 直接使用 |
| --- | --- | --- |
| `vector_lang` | `vec.dot2` 的定义、验证规则和到 `core.arith` 的转换 | 公共 `core.arith` 方言 |
| `geometry_lang` | 几何语法、`geom.length_sq` 及其转换 | `vector_lang` 公开的 `vec` 方言 |
| `app` | 应用入口 | `geometry_lang` 的语法入口 |

`app` 可以只声明几何语言依赖。编译器沿依赖关系准备 `vec` 的定义及所需转换。
若 `app` 自己也要构造 `vec.dot2`，则需显式引入该公开接口。方言依赖不在宿主源码中
自动注册语法别名、文件扩展名或可见符号。

方言身份由解析后的包身份和包内方言名确定。文本中的 `vec` 是显示名，两个别名指向同一
包时共享定义。不同包导出同名方言时使用限定身份消歧，禁止按加载先后覆盖。
注册时检查依赖可用性、导出可见性和接口兼容性。缺少定义时报告请求方、依赖包和操作名。

### 三种不同的调用

| 需求 | 接口语义 |
| --- | --- |
| 构造另一个方言的操作 | 使用该方言公开的 Builder 或操作视图，在当前 IR 中创建操作并连接 SSA 值 |
| 复用另一方言的分析和下降 | 通过公开 Interface 请求事实，由当前目标选择已启用的转换规则 |
| 在目标程序中调用另一语言的函数 | 引用导出符号并执行调用，检查签名、调用约定、所有权和错误传播 |

前两项发生在编译期间。构造 `vec.dot2` 本身不会引入运行时函数调用。若其实现需要运行库，
相应的转换必须显式声明符号和链接依赖。

### 几何方言如何复用向量方言

设 `geom.length_sq(x, y)` 计算二维向量长度的平方。此例中输入为 32 位整数，
两个方言约定乘加结果按 2 的 32 次方取模。下列三个片段展示同一处表达式的逐步替换。

```mlir
// 几何语言从 AST 生成操作
%r = "geom.length_sq"(%x, %y) : (i32, i32) -> i32

// 几何包的规则生成向量包公开的操作
%r = "vec.dot2"(%x, %y, %x, %y) : (i32, i32, i32, i32) -> i32

// 向量包提供的标量实现
%xx = core.arith.muli %x, %x : i32
%yy = core.arith.muli %y, %y : i32
%r = core.arith.addi %xx, %yy : i32
```

几何包复用已经计算好的 `%x` 和 `%y`，不会重复求值源表达式。它只拥有第一条转换规则。
如果另一个目标可以直接消费 `vec.dot2`，转换就可以停在第二个片段。若几何语言规定溢出
必须报错，当前点积契约无法满足该要求，转换必须补充检查或选择其他实现。

### 用现有 Provider 验证跨包组合

[应用](../../test/compiler/ir/framework/run/geometry_language/package.jiang)只声明 `geom` 语法依赖。
[语法包](../../test/compiler/ir/framework/geometry_lang/provider.jiang)只依赖标准库与几何模块。
[几何模块](../../test/compiler/ir/framework/geometry/package.jiang)显式依赖
[向量模块](../../test/compiler/ir/framework/vector/package.jiang)。两者都是 `.module`，通过包配置声明自己的操作和转换规则。
只有语法包是 `.lang`，需要 `@entry(lang)`。

```jiang
UInt32 scalar = #geom { 3, 4 };
UInt32 vector = #geom { [3, 4] };
```

第一种直接展开到公共乘加操作。第二种先在 `vec.dot2` 停下并验证 SSA，随后对同一个函数体
恢复标量目标。两条路径都由宿主生成 Jiang AST，编译期求值和运行期都得到 25。宿主按块内顺序
为每个输入和操作结果生成一个局部绑定，重复使用与未使用的实参都只按源码顺序求值一次。
实参沿用自己的源码位置和 Jiang 的类型、借用检查。

#### 已实现的整数表达式接口

[几何包](../../test/compiler/ir/framework/geometry/spec.jiang)用 `std.jiang.IntegerOperation` 声明
签名，按执行顺序列出 `IntegerStep`。在 `#package` 中设置 `integer_operations = spec.operations[..]`。
纯方言包可以只依赖标准库和它要调用的方言，无需编写 Provider 或导入编译器实现。

```jiang
const Int[4] pair = [0, 1, 0, 1];
const std.jiang.IntegerStep[1] steps = [
    std.jiang.IntegerStep(dependency = "vector", dialect = "vec", name = "dot2", slots = pair[..])
];
public const std.jiang.IntegerOperation[1] operations = [
    std.jiang.IntegerOperation(dialect = "geom", name = "length_sq", arity = 2, exported = true, steps = steps[..])
];
```

1. 包配置求值时索引操作签名。操作归属由包身份确定，同一包内方言版本必须一致，默认为 1。
   同一方言禁止重复声明操作。签名表示等宽、同符号、单结果的纯整数操作，支持 32 和 64 位。
   操作默认私有，本包可调用，跨包需声明 `exported = true`。不同包可以使用相同的方言名和操作名。
2. Provider 用 `parser.integer_signature(span, "geometry", "geom", "length_sq", 1)` 查询签名。
   宿主按 Provider 的直接依赖别名查找，返回带有 `arity` 的签名句柄。此时不构图，也不遍历转换边。
   接口版本须精确匹配。每一步的依赖别名都在声明该步的包中解析，空别名表示本包。
   空依赖下的 `core.arith` 提供 `addi`、`subi` 和 `muli`。`arith` 不会自动解析为内建方言。
   扩展方言可使用单个标识符或多个以点分隔的标识符，如 `vec` 或 `custom.vector`。
   操作名仍是单个标识符。包配置不能声明 `core.*`、`jiang.*` 或 `builtin.*` 下的方言。
3. Provider 调用 `parser.integer_expression(span, .u32, signature, inputs[..], keep_step)`。
   [宿主](../../src/compiler/syntax/dialect.jiang)重新核验签名并按需读取可达规则。输入槽从 0
   开始，每步追加一个结果槽，末步给出最终结果。缺少规则、越界引用、循环和越权调用均报错。
   `keep_step` 可省略，设为 0 表示先保留入口规则第一步的操作，再继续下降到标量。
4. 操作按实际包身份、名称和整数类型特化，转换目标仅在本次调用内有效。解析失败或回退到
   Parser 保存点会撤销其后登记的操作。包指纹包含导出配置的常量值，修改依赖包的规则也会
   使结果失效。私有 Provider ABI 升至 33，旧动态库需重建，`Provider.parse` 仍返回 Jiang AST。

[进程内测试](../../test/compiler/ir/framework/run/conversion.jiang)用相同声明验证公开 IR 模块接口，
目标允许向量方言时无需登记标量规则。[宿主测试](../../test/compiler/ir/framework/run/provider.jiang)
覆盖签名查询、私有辅助操作、版本冲突和失败回退。当前 Provider 表达式最终必须能标量化。
引用、控制流和其他带副作用的扩展操作尚未开放。涉及宿主借用的输入由 Jiang 原有检查器验证。

## 按需语义分析与下降

方言声明操作的语义接口，查询系统负责依赖、复用和重入，转换规则根据已经确定的事实改写 IR。
框架允许从单个操作发起请求，具体分析选择能获得正确结果的最小范围。

### 从成员访问接入语义分析

以 `user.name` 为例，[宿主侧的成员绑定](../../src/compiler/analysis/member.jiang)
将一个 Semantic Model 成员节点与源级 `jiang.lang.member` 操作关联。操作保留接收者、拼写和源码位置，
结果类型可以暂为 `!jiang.lang.pending`。不同作用域的同名访问可以共享拼写，选择结果以各自的语义节点为准。
绑定仅在当前编译会话和源函数体内使用，替换接收者后需重建绑定。

1. **查询类型**。优先读取 `TypeCheckStore`。缺少事实时，请求检查所属函数体，
   由现有检查器处理前序语句、成员可见性和类型推导。缺失与私有字段沿用原诊断和位置。
   查询不改写源级函数体，也不生成目标操作。
2. **确认存储字段**。只有选中的声明是接收者所属具名类型的字段，才提供投影。
   例如切片的 `length` 类型为 `Int`，却没有对应的存储字段。
3. **请求投影**。调用方提供目标体内已映射的接收者。核对引用的元素类型后，按已选声明
   和逻辑类型构造 `jiang.place.field`，引用接收者先生成 `jiang.place.deref`。投影本身不消费字段。
4. **按用法访问**。按值使用时复用宿主复制资格和该访问点的部分移动许可，生成
   `jiang.ownership.copy` 或 `jiang.ownership.move`。直接取引用时生成 `jiang.ownership.borrow`，保留访问权限。

[成员访问测试](../../test/compiler/ir/framework/run/member.jiang) 从源程序生成语义模型，
显式构造源级操作和目标体。编译时，
[字段下降](../../src/compiler/jil/lower/field_access.jiang)直接复用已检查的字段选择，
接管局部变量、形参和内建下标结果上的字段链。对 `data.rows[i].value`，同一张 SSA 图
从基址依次构造 `jiang.place.field`、`jiang.place.index` 和 `jiang.place.field`，最后连接所有权操作。
多层字段、解引用和内建下标可以交替出现。入口参数依次表示基址和各个待求值的动态下标。
验证器沿使用链核对每一步的输入、所选字段和索引槽位，防止交换两个同类型的下标。
方法的 `self` 在签名和表达式里可以有不同的类型 ID。匹配根存储时按声明身份、泛型实参、
可变性和嵌套生命周期契约核对类型。确认一致后使用实际形参的类型构造解引用。
验证通过后才按源码顺序求值并生成 JIL 投影，保留原始存储和字段声明，交给借用检查及析构流程。
自定义下标按调用处理。捕获环境和需要转换的句柄仍由宿主处理。

### 赋值与覆盖

[赋值下降](../../src/compiler/jil/lower/assignment.jiang)在同一张投影图上处理字段和内建下标写入。
入口的最后一个参数代表延迟求值的右侧。普通赋值由 `jiang.lang.assigned_value` 生成新值。
复合赋值先用 `jiang.ownership.copy` 读取目标，再由 `jiang.lang.update_value` 结合旧值和右侧计算新值。
两者最终都用 `jiang.place.store` 写回原位置。验证时同时检查位置、旧值、右侧输入和写回值的身份，
即使替换后的类型相同也不能绕过计算或写入另一个字段。运算、隐式转换和提前退出仍沿用宿主语义。

对有析构义务的局部值或按值形参的静态字段，右侧成功后才替换旧值。
借用检查之后由 [JIL 析构处理](jil.md#drop-elaboration) 根据字段是否已经移出决定是否析构。
通过引用、动态下标或全局存储写入的目标不复用局部字段的初始化标记。

### 内建索引投影

[索引下降](../../src/compiler/jil/lower/index_access.jiang)按容器的逻辑类型确定元素位置。
数组与元组的固定偏移由 `jiang.place.constant_index` 的属性保存。`jiang.place.index` 使用第二个 SSA
输入表示动态下标。两种操作均产生元素位置，验证器核对容器和元素类型、动态索引类型或非负偏移。
容器与元素的对应关系由宿主提供，边界检查沿用语言原有规则。自定义下标继续调用选中的访问器。

读取、写入和借用由 JIL 消费该位置。对于 `xs[i] += change(i$.mut_ref())`，先保存当前下标，
然后读取元素、求右侧值，最后写回同一位置。独占调用同时记录实参和自动借用前的源位置，
保留字段路径并避免重放下标表达式。见[求值顺序测试](../../test/lang/control_flow/run/index_evaluation.jiang)。

协程改写分别查询基址和动态下标的帧布局。如果下标跨挂起点存活，JIL 投影记录帧指针和字段编号，
解释器与 LLVM 后端从对应的帧字段读取它。留在栈上的下标继续使用局部槽。

### 自定义下标

类型检查在下标节点上记录读取方法，写入时还在赋值节点上记录写入方法。两个节点分别保存自己的
泛型实例信息。只读表达式不查询写入方法。简单赋值根据读取签名确定元素类型，只调用写入方法。
复合赋值先保存基址与索引，读取旧值、计算右侧，再用同一个索引写回。

同步访问器复用普通方法的 `jiang.lang.call`、实例请求和生命周期契约。独占接收者携带原始位置，
返回的借用沿调用契约追溯到接收者。访问器不会产生内建的 `jiang.place.index`。
[下标用例](../../test/lang/control_flow/run/custom_subscript.jiang)检查两种接收者类型与求值顺序，
[调用测试](../../test/compiler/ir/framework/run/call.jiang)检查重复访问复用同一实例。

### 从声明契约到调用点

[签名查询](../../src/compiler/analysis.jiang)只推进所需声明。名义类型的 `#jiang.lang.regions`
按声明顺序列出区域参数、字段绑定和区域之间的约束。函数的 `#jiang.lang.life` 包含从来源到目标的
路径对，覆盖参数、返回值和高阶参数的内部签名。字段通过有作用域的符号与 `jiang.place.field`
共享身份，元组索引和解引用按投影顺序保留。空契约与尚未查询的签名可以区分。

例如，`@life(return: right)` 规定结果来自第二个形参。即便调用写作
`select(right = stable, left = temporary$.ref())`，来源仍是形参 1 绑定的 `stable`。
契约的逻辑表示如下。

```text
#jiang.lang.life<#jiang.lang.flow<#jiang.lang.param<1>, #jiang.lang.result>>
```

[待解析调用](../../src/compiler/analysis/call.jiang)用 `jiang.lang.call` 保存被调用者、显式泛型实参和
普通实参，结果类型为 `!jiang.lang.pending`。`#jiang.lang.unresolved` 记录显式泛型实参数量、参数标签
和尾随闭包标记。查询首先检查 SSA 输入是否仍与绑定时一致，然后读取宿主的语义事实。缺少事实时
检查调用所在函数体。查询保留源操作，返回重载目标、实例签名、表达式类型和形参顺序的实参，
无需生成被调函数的 JIL。常规编译仍由宿主驱动类型检查。待解析调用和整函数转换共用
[已检查的调用选择](../../src/compiler/analysis/signature.jiang)。整函数构图只读语义事实，
不能递归触发另一个函数的类型检查或发射。

[同步直接调用](../../src/compiler/jil/lower/source_call.jiang)使用宿主选定的声明和代入泛型实参后的
签名。实参求值完成后，按形参顺序绑定 SSA 输入。独占引用或切片可以通过 `jiang.ownership.share`
收窄为共享视图，保留元素类型、内层契约与切片哨兵。其他隐式转换仍由宿主处理。
`jiang.lang.call` 验证路径和参数索引，宿主再核对声明、完整契约与输入身份。验证通过后，
借用检查沿 SSA 输入对应的 JIL 实参传播来源。追溯时穿过 `share`，保留原有存储身份。

函数指针、闭包、动态分派和异步调用使用 `jiang.lang.call_contract` 绑定逻辑签名，无需指定静态目标。
同步闭包的环境占用块参数零，契约的第一个用户参数对应块参数一。异步调用保留独立的逻辑参数表，
不把续体算作用户参数。JIL 验证器和借用检查先选择逻辑参数表，再按索引读取来源和目标。
间接调用按逻辑形参复用直接调用的重借用规则。已有的可变引用或切片传给共享形参时，
后续调用仍能复用原位置，显式移动继续消费来源。见[连续调用测试](../../test/lang/lifetime/run/indirect_shared_reborrow.jiang)。
方言比较已求值实参与形参的外层权限。即使没有返回生命周期关系，独占引用或切片
传给共享形参时也会构造并验证 `jiang.ownership.share`。如果宿主已经生成了共享视图，就不再
重复收窄。合成的函数指针适配器同类型转发参数，其局部编号属于适配器自身。其他实参转换
和物理 ABI 的生成仍由宿主负责。见[调用与借用样例](../../test/compiler/ir/framework/ownership_program.jiang)。

查询和 JIL 下降共用[实参选择与签名替换](../../src/compiler/analysis/signature.jiang)。
对于实参已经具体化、无需动态分派的泛型直接调用，`#jiang.lang.callee` 同时携带声明符号和
当前编译会话的实例编号。编号沿用 JIL 的实例表，键包含声明与完整实参，区分嵌套类型、
常量值和具名常量绑定。登记编号不标记可达性。JIL 调用终结指令保存经过验证的编号，析构调度
改写后继边时保留它。运行期工作队列沿这个编号请求 `JilInstanceQuery`，编译期求值用同一编号
准备依赖，后端只引用已标记可达的实例。

调用依赖外层泛型参数时，模板保存 `CallInstance.dependent`。例如 `plus<N>()` 的函数体中
有 `leaf<N>() + leaf<3>()`。读取 `plus<4>` 时，左侧按当前实例绑定到 4，右侧直接使用
已选定的编号。读取 `plus<3>` 时，两次调用指向同一实例，各执行一次。转发常量时同时替换值和
来源，字面量不携带外层形参的声明身份，具名常量保留实际声明。整个过程只改变本次收集的依赖，
不会把某个调用者的实参写回共享模板。见[调用集成测试](../../test/compiler/ir/framework/run/call.jiang)。

### 请求范围

| 消费者 | 请求范围 | 应推进的工作 |
| --- | --- | --- |
| LSP 悬停 | 表达式及依赖的声明 | 解析名称、推导类型、保留原始位置 |
| 函数调用 | 调用点、候选签名和约束 | 选择重载和泛型参数，必要时才请求函数体 |
| 借用检查 | 函数的控制流图 | 合并前驱状态，在循环上求固定点 |
| 编译期求值 | 表达式和实际执行依赖 | 生成求值 Pass 支持的 IR，先完成必要的借用与析构处理 |
| 完整编译 | 语言要求检查的声明及可达实例 | 补齐必需诊断，对实际发射的部分完成目标转换 |

例如 LSP 查询 `geom.length_sq` 的类型时，只要公开签名足够，就可以直接返回结果。
只有需要检查转换实现或生成目标代码时，才需要构造 `vec.dot2`。查询过程中试探候选
不得破坏性改写源级操作。转换在选定规则后提交，保留来源映射，并使受影响的分析结果失效。

沿用 [现有查询系统](database.md) 的单一事实归属原则。同一操作处于不同泛型实例、期望类型
或目标配置时，相关查询必须区分上下文。会话内的操作句柄不可写入持久缓存。跨次复用还要
记录实际使用的语言包、方言定义和转换实现的稳定指纹。签名递归、常量求值环和转换循环
分别由对应查询或转换过程处理。

### 转换如何结束

采用 [MLIR Dialect Conversion](https://mlir.llvm.org/docs/DialectConversion/) 的目标合法性模型。
目标可以按方言、操作、类型及属性声明哪些结果可接受。中间阶段允许部分转换。求值与导出前，
所有将被消费的操作及其嵌套区域均须满足目标约束。

1. 收集本次请求显式启用的规则及其方言依赖。构造方言操作的权限不自动授予全局改写权限。
2. 对目标不接受的操作选择适用规则。优先级由目标配置确定，同级冲突无法消歧时报告候选来源。
3. 在提交替换前检查结果类型、使用关系、控制流和方言约束。新生成的操作继续接受合法性检查。
4. 无规则、无进展或转换超出预算时终止，报告源位置、目标、残留操作和尝试过的转换链。
   例如 `geom.length_sq → vec.dot2` 后缺少标量转换，应指出 `vec.dot2` 尚不满足目标。

## 宿主与扩展的边界

- **语法与生命周期**。保留现有返回 Jiang AST 的 Provider。新增路径允许语言在自己的 AST
  完成后通过宿主 Builder 构造高层 IR。语法阶段记录来源和待解析引用，语义查询随后按需进行。
  宿主持有 IR 和使用关系，不能把 Provider 临时内存或动态库函数地址写入持久 IR。
- **名称与值**。内嵌语言通过显式捕获、操作数与块参数接收外部值，通过结果向外返回值。
  跨文件声明通过导出的符号和签名引用。依赖声明决定能引用哪些定义，符号可见性仍由所属语言检查。
- **类型与副作用**。同名类型不自动互通。跨方言的表示变化应显式定义转换及其失败条件。
  缺失副作用信息时保守处理，优化不得擅自删除、复制或重排该操作。
- **所有权**。涉及 Jiang 引用、移动或析构的自定义操作必须提供可验证的访问语义，
  或在借用检查前下降到可分析的操作。未能证明有效的访问拒绝通过检查。保留存储位置身份、
  字段投影和析构义务，直至相应检查完成。低层目标合法性不能替代源语言检查。
- **诊断**。跨方言替换保留来源链。用户首先看到自己源码中的位置，规则作者可进一步查看
  哪个包的哪次转换引入了不合法操作。

## 编译器中的方言下降

从 [Semantic Model](semantic-model.md) 到 [JIL](jil.md) 的边界开始迁移。
先沿用类型检查和目标布局信息，验证方言下降后生成的 JIL 能直接交给现有的借用检查、
析构处理、编译期执行和 LLVM 后端。当前可以从同一份源码快照的 AST 构造首批整数函数。

编译器先尝试整数函数级下降，其余函数按词法块和表达式分别转换。
两条路径都转换同类型内建整数加、减、乘和比较。函数级路径还支持简单条件分支和 `while`。
`Int` 和 `UInt` 使用目标指针位宽。
已接管的操作转换失败时报告错误，保留可用的源位置。

### 整数与布尔函数

[函数级下降](../../src/compiler/jil/lower/integer_function.jiang) 从当前会话的函数体来源映射
找到对应 AST，按语法树的语句与表达式顺序构造 `jiang.lang.func`。编译器仍先完成名称解析和类型检查。
语义模型提供每次读取对应的局部变量身份，类型检查结果决定可以使用哪一组算术操作。
块来源映射随语义节点一起清空，AST 句柄不写入跨轮缓存。接口缓存恢复的函数体没有源码
区间和 AST，按已检查的语义节点顺序进入相同的 SSA 构造、方言转换和 JIL 发射过程。
有源码区间的函数仍须核对当前快照的 AST。类型、绑定或调用目标信息不足时保留原有下降路径。

普通同步函数可以混用内建整数和 `Bool` 作为参数、局部变量和返回值，也支持无参函数。
同一 IR 上下文按需为每种标量登记操作签名。入口块参数保留声明顺序，每个 SSA 值携带具体类型。
`Int` 和 `UInt` 在 `core.arith` 中使用 `sindex` 和 `uindex`，即使与定长整数位宽相同，
发射 JIL 时也能还原各自的宿主类型。`Bool` 与比较结果共用 `ui1`。
函数体支持局部绑定、读取、赋值、整数常量、加减乘、直接调用以及末尾的显式返回或尾表达式。
例如 `Int f(Int a, Int b) { Int x = a + b; return x * x; }` 只计算一次加法。
两个参数对应入口块参数，`jiang.lang.bind` 的同一个结果供两次 `jiang.lang.read` 使用。
转换目标允许保留函数、绑定、读取、直接调用和 `jiang.lang.return` 终结操作，要求算术操作转换为 `core.arith`。
完成验证后，JIL 依次建立局部存储、执行调用、写入返回值和结束作用域。

带初值的可变局部标量通过 `jiang.place.local` 建立独立位置。它的 SSA 结果始终指向同一个
`!jiang.place.ref<T>`。每次读取用 `jiang.ownership.copy` 产生当前值，每次赋值用 `jiang.place.store` 更新该位置。
整数复合赋值 `+=`、`-=` 和 `*=` 先读取旧值，再求右侧表达式。位置只在声明时开始存活，后续写入
不重复建立存储。语义绑定区分不同作用域的同名局部变量。`ir_integer_locals` 统计整函数中
实际建立的可变位置，`ir_integer_stores` 统计后续写入操作，不包含声明时的初始化。

可变形参仍按值传递。`jiang.place.parameter` 在函数入口把传入的标量绑定到已有的形参存储，
后续读写分别使用 `jiang.ownership.copy` 和 `jiang.place.store`。它不改变调用签名，也不重复发射
存储初始化。验证器按形参顺序检查位置与入口参数一一对应，拒绝绕过位置直接读取原值。
`ir_integer_mutable_params` 单独统计这些形参。

已确定的整数、布尔字面量和能从宿主读取结果的命名常量生成 `core.arith.constant`。属性保留 64 位位模式和
原始符号信息，结果类型记录目标位宽。局部常量初始化沿用宿主的编译期求值结果。

`jiang.lang.call` 通过符号引用类型检查最终选中的声明。可变输入原型按实参列表生成固定签名，
构图时逐项核对实参的 SSA 类型和形参类型，验证器检查具体调用的输入数量和类型。
当前接管参数和返回值均为内建整数或 `Bool` 的普通同步直接调用，
允许位置实参和具名实参，要求显式提供全部参数。含缺省实参的调用、接收者、泛型、外部函数
和特殊调用继续由通用路径处理。调用具有副作用。
例如 `combine(y = g(), x = f())` 调用形参顺序为 `(x, y)` 的函数时，按已检查的绑定先求
`f()` 再求 `g()`。构图按语义节点身份找回实参的源码位置，在有 AST 时核对标签和表达式，
恢复的语义体使用相同的形参顺序。源调用的输入仍保留书写顺序。
转换后按语句顺序检查 SSA 依赖，确保调用的结果不会因递归发射而重复求值、丢失或乱序。
JIL 按顺序将每个实参写入其自身类型的临时存储，沿用现有调用终结指令和后继块。

### 整数比较与分支

同一个 `core.arith.cmpi` 结果既可控制分支，也可直接返回。例如
`Bool above(UInt64 a, UInt64 b) { a > b }` 按无符号 64 位比较。
`jiang.lang.return` 的输入签名按函数的返回类型特化。验证器检查所有出口，包括提前返回，
都使用该函数选定的返回操作。比较结果可直接写入返回位置，无需构造两个返回布尔常量的分支。
比较结果也可存入布尔局部变量，或直接传给 `Bool` 形参。

`if` 可作为绑定的初始值、普通赋值的右侧或函数返回值。条件可以是布尔常量、变量、
返回 `Bool` 的直接调用，或同类型整数的六种关系比较。
`core.arith.cmpi` 的谓词属性标明比较关系，操作数类型决定符号性，结果是一位无符号整数。
两个分支各有一个尾表达式，例如 `Int d(Int a, Int b) { if a < b { b - a } else { a - b } }`。

[`core.cf.cond_br`](../../src/compiler/dialect/core/cf/cf.jiang) 消费布尔值，两个后继块分别计算各自的值，
再通过 `core.cf.br` 将值传给同一汇合块的参数。通用验证器检查跳转实参和支配关系。
JIL 发射前还要求汇合参数只供紧随的绑定、写入或返回使用，两条互斥路径才能直接写入同一目的地。
条件只计算一次，未选择的分支不会执行调用。汇合后可以继续读取绑定和进行下一次分支。

无值条件语句的两个分支可以更新同一外层位置，也可以分别建立局部绑定、嵌套条件和循环。
块末尾无分号的无值 `if` 同样保留分支内的写入和提前退出。
正常结束时，`jiang.lang.end_if` 指向无参数的汇合块。省略 `else` 时，假分支只有这一条边。
`jiang.lang.return`、`jiang.lang.break` 和 `jiang.lang.continue` 直接离开当前路径，不再参与汇合。
验证器沿后继边检查存活路径是否汇合到同一块，并区分语句出口与循环回边。
发射器分别清理两侧的局部存储，恢复外层的活跃局部变量。带有资源析构义务的局部变量
由通用词法块定义清理边界，继续接受借用检查。

整函数中的条件语句、值分支和 `while` 允许用 `&&` 连接这些布尔条件。
各条件的 `core.cf.cond_br` 共享失败目标，成功边指向下一个条件或真分支。
验证器检查右侧各块只求值一棵布尔表达式树，拒绝重复经过同一测试块的路径。
发射器按条件的语法嵌套顺序预留 JIL 块，沿成功边求值，只有前面的条件全部为真才执行右侧调用。

### 整函数内的整数循环

条件为上述布尔表达式或其合取的 `while` 可以直接进入 `jiang.lang.func` 的控制流图。
入口的 `core.cf.br` 跳至循环头，在那里重新求值条件及其输入。`core.cf.cond_br` 的成功边进入循环体，
失败边继续执行循环后的语句。正常结束沿 `core.cf.br` 返回循环头，形参和外层变量的位置跨迭代保持不变。
循环体中的局部绑定在每轮进入时重新初始化。

循环体支持嵌套循环、提前返回以及 `if condition { break; }` 等提前退出。
`jiang.lang.break` 和 `jiang.lang.continue` 各有一条显式后继边，验证器核对它是否指向最内层循环的
出口或测试块。发射时先清理本轮局部存储，再转移控制。验证器还检查每个测试的求值顺序、
完整的块覆盖和回边归属。`ir_integer_loops` 统计整函数内的循环，不重复计入 `ir_while_loops`。

遇到未初始化的绑定、默认实参补齐、值分支内声明、两侧都提前退出的条件语句、
模式测试或含 `||` 的条件时，编译器在写入 JIL 前放弃构造整函数，分别处理控制流和表达式片段。

### 通用词法块

[作用域方言](../../src/compiler/dialect/jiang/lang/scope.jiang) 用 `jiang.lang.scope` 表示一个词法块。
它可以出现在含有泛型、引用、资源、闭包或异步效果的函数中。解析阶段把每个块的语义节点
关联到同一快照的 AST。下降时从 AST 读取语句顺序、操作种类和源码区间，向语义模型取得
绑定和表达式输入。块结构、操作种类或 SSA 验证不通过时报告 `ir_scope_conversion_failed`。
[来源检查](../../test/compiler/ir/framework/run/scope_origin.jiang) 在语句数量相同的两个块之间
替换语法句柄，检查声明与赋值不匹配时拒绝下降。

没有语法句柄的合成块、缓存恢复的语义体，以及提供者没有缓存语法树的块，按语义输入建立
同一组操作并接受相同的验证。例如 `init` 的合成外层块调用用户编写的内层块，两者可以分别
由语义模型和 AST 提供输入。

第一个块参数表示本层尚无
待执行的清理，后续参数按顺序对应未求值的语句与可选的尾表达式。显式出口之后的源码无需求值。

- `jiang.lang.local` 建立存储，`jiang.lang.initialize` 通过前者的 SSA 结果指定初始化目标。
  `jiang.lang.reserve` 只建立存储。初始化期间也可能提前退出，已生效的存储须参与清理。
- `jiang.lang.defer` 消费上一条清理链和延迟执行的输入，返回新链。`jiang.lang.yield_value` 先取得块值，
  再沿链逆序执行本层清理。`jiang.lang.end_scope` 对应没有尾表达式的正常出口。宿主随后按声明顺序
  请求取消作用域内的任务，逆序等待并结束存储。析构处理根据初始化和移动状态插入实际析构。
- `jiang.lang.scope_return`、`jiang.lang.scope_throw`、`jiang.lang.scope_break` 和 `jiang.lang.scope_continue`
  终结当前路径。跨块出口由宿主根据函数、编译期求值或循环目标选择清理深度。
  内层表达式也能退出，发射时同步维护活动的局部变量与延迟清理，兄弟分支共享外层状态。
- `jiang.lang.assign`、`jiang.lang.destructure`、`jiang.lang.guard` 和 `jiang.lang.eval` 保留语句的求值顺序。
  [发射器](../../src/compiler/jil/lower/scope.jiang) 复用已有的表达式、条件和投影转换。
  构造器自身的初始化、模式引入的多个绑定、闭包捕获、任务布局和错误传播仍依赖宿主语义及 JIL 控制流。

完整块在写入 JIL 前验证。除通用的类型与支配检查外，还要核对输入顺序、相邻的初始化目标和
每次延迟清理的前驱，包括出口消费的最后一条链。[反例](../../test/compiler/ir/framework/run/scope.jiang)
分别替换同型绑定、清理链和源输入。[运行样例](../../test/compiler/ir/framework/scope_program.jiang)
用事件编号检查正常路径、提前返回、抛错以及循环跳转中的清理顺序。

`--jil-stats` 中的 `ir_scopes`、`ir_scope_bindings`、`ir_scope_defers` 和 `ir_scope_exits`
分别统计通过验证的词法块、发射的简单局部声明、注册的清理和显式跨块出口。它们是静态计数，
同一个循环迭代多次不会重复统计。成功时可用 `ir_scope_ast`、`ir_scope_no_syntax` 和
`ir_scope_no_origin` 拆分来源，依次表示当前 AST、带来源但无缓存语法树、没有当前语法映射的块。

### 条件与循环片段

整函数转换范围外的 `if`、`guard` 与 `while` 从语义节点建立
[`jiang.lang.branch` 或 `jiang.lang.while`](../../src/compiler/dialect/jiang/lang/control.jiang)。
入口块参数代表待求值的条件和可选的循环体。每个 `jiang.lang.test` 在到达时才求值，
保留调用副作用。其布尔结果供 `core.cf.cond_br` 使用。`&&` 的成功边建立模式绑定后进入
下一测试，任意失败边直接进入失败块。`||` 仍由宿主作为单个条件内部的表达式处理。

循环的成功块用 `jiang.lang.run_body` 消费循环体参数，随后由 `core.cf.br` 回到测试入口。
通用验证检查 SSA 和控制流。方言进一步检查每个槽位恰好使用一次、顺序与源程序一致、
失败边和回边指向正确的块。[JIL 发射器](../../src/compiler/jil/lower/condition.jiang)
沿验证后的边选择目标。模式解构由宿主处理，循环体按通用词法块转换，跳转目标由最内层循环提供。

`--jil-stats` 的 `ir_condition_tests` 和 `ir_while_loops` 统计这些片段中的静态测试数和循环数。
整函数中的测试和循环分别计入 `ir_integer_branches` 和 `ir_integer_loops`。
`ir_short_circuit_edges` 统计两条路径中连接相邻合取测试的成功边数。以上统计不包含 `for` 的迭代协议。

### 迭代协议

宿主根据语义分析选中的协议，求值一次区间边界、连续存储的基址和长度，或调用一次
`make_iterator`。`jiang.lang.for` 接收循环体和初始化后的迭代状态。五个块分别负责入口、
测试、访问当前项、推进和退出。三类协议共用 `core.cf.cond_br` 的成功边与退出边。

| 输入 | 循环头 | 成功边 | 下一轮 |
| --- | --- | --- | --- |
| 区间 | `jiang.lang.in_bounds` 比较当前索引与上界 | `jiang.lang.range_item` 使用当前索引 | `jiang.lang.advance` 的结果沿回边传给循环头参数 |
| 连续存储 | 同样比较索引与长度 | `jiang.lang.index_item` 按索引投影基址 | 同样沿回边传递索引 |
| 序列 | `jiang.lang.next` 调用一次，`jiang.lang.has_item` 判空 | `jiang.lang.unwrap_item` 使用同一结果 | 直接跳回循环头 |

`jiang.lang.visit` 消费当前项和待执行的循环体。方言验证器检查比较、取项和推进使用同一个归纳变量，
回边传递新索引，序列的判空和解包共享一次调用。即使 SSA 类型正确，交换起点和上界或传回旧索引也会被拒绝。
[宿主](../../src/compiler/jil/lower/control_flow.jiang) 读取验证后的入口实参和跳转目标，
负责具体的元素类型、模式绑定和析构。`continue` 先清理当前项再进入推进块，`break` 直接退出，
不会预取下一项。隐藏迭代器的存储跨越整个循环。

`ir_range_loops`、`ir_contiguous_loops`、`ir_sequence_loops` 分别统计三类通过验证的循环。
这些 `for` 片段仍从语义节点建立，整函数 AST 转换尚未覆盖迭代协议。

### 局部表达式

[二元表达式下降](../../src/compiler/jil/lower/control_flow.jiang) 使用
[转换规则](../../src/compiler/jil/lower/arithmetic.jiang) 把相邻的同类型整数运算放入同一 SSA 片段，
将 `jiang.lang.add/sub/mul` 一起转为 [`core.arith.addi/subi/muli`](../../src/compiler/dialect/core/arith/arith.jiang)。
例如 `(a - b) * (a + b)` 中乘法直接使用减法和加法的结果。若将乘法改为除法，
左右两侧各自生成一个独立片段，除法仍由 JIL 直接处理。

比较可以作为片段的根。例如 `a + 1 >= b * 2` 的加法和乘法先生成 SSA 值，再由
`core.arith.cmpi` 产生布尔结果。相等比较沿用宿主的类型分派，只有内建整数的标量比较进入此处。
复杂函数的条件也可以使用这一转换，外围的条件和循环片段按上节所述连接。

块参数依次代表片段外的表达式。每次出现都单独绑定，避免合并两次读取之间可能发生变化的值。
转换后先验证从根结果沿操作数回溯时，每个块参数按源码顺序恰好出现一次。
随后沿 SSA 依赖生成 JIL，先保存左操作数的计算结果，再求右侧。函数调用、借用、类型转换等
在对应的求值位置沿用原有处理，不能提前到片段入口。当前只接受树形依赖。

### 观察转换范围

可以在仓库根目录用开发版编译器检查[回归程序](../../test/compiler/ir/framework/integer_program.jiang)。

```bash
./build/bin/jiangc.next --verify-jil --jil-stats --emit-llvm \
  -o build/integer.ll test/compiler/ir/framework/integer_program.jiang
./build/bin/jiangc.next --verify-jil --jil-stats --check \
  test/compiler/ir/framework/field_program.jiang
./build/bin/jiangc.next --verify-jil --jil-stats --check \
  test/compiler/ir/framework/lifetime_program.jiang
```

普通编译、检查、项目构建和自举都无需额外选项。迁移期间可用 `--legacy-ir` 运行对照路径，
也可继续使用旧的 `--experimental-ir` 显式选择方言路径。嵌套构建的 Provider 继承宿主选项。
两条路径分别缓存目标文件和 Provider 动态库。对照路径共用语义检查、JIL 清理和最终后端，
用于定位方言转换造成的差异。执行 JIL 下降时，方言路径的 `ir_integer_ops` 统计成功转换的
算术操作数，`ir_integer_fragments` 统计 SSA 片段数，每个整函数计一个片段。
`ir_integer_functions` 统计从 AST 或恢复的语义体完成整函数转换的次数，`ir_integer_constants` 和
`ir_integer_calls` 分别统计这些函数中的整数常量和直接调用。
`ir_integer_comparisons` 包含整函数和局部片段中的整数比较。`ir_integer_branches` 统计整函数
内的条件分支，包含循环头的条件跳转。比较和跳转不计入算术操作数。

`ir_field_copies`、`ir_field_moves`、`ir_field_borrows` 分别统计按字段复制、移动和直接借用的次数，
`ir_field_derefs` 统计投影链经过的引用解引用次数。`ir_indexed_fields` 统计同时含内建下标和字段的访问。
`ir_projection_stores` 统计字段或内建下标写入次数，`ir_projection_updates` 统计其中的复合赋值。
`ir_constant_indices` 和 `ir_dynamic_indices`
统计经验证并下降的内建固定与动态索引投影次数。`ir_direct_calls` 统计通过调用片段
验证的同步直接调用，`ir_subscript_calls` 统计其中的下标访问器，复合赋值包含读写两次调用。
`ir_generic_calls` 统计其中携带具体实例编号的调用次数，同一实例可出现多次。
`ir_call_lifetime_flows` 统计这些调用向 JIL 传递的生命周期关系数，`ir_shared_arguments`
统计其中由独占收窄为共享的实参数。`ir_abi_lifetime_flows` 单独统计经 `jiang.lang.call_contract`
传递的关系数，`ir_async_lifetime_flows` 为其中使用异步签名的子集。`ir_abi_shared_arguments`
单独统计通过调用契约验证的权限收窄次数，包含没有返回生命周期关系的调用。`ir_reborrows` 合计
两条路径显式记录的重借用关系数。一次调用可以有多条关系。
`ir_instance_requests` 和 `ir_dependent_requests` 分别统计运行期可达性分析对已绑定调用和
需要外层替换的调用发出的实例请求。包入口和协程派生后都可能扫描同一条边，计数含缓存命中。
统计实际可达实例时读取 `Program.source_instance_count()`。
统计包含标准库等依赖，直接复用产物时不会重新统计。

## 迁移与首个验收场景

1. **先验证共用接口**。在现有编译器旁独立实现最小 IR 核心和混合方言、
   use-def 与重写测试。用两个独立的扩展包实现上面的几何与向量示例，禁止在框架中
   按 `geom` 或 `vec` 名字分支。
2. **接入 Jiang**。用字段部分移动与同一泛型函数的两次不同实例化验证高层方言边界。
   以定宽整数表达式作为代码生成对照，复用现有
   [Semantic Model](semantic-model.md) 和 [JIL](jil.md) 路径验证语义、诊断和执行结果。
   迁移期间保留对照路径和原有的 Provider 源码接口。
3. **扩大覆盖面**。逐步迁移泛型、所有权、编译期执行和协程。保持按函数复用泛型函数体，
   在自举、回归和资源开销验证通过后再移除被替代的旧表示。

首个跨包用例应验证以下行为。

- 输入 `(3, 4)` 得到 `25`，宿主无需安装向量语言的语法别名。带副作用的输入各求值一次。
- 仅请求类型时不触发标量下降。保留向量操作和完全标量化两种目标得到一致结果。
- 同一包的两个别名共享定义。未声明依赖、访问私有操作、类型不匹配及缺少转换均给出定位诊断。
- 转换循环可以终止并报告链路。修改向量包实现后，依赖其下降结果的缓存失效。
- 现有只生成 Jiang AST 的 Provider 仍可编译，跨语言传递非法借用不能绕过检查。

公开 API 的具体形式、动态库 ABI 的版本协商、包清单中的导出语法和转换优先级配置留待原型验证。
