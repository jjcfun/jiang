# IR 实现与验证记录

[架构与概念](ir-framework.md)单独维护。本文集中保存重建入口的用例和对照编译器的迁移记录。
两条路径使用各自的验证命令。

- [构建与验证](#构建与验证)
- [泛型与按需下降](#泛型与按需下降)
- [对照编译器](#对照编译器)
- [跨包实验](#用现有-provider-验证跨包组合)
- [原有编译入口到 JIL 的转换](#编译器中的方言下降)

## 当前架构核对

以[编译器全景](ir-framework.md#编译器全景)为准。下表记录独立入口的实际分工，后续各节只追踪局部调用。

| 组件 | 当前实现 | 待收敛 |
| --- | --- | --- |
| Driver / Parser | Parser 直接生成语法 IR。[Driver](#p1-编译入口与转换流程)组装输入和目标并交付产物 | 构建配置与执行域仍按单次编译选择 |
| Context | `convert.Pipeline.ctx` 管理方言、身份与驻留。操作记录只存一份。类型与属性按句柄[直接读已发布页](../../test/compiler/ir/framework/run/interner_concurrency.jiang) | 写入、按名字查重和具名类型定义仍需分表加锁 |
| IR Storage | 源码绑定图记录模块、文件、包入口、泛型条件、扩展目标与关联类型检查。`Resolution` 分开共享查询和独占恢复 | 整图恢复仍需等待共享任务结束 |
| AnalysisManager | 管理作用域、块内唯一键和支配分析。公开接口检查按需计算可达性 | 类型匹配索引由方言维护，跨版本失效范围待收敛 |
| RequestManager | `Resolution.shared` 统一签名、布局常量、初值求值与泛型实例准备的认领、等待和发布 | 签名等待可交错，布局依赖的提交仍由协调域顺序推进 |
| PassManager | [函数转换与所有权检查](#p1-函数转换与所有权-pass)、core 与 LLVM 下降已接入 | 发布函数集合时仍同步复核实例的写入来源和调用契约 |
| 函数任务 | 正式入口[分批并行转换](#p1-函数批量转换)，同组等待期间继续启动函数，按源码顺序提交结果和诊断 | [单项转换与按需加载](#p1-单项转换与按需加载)可交错推进，批次之间仍需汇合 |
| 增量编译 | 可选的[增量会话](incremental.md#声明索引更新)复用 Context 和已检查函数。按文件版本复用语法，批量更新导入、类型别名和普通函数，通过普通批次重新转换失效项 | 结构变化仍扫描整组声明以预检变更。命令行仍为单次会话，尚未复用发射产物 |

执行域由运行时提供。入口选择协调域，函数批次由协调域和独立串行域分担，解析和 LLVM 下降还会使用并发工作域。
PassManager 负责已接入的转换，Pass 沿用调用方的域。

三个名称相近的对象有不同职责。`sema.signatures.Requests` 提供语义查询，`evaluations.Requests` 管理求值根与结果，
`ir.RequestManager` 管理跨任务协作。前两者仍有调度逻辑待迁移。

数据持有关系、访问边界及尚未收敛的设计统一记录在[存储架构审计](storage.md)。

### P2 局部失效

[交错测试](../../test/compiler/ir/framework/run/revisions.jiang)在两批读取之间改名，验证外层索引仍可用、内层查找更新且旧凭据不能提交。
另一个任务在取得提交权后暂停。更新先隔离旧订阅，等待写入退出后才替换，旧结果不能发布。
取消更新也必须等旧写入结束才能重新认领对应的键。等待与恢复都在请求锁外。
[函数编辑测试](../../test/compiler/ir/framework/run/function_edits.jiang)从新语法 IR 更新旧符号对应的声明。
[语义查询](../../src/compiler/dialect/jiang/sema/signatures.jiang)确定直接失效的键，
[源码绑定](../../src/compiler/dialect/jiang/sema/symbols.jiang)重建改名所在块的查找索引，
[解析图](../../src/compiler/dialect/jiang/sema/members.jiang)撤回旧签名。比较基准为同一 Context 下重新收集的声明。

[函数任务测试](../../test/compiler/ir/framework/run/function_tasks.jiang)在保留函数集合的会话中启用依赖记录。
[FunctionPass](../../src/compiler/dialect/jiang/sema/functions.jiang)提取直接调用、取函数地址和构造操作使用的签名。
[转换任务](../../src/compiler/rebuild/stages.jiang)交回函数体和读取凭据。提交时请求表复核输入并登记反向依赖。
[刷新入口](../../src/compiler/rebuild/revisions.jiang)按源码顺序对失效区间执行原有转换与所有权检查，
在原位置替换函数。独立编译默认不记录跨版本依赖。

[默认值编辑测试](../../test/compiler/ir/framework/run/file_inputs.jiang)同时保留显式传参和省略实参的调用方。
等宽修改整数默认值只替换附属函数。移动默认表达式还会重检正文位置改变的主函数。
测试从解析图核对唯一的 `default_use`，修改切片默认值时检查调用方身份、嵌套依赖、显式实参覆盖和错误恢复。
[复核测试](../../test/compiler/ir/framework/run/high_level.jiang)验证重叠路径去重，以及与改动无关的调用方不会被选中。
跨 Context 对照会展开实例与静态字节符号中的驻留编号，核对其实际内容。
嵌套默认值测试反复反转和删除依赖，从空槽和存活边分别恢复索引，核对图大小、无关函数身份和成环诊断。

[属性驻留测试](../../test/compiler/ir/framework/run/interning.jiang)区分整数和同值源码偏移。
`Context.same_after_shift` 核对统一平移量。`Symbols.compare_header` 使用 `Context.same_except_offsets` 判断语义是否改变，
保留方言、驻留名称和所有非偏移参数的比较。局部间距改变后，绑定图记录新坐标，未移动的调用方保留原请求版本。
[声明编辑测试](../../test/compiler/ir/framework/run/function_edits.jiang)双向核对位置移动、参数改名与局部间距变化。

测试中 `f` 调用 `g`，`h` 独立。修改 `g` 的正文字面量后只重算 `g`，修改形参名后重算 `f` 和 `g`，
相同输入再次刷新时没有重算。形参名变化保守地视为签名输入变化。每次成功刷新后，逐个验证函数 IR，
并与新建 Pipeline 冷编译得到的格式化 IR 对照。

同一测试先拒绝两个函数同时改成同名，再交换首尾函数并保留中间函数，随后一起改名被调函数和调用点。
连续两次提交未初始化读取均应报错，修复后只重算出错函数。当前按声明位置匹配，位置变化也计入差异。

单文件末尾追加一个调用已有函数的新定义时只重算新函数，删除它时重算零个函数。
在文件中间重新使用刚删除的名字并改变参数列表，新定义和后移的函数都要重算。
清空文件后旧签名与函数体不可见，恢复文件时重新转换全部函数。
删除仍被调用的函数后，原位的调用者也会失效。缺少被调函数和未初始化读取两组错误均与冷编译
核对诊断数量、错误码、严重级别、文件和字节范围。

两文件用例先收集固定的具名导入，再把两个文件的直接函数交给同一个增量会话。
根模块与依赖模块各有一个名为 `stable` 的函数。增删依赖模块中的定义时，根模块的同名函数仍可复用。
将 `lib.value` 移到根模块后，原限定调用的诊断与冷编译对照。移回后只重算调用者和被移动的函数。
仅修改导出函数的正文时，调用者的结果仍然有效。撤销 `public` 后核对可见性诊断，
恢复后清空请求和分析缓存，从 IR 重建绑定并核对两个作用域的查找结果。
[声明移动](../../src/compiler/ir/body.jiang)仅允许符号表之间无 SSA 依赖的叶操作或空作用域。
[作用域测试](../../test/compiler/ir/framework/run/symbol_scopes.jiang)检查原块和目标块索引失效、插入顺序与非法移动。
源码声明操作按函数编号复用，签名请求独立复用空位。两个模块增删同名函数时核对未改模块的块句柄和修订号，
跨模块移动并恢复后核对未改函数的签名操作句柄。测试覆盖方言和函数任务，未通过命令行重新加载文件或更改导入路径。

三文件用例中，根模块通过通配导入引用中间模块，中间模块公开转发依赖模块的函数。
从空依赖开始，分别验证新增公开函数、与根模块的同名冲突、撤销公开权限、恢复、删除和再次新增。
[导入边](../../src/compiler/dialect/jiang/sema/extension_bindings.jiang)保存是否通配，即使目标暂时没有任何导出，
也能在后续编辑时识别需要更新的作用域。冲突时保留先前的绑定，调用不可见函数时与冷编译核对诊断。

同一文件的首个具名导入与后续导入共享文件作用域。修改导入时，[源码绑定](../../src/compiler/dialect/jiang/sema/symbols.jiang)
按旧位置、所属模块和原目标定位导入边，[解析图](../../src/compiler/dialect/jiang/sema/aliases.jiang)同步更新已绑定路径。
声明图保留原函数，扩展可见性索引从当前导入边恢复。导入变更按各作用域中改变的名字失效，函数体仍走原有批次。
[三模块测试](../../test/compiler/ir/framework/run/function_tasks.jiang)让两个模块分别定义同名同签名函数。
仅更换导入目标后，调用操作引用新符号，只重新转换调用方，两个被调函数的请求凭据都继续有效。

通配导入可转发公开模块别名。测试在转发函数与转发模块之间切换，验证限定调用，并连续增删同一条导入八次，
核对解析图操作数和路径复用。两条等价路径分别删除时，仅最后一条消失才撤回名字。
[正式入口](../../src/compiler/rebuild/pipeline.jiang)与增量会话从同一份[已绑定路径](../../src/compiler/dialect/jiang/sema/members.jiang)
计算可达文件，包加载器只提供额外的检查入口。路径遍历在任务汇合后独占解析图，临时邻接表随计算结束释放。

[FileInputs.refresh](../../src/compiler/rebuild/inputs.jiang) 复用正式入口的路径解析，按版本保留可达文件的语法。
选择包入口时传入清单文件，令 [Graph](../../src/compiler/rebuild/package_graph.jiang) 检查本轮依赖图。
清单头和已检查的字段按版本复用。目录向上查找只跨轮保留词法父目录的清单编号，
每轮重新检查清单是否存在和导入的真实路径。目录边界的命中和未命中只缓存到本轮结束。
每轮临时收集包根和导入目标。输入结构稳定时复用 `prepare_body_edits`，结构变化时由 `revise_sources` 预检并提交。已绑定路径由语义方言维护。
[编辑计划](../../src/compiler/rebuild/revisions.jiang)区分输入序号和发布位置。普通文件和预导入组均先检查变化的函数，
再由 `FunctionBatch.install` 写回目标位置。命令行单次编译无需创建 FileInputs。
[文件增量测试](../../test/compiler/ir/framework/run/file_inputs.jiang) 对照冷编译的函数 IR 和错误位置，
覆盖循环导入、撤回错误依赖、重新导入、同名函数替换导入和清除编辑器覆盖后恢复磁盘内容。
包入口用例按文件身份比较模块限定名，覆盖依赖改指、包根切换、预检失败恢复和清空索引后的包根重建。
[函数转换](../../src/compiler/dialect/jiang/sema/functions.jiang)在任务内记录普通调用和取值的模块路径。
提交前对查找键和签名键去重，与语法输入一起校验版本。查找键只记录版本，声明仍从作用域读取。
新增同名函数时，原先使用内建断言的调用方要重算，同名局部参数的使用者保留原结果。

[普通重载](../../src/compiler/dialect/jiang/sema/signatures.jiang)按新声明顺序预检，首项使用源码名，
后续项沿用冷编译的重载编号。增量更新把后继写回前一项的绑定操作，清空索引后可从操作恢复重载链。
通配导入转发整组的首项，逐候选检查可见性。首项私有时仍能通过转发使用后续公开候选。
候选集变化通过原模块的名称依赖传播。文件增量用例对照 `pick(null)` 的歧义诊断和恢复后的 IR，
并检查未选中候选的正文编辑不会触发调用方重算。

[类型绑定](../../src/compiler/dialect/jiang/sema/type_bindings.jiang)在文件批次中预检重复声明和通配转发。
[解析图](../../src/compiler/dialect/jiang/sema/members.jiang)与冷编译共用路径编码，复用空位并按需解析。
文件批次从路径属性建立临时反向依赖。名字变更沿引用它的路径传给所有转发名。
相同路径保留操作句柄，只有受影响的结果退回请求状态。类型绑定索引随操作增删就地更新。
函数头的直接依赖按需反查，声明结构或模块指向变化后丢弃该索引，下次从语法恢复。
函数体的类型注解随转换登记到请求依赖图。即使当前没有别名，也要观察尚未命中的类型名。
名义类型和隐式约束尚未接入逐函数失效，编辑期间仍需独占源码绑定。

[隐式预导入](../../src/compiler/rebuild/inputs.jiang)的候选来自解析器已扫描的标识符。判定遮蔽时使用
本轮完整声明。涉及核心模块的检查复用正式入口的可达性、按需转换和所有权检查。
输入未变时可直接复用整个声明组。只改独立函数正文时，[重新转换](../../src/compiler/rebuild/revisions.jiang)
使用原有的语义和所有权 Pass，按符号定位结果，不假定发布顺序与源码一致。
声明或预导入规则变化、需要重新求值或更新跨函数约束时，保留 Context 和目标配置，重新收集并检查。

### P0 签名提交与作用域索引

```text
pipeline.lower → tasks.convert_roots → complete → tasks.advance_work → stages.resolve_item / PassManager.run_on → FunctionPass
    → Resolution.shared (RequestManager)       认领或订阅签名
    → Resolution.with_declarations           定位声明槽或读取已有签名
    → 锁外准备类型、推导契约并构造签名
    → RequestManager.commit                   核对提交权后释放请求锁
    → DeclarationGraph                        核对声明并改写操作、链接和入口
    → 解锁后通知等待者
```

以上为首次计算路径。请求表命中时直接读取结果。解析图的 AnalysisManager 缓存作用域索引，
签名完成状态只由图中操作表示。[跨域提交](../../test/compiler/ir/framework/run/high_level.jiang)和
[清空缓存后恢复](../../test/compiler/ir/framework/run/alias_queries.jiang)使用正式提交和查询接口。

### P0 索引恢复

| 数据 | 事实来源 | 恢复方式 |
| --- | --- | --- |
| 模块与文件的双向索引 | 绑定图中的 `jiang.sema.source_module` | 校验模块顺序和文件唯一性，从属性读取所属包入口，覆盖空文件 |
| 公开接口可达性 | 模块、值和类型绑定，已发布的扩展接收者 | 每次从包入口重新计算，检查结束即释放 |
| 求值需求 | 本轮语法 IR | 按目标检查声明和函数体，遇到第一个求值点即停止 |
| 名称、重载、可见性和声明头 | 绑定图的作用域和绑定操作 | 新建 AnalysisManager，验证图后替换索引 |
| 已解析的签名和接收者 | 解析图的 `jiang.sema.declared` | 完整恢复时清除请求结果与图分析，首次请求读取原操作并发布 |
| 借用槽、区域映射、复制与移动权限 | 绑定图中的类型头和形参约束，解析图中的布局、签名、别名与实例 | 清空布局和原型索引，用任务局部栈按依赖顺序重建 |
| 核心 Trait 身份 | 绑定图中的隐式模块、类型声明与关联项 | 从当前核心模块重新查找 Sendable、Sequence、Iterator、Contiguous 和 Element |
| 泛型等式与常量条件 | 绑定图中的 `jiang.sema.condition_request` 和 `jiang.sema.generic_conditions` | 按操作顺序收集未完成请求，已完成的测试按泛型声明身份加入实现索引 |
| Trait 方法选择 | 解析图的 `jiang.sema.method_binding` | 按块查询选择操作，完整恢复时核对要求和实现的签名 |
| 约束与调用边 | 解析图中已提交的操作 | 仅复核约束时保留现有签名请求，要求声明未变 |

绑定图根块追加模块、扩展和条件请求时统一更新作用域索引。即使操作没有符号名，块尾也已改变，
只读查找会拒绝沿用旧的索引位置。条件请求完成时原地更新，保留原操作的位置和身份。

完整恢复要求任务已汇合。独立请求句柄、未完成的生产或未撤销的订阅会阻止清理。
清理后只读订阅可观察到 `missing`，首次主动请求负责恢复签名。恢复失败时不能把旧请求结果当成当前声明。
[回归用例](../../test/compiler/ir/framework/run/alias_queries.jiang)覆盖同名旧签名、重载顺序、空文件、未解析类型和循环别名。
[布局恢复用例](../../test/compiler/ir/framework/run/rebuild.jiang)先完成声明和签名，清空布局并向整数类型注入错误借用槽。
连续恢复两次，核对反向绑定的区域、泛型枚举载荷、形参的 Copyable 约束、固定地址记录和可变切片。
[泛型条件恢复用例](../../test/compiler/ir/framework/run/rebuild.jiang)分别在首次准备前、部分失败后和全部完成后恢复索引。
[扩展索引测试](../../test/compiler/ir/framework/run/high_level.jiang)验证旧的核心符号和待处理标记被清除，以及条件先于扩展头出现时的绑定。
[求值需求](../../src/compiler/dialect/jiang/syntax/syntax.jiang)由语法方言识别全局存储、常量、编译期语句、枚举判别值、
局部求值和数组操作。Driver 只决定所选目标是否需要这项查询。跨编辑时仍需验证布局和类型准备的失效范围。

[完整恢复](../../src/compiler/dialect/jiang/sema/signatures.jiang)在解析图的一次遍历中重建声明索引，
同时提取类型别名查询、布局常量和按父子排序的投影。任务在锁外从源码绑定图恢复类型名，核对投影和布局。
别名与布局常量先经过解析图校验，再用于恢复其余索引。单独恢复函数约束时跳过这批类型数据。
完整恢复中途失败后必须先修复输入并重试，不能将部分恢复的状态交给其他任务。

声明收集结束时，扩展目标和关联类型约束写入绑定图的 `extension_binding` 操作，随即释放
`Index.pending` 和整个 `traits.Table`。声明准备只持有可重建的操作句柄。

- `extension_target` 保留目标类型表达式、可见性、来源和权限。恢复时按接收者实际发布顺序重建候选链，
  跳过已有接收者的目标，允许扩展先于类型声明。
- `associated_bound` 检查成功后原地改写为 `item_binding`。无需扩展时也记录完成状态。
  检查失败则保留原约束和位置，重试时之前的选择只计一次。

[恢复测试](../../test/compiler/ir/framework/run/rebuild.jiang)在准备前和重试前分别清空缓存，
核对前向扩展、关联类型的实现身份、记录条数及后续约束失败的位置。

删除操作可能压缩 IR 存储，旧操作句柄随之失效。当前恢复范围是整张图，恢复期间需要独占修改权。
[别名与常量用例](../../test/compiler/ir/framework/run/alias_queries.jiang)覆盖冲突、删除和再次恢复。

[静态数据收集](../../src/compiler/rebuild/stages.jiang)在外部链接写入结束后按声明顺序读取。
图锁内每批只取固定数量的操作属性句柄，锁外解码并收集导出全局变量。游标只在本轮发射期间有效。
显式转储解析图时，[转换流程](../../src/compiler/rebuild/pipeline.jiang)触发完整恢复、约束索引复核和最终验证与格式化。
这三项操作均要求独占 `Resolution&!`，正常发射不经过该路径。
[Resolution](../../src/compiler/dialect/jiang/sema/members.jiang) 用 `Mutex<Declarations>` 直接持有一张声明图。
所有访问都经过 `with_declarations`。同步回调不能重入、等待或带出图内借用。校验失败时图仍在原处。
并行阶段只允许短查询与提交。取得 `Resolution&!` 后才允许预检导入、恢复索引或转储整图。
这些步骤仍持图锁，前提是其他任务已经汇合。不得将整图操作移入并发查询路径。
[跨域默认值用例](../../test/compiler/ir/framework/run/high_level.jiang)在两个任务发布后重复检查恢复、转储与后续查询。

### P0 共享状态与锁范围

| 入口 | 持锁工作 | 锁外工作 |
| --- | --- | --- |
| [RequestManager](../../src/compiler/ir/requests.jiang) | 认领、检查等待环、登记或分离订阅者、确认提交权 | 生产、声明写入、协程挂起和恢复 |
| [签名](../../src/compiler/dialect/jiang/sema/signatures.jiang) | 查找或建立声明槽，读取链接，复核目标后提交 | 推导接收者、形参、返回类型和契约 |
| [类型和布局常量](../../src/compiler/dialect/jiang/sema/type_names.jiang) | 读取请求与结果，核对并发布操作和索引 | 展开类型、校验嵌套常量、构造初值属性 |
| [函数提交](../../src/compiler/dialect/jiang/sema/members.jiang) | 逐节点读取默认值依赖，核对版本后整批发布 | 遍历函数体、检查默认值循环、传播约束 |
| [扩展](../../src/compiler/dialect/jiang/sema/extensions.jiang) | 查询、发布及失效可达性缓存 | 遍历导入图，选择适用实现 |
| [关联项](../../src/compiler/dialect/jiang/sema/associated.jiang)与[公开接口](../../src/compiler/dialect/jiang/sema/surface.jiang) | 读取成员键、规则和操作属性 | 排序、合并约束、计算公开路径和诊断 |

函数提交的锁内成本随调用点、默认值和约束数量增长。整批可见性依赖同一次提交，仍需在函数并发时测量锁等待。
[取消和重试测试](../../test/compiler/ir/framework/run/high_level.jiang)先用反向依赖确认任务已挂起，再取消构造任务，
检查未提交的约束不会进入图。跨函数泛型增长环在索引恢复后保留调用点诊断，删除增长边后重新检查可通过。
[共享声明测试](../../test/compiler/ir/framework/run/shared_declaration.jiang)覆盖取消订阅、重新等待与过期提交。

### P0 类型匹配

`Resolution` 持有 [TypeMatcher](../../src/compiler/dialect/jiang/sema/inference.jiang)。
任务共享只读索引。依赖判断、候选类型替换、模式检查和扩展匹配都不需要借用声明图。
重新绑定持有驻留的实例键。只有发布布局需要定位操作，发布前核对所属图、实例符号和键。

完整恢复需要独占 `Resolution`。扫描解析图时收集 `nominal_instance` 的操作和属性句柄，
`Resolution.restore_indices` 解锁后校验实参和布局，同时收集布局根。实例校验通过后才发布布局常量并替换匹配索引。
操作压缩后，写入前必须完成恢复。直接恢复与 `signatures.Index.rebuild_bindings` 使用同一入口。
匹配索引只负责名义实例。关联类型槽由 `Formals` 按投影操作恢复。
[正式入口](../../src/compiler/rebuild/convert.jiang)直接查询类型依赖。
[方言测试](../../test/compiler/ir/framework/run/high_level.jiang)单独覆盖嵌套名义实例的替换和重新发布。

### P0 嵌套关联类型

```text
声明阶段  Index.open_projection → 源码图的 parameter 与直接投影
查询阶段  requirement_signature → expand_projection → 解析图的 jiang.sema.projection
重建阶段  Symbols.rebuild → restore_projections → Formals → 单态化逐层代入
```

[递归 Trait](../../test/rebuild/run/associated_recursive.jiang) 的每个已用接收者只展开下一层。
槽的父符号标识接收者，同一接收者的映射仅登记一次。重建时按父子顺序重算约束并核对映射。
[跨域测试](../../test/compiler/ir/framework/run/high_level.jiang)共享同一份形参索引展开嵌套关联类型，再从独立索引查询同一路径，
检查槽身份、重复发布、索引重建和未展开的下一层。正式入口通过共享借用展开关联槽。

[关联类型查询](../../src/compiler/dialect/jiang/sema/associated.jiang)只取接收者涉及的 Trait 成员和成员对应的细化规则。
在图锁外按原声明顺序合并约束、驻留槽位，随后核对并发布投影。索引重建按操作顺序收集已发布的投影，
解锁后按同一路径重算。声明序号只用于排序，清空索引后可从 IR 恢复。

### P0 导入传播和导出检查

[导入队列](../../src/compiler/dialect/jiang/sema/imports.jiang)持有待处理边和各模块的导出进度。
只有读取路径和提交绑定需要访问解析图。迟到的本地声明可以替换隐式导入，提交时核对操作、路径和原目标。
相同绑定重复提交不改写操作。传播队列、源码符号表和类型索引仍由声明收集任务独占。

[公开接口](../../src/compiler/dialect/jiang/sema/surface.jiang)在本轮声明完成后检查。
导入队列已释放。按模块直属绑定遍历公开转发，重载组逐项检查可见性。公开类型路径来自根块的类型绑定，
扩展来自按接收者恢复的索引。模块搜索不越过包边界，每个依赖包从自己的入口开始。
每次最多读取 32 个操作，带出相关的属性句柄和位置。检查泛型、签名、关联类型和字段时已释放图锁。
公开路径校验通过后，跨批次按输入文件编号和源码偏移选择最早的声明诊断，避免前向查询或并发发布改变结果。检查期不允许并发删除或替换本轮声明。

### P0 接收者与源码绑定

```text
Index.selection → 计算型导入登记 → 求值与导入选择
Requests.prepare_signature → 本次推导使用的 Self 和签名类型
    → SignatureUpdate → Resolution.commit_signature → jiang.sema.declared
    → DeclarationGraph.receiver → 按作用域读取已提交的 Self
```

[函数声明头](../../src/compiler/dialect/jiang/sema/headers.jiang)保留容器语法和泛型声明。
解析图在已完成的签名属性中保留接收者，复用同一作用域索引。别名和嵌套声明按原作用域解析。
[同名静态方法](../../test/compiler/ir/framework/run/high_level.jiang)验证过期提交不可见、跨域提交与清空分析后重查。
[泛型签名重试](../../test/rebuild/run/generic_method_retry.jiang)需要等待数组长度，
[计算型导入](../../test/rebuild/run/direct_ir_alias_discovery.jiang)在发现后续模块后重试。

### P0 函数约束提交

```text
FunctionPass.run → FunctionTask.pending
    → verify_functions → Resolution.publish_definition
        → 锁外检查已发布的依赖和本批次内的环
        → 锁内核对依赖版本
        → default_use + extension_call + obligation
```

[函数任务](../../src/compiler/dialect/jiang/sema/functions.jiang)独占普通调用、隐式迭代、默认值、
常量条件和存储要求。转换中途等待布局时，局部求值可使用已闭合的区域，外层函数批次仍归任务独占。
[提交](../../src/compiler/dialect/jiang/sema/members.jiang)只为默认表达式之间的依赖检查递归。
任务按节点读取邻接边，在锁外维护访问集合和队列。追加嵌套依赖或重建索引会推进版本。
提交和报告成环前都要核对版本。版本变化时保留任务数据，重新检查，不重复执行函数转换。
无嵌套依赖的任务直接提交。独占重建索引时复用相同的可达性算法。
[重试测试](../../test/compiler/ir/framework/run/high_level.jiang)覆盖同批成环、借用标记以及重试后的来源位置。
跨域用例让两个任务连接两条依赖链，验证只有一个方向提交成功，重建后仍拒绝反向连接。
扩展重选按选定调用点独立提交。类型准备产生的约束随各自的类型查询提交。
本次提交边界是函数转换和 IR 验证完成，后续所有权检查仍可能报告错误。

### P0 类型约束提交

[类型查询](../../src/compiler/dialect/jiang/sema/type_names.jiang)按别名和布局的嵌套深度记录泛型条件、
句柄和枚举判别值要求。只有发生实例化的层才分配批次。别名绑定或布局闭合时提交本层要求。
外层失败会丢弃剩余批次，再次查询可直接读取已完成的内层结果。
扩展接收者尚未齐备时，查询将实例键、可选作用域和使用位置作为 `jiang.sema.obligation` 的 `type_bound` 记录提交。
[声明准备](../../src/compiler/dialect/jiang/sema/signatures.jiang)在接收者就绪后从解析图分批读取，锁外复核约束。
复核产生的条件通过原有的约束传播流程处理。类型实参检查本身不会引入调用边或触发单态化。

[记录构造](../../src/compiler/dialect/jiang/sema/functions.jiang)用独立的临时批次探测期望类型。
实际构造的要求随函数任务提交。约束传播和索引恢复只读取已发布操作。
[高层测试](../../test/compiler/ir/framework/run/high_level.jiang)覆盖挂起时取消构造任务、放弃探测、
重试后只保留成功位置，以及在两次读取之间显式追加增长边。

### P0 泛型约束与调用复核

```text
解析图中的 obligation 与 extension_call
    → Requests.check_constraints
        → Obligations.read             本轮读取进度、增长图、传播队列
        → Obligations.link             沿 Trait 调用补充实现依赖
        → CallGraph                    调用关系、扩展选择和复核顺序
    → FunctionBatch.check_instances        只读复核写入来源和调用契约
    → applications.Bindings            实例规划只借用重选表
```

解析图锁内按批读取约束属性和位置，在锁外解码、检查增长并传播调用。
函数转换只登记调用和默认值依赖。每轮检查独占 `core.generic.ExpansionGraph`，重选扩展时续读新增要求。
[布局和计算型导入](../../src/compiler/rebuild/evaluations.jiang)若先请求泛型实例，在求值前单独运行读取和链接。
检查开始时清空上轮结果，
失败时丢弃本轮临时状态。布局求值可以使用本轮选择，依赖就绪后重新检查。仅在约束全部通过后复核借用并发射。
[重查测试](../../test/compiler/ir/framework/run/high_level.jiang)覆盖错误与删除调用后的失效，
[扩展用例](../../test/rebuild/run/direct_ir_dispatch_recheck.jiang)对照编译期与运行期的默认实参。

### P0 Trait 方法选择

```text
Requests.implementation → 核对需求与实现的签名
    → Resolution.record_method → 解析图的 method_binding

applications.find_witness → Resolution.method → 查找目标声明，返回其签名
    → Witness.bind → 锁外绑定接收者和方法泛型实参
```

解析图以需求和实现方的符号对索引方法选择，目标签名通过图的作用域索引读取。
`method_binding` 和 `projection` 注册 `index_key`。同一块中，各方言用各自的属性区分键的含义。
[块索引](../../src/compiler/ir/symbols.jiang)只保存操作编号，追加时从上次末尾继续，改键时按块重建。
同键改写直接从操作读取新内容。名称和结构化键分表保存，共用块修订号。
[索引测试](../../test/compiler/ir/framework/run/symbol_scopes.jiang)核对同名符号、未命中后追加、重复键及改键恢复。
调用检查、泛型约束传播、常量求值和实例规划共用同一条查询路径。源码绑定图不再追加方法选择。
[方法绑定测试](../../test/compiler/ir/framework/run/high_level.jiang)覆盖缺失签名、跨域重复提交、冲突和删除后重建。
[默认实参辅助函数](../../test/rebuild/run/direct_ir_tdefault_args.jiang)也能使用 `Self`。
声明登记与实例规划共用 `Header.is_method`，避免将这类函数当作协议要求分派。

### P0 语义模块依赖

- [生命周期契约](../../src/compiler/dialect/jiang/ownership/types/lifetime.jiang)定义路径、来源与目标、排序和验证。
  [签名推导](../../src/compiler/dialect/jiang/sema/life.jiang)解释 Jiang 的缺省规则和 `@life`。闭包和借用检查直接读取契约。
- [数值检查](../../src/compiler/dialect/jiang/sema/numeric.jiang)通过 `control.require` 生成失败分支，独立于函数体的值合流和字段访问。
- [数组索引](../../src/compiler/dialect/jiang/sema/arrays.jiang)只依赖通用诊断结构，无需导入类型解析模块。

`sema` 包内的文件导入已无环。语义依赖仍允许递归，由签名和类型请求处理。

### P0 扩展查询共享

[扩展索引](../../src/compiler/dialect/jiang/sema/extensions.jiang)从导入边推导模块可达集。
同模块、私有声明、基础模块以及无导入的查询直接返回。其余查询先查缓存，未命中时在锁外遍历导入图。
同一模块允许并发计算，只有第一份结果进入缓存。修改导入图需要独占索引，新增私有边仅使起点失效，新增公开边清空缓存。

[实现匹配](../../src/compiler/dialect/jiang/sema/providers.jiang)只读实现表。候选、递归检查栈和临时证据由调用方或本次查询持有。
[跨域测试](../../test/compiler/ir/framework/run/high_level.jiang)从扩展声明恢复索引，检查两个域对私有导入和公开转发的选择及顺序。

### P0 泛型约束与布局

`Requests.probe → applications.probe → providers.Table.check` 只读声明、实现和布局。
[类型能力查询](../../src/compiler/dialect/jiang/sema/shapes.jiang)优先读取已发布的布局。
对尚未生成布局的类型，查询和完整布局使用相同的类型拆解规则。查询局部缓存记录复制与移动能力、公开区域、物理借用槽和确定借用，
数组只访问一次元素类型。形参的未知复制能力保留到实例化。

[跨域约束测试](../../test/compiler/ir/framework/run/high_level.jiang)让两个域通过同一个条件实现检查数组，
核对实现证据、失败位置和错误码，确认检查没有写入共享布局。再生成完整布局，对照共享和独占借用、
嵌套元组、零长度数组和拥有句柄的复制能力。

### P0 存储检查、声明准备与常量依赖

[存储检查](../../src/compiler/dialect/jiang/sema/storage_checks.jiang)只读类型属性。
形参占位槽可以随实例化消失，含有确定借用的聚合不能作为缓冲区元素。
[高层测试](../../test/compiler/ir/framework/run/high_level.jiang)对照布局生成前后固定地址、形参、零长度数组和拥有句柄的诊断。

`Index.prepare` 按需读取条件、常量和扩展接收者。扩展登记和待决约束验证在图锁外完成。
`Obligations.check` 只读名称和布局，返回完成、等待或失败。等待时保留符号和位置，调用方不会拿到半份调用图。
[组合用例](../../test/rebuild/run/direct_ir_constraint_demands.jiang)在一次转发中引入枚举判别值和常量等式，
[反例](../../test/rebuild/fail/direct_ir_constraint_demands.jiang)验证求值后仍会拒绝错误的实参。

### P0 查询独立返回布局依赖

```text
pipeline.lower → tasks.convert_roots → stages.FunctionBatch → jiang.sema
                         ↑                   ↑              │
                         └──── Demand ───────┴─ Issue.dependency
```

数组长度、哨兵、枚举判别值和泛型实参缺少初值时，查询返回符号、引用位置和局部标记。
[候选筛选](../../src/compiler/dialect/jiang/sema/functions.jiang)遇到未决依赖就交回调用方。
[布局调度](../../src/compiler/rebuild/tasks.jiang)把布局常量依赖交给同一张请求表，发布后继续转换。
[所有权检查](../../src/compiler/rebuild/stages.jiang)区分来源和常量的唤醒事件，嵌套求值只要求其可达函数完成检查。
[只读查询](../../test/compiler/ir/framework/run/high_level.jiang)反序发布两个实参，
[重载用例](../../test/rebuild/run/direct_ir_layout_overload.jiang)验证两次调用按求值结果选择不同候选。
[递归构造器](../../test/rebuild/fail/direct_ir_layout_recursive_init.jiang)在无关常量求值后仍保留原调用位置。

### P1 转换规则与函数发布

[转换目标](../../src/compiler/ir/conversion.jiang)默认只匹配具体签名。独立入口的 core 与 LLVM 目标开启原型匹配。
精确规则优先，缺失时才沿用一对一保结构规则。一对多展开仍需显式匹配签名。
目标操作按源操作的实际输入和结果类型驻留，转换路径、展开预算和属性验证由本次计划管理。
[跨域用例](../../test/compiler/ir/framework/run/conversion.jiang)让两个任务使用同一个目标转换可变参数操作，
核对目标身份、SSA 结果、精确规则优先级和共享规则表不变。

[函数转换](../../src/compiler/rebuild/stages.jiang)由 `Conversion.lower` 运行 FunctionPass 和嵌套定义验证。
完整编译时 `FunctionBatch.publish` 同步提交约束、嵌套定义、默认实参和所有权工作项。
完整组的局部编辑先在 `FunctionChecks` 暂存默认值依赖，安装结果时由 `Resolution.replace_defaults` 检查并写回。
需要其他定义提供来源的局部编辑由 `Publication.check_edits` 在安装前交给同一所有权 Pass。
安装前对照新旧构造器字段来源和接收者方法结论。证明变化时，[调用方复核](../../test/compiler/ir/framework/run/file_inputs.jiang)
借用已检查的正文和候选证明。函数结果按需保留 `ProofUsers`，其[逆后序遍历](../../test/compiler/ir/framework/run/high_level.jiang)
只处理变化可达的子图。中间定义可单独更新证明，原函数体保持不变。失败时放弃本批次，完整检查负责产生诊断。
等待队列随本轮检查结束释放，[跨函数来源证明](incremental.md)随保留的函数结果一起失效。
等待局部初值时，协调器可先发布已经闭合的区域，恢复帧仍归任务持有。
批量转换和单项转换共用 `Conversion.prepare`、`Conversion.emit` 与 `FunctionBatch.accept`。
所有权检查与清理生成只借用 `Pipeline&`，改写归任务所有的 Body。延迟析构、比较和常量读取通过
`Context.intern_operation` 在同一个临界区内查重和注册。

### P1 单项转换与按需加载

[协调器](../../src/compiler/rebuild/tasks.jiang)先准备单个定义的签名，返回后才查询函数集合，
已提交的函数跳过正文。按需加载使用以下边界。

```text
FunctionBatch.next / take_definition     同步选取依赖，移交恢复状态
    ↓
Converted.run                        只借用共享输入，任务独占 Conversion
    ↓
FunctionBatch.accept_load                同步提交或保存等待布局的函数帧
```

依赖闭包、重选的默认实参和所有权来源共用这条路径。遇到布局常量时保留原游标，
等待方法或构造器的任务同时订阅该常量。仅在提交成功后推进默认实参游标。
[跨挂起点用例](../../test/compiler/ir/framework/run/function_tasks.jiang)让按需加载的函数等待签名，
期间另外一个函数可提交到同一集合。恢复后核对闭包中的函数编号与提交次数。

[Publication](../../src/compiler/rebuild/stages.jiang)在协调域内隔离一个 `FunctionBatch`，其 `results` 保存函数和槽位，`checks` 只保存本轮检查状态。同域任务通过同步回调查重、提取或提交定义。
`access` 原地借用集合。回调不能重入、挂起或返回集合内的引用。工作域只接收批量转换所需的只读索引。
任务汇合后，持有 `Publication&!` 的调用方通过 `exclusive()` 取得有作用域的访问对象，借用随访问对象结束。
调用图在一轮内只读，汇合后整体替换。所有权规则初始化时登记隐式移动标记，后续转换与布局求值只读 Pipeline。

`tasks.complete` 可同时推进多个独立工作项，每项独占自己的恢复状态和诊断。
正式入口为每个直接定义独立收集诊断，合并到首个失败项为止。批内签名等待允许其他任务推进，
提交阶段遇到布局依赖时仍优先完成当前定义。

### P1 共享签名查询

[函数转换](../../src/compiler/dialect/jiang/sema/functions.jiang)、初值依赖收集和约束传播共用
`signatures.Requests&`。输入登记、条件和扩展目标准备及绑定恢复保留独占访问。
声明准备遇到布局常量依赖时，向生产者借出共享查询。函数工作项不再负责修改声明索引。

- [枚举](../../src/compiler/dialect/jiang/sema/enums.jiang)在任务内检查判别值和载荷，成功后一次发布成员索引。
  锁内读取成员值，锁外查询布局常量。失败的查询不留下部分成员。
- [形参约束](../../src/compiler/dialect/jiang/sema/constraints.jiang)按符号同步。
  声明阶段拒绝重复定义，关联类型展开允许不同任务提交相同槽位事实。常量名索引在函数转换期间只读。
- [重载测试](../../test/compiler/ir/framework/run/alias_queries.jiang)在一个查询未结束时用同一张表准备另一个方法签名。
  完整查询表和 FunctionPass 的字段由编译器逐层检查 Sendable。可变函数帧和诊断留在各自任务内。

### P1 多个函数等待同一签名

[函数任务用例](../../test/compiler/ir/framework/run/function_tasks.jiang)从源码构造两个调用者和一个被调函数。
协调域登记声明并启动两个调用者。工作域借用同一份查询表和转换规则，发布签名并转换被调函数。
三个函数各自持有转换进度和 IR。
签名生产者只需符号、认领凭据及共享查询。启动时筛掉过期凭据，写入时由请求表重新核对提交权。
立即计算与延后计算复用同一套签名规则和失败清理。

竞争用例在并发域启动两个任务，只有拿到生产凭据的一方计算签名。
先收齐两个认领结果，确认一个任务取得生产凭据、另一个遇到占用。
协调域启动声明查询并确认订阅后才让工作域发布，恢复后核对签名与发布值一致。

循环用例用两个函数的签名键显式建立相互等待。请求表应拒绝一条边，通知另一方失败并清理订阅。
之后两个函数都能重新认领。普通源码互递归只需要对方的签名，不会构成这种等待环。
[独立入口测试](../../script/test_direct_ir.sh)分别验证互递归的运行结果与跨两个函数的布局求值环。

原有双订阅用例在两个调用者均已订阅后交付签名。检查旧凭据不能唤醒等待者，
恢复后每个调用者恰好保留一次加法和一次调用，三个函数均通过 IR 验证。订阅数仅供观测，调度依靠发布唤醒。
用例还调用正式批处理入口，强制同组两个调用者同时订阅一个签名，检查第三项在签名发布前完成自己的查询。
另一路让生产者退出，等待者重新认领。即使第三项先失败，也只提交前面成功的定义并报告源码中最早的错误。

### P1 函数批量转换

[根定义调度](../../src/compiler/rebuild/tasks.jiang)用 [Batches](../../src/compiler/rebuild/stages.jiang)
选取同一文件的连续函数。多核下每批至多八个函数，累计达到 4,096 个语法 IR 操作后停止加入新函数。
预算按完整函数累计，最后一个函数可使批次超出预算。首个函数已达到预算时单独处理。
独立串行域执行前半组，协调域同时执行后半组。
每组最多四项，当前任务挂起后即可启动下一项。两个域各自最多同时执行一个函数体，Pass 沿用调用域。
两组共享输入、签名查询、转换规则和已加载符号索引，
任务独占访问分析、局部绑定、恢复点和函数体。任务不借用 Pipeline 或诊断表，也不持有函数集合的写权限。

[协调器](../../src/compiler/rebuild/tasks.jiang)通过 `tasks.convert_batch` 启动转换。
各组调用者持有结果数组，组内递归只借用数组，按与输入相反的顺序回收子任务。
后半组预留整批容量，追加前半组后从尾部按源码顺序提交。
转换失败时只传回位置和诊断码。提交时为每项建立局部诊断表，依赖求值和恢复共用该表。
首个错误结束本批，后续未提交的定义和诊断一并丢弃。
若前一项求值期间已按需加载后面的定义，提交前按符号去重。等待布局时仅推进当前依赖，保留其余结果。
签名生产者放弃后，等待者重新认领当前候选以取得真实诊断或布局依赖，遇到其他生产者则再次挂起。
[批次测试](../../test/compiler/ir/framework/run/function_tasks.jiang)让两个函数同时等待同一签名，
检查后续函数能继续转换、最早错误优先、取消不撤销其他生产者的请求。
[嵌套等待测试](../../test/compiler/coroutine/run/await_nested.jiang)核对取消时各层局部值的释放。

[前向调用](../../test/rebuild/run/direct_ir_batch_forward_link.jiang)可能早于同名链接声明触发 ABI 检查。
调度前从声明头找出共享链接名的符号，等它们按原顺序发布后再并行。没有被按需加载的共享链接声明可能延长串行区间。
定向查询、签名和解析图转储保留顺序执行。诊断和已发射的 LLVM 文本直接比较。
中间方言转储还可能含有会话内的实例和字节串编号，比较时按首次出现顺序规范化。

用 [bench_rebuild_functions.py](../../script/bench_rebuild_functions.py) 比较同一源码的两份 Release 构建。
串行基线仅将 `Batches.width` 固定为 1，其他并发设置保持一致。每次启动新进程做 `--check`，
每组预热一次后交替运行十五轮，连续做三组。耗时取三组中位数的中位数，内存取最高值。以下为本机数据。

| 输入 | 串行 / 并行耗时（ms） | 串行 / 并行峰值（MiB） |
| --- | --- | --- |
| 256 个函数，各调用一次 | 9.75 / 9.71 | 8.28 / 8.64 |
| 128 个函数，各嵌套调用 24 次 | 18.11 / 16.71 | 8.95 / 9.16 |
| 32 个函数，各嵌套调用 100 次 | 16.70 / 15.04 | 8.70 / 9.28 |
| 128 个函数，各做 24 次加法 | 10.48 / 10.10 | 9.97 / 10.28 |
| 32 个函数，各做 100 次加法 | 8.88 / 9.42 | 8.97 / 9.81 |
| 16 个函数，各做 600 次加法 | 17.71 / 16.65 | 15.61 / 20.67 |

在修正公开接口诊断顺序前做了两次独立对照。第一次固定两组和同一份驻留实现，只把前半组从并发工作域移至独立串行域。
128 个函数嵌套调用时，耗时从 23.77 ms 降至 15.89 ms，累计内核 CPU 时间从 27.94 ms 降至 11.13 ms。
每函数单独派发的旧版 `9faa884f` 与本版另测同一输入，耗时分别为 47.37 ms 和 18.72 ms。
短函数收益不稳定。32 个函数各做 100 次加法时，三组中有两组并行更慢。大函数同时保留待提交的结果会推高内存，
因此增加了按语法操作数限制批量的对照实验。

固定两组调度，仅开启 4,096 个操作的软预算，仍按三组各十五轮测量。
16 个长加法函数的峰值从 22.47 降到 18.80 MiB，耗时从 18.27 降到 17.60 ms。
大小混排时，大函数连续排列的峰值从 15.66 降到 14.61 MiB，分散排列从 12.81 降到 12.27 MiB。
三个包样例的耗时中位数变化均小于 0.2 ms，256 个短调用函数从 10.00 增至 10.88 ms。
这些数字只用于比较同组构建的预算开关。预算限制保留的函数体数量，无法限制单个函数的内存。

### P1 串并行输出与开销

两份 Release 构建使用相同种子。串行副本仅将 `cpu.available_count()` 固定为 1，
关闭解析、函数批次及 LLVM 下降的并行派发。默认构建在本机 arm64 macOS 读到 10 个逻辑 CPU。
两份构建均由协调域驱动，串行指编译工作串行，运行时仍可创建辅助线程。

对照 3,198 个输入，检查、解析图和 LLVM 输出连同诊断逐字相同。
语义与 core 转储分别有 508 和 485 项仅会话编号不同。按首次出现顺序重编号后无差异。
对照包含双方均失败的输入，不能据此推断语言功能覆盖率。33 个正例的退出码和输出一致。

[检查基准](../../script/bench_rebuild_functions.py)每次启动一个进程，每组预热后交替检查 15 轮，重复三组。
表中吞吐按耗时中位数的中位数换算，峰值取所有进程的最大常驻内存。斜线左侧为串行，右侧为并行。

| 输入 | 每秒检查次数 | 峰值 MiB | 并行累计等锁 ms |
| --- | ---: | ---: | ---: |
| 256 个函数，各调用 1 次 | 90.3 / 92.1 | 8.33 / 8.81 | 1.080 |
| 128 个函数，各嵌套调用 24 次 | 48.6 / 51.8 | 9.16 / 9.48 | 2.066 |
| 32 个函数，各嵌套调用 100 次 | 53.3 / 50.4 | 8.8 / 9.55 | 2.491 |
| 128 个函数，各做 24 次加法 | 83.4 / 85.0 | 10.22 / 10.53 | 0.957 |
| 32 个函数，各做 100 次加法 | 102.0 / 103.8 | 9.39 / 10.11 | 0.399 |
| 16 个函数，各做 600 次加法 | 50.6 / 54.3 | 16.23 / 19.27 | 1.265 |
| 长函数集中 | 74.7 / 79.5 | 12.23 / 14.89 | 1.503 |
| 长函数分散 | 77.0 / 77.9 | 12.19 / 12.28 | 0.132 |

锁等待用单独的测量副本统计。仅在系统层 `Mutex.lock` 尝试获取互斥锁遇到忙碌时，
计量随后阻塞获取的耗时。预热一次后取 11 次进程内各线程累计值的中位数。串行组均为零。
这些数字包含唤醒和线程调度延迟，不区分具体的表，也不能直接从墙钟耗时中扣除。
吞吐和内存使用未插桩版本。测量结果只反映本机这批输入。

32 个函数各嵌套调用 100 次时，耗时由 18.76 ms 增至 19.86 ms，累计锁等待也最高。
其余七组并行耗时较低，所有组的并行峰值内存均较高。下一轮性能分析应先区分声明查询、
驻留表与请求表的竞争，再决定是否调整并发粒度。

### P1 借用布局的并发发布

[布局表](../../src/compiler/dialect/jiang/sema/shapes.jiang)允许通过共享借用推导引用、数组和聚合类型的借用槽。
索引指向固定容量的页。锁内只查找地址或发布完整布局，锁外读取字段、递归展开子类型。
共享期间条目不可替换，返回的引用受表的借用期限约束。名义类型的约束和泛型原型通过同一把锁按符号读写。整体恢复使用独占借用。
[跨域测试](../../test/compiler/ir/framework/run/high_level.jiang)反向遍历同一组数组类型，验证页扩容、槽号和清空后重算。

已完成依赖收集的初值求值和所有权检查通过共享借用读取签名，实例规划只读绑定。
收集期间通过同步步骤新增函数，解析声明时已归还集合。

### P1 布局常量认领

布局常量使用 `initializer(symbol)` 作为请求键，签名使用 `signature_request(symbol)`。
同一初值在不同源码位置只认领一次。请求的父凭据把嵌套依赖连接到共享等待图，
遇到环时按引入回边的使用位置报告。任务保留迭代栈，退出时从最深层开始放弃未提交的凭据。

[提交](../../src/compiler/dialect/jiang/sema/members.jiang)先校验类型和值，再取得提交权。
声明图解锁后，请求表唤醒等待者。类型解析、泛型约束、枚举判别值和清理代码都通过
`Resolution.dimension` 读取已完成的属性，在请求锁外解码。任务不再维护独立的布局常量表。
[布局请求](../../src/compiler/rebuild/tasks.jiang)只在认领成功后建立生产帧。
认领与等待只借用本任务的路径和共享请求句柄。外层协调器逐项提取依赖闭包中的函数，求值时共享本轮调用图。
生产者放弃布局请求后，等待者检查取消状态和父凭据，再重新认领同一布局。若已有新生产者，继续订阅。
[嵌套恢复测试](../../test/compiler/ir/framework/run/rebuild.jiang)在等待期间提交独立函数，随后放弃原凭据，核对原函数体身份、结果和订阅清理。
独占恢复从解析图重新发布常量，重复的初值会使恢复失败并清空本次发布的结果。

[跨域测试](../../test/compiler/ir/framework/run/alias_queries.jiang)检查同域和工作域消费同一结果、
签名与布局之间的等待环、失效凭据、重复写入和损坏图恢复。
### P1 编译期求值

[初值求值](../../src/compiler/rebuild/evaluations.jiang)在下降前认领请求。键由符号、结果类型和用途构成。
普通常量使用 `comptime_request`，静态存储初值使用 `storage_request`，布局参数仍单独校验。
普通嵌套读取通过父凭据在共享等待图上检测环。任务退出时先释放正在下降的初值，再从栈顶放弃未完成的请求。

只发布[冻结的结果](../../src/compiler/rebuild/constant_data.jiang)。静态投影保留根符号、类型、路径和切片区间。
命中普通常量时通过 `RequestManager.completed` 读取已发布的存储根，按需在本任务内重建地址。
读取失败不会生成新的生产者。运行期全局引用交给发射阶段处理。

[框架测试](../../test/compiler/ir/framework/run/rebuild.jiang)用独立任务验证失败后重新认领、命中时跳过下降、
请求清空后重新计算，以及同一切片在不同内存中使用各自的逻辑地址。

### P1 泛型实例准备

[实例准备](../../src/compiler/dialect/jiang/sema/applications.jiang)按具体签名、原声明头和已求出的局部初值认领。
生产者检查布局并发布原定义中调用点对应的签名及默认值检查项。各任务独立应用重载重选和缺省实参，
独占可变函数体。任务内的定义序号不参与跨任务查找。

[局部调度](../../src/compiler/rebuild/evaluations.jiang)用工作队列登记区域，每个任务只推进一条求值栈。
遇到未登记的区域时，沿区域依赖找到可求值的初值，并继承栈顶请求凭据。
这样即使中间需要先计算数组长度，[相互等待](../../test/rebuild/fail/direct_ir_instance_layout_mutual.jiang)也能报告循环。
[框架测试](../../test/compiler/ir/framework/run/rebuild.jiang)覆盖实例隔离、等待环、取消、重新认领和命中后的调用点重选。

### P1 布局等待与恢复

[函数集合](../../src/compiler/rebuild/stages.jiang)按工作项推进声明、函数、依赖、所有权、约束和默认实参。
[布局路径](../../src/compiler/rebuild/tasks.jiang)和[求值帧](../../src/compiler/rebuild/evaluations.jiang)借用会话的请求表，取消时按栈逆序撤销未完成的生产权。
[独立任务](../../test/compiler/ir/framework/run/requests.jiang)需要在原所有者被替换后继续运行时，才用 `share()` 延长请求表的寿命。
命中后唤醒相关工作，取得生产权后沿当前依赖栈求值。每帧保留自己的队列、游标、已访问符号和可达定义。
已登记的调用不会因为内层数组长度求值而重新收集。默认实参引入新定义时仍需再次检查约束。

[框架用例](../../test/compiler/ir/framework/run/rebuild.jiang)检查函数签名和依赖队列的恢复。
[独立入口用例](../../test/rebuild/run/direct_ir_resume_layout.jiang)覆盖初值中间的调用需要另一份布局的情况。
直接转换和按需加载共用签名解析与访问分析。函数集合按符号暂存等待中的按需定义，
恢复时取出原语法项序号、已完成的签名和访问分析。只有再次等待才放回，结束时没有额外副本。

### P1 函数转换与所有权 Pass

[PassManager.run_on](../../src/compiler/ir/pass.jiang) 对任务独占的函数帧执行一次异步 Pass。
输入根操作必须符合约定。回调未完成时，依赖和诊断留在调用方，框架跳过输出验证。
完成后与普通 Pass 共用结构和输出根检查。Pass 沿用调用方的执行域。

- [Conversion.lower](../../src/compiler/rebuild/stages.jiang) 读取收集阶段已验证的语法 IR，
  把转换结果写入函数帧。输出通过结构检查后，方言核对已发布的签名和嵌套定义。
- [Commit.finish](../../src/compiler/rebuild/tasks.jiang) 按提交顺序处理新增函数。
  方法或构造器的来源尚未就绪时，函数留在集合中，依赖就绪后由工作队列重新交付编号。
- `Publication.check_one` 取出单个函数，结束对集合的独占访问，再运行所有权 Pass。
  来源读取使用同步回调，借用检查在回调外执行。验证成功后才发布契约并唤醒依赖者。

提交由协调域串行执行。`Publication.access` 在构造可变引用前用原子标记检测重入或重叠访问，
冲突会立即终止进程。当前使用 [Isolated.local](../../src/compiler/support/isolated.jiang)，同域回调不会切换执行域。跨域句柄只在专项测试中验证，互斥与作用域见[存储架构审计](storage.md#访问边界实测)。

### P1 编译入口与转换流程

[Driver](../../src/compiler/rebuild/driver.jiang) 选择输入、构建配置和目标，组装方言并交付产物。
[转换流程](../../src/compiler/rebuild/pipeline.jiang) 在本轮创建声明索引和语法 IR。
语法转储在收集后结束，与后续阶段共用顶层函数选择规则。

```text
pipeline.compile
    inputs.collect → jiang.syntax
    tasks.convert_roots
        声明准备 → 分批或定向转换 → 按需补齐依赖 → 所有权与约束闭合
        stages.Publication.finish → 按最终调用图复核实例
    已检查的函数 → 按目标求值、转储或发射可达程序
```

[工作队列](../../src/compiler/rebuild/tasks.jiang)决定批次和提交次序，单个函数的 Pass 仍由 PassManager 执行。
[函数集合](../../src/compiler/rebuild/stages.jiang)复核失败时不交付结果。
[运行时输出](../../src/compiler/rebuild/runtime.jiang)负责发现可达定义、按序下降和发射，链接参数留在 Driver。
上述调用使用局部数据，共享依赖仍走同一份 RequestManager。

### P1 函数体恢复点

[FunctionPass](../../src/compiler/dialect/jiang/sema/functions.jiang)在期望类型、局部类型或调用目标查询等待布局时，
保留尚未发射的操作位置。部分写入的操作还需要记录已经完成的步骤。函数任务独占原函数体、绑定、SSA 映射和未提交的约束。
每层区域按退出顺序记录操作位置、输出块、作用域起点、待绑定初值和清理记录。恢复时从外向内
取出记录，重新借用访问分析、声明和共享上下文。局部初值可独立交付求值，外层函数仍须验证成功后才能发布。

词法块和 unsafe 块沿用父块。条件和短路表达式保留已生成的边，进入 else 前保留左侧出口，
包括左侧提前返回的情况。guard 失败路径暂存成功匹配的绑定。循环复用原入口、回边和游标。
[框架测试](../../test/compiler/ir/framework/run/rebuild.jiang)检查嵌套循环重复等待时的操作数量和恢复前后的函数体身份。
[作用域用例](../../test/rebuild/run/direct_ir_resume_scope.jiang)和[控制流用例](../../test/rebuild/run/direct_ir_resume_control.jiang)
覆盖引用、分支汇合、匹配绑定和连续布局请求。

[分支与可选值](../../test/rebuild/run/direct_ir_resume_selection.jiang)沿已建立的边继续。switch 分支体等待时，
函数任务接管分支顺序、当前入口、下一个匹配位置和已完成的出口。恢复后跳过已执行的模式测试和绑定，
所有分支完成后再检查覆盖范围。可选链和缺省表达式复用原判别边和负载，不重复执行实参。
直接调用先借用只读函数体查找目标，查找完成后才允许发射接收者和参数转换。

闭包进入时只构建一次捕获环境。等待布局时，各层闭包交回自己的函数体、绑定、作用域和环境位置，
与外围函数共用语法值映射。恢复时从最外层取回，完成后才生成函数地址和对应的清理函数。
局部声明解构按层记录正在等待的元素序号与投影值。恢复时从该元素继续，保留之前已建立的局部绑定。
[函数任务测试](../../test/compiler/ir/framework/run/function_tasks.jiang)在双层闭包中依次等待数组长度和嵌套元组叶子的类型，
核对重复等待时各层函数体身份、操作数量及最终嵌套定义顺序。取消用例先推进到缺少布局的叶子，
再将保留访问分析的工作项交给等待任务，检查取消后没有发布同一函数内已完成的闭包，原生产者仍持有请求。

`switch` 和 `is` 共用[模式尝试](../../src/compiler/dialect/jiang/sema/cases.jiang)。标签查询等待时保留已投影的负载和失败边，
绑定类型等待时从当前捕获继续。`switch` 保留已接入公共入口的替代路径，`is` 保留成功路径上已引入的名字。
循环入口沿用局部解构的投影位置，临时存储只创建一次。函数任务测试在同一函数中重复请求三组布局，
分别检查第二条替代路径、条件绑定和循环入口的块数、操作数量和函数体身份。

调用和记录构造先查询省略的实参或字段所需的签名。已有生产者时，协程等待结果。缺少布局时，
函数任务保留当前操作，构造器在创建入口块前等待。签名就绪后才写入接收者临时值、参数转换和默认值调用，
并合并本次构造的泛型约束。显式字段按源码顺序检查，省略字段按声明顺序初始化。

实参本身也可能需要布局。例如读取局部数组作为泛型字段的初值时，必须先根据字段类型判断是否借用切片。
此时恢复点在读取数组的位置。函数地址和成员查询也在生成值之前保留恢复点。

[编译期求值](../../test/compiler/ir/framework/run/function_tasks.jiang)与闭包共用嵌套函数帧。独立求值只在第一次进入时建立捕获。
同一函数体中的嵌套求值按层保存期望类型和返回分支的起始位置。恢复后只合并本层的出口，包括等待前已经生成的提前返回。
只有封闭并验证过的初值函数可以交付求值，未完成的函数体由当前任务独占。

全局存储读取保留已经生成的地址。字段投影或临时所有者等待期望类型时保留结果值和当前块，
恢复后继续处理解引用、移动与清理。[协议遍历](../../src/compiler/dialect/jiang/sema/iteration.jiang)
先解析创建和推进游标所需的签名，或连续存储的指针和长度签名。整组就绪后再合并泛型约束和建立循环入口。

### P1 约束传播恢复

[语义方言](../../src/compiler/dialect/jiang/sema/signatures.jiang)的每轮检查独占候选列表、传播队列和未交付的调用图。
布局值就绪后，从未完成的候选或[判别值与条件](../../src/compiler/dialect/jiang/sema/applications.jiang)继续。
判别值通过验证后才标记为已处理，等式两侧都就绪后才移除该条件。整轮成功才交付调用图。

同一轮只允许追加事实。若求值期间新增约束或调用点，原调用关系可能遗漏新实参，需要从解析图重建本轮。
[框架测试](../../test/compiler/ir/framework/run/high_level.jiang)覆盖两侧分别等待，以及等待期间追加相反条件。
此处的数量核对只适用于同一轮，不能代替跨编辑版本的失效检查。

### P0 类型遍历与发布

[声明收集](../../src/compiler/rebuild/inputs.jiang)、Trait 约束、签名准备和函数体按需访问同一份 `Resolution&`。
[类型遍历](../../src/compiler/dialect/jiang/sema/type_names.jiang)独占访问集合、遍历栈和约束批次。
类型索引只保存声明定义，嵌套查询互不覆盖循环检测标记。字段和泛型实参的计算在图锁外完成。

[提交](../../src/compiler/dialect/jiang/sema/members.jiang)核对别名或布局操作。相同结果可复用，
冲突结果不发布约束。记录的 Trait 实现、布局与本层约束共同提交。
[跨域用例](../../test/compiler/ir/framework/run/high_level.jiang)核对同一布局的重复提交、另一张图的请求、
冲突写入和索引重建。这里的身份校验只覆盖本轮追加式更新。

**剩余偏差**　函数转换已共享签名和类型查询，完整查询表已可跨域借用，声明准备仍要求独占。
接收者收集阶段仍由声明准备任务独占。默认值依赖的版本覆盖整张依赖图，无关嵌套边也可能触发重查。
方法和投影的查找索引按块失效。实现候选或上层约束变化时，仍须重新计算选择结果和投影语义。
约束读取假定同一轮中只追加事实，改写或删除发生在两轮之间。布局常量已共享认领，暂停时的工作项由当前函数任务独占。
函数集合按序提交，实例复核尚未并行。
后续按[数据所有权与重构顺序](incremental.md#数据所有权与重构顺序)推进。

## 0.7 独立编译入口

[Driver](../../src/compiler/rebuild/driver.jiang) 复用[共享扫描器](../../src/compiler/lexical/tokenizer.jiang)、
符号表、诊断、公共方言和 LLVM 发射。[解析器](../../src/compiler/rebuild/parse.jiang)直接生成
`jiang.syntax` 函数，语法操作用 SSA 边记录表达式依赖，名字与类型在此处仍是拼写。
[签名索引](../../src/compiler/dialect/jiang/sema/signatures.jiang)登记声明并检查重名。
检查单个函数时，按需绑定类型别名与被调函数的签名。`--dump-resolution` 显示解析结果。
完整检查覆盖全部已加载文件的声明和函数体。

[符号登记器](../../src/compiler/ir/schema.jiang)按父符号和名称查找会话身份。
源码符号只登记作用域与名称。只有 `derived_symbol` 可以携带 `symbol_key`，键和名称在同一把锁内发布。
`core.generic.Application` 为实参和实现证据生成实例符号，反查时验证键的结构及其所属声明。
`jiang.sema.parameter` 保存类型形参约束或常量形参绑定。常量绑定包含原名、带类型的形参符号和遮蔽状态。
同一声明先登记全部类型形参，再求解内联和 `@where` 约束。[前向引用](../../test/rebuild/check/associated_forward_parameter.jiang)与声明顺序无关。
判断[名义类型形参](../../test/rebuild/run/generic_member_parameter.jiang)是否使用时也检查方法签名，排除被方法自身形参遮蔽的名字。
类型形参的直接投影随声明绑定，独立于约束中的显式等式。声明图收齐后检查槽的归属和目标形参。
嵌套投影只在使用时展开，恢复形参索引时同时读取源码图和解析图。
[方法捕获](../../test/rebuild/run/generic_method_shadow.jiang)保留外层实参槽。被遮蔽的常量仍可按符号替换，按源码名查找时只返回当前作用域的可见绑定。
[形参索引](../../src/compiler/dialect/jiang/sema/constraints.jiang)随绑定一起重建，供重载、Trait、布局和枚举判别值检查查询。
[重建测试](../../test/compiler/ir/framework/run/high_level.jiang)覆盖同名类型与常量、不同作用域的同名常量、外层遮蔽、无约束形参和显式负约束。
[声明图](../../src/compiler/dialect/jiang/sema/symbols.jiang)用 `jiang.sema.symbol_binding` 记录所属模块、可见性、
导入目标、转发来源、成员关系和下一个重载。导入传播直接改写绑定操作。
[函数头](../../src/compiler/dialect/jiang/sema/headers.jiang)用 `jiang.sema.function_header` 保存绑定、Trait 归属、
泛型声明和语法方言的声明属性。解码函数或全局变量的声明头无需读取函数体或初始化表达式。
符号编号到绑定的索引保存解码结果和操作位置，重载链入边、函数编号和 Trait 需求顺序由索引推导。
默认实参生成的辅助函数保留 Trait 的 `Self`，不加入实现要求。
普通文件的独立作用域标记为 `module_scope`，显式导入别名只引用模块编号。
根操作用 `prelude` 按查找顺序记录隐式模块。[执行器类型](../../test/rebuild/run/implicit_executor.jiang)按需加载，本地声明优先。
[显式导入](../../test/rebuild/run/prelude_explicit_first.jiang)与隐式加载复用同一模块和 Trait 身份。
[同步原语](../../test/rebuild/run/prelude_storage.jiang)通过 `implicit_type` 记录模块和选中的名字，
隐式查找不暴露[其他内建函数](../../test/rebuild/fail/prelude_hidden.jiang)。
转换流程从入口文件和完整引入的核心协议、扩展出发，沿实际导入边确定完整检查范围。
选择性引入的类型只加载所需定义，显式导入同一文件后仍完整检查。
重建时恢复每个模块的作用域，并检查重载链入边与模块编号。
文件身份及对应的模块编号由输入层提供，不跨编译复用。
`Parameter.symbol_ref` 保存会话内句柄。[符号路径](../../src/compiler/ir/symbols.jiang)则从最近的作用域逐段查找定义。

[构建常量](../../src/compiler/rebuild/build_constants.jiang)在语法图中保留为 `jiang.syntax.builtin_constant`。
输入层核对工具链的构建模块路径后，按宿主目标和本次 `--mode` 生成普通常量初值，交给统一的类型检查和求值流程。

声明发现与签名请求分开。未使用的函数参与名称决议，无需为它生成已检查签名。
`--dump-resolution` 在检查函数前从声明图重建符号绑定、函数头和[类型名称索引](../../src/compiler/dialect/jiang/sema/type_bindings.jiang)。
`jiang.sema.type_binding` 记录所属模块、名字、可见性和可选的成员符号。记录、枚举和 Trait 引用各自的声明符号，
类型别名通过路径属性关联解析图中的 `alias_path` 或 `alias_bound`。通配导入共享原始声明，公开转发只修改本地绑定。
[`jiang.sema.nominal_header`](../../src/compiler/dialect/jiang/sema/nominal_headers.jiang)保存记录和枚举的声明属性、泛型信息与约束。
字段索引按声明顺序恢复。已有布局的枚举从标签类型读取存储宽度和泛型参数，重建成员位置与判别值，未请求的布局继续按需解析。
[别名测试](../../test/compiler/ir/framework/run/alias_queries.jiang)覆盖绑定前后的重建、失败重试、重复声明和枚举成员恢复。
方法签名解析出 `Self` 后将其写回[函数头](../../src/compiler/dialect/jiang/sema/headers.jiang)，重试和索引重建时直接复用。
静态方法同样有 `Self`。裸切片保留未定长类型，显式切片视图保留借用权限。模块常量由函数头的求值种类识别。
解析图根操作和 `jiang.sema.namespace` 提供符号表。签名请求按父作用域和名称查找。
[作用域索引](../../test/compiler/ir/framework/run/symbol_scopes.jiang)可从操作重建。末尾追加时只扫描新增部分，
改名或重排后重新索引受影响的块。首个定义直接存入索引，第二个不同名称才需要分配桶数组。
`jiang.sema.declaration` 表示待处理请求，
`jiang.sema.declared` 携带完成的签名和可选的泛型信息。重复请求直接检查操作种类。
解析图从当前根操作取得入口块，重建索引时同时恢复外部链接作用域、Trait 继承闭包和关联项。
`jiang.sema.trait` 按父项优先发布，包含自身、继承的能力和关联项等式。默认项检查仍按源码顺序进行。
[继承索引测试](../../test/compiler/ir/framework/run/high_level.jiang)覆盖重复声明和压缩存储后重新发布。
`jiang.sema.associated` 保存关联类型的基础约束或关联常量的类型。`jiang.sema.refinement` 记录子 Trait 为关联类型追加的约束。
在确认父项后，Trait 内的 [`associated Context = Int`](../../test/rebuild/run/associated_type_default.jiang)
沿用已有成员的符号。没有同名成员时，无限定的类型默认值同时声明关联类型。
默认方法的[关联类型等式](../../test/rebuild/run/associated_method_conditions.jiang)约束当前方法的 `Self`。
显式类型与常量形参优先，其他方法仍使用原来的约束。
默认值作为 `jiang.sema.trait` 的可选属性写回，与强制等式分开保存。显式实现可覆盖默认值，
[公开接口检查](../../test/rebuild/fail/surface_default/main.jiang)也检查默认值中的类型。
形参等关联项声明就绪后再建立投影。每个[接收者](../../test/rebuild/run/associated_declared_bound.jiang)有独立的投影，
[递归约束](../../test/rebuild/run/associated_recursive.jiang)按访问深度展开，实例化时根据实现逐层代入。
记录和枚举在合并[关联项默认值](../../test/rebuild/run/associated_nominal_defaults.jiang)后将最终约束写回 `jiang.sema.nominal_header`。
声明头和已解析布局共同恢复 Trait 实现、关联项和泛型布局索引。
0.6.1 对公开类型的 `Source<Item = Hidden>` 报错，却允许在类型体内写 `associated Item = Hidden`。
重建版按[公开实现](../../test/rebuild/fail/surface_impl/main.jiang)对外暴露的类型检查，两种写法都要求该类型有公开访问路径。
记录和枚举共用按声明符号查找的[布局请求索引](../../src/compiler/dialect/jiang/sema/members.jiang)。
挂起依赖保留在 `jiang.sema.declaration` 上，完成时原地改写为携带布局类型的 `jiang.sema.declared`。
非泛型记录经[回调](../../test/rebuild/run/recursive_record_alias.jiang)或
[裸指针](../../test/rebuild/run/recursive_record_pointer.jiang)指回自身时，
原请求记录 `core.aggregate.named_record` 身份。[常量求值后恢复](../../test/rebuild/run/recursive_record_resume.jiang)仍使用同一类型。
驻留表一次性发布字段属性，替换只遍历身份参数。直接或经可选值形成的[按值环](../../test/rebuild/fail/recursive_record_mixed.jiang)仍被拒绝。
布局依赖的常量求值完成后，`jiang.sema.layout_constant` 保存初值符号和带类型的值。请求表管理等待关系和循环检测，求值栈归各任务独占。
[重建绑定](../../test/compiler/ir/framework/run/alias_queries.jiang)时从解析图恢复常量索引。同一符号重复发布相同值只保留一条操作，冲突值会被拒绝。
[声明依赖测试](../../test/compiler/ir/framework/run/high_level.jiang)覆盖重建后复用挂起请求和读取已完成结果。
[`jiang.sema.extension_binding`](../../src/compiler/dialect/jiang/sema/extension_bindings.jiang)记录导入边、基础模块、扩展声明和接收者。
接收者登记期间，字段布局先代入实参，待候选完整后按[原使用点](../../test/rebuild/run/receiver_bounds_forward.jiang)验证约束。
[无成员的泛型 Sendable 担保](../../test/rebuild/run/receiver_bounds_marker.jiang)用名义模式匹配已构造的记录，使用时仍检查扩展条件。
扩展可能等待常量求值，方法候选链按接收者实际发布顺序重建。模块可达集在首次查找时计算。
`jiang.sema.generic_conditions` 保存泛型声明的类型等式与常量测试。局部假设和调用点选出的实现证据仍属于各自的检查请求。
声明处为关联项选定的直接实现写入 `jiang.sema.item_binding` 属性，随扩展索引一起恢复。
[嵌套调用](../../test/rebuild/run/associated_evidence.jiang)按需沿绑定查找，递归路径只展开每组选择一次。
泛型转发沿被调形参的约束筛选关联项实现，仅传递外层实例已经选定的实现。调用点已有的选择优先。
`jiang.sema.method_binding` 记录 Trait 需求、实现方及目标方法三个符号。默认实现以需求自身为目标。
[恢复方法绑定](../../test/rebuild/run/method_bindings.jiang)时从解析图操作重建索引并校验引用的签名，不发起新请求。
`--dump-resolution` 在复核实例约束前重建该索引。调用点的扩展重选单独按所属函数、实例和操作编号查找，源码位置只用于诊断。
当前 `sema.Index` 和 `sema.Requests` 仍保存其他语义状态，尚未全部迁到操作和可重建的索引。
[PassManager](../../src/compiler/ir/pass.jiang) 已支持按根操作顺序运行转换和自定义 Pass。
[AnalysisManager](../../src/compiler/ir/analysis.jiang)按 IR 单元管理作用域索引和跨块支配查询。
同一次 Pass 流程的前后验证共享缓存，语义解析图的查找与验证也共享一份索引。
[控制流变化](../../test/compiler/ir/framework/run/analysis_cache.jiang)使支配查询失效，普通改名只影响所在块的符号索引。
缓存可随时清空，管理器限同一 Context 使用。第三方分析注册、跨文件语义任务调度和跨编译复用仍待实现。

[文件收集](../../src/compiler/rebuild/inputs.jiang)在解析前注册 `jiang.syntax` 的所有操作原型。
有多个待解析文件和多个可用处理器时，每批最多为每个处理器分配一个文件。任务共享 `Context&`，
独占词法符号、token、语法 Body 和诊断。单个文件和清单直接解析。
所有任务返回后，按导入发现顺序合并诊断和登记声明，文件内保留源码顺序。声明图仍由单个任务写入。
隐式核心模块按各文件出现的标识符加载。字符串、注释和其他文件已经驻留的同名属性不参与判断。
这一步只筛选可能的依赖。局部同名声明仍可触发加载，可见性由语义方言决定。

泛型函数调用和[局部记录构造](../../test/rebuild/run/direct_ir_record_predicate_forward.jiang)共用常量条件检查。
`@where` 中尚未确定的常量等式沿调用边替换，[未发射的调用](../../test/rebuild/fail/direct_ir_record_predicate_forward.jiang)
也要验证。局部记录无需出现在函数签名中。

泛型定义保留已检查的 IR 和词法作用域。实例替换类型并确定复制或移动后，
[清理规划](../../src/compiler/rebuild/cleanup.jiang)按具体类型生成析构操作。
[分支移出](../../test/rebuild/run/specialization_cleanup.jiang)后只清理仍由当前函数持有的值。
定长数组按[静态移出路径](../../test/rebuild/run/specialization_array_composite_drop.jiang)拆分，
连续区间使用逆序循环，[嵌套数组字段](../../test/rebuild/run/direct_ir_generic_array_drop.jiang)同样处理。
[动态下标移出](../../test/rebuild/fail/specialization_array_drop_index.jiang)仍报 `projection_move_not_allowed`。
编译期结果递归导出时复用存储的生存期检查，
[聚合中的失效局部地址](../../test/rebuild/fail/drop_ptr_escape.jiang)报 `comptime_invalid_pointer`。

[拥有指针](../../test/rebuild/run/heap_value.jiang)在类型解析时保留为 `core.mem.box<T>`。
`new` 接收[初始化目标的元素类型](../../test/rebuild/run/direct_ir_box_literal.jiang)，
`_ q = p` 转移句柄，读取和借用则使用堆位置。
[共享引用可观察原位置写入](../../test/rebuild/run/heap_observe.jiang)，
[活跃引用阻止替换旧分配](../../test/rebuild/fail/direct_ir_box_replace.jiang)。

[所有权方言](../../src/compiler/dialect/jiang/ownership/ownership.jiang)根据位置的移动、写入和词法出口计算释放点。
具体函数在初始化检查后执行[清理转换](../../src/compiler/rebuild/cleanup.jiang)，再分析借用。
新增操作沿用覆盖语句或作用域出口的词法位置，析构器读取的引用必须存活到实际调用点。
因此[提前释放](../../test/rebuild/fail/owner_loan_drop_free.jiang)和
[逆序清理冲突](../../test/rebuild/fail/owner_loan_drop_order.jiang)在检查阶段就会被拒绝。
泛型定义保留作用域，实例绑定具体布局后再生成清理。
仅对[合流后可能已移出](../../test/rebuild/run/direct_ir_box_branch.jiang)的路径使用存活标志。
[循环跳转](../../test/rebuild/run/direct_ir_box_loop.jiang)逐轮结束内层绑定，
[泛型转交](../../test/rebuild/run/direct_ir_box_forward.jiang)由接收方负责释放。
编译期和运行期使用相同的清理操作。

[记录和元组的拥有字段](../../test/rebuild/run/direct_ir_box_fields.jiang)沿用模板的投影路径，
重复读取同一字段只借用它的位置。清理按叶子字段跟踪父值和局部投影的移动及覆盖。
[分支移出](../../test/rebuild/run/direct_ir_box_field_move.jiang)只改变对应字段的存活状态。
[堆上记录](../../test/rebuild/run/direct_ir_box_nested.jiang)禁止独立移出子字段，释放父分配前逐层清理子对象。

[非泛型析构器](../../test/rebuild/run/direct_ir_deinit_order.jiang)接收原存储的位置。
[泛型析构器](../../test/rebuild/run/direct_ir_generic_array_drop.jiang)从函数声明头取得泛型声明，沿用接收者的实参。
析构调用在 `jiang.ownership.drop` 中保留声明身份，下降到 `core.func.call` 后由编译期和运行期共用。
先调用父对象的析构器，再逆序清理记录字段。带析构器的记录禁止隐式复制和部分移动。
[临时接收者](../../test/rebuild/run/drop_temporary.jiang)借用结束后清理，按值传入时交给被调方。
[构造器重复写入](../../test/rebuild/run/drop_constructor.jiang)区分首次初始化和覆盖旧值。
[数组](../../test/rebuild/run/drop_aggregates.jiang)按实际长度逆序循环，
[可选值](../../test/rebuild/run/drop_optional.jiang)和[枚举](../../test/rebuild/run/direct_ir_deinit_variant.jiang)
只投影实际判别值选中的载荷。
[泛型记录的析构器](../../test/rebuild/run/direct_ir_deinit_generic.jiang)按接收者的类型和常量实参绑定。
析构和普通方法共用实例符号，所有权方言[逐项校验实参](../../test/compiler/ir/framework/run/generic_drop.jiang)，
即使两个实例的布局相同也不能互换。

[临时拥有者](../../test/rebuild/run/direct_ir_box_temporary.jiang)与具名绑定遵循同一套目标类型规则。
调用结果被丢弃或已复制出标量时立即结束临时存储，按值传参时由接收方接管。
[字段、方法和下标投影](../../test/rebuild/run/heap_temporary.jiang)将临时所有者保留到所在词法块退出。
0.6.1 拒绝将 `new 7` 或返回 `Int^` 的调用直接用于 `Int` 初始化，
这里遵循[语言文档](../jiang.md)的目标类型解引用规则。
直接对调用结果取引用仍报 `borrow_requires_place`。
[显式释放](../../test/rebuild/run/direct_ir_box_dealloc.jiang)只允许在 `unsafe` 上下文中使用，
按值移走句柄并交还分配，借用未结束时由所有权检查拒绝。

[同步裸函数指针](../../test/rebuild/run/raw_fn_eval.jiang)复用 `core.func.pointer`。
签名按结果和参数递归解析，保留[嵌套类型实参](../../test/lang/constant/run/const_nested_type_argument.jiang)、
调用权限和借用来源。函数名按目标类型选择重载，[未绑定方法](../../test/lang/function/run/self_method_function_pointer.jiang)
需要显式传入接收者。`jiang.syntax.invoke_value` 用首个输入保存[被调表达式](../../test/rebuild/run/raw_fn_order.jiang)，
取址和间接调用经 `jiang.sema`、`core.func` 下降到 LLVM。编译期按同一签名调用，函数地址不能随常量离开求值区域。

裸回调的缺省返回来源为空。推导得到的函数指针保留声明契约，所有权检查从被调值类型读取
[返回来源](../../test/rebuild/fail/direct_ir_callback_escape.jiang)和
[字段写回](../../test/rebuild/fail/direct_ir_callback_writeback.jiang)。
0.6.1 也拒绝返回局部借用，但允许后一个用例改写新来源。新入口在写入处报告 `mutable_borrow_conflict`。
当外层函数和回调都存在重载时，0.6.1 拒绝[唯一可行组合](../../test/rebuild/run/fn_effect_match.jiang)，
却接受[两组均可行](../../test/rebuild/fail/fn_effect_select.jiang)的调用。新入口逐个候选核对回调类型与调用权限，
只有唯一最佳组合才取址。

[具名回调](../../test/rebuild/run/named_callback_pair.jiang)的生命周期在声明时按回调分组，
`cb.r: cb.b` 只约束该指针内部的结果和形参，`return: y` 约束外层函数。名称只用于解析，
转发时可以[重新命名](../../test/rebuild/run/named_callback_forward.jiang)，不能
[跨回调引用](../../test/rebuild/fail/named_callback_cross.jiang)或
[仅凭契约重载](../../test/lang/lifetime/fail/callback_contract_only_overload.jiang)。
返回的回调用 [`return.r: return.b`](../../test/rebuild/run/named_callback_returned.jiang) 描述自己的来源。
泛型实例按实际布局重算回调的物理位置，试配、签名和函数体采用同一份绑定结果。

0.6.1 拒绝[特化为纯值](../../test/rebuild/run/named_callback_scalar.jiang)的回调和
[回调参数的字段来源](../../test/rebuild/run/named_callback_field.jiang)。
新入口在纯值实例中消除空契约，保留字段来源和[转发的写回](../../test/rebuild/run/pointer_write_template.jiang)。
[转发后修改新来源](../../test/rebuild/fail/pointer_write_hold.jiang)时，0.6.1 先报告契约名无效，
新入口能定位到冲突的写入。

[非捕获匿名函数](../../test/lang/function/run/lambda_rawfn.jiang)由 `jiang.syntax.lambda` 保存参数名和函数体区域。
期望的 `RawFn` 提供参数与返回类型、调用权限和借用契约。语义转换建立独立函数体，复用函数取址与所有权检查。
[具名回调](../../test/rebuild/run/named_callback_lambda.jiang)在编译期和运行期使用同一份函数体。
[返回错误来源](../../test/rebuild/fail/named_callback_wrong_lambda.jiang)和
[写回后修改新来源](../../test/rebuild/fail/lambda_writeback.jiang)都会被拒绝。
0.6.1 在写回用例中先拒绝契约名，在[捕获局部回调](../../test/rebuild/fail/lambda_capture_callback.jiang)时报告调用参数数量错误。
新入口分别报告借用冲突和非法捕获。
[尾随闭包](../../test/rebuild/run/lambda_trailing.jiang)绑定最后一个形参，允许前面的形参使用默认值。
[泛型调用](../../test/rebuild/run/lambda_generic.jiang)先从普通实参推导类型，再检查闭包。
[条件表达式](../../test/rebuild/run/direct_ir_trailing_control.jiang)保留控制流块，括号内允许尾随调用。
泛型定义内部的匿名函数和 `Fn` 捕获环境仍待接入。

[成员解析](../../src/compiler/rebuild/parse.jiang)根据实际声明种类区分字段的 `@life` 绑定和方法生命周期契约。
`jiang.syntax` 已保留异步域、调用效果、错误联合、抛出与捕获、全局变量、类型转换和字符及浮点字面量。
`try` 的两个区域分别保存受保护表达式和处理分支。单引号内的内容必须恰好包含一个 Unicode 标量。
上述语法可以独立导出，后续类型检查和执行支持仍在恢复。

[顶层求值块](../../test/rebuild/run/direct_ir_comptime.jiang)在语法 IR 中带有 `comptime` 标记。
块内的局部绑定、调用和控制流共用函数的语义与所有权检查。检查结束后移除临时签名，
由 `jiang.sema.comptime` 下降到匿名的 `core.func.initializer`，验证入口参数和返回类型。
[求值 Pass](../../src/compiler/rebuild/evaluate.jiang)只在实际执行调用时请求定义。
[实例计划](../../src/compiler/rebuild/reachability.jiang)在两种目标间共享，运行期可达性单独计算。
[静态字节串](../../test/rebuild/check/direct_ir_comptime_data.jiang)在一次请求内共享只读地址。
调用深度与执行步数按请求限制，失败定位到实际执行的操作。

模块级 [`const` 初始化](../../test/rebuild/run/direct_ir_const.jiang)是隐式求值区域，
显式 `comptime { ... }` 可以作为子表达式。解析名称时区分模块前缀、常量和后续字段投影。
`core.func.constant_ref` 持有声明签名，结果类型与声明一致，源码不能把常量当成无参函数调用。
[求值请求](../../src/compiler/rebuild/evaluations.jiang)遇到未完成的常量时保存执行位置，转去求值其初值。
如果读到仍在求值栈上的常量，在读取处报告 `recursive_const_initializer`。
缓存按初值符号、结果类型和用途保存独立于求值帧的 IR 属性。标量直接替换为字面量，
[记录、数组和枚举](../../test/rebuild/run/direct_ir_const_product.jiang)与泛型实例化共用
[聚合值展开](../../src/compiler/dialect/core/aggregate/aggregate.jiang)，保留原有 SSA 使用链。

[非 const 全局变量](../../test/rebuild/run/static_init.jiang)复用求值区域生成静态初值。
省略初值时，当前仅为整数、布尔和浮点类型生成零值。运行期取址保留声明符号，
与局部存储共用投影、切片和读写权限检查。[重复取址](../../test/rebuild/fail/view_alias_global.jiang)指向同一位置。
全局初值可以保存[共享引用](../../test/rebuild/run/static_ref_nested_mutable.jiang)，记录根符号、类型和投影路径。
求值期间仅能取得运行期全局的地址，不能读写其内容。普通 [const 求值](../../test/rebuild/fail/static_ref_alternate.jiang)
也不能取得该地址。发射时按声明决定存储权限，即使[首次引用](../../test/rebuild/run/direct_ir_global_identity.jiang)只读。

外部数据和函数共享解析图中的链接作用域。兼容的外部数据声明共用一个 `core.mem.binding`，
即使[跨模块使用不同名称](../../test/rebuild/fail/foreign_global_write_alias.jiang)，借用检查也能识别同一个位置。
[静态字段引用](../../test/rebuild/run/foreign_global_record.jiang)的重定位保留链接绑定和投影路径。
带 `@link_symbol` 的[数据定义](../../test/rebuild/run/foreign_global_export.jiang)是发射根，外部声明仅在被引用时发射。

[静态切片](../../test/rebuild/run/direct_ir_const_relocation.jiang)按只读全局符号、根类型、
字段或数组下标路径和元素区间保存。请求结束后释放本次的字段空间，读取时在当前请求中恢复地址。
局部地址不能导出。指定上界的区间不保留数组末尾的哨兵保证，后缀保留。
运行期从可达函数取址的符号开始，递归收集初始化器引用的静态数据，按符号去重。
[嵌套切片](../../test/rebuild/run/slice_leaf_frozen.jiang)和
[跨模块引用](../../test/rebuild/run/slice_leaf_module.jiang)共用这条路径。

完整 `--check` 和发射均执行模块级块和所有常量初始化。语法转储不触发求值，签名转储只求解签名所需的布局依赖。
`--function` 只收集选中函数所引用的常量及其初值依赖。单函数转储不会额外输出这些依赖的函数体。
[局部常量和显式求值块](../../test/rebuild/run/direct_ir_local_comptime.jiang)由
`jiang.syntax.const` 和 `jiang.syntax.comptime` 保留区域边界。运行期函数中的最外层求值区域
独立生成语义 IR，经过初始化与借用检查后进入同一个求值队列。捕获只通过已绑定的常量签名传递，
读取运行期局部变量会报错。已在求值上下文中的嵌套块共享局部状态，提前返回只汇入本块出口。
[选中函数检查](../../test/rebuild/run/direct_ir_local_const_call.jiang)同时收集被调函数的局部求值根。
仅供求值的调用不进入运行期调用图。

[语言设计](../language-design.md#编译期执行)允许后续计算读取已绑定聚合常量的成员，并限制局部存储逃逸。
0.6.1 对读取前一条局部字符串常量的 `length` 和[借用捕获副本](../../test/rebuild/run/direct_ir_local_const_borrow.jiang)
都报 `comptime_uninitialized_value`。新入口允许读取已完成的值，按需在当前求值任务内建立局部副本。
[返回副本引用](../../test/rebuild/fail/direct_ir_local_const_escape.jiang)仍拒绝，诊断为 `borrowed_value_escape`。
`defer` 清理和普通引用常量的重定位仍待接入。
[常量数组的局部切片](../../test/rebuild/run/direct_ir_const_view.jiang)可以在当前请求内读取，
跨请求返回切片仍可能报告 `borrowed_value_escape` 或 `comptime_value_not_materializable`。

有一处语义差异待核定。0.6.1 拒绝 `const Int x = if false { x } else { 42 };`，
也拒绝在未选中分支调用读取 `x` 的函数。新入口检查两个分支的类型，只在实际执行读取时判定求值循环。
直接、间接和经过函数调用的已执行循环均保留原诊断。

函数的整数和布尔常量形参支持字面量及同类型形参转发。
[枚举实参](../../test/rebuild/run/enum_arg_identity.jiang)保留枚举声明和判别值。
读取常量后恢复标签类型，供[成员推导与模式匹配](../../test/rebuild/run/enum_arg_match.jiang)使用。
[载荷布局生成的内部符号](../../test/rebuild/run/direct_ir_predicate_enum.jiang)不进入源码名称查询和导出列表。
[泛型局部常量](../../test/rebuild/run/direct_ir_const_param_regions.jiang)的初值保留为已检查的 IR，
按可达实例分别绑定和求值。只用于编译期的实例不进入运行时代码。
实例内部循环依赖报 `comptime_dependency_cycle`，模块常量初始化环仍报 `recursive_const_initializer`。

[具名标量实参](../../test/rebuild/run/direct_ir_const_param_named.jiang)在语义 IR 中保存初值签名。
按声明作用域查找模块常量，按实例替换局部初值，单函数检查也沿实参加载依赖。
初值闭合后，直接调用按声明、类型、值和实现证据共享目标。
[同值实参](../../test/rebuild/run/direct_ir_const_param_identity.jiang)在 Core 转储和运行时各只发射一份函数。
求值前仍保留独立请求。0.6.1 允许将具名布尔常量传入整数槽，新入口要求声明类型一致。

[直接转发的递归](../../test/rebuild/run/direct_ir_const_param_recursion.jiang)可以复用实例。
若递归路径把本实例的局部初值作为新实参传回同一槽位，实例键会逐层嵌套，
[展开检查](../../test/rebuild/fail/direct_ir_const_param_unbounded.jiang)报 `unbounded_generic_instantiation`。
这项检查按区域身份保守判断，尚未证明局部表达式的值是否收敛。

[依赖类型的常量形参](../../test/rebuild/run/direct_ir_const_dependent.jiang)先登记类型名，再绑定声明中的
`N: const T`。调用先确定类型槽，再按相应的类型检查常量。0.6.1 拒绝后置类型形参，
却放行了[两个独立类型槽之间的常量转发](../../test/rebuild/fail/direct_ir_const_dependent_forward.jiang)。
新入口允许前向引用，转发时要求类型已证明相同。

[聚合常量形参](../../test/rebuild/run/const_shape_relay.jiang)可引用同一声明内的元素类型、长度和哨兵。
语义方言先绑定标量，再解析复合类型，实参顺序始终按声明保留。
[方法捕获](../../test/rebuild/run/direct_ir_dependent_capture.jiang)将接收者的依赖一起替换到方法作用域。
模板转发时，[两次独立绑定](../../test/rebuild/fail/const_shape_proof.jiang)即使在某次调用中取值相同，
也不能证明长度相同。0.6.1 到 JIL 校验时才拒绝该例，新入口在语义检查时指出常量实参不匹配。
[名义实例](../../test/rebuild/fail/direct_ir_dependent_nominal.jiang)还要比较声明和有序实参。
[实例复用](../../test/rebuild/run/const_shape_identity.jiang)按具体类型和值判断。

[按值数组返回元素](../../test/rebuild/run/const_param_element.jiang)的旧正例仍有分歧。
其中 `@life()` 排除了返回来源，0.6.1 和新入口都报 `return_lifetime_source_not_allowed`。
暂保留用例和检查，等待明确泛型元素的生命周期规则。

[参数化数组](../../test/rebuild/run/const_param_array.jiang)的长度在语义方言中保留为 `Int` 常量形参，
由显式实参或已有数组类型确定。绑定后按目标的元素步长验证容量，再生成 `core.aggregate.array`。
函数体内的定长数组也会随泛型调用逐层校验布局。没有跨槽约束时，数组复用元素的借用布局，
按投影下标计算槽号。相同长度在[字节元素](../../test/rebuild/check/direct_ir_extent_forward.jiang)下可表示，
[机器字元素](../../test/rebuild/fail/direct_ir_extent_forward.jiang)则可能越界。
0.6.1 在部分调用上要求显式长度，也拒绝读取数组的 `.length`。新入口支持两者。
[旧重建负例](../../test/rebuild/fail/pattern_explicit.jiang)沿用 0.6.1 的显式长度要求，
与[按已知数组类型推导长度](../../test/rebuild/run/direct_ir_const_array_infer.jiang)的正例冲突。
当前保留推导行为和两份原始用例，语言规则待确认。嵌套数组推导仍待补齐。

[类型布局查询](../../test/rebuild/run/direct_ir_type_layout.jiang)从 `jiang.syntax.layout` 转为
`core.generic.layout`。普通函数在转换到 Core 时读取目标布局，泛型实例在裁剪仅用于查询的类型实参前
将布局答案写入替换表。两条路径与 LLVM 发射共用目标表示，查询本身不要求移动或借用值。
`max_align` 沿用当前目标的字长对齐，跨目标分配器保证仍待核对。

[固定数组和切片](../../test/lang/type/check/type_info_implicit_ops.jiang)的哨兵参与类型身份。
[语言设计](../language-design.md)规定固定数组逻辑长度为 `N`，带哨兵时物理存储为 `N + 1`。
[泛型哨兵切片](../../test/lang/generic/run/const_generic_sentinel_slice_identity.jiang)按实例绑定。
0.6.1 在[推导布尔数组长度](../../test/rebuild/run/direct_ir_tail_bool.jiang)后拒绝赋给相同哨兵的显式类型，
在[读取逻辑长度](../../test/rebuild/run/direct_ir_tail_layout.jiang)时报成员不存在。新入口保留推导前的
哨兵，并分别检查逻辑长度和物理大小。[不同哨兵](../../test/rebuild/fail/direct_ir_tail_identity.jiang)
仍不可隐式赋值。0.6.1 在该例中还提前拒绝了用作哨兵的局部常量。

[数组实参推导](../../test/rebuild/run/direct_ir_tail_inference.jiang)与扩展匹配共用长度和哨兵的绑定规则，
递归匹配元素类型。0.6.1 对未显式给出哨兵的泛型转发和固定长度调用报告实参数量不符。
新入口允许从实参推导，多个实参绑定到同一形参时要求[取值一致](../../test/rebuild/fail/direct_ir_tail_conflict.jiang)。

带哨兵的数组和[切片后缀](../../test/rebuild/run/direct_ir_tail_slice_read.jiang)可在逻辑长度处读取，
包括[继续读取字段](../../test/rebuild/run/sentinel_product_field.jiang)。0.6.1 在固定下标对照中允许写入、
借用哨兵和越过末端读取。新入口沿用[重建规则](literals.md)，运行期对这些操作触发边界检查，
编译期[借用哨兵字段](../../test/rebuild/fail/direct_ir_tail_field_borrow.jiang)报告 `comptime_invalid_projection`。
固定数组和[泛型数组](../../test/rebuild/run/slice_plain_generic.jiang)共用元素类型和哨兵提取规则。
数组或借用切片的 `a[..]` 默认产生普通切片，[拥有者](../../test/rebuild/run/slice_plain_owner.jiang)默认保留哨兵。
[显式截取](../../test/rebuild/run/slice_plain.jiang)可以按目标类型放弃末尾保证，直接赋值不能隐式放弃。
0.6.1 对借用切片的后缀总是去除哨兵。重建版在没有普通视图要求时保留后缀的末尾保证。

[模块常量作为长度](../../test/rebuild/run/direct_ir_layout_forward.jiang)时，语义转换按符号请求初值，
用已检查的 IR 求值，确认结果是非负的 `Int` 后恢复原声明。布局和 Trait 实现表由语义阶段持有，
求值与运行期实例规划只在使用时借用。请求可以[嵌套](../../test/rebuild/run/direct_ir_layout_chain.jiang)，
[重试](../../test/rebuild/run/direct_ir_layout_reuse.jiang)沿用原有声明和局部求值区域的符号。

[局部常量](../../test/rebuild/run/direct_ir_lexical_layout_chain.jiang)参与布局时，按词法作用域绑定长度，
以局部求值区域的符号请求结果。函数体可以在提交区域后暂停，重试时复用已检查的定义。
[嵌套求值块](../../test/rebuild/run/direct_ir_lexical_layout_capture.jiang)也捕获仅出现在类型中的名字。
展开[其他声明](../../test/rebuild/run/direct_ir_lexical_layout_record.jiang)时使用声明自己的环境。
[局部初值形成环](../../test/rebuild/fail/direct_ir_lexical_layout_cycle.jiang)时直接报告
`comptime_dependency_cycle`，0.6.1 在该例中先报告 JIL 不支持局部声明。

[泛型函数可以为模块长度提供结果](../../test/rebuild/run/direct_ir_lexical_layout_generic.jiang)。
泛型定义以 `jiang.sema.const_ref` 保留局部长度和哨兵的引用。实例按自己的符号请求初值，
[跨实例依赖](../../test/rebuild/run/direct_ir_instance_layout_chain.jiang)沿用 IR 工作队列，
分别等待求值区域登记和结果就绪。绑定从[内层数组](../../test/rebuild/run/direct_ir_instance_layout_nested.jiang)
开始，逐个校验字面量，不修改共享定义。未能解除的[递归依赖](../../test/rebuild/fail/direct_ir_instance_layout_cycle.jiang)
报告 `comptime_dependency_cycle`。

与 0.6.1 有两处已核对的差异。旧版在长度绑定前拒绝[长度相符的字面量](../../test/rebuild/run/direct_ir_instance_layout_literal.jiang)，
又允许[负长度的布局查询](../../test/rebuild/fail/direct_ir_instance_layout_negative.jiang)生成退出码 255 的程序。
新入口按实例长度判断字面量是否匹配，负数沿用普通数组长度的诊断 `const_generic_arg_not_const`。

0.6.1 也拒绝[布局环](../../test/rebuild/fail/direct_ir_layout_cycle.jiang)，首条诊断为
`recursive_const_initializer`，新入口在长度引用处报告 `comptime_dependency_cycle`。
[无关初值](../../test/rebuild/fail/direct_ir_layout_unrelated.jiang)的未定义调用在完整检查中由
`unresolved_value` 改报 `unknown_function`，单函数转换不加载该初值。

长度未知时，所有权分析按元素的借用位置汇总所有下标的来源。绑定后，
[返回单个引用](../../test/rebuild/fail/direct_ir_const_array_escape.jiang)会在调用方合并所有候选来源。
[既有正例](../../test/rebuild/run/const_param_element.jiang)使用 `@life()` 返回数组内部的泛型元素。
0.6.1、固定长度模板和新入口都报 `return_lifetime_source_not_allowed`。保留原用例记录差异。
[显式标明来源](../../test/rebuild/run/direct_ir_const_array_element.jiang)后可以通过。

0.6.1 拒绝[同名类型与常量形参转发](../../test/rebuild/run/direct_ir_const_param_spaces.jiang)，
新入口按[语言设计](../language-design.md)分别查找类型和值。0.6.1 放行的布尔值传入整数槽、
跨位宽形参转发和超范围整数字面量，新入口按常量形参的声明类型拒绝。

泛型函数的形参由声明符号限定作用域。`--dump-resolution` 可见 `core.generic.declaration`，
`--dump-sema` 保留 `core.generic.type`。无约束形参按移动处理，`!Movable` 禁止按值转移。
[调用绑定](../../src/compiler/dialect/jiang/sema/applications.jiang)支持显式类型实参、按值推导、
引用、元组、定长数组及借用切片匹配。实参键保存在实例符号上，签名中的抽象借用位置按实参展开为零个或多个位置。
[字段逃逸](../../test/rebuild/fail/direct_ir_generic_tuple.jiang)和
[独占借用冲突](../../test/rebuild/fail/direct_ir_generic_mut_ref.jiang)在调用方检查。
0.6.1 放行了后一项，重建入口按返回引用仍指向原位置处理。

定长数组只推导一次元素类型。[原样转发数组](../../test/rebuild/run/direct_ir_generic_array_slots.jiang)
时按下标分别展开借用。[返回单个元素](../../test/rebuild/fail/direct_ir_generic_array_element.jiang)
时，签名没有指定下标，调用方须保留所有候选元素的对应来源。0.6.1 允许后一个用例带出局部引用，
新入口仅凭签名即可报告 `borrowed_value_escape`。已知数组形参长度时，字面量长度不符报
`array_literal_length_mismatch`。形参仍含待推导元素类型时，泛型试配失败可能先报 `call_arg_type_mismatch`。
[切片转发](../../test/rebuild/run/direct_ir_generic_slice_relay.jiang)允许可写实参临时重借用为只读切片。

[数组字面量](../../src/compiler/dialect/jiang/sema/arrays.jiang)从使用点取得元素类型，
`T[_]` 用语法操作的输入数补足长度。空数组需要元素类型，临时数组不能提供借用视图的稳定存储。
[重载试配](../../src/compiler/dialect/jiang/sema/overload.jiang)只读取尚未转换的字面量形状和种类，
不向候选函数发射操作。布尔值与整数分开处理，已绑定的整数变量不隐式缩窄。
[字节数组](../../test/rebuild/run/direct_ir_literal_bytes.jiang)的 LLVM 元素和比较操作数均为 `i8`。
原用例 `plain_array_to_sentinel_slice` 要求错误落在切片声明处，专项检查同时核对诊断码和位置。

与 0.6.1 对照，新入口允许 [UInt8 推导数组长度](../../test/rebuild/run/direct_ir_literal_infer.jiang)
和[数组实参内的简写构造](../../test/rebuild/run/direct_ir_literal_context.jiang)，两者都有明确的元素类型。
0.6.1 把赋给 `UInt8` 的字面量 `256` 截为零。重建版按[字面量范围测试](../../test/rebuild/fail/integer_range.jiang)
报 `invalid_integer_literal`。[显式整数转换](../../test/rebuild/run/intcast.jiang)通过 `core.arith.intcast`
缩窄到低位，同宽时保留位模式，扩展时按源类型选择符号扩展或零扩展。普通变量仍须显式转换。

`jiang.syntax.minus` 保留一元负号。单用整数字面量可延迟到负号或二元操作处定型，
以便直接表示[最小有符号整数](../../test/rebuild/run/direct_ir_integer_minus.jiang)，
也允许[左侧字面量](../../test/rebuild/run/direct_ir_integer_left.jiang)按右侧整数类型定型。
0.6.1 在窄类型负值和左侧整数常量的部分场景中按默认 Int 检查。
这里遵循[数值字面量的上下文规则](../jiang.md)，仅推迟纯字面量，保留表达式的求值顺序。

行内 Trait 约束与 `@where(T: Trait)` 共用 [Bounds](../../src/compiler/dialect/jiang/sema/constraints.jiang)。
声明绑定时合并同向约束，拒绝同时要求 `Copyable` 和 `!Movable`，将结果保存在形参符号上。
定义检查只依赖已知能力。外层参数可复制性未知时，[负约束](../../test/rebuild/fail/where_negative_int.jiang)
沿调用关系向调用方传播，仅替换相关类型，按声明和类型去重。
仅检查单函数时不会进入未选中的函数体，函数体内产生的额外约束由全量检查验证。

`jiang.sema.obligation` 在解析图中保留[原始要求](../../src/compiler/dialect/jiang/sema/generic_checks.jiang)。
泛型调用记录调用方和实例键，Trait 调用保留分派需求。默认值验证单独连接形参，不产生运行期调用。
[存储要求](../../src/compiler/dialect/jiang/sema/storage_checks.jiang)、负约束、常量条件和判别值检查都保留来源位置。
首次检查和重查都从解析图构造增长依赖、调用关系和工作队列。删除增长边后重查不继承旧推导。
求值前的增长检查拒绝沿递归调用不断嵌套的[常量参数](../../test/rebuild/fail/direct_ir_layout_unbounded.jiang)
和[类型参数](../../test/rebuild/fail/direct_ir_layout_type_unbounded.jiang)。
[重建测试](../../test/compiler/ir/framework/run/high_level.jiang)覆盖追加和删除调用、重复发布以及经过默认值的递归增长。

[类型布局](../../src/compiler/dialect/jiang/sema/shapes.jiang)分别缓存移动、隐式复制和显式读取能力。
普通结构体默认可移动，隐式复制要求声明 `Copyable` 且所有字段可复制。
[显式读取](../../test/rebuild/run/direct_ir_bounds_read.jiang)保留 Jiang 的 [`$.get()` 规则](ownership-compatibility.md#显式读取)。
0.6.1 放行了[固定地址元素的数组转移](../../test/rebuild/fail/direct_ir_bounds_array.jiang)、
上述负约束和[经过数组及递归调用的负约束](../../test/rebuild/fail/direct_ir_bounds_recursive.jiang)。
新入口按[语言设计](../language-design.md)将不可移动性传递给聚合，并在具体实参可复制时拒绝 `!Copyable`。

运行期发射从入口沿调用边请求实例。检查后的定义只保存方言 IR，嵌套调用替换实际类型并复用被调声明。
[跨模块转发](../../test/rebuild/run/direct_ir_generic.jiang)中两个整数调用共享同一份实现，
布尔调用使用独立实现，未调用函数中的元组实例不进入 LLVM 文本。
[类型依赖检查](../../src/compiler/dialect/core/generic/expansion.jiang)允许同类型递归，
拒绝沿调用环不断嵌套类型的替换。阶段转储展示声明上的方言转换，查看实际发射的实例用 `--emit-llvm`。

核心 Trait 由[普通源码](../../src/compiler/core/traits.jiang)声明。模块发现根据新出现的语法名字按需加载核心文件，
非限定类型名先查当前模块，缺失时才查核心公开声明。隐式可见性不转发给导入者。
[标量扩展](../../src/compiler/core/primitives.jiang)通过普通 Trait 需求和泛型方法实现相等比较和哈希。
核心 `Hashable` 的父项指向声明处的 `Equatable`，调用方的[本地同名协议](../../test/rebuild/run/direct_ir_prelude_shadow.jiang)
保留独立身份。按[公开方法规则](../jiang.md)检查实现，私有类型也必须公开对应的实现方法。
0.6.1 允许部分私有实现，早期重建的 `equality_dispatch` 等用例仍保留这种写法。

`Sendable` 和 `Contiguous` 的结构规则使用核心声明符号识别。
[Sendable](../../test/rebuild/run/sendable_parts.jiang) 在实现处检查字段和枚举负载，
在使用处按声明或可见扩展验证名义类型。[显式担保](../../test/rebuild/run/sendable_wrapper.jiang)
只作用于指定类型。[核心库的无体扩展](../../test/rebuild/check/contiguous_core.jiang)和内建派发都从数组或切片取得 `Contiguous.Element`。
泛型调用按定义阶段绑定的需求符号分派。
原生存储的 `ptr` 和 `length` 在实例化时展开，保留哨兵信息和原有借用权限。
泛型遍历只登记编译器生成的操作。[双协议实例](../../test/rebuild/run/specialization_contiguous_dispatch.jiang)
可在游标无需额外清理和借用时优先选择序列，显式协议调用保持原义。
[丢弃元素](../../test/rebuild/run/direct_ir_contiguous_discard.jiang)仍推进游标，省去元素解包。
[用户实现](../../test/rebuild/run/direct_ir_contiguous_custom.jiang)沿用普通 Trait 分派，直接调用仍优先匹配显式扩展。

[标记 Trait](../../src/compiler/dialect/jiang/sema/traits.jiang)在导入解析后计算继承关系。
普通结构体和泛型结构体按声明记录实现，正约束包含父 Trait，负约束只排除指定的 Trait。
[跨函数传递的排除条件](../../test/rebuild/fail/direct_ir_marker_forward.jiang)在实参确定时检查。
`--dump-resolution` 展示声明、继承与实现关系。完整的泛型借用形状替换仍待接入。

与 0.6.1 对照时，新入口允许[菱形继承的复制能力](../../test/rebuild/run/direct_ir_marker_diamond.jiang)
和 [Mutable 约束转发](../../test/rebuild/run/direct_ir_marker_mutable.jiang)，
拒绝经泛型转发违反 `!Parent` 或 [`!Mutable`](../../test/rebuild/fail/direct_ir_marker_mutable_forward.jiang)
的实参，也拒绝[构造时违反类型约束](../../test/rebuild/fail/direct_ir_marker_struct.jiang)的实例。

[方法签名](../../src/compiler/dialect/jiang/sema/signatures.jiang)按所属声明建立符号作用域。
`self` 和 `Self& self` 共享借用接收者，`Self&! self` 要求可写位置。
[返回引用](../../test/rebuild/run/direct_ir_method_reference.jiang)与普通函数共用生命周期契约。
完整检查会核对每个结构体的直接和继承需求，记录通过检查的具体方法签名。

[参数化调用](../../test/rebuild/run/direct_ir_method_dispatch.jiang)只在类型形参的约束中解析方法。
`--dump-sema` 中 `read<T>` 借用 `T`，调用目标仍是 `Value.get`。
[实例化](../../src/compiler/dialect/jiang/sema/applications.jiang)根据需求符号和具体接收者查表，
分别绑定 `Left.get` 与 `Right.get`。同签名需求可共享实现。
每个 Trait 方法将 `Self` 作为自身作用域下的 `core.generic` 形参。
[类型方法](../../test/rebuild/run/direct_ir_receiver_static.jiang)即使参数和返回值都没有出现 `Self`，
实例键仍包含分派类型。[嵌套替换](../../test/rebuild/run/trait_self_nominal.jiang)保留名义类型身份。

[关联声明](../../src/compiler/dialect/jiang/sema/associated.jiang)在解析图中形成 `jiang.sema.associated`。
`--dump-resolution` 为[同名成员](../../test/rebuild/run/associated_const_projection.jiang)保留各自的 Trait 符号路径，
关联常量另带声明类型。包接口检查沿声明检查[公开约束](../../test/rebuild/fail/surface_associated/main.jiang)。
内联实参和限定投影等式都进入 `Bounds`。调用从记录或选中的可见扩展取得对应绑定，
支持[按接收者替换类型](../../test/rebuild/run/assoc_pattern.jiang)和[转发常量](../../test/rebuild/run/associated_const_forward.jiang)。
显式实现优先于继承的默认值。方法结果替换后重新推导默认生命周期，[显式契约](../../test/rebuild/run/assoc_borrow.jiang)继续生效。

[无接收者的需求](../../test/lang/generic/check/trait_static_without_keyword.jiang)按语言文档作为类型方法检查。
0.6.1 检查和发射时允许[实例方法实现类型方法](../../test/rebuild/fail/trait_static_mismatch.jiang)。
独立入口会拒绝这种签名，原有[限定实现](../../test/lang/generic/check/associated_type_qualified_impl.jiang)、
[扩展实现](../../test/lang/generic/check/associated_type_extend_qualified_impl.jiang)和
[方法返回关联类型](../../test/lang/generic/check/associated_type_trait_method_signature.jiang)用例仍保留作对照。

未绑定的关联类型以接收者形参和成员声明为身份。
[同一形参](../../test/rebuild/run/assoc_same.jiang)上的两次访问可以复用结果，
[不同形参](../../test/rebuild/fail/assoc_isolate.jiang)的投影独立。
[嵌套调用](../../test/rebuild/run/assoc_unbound.jiang)在语义 IR 中保留两次不同的类型请求。
实际绑定来自记录或调用点选择的[泛型扩展](../../test/rebuild/run/direct_ir_open_extension.jiang)，
[默认方法](../../test/rebuild/run/assoc_defaults.jiang)的签名和方法体沿用同一组替换。
即使元素允许复制，[显式空生命周期契约](../../test/rebuild/fail/direct_ir_open_extension.jiang)仍限制借用来源。

继承关系先确定布局需要的能力，随后按父项在前的顺序合并[强制等式](../../test/rebuild/run/refine_diamond.jiang)。
子 Trait 可以对同级项增加[嵌套约束](../../test/rebuild/run/refine_nested.jiang)，
其他继承路径不受影响。[部分绑定](../../test/rebuild/run/refine_partial.jiang)在声明处检查已知的等式，
尚未确定的等式留到[具体实现](../../test/rebuild/fail/refine_partial_impl.jiang)检查。
[记录](../../test/rebuild/run/associated_const_generic.jiang)、
[枚举](../../test/rebuild/run/associated_const_enum_generic.jiang)和
[扩展](../../test/rebuild/run/associated_const_extension.jiang)按接收者实参替换关联常量。
内建迭代协议和更复杂的常量模式仍待完善。

[链式调用](../../test/rebuild/run/direct_ir_receiver_once.jiang)将接收者作为 `jiang.syntax.invoke_member`
的首个 SSA 输入。查找方法和[推导实参类型](../../test/rebuild/run/direct_ir_receiver_context.jiang)
共用已求值的接收者。按值的 `Self self` 按移动或复制规则传参。
引用接收者的默认返回契约优先取 `self`，显式 `self.a` 只选择[对象内部的区域](../../test/lang/ownership/check/nested_region_receiver_after_borrow.jiang)。
[泛型记录方法](../../test/rebuild/run/direct_ir_gmethod_apply.jiang)在方法的 `core.generic.declaration`
中先声明记录的类型参数，再声明方法自己的类型参数。调用点从接收者取得前者，后者可显式提供或从实参推导。
[同名形参](../../test/rebuild/run/direct_ir_gmethod_shadow.jiang)按符号身份区分。
[方法的附加条件](../../test/rebuild/run/direct_ir_gmethod_local.jiang)只在方法内部生效。
泛型记录实现 Trait 时，[方法不能收紧记录承诺的条件](../../test/rebuild/fail/direct_ir_gmethod_trait.jiang)。

检查阶段沿调用关系把 [Trait 需求](../../test/rebuild/run/direct_ir_gmethod_dispatch.jiang)传递到具体记录，
再用记录的实参绑定实现方法。整个过程只读取签名和参数化绑定，用来检查
[转发的负约束](../../test/rebuild/fail/direct_ir_gmethod_dispatch_bound.jiang)和
[不断增长的实例](../../test/rebuild/fail/direct_ir_gmethod_dispatch_unbounded.jiang)。
发射时只对可达实例替换函数体。[常量方法形参](../../test/rebuild/run/require_constant.jiang)
按声明位置对齐，比较类型与取值条件。重复项不能抵消[额外条件](../../test/rebuild/fail/require_mismatch.jiang)。

[仅在成员签名中嵌套类型](../../test/rebuild/fail/nominal_growth.jiang)时，
`Wrap<Wrap<T>>` 没有触发对成员函数的递归调用。0.6.1 和当前入口均接受该定义。
旧重建负例期望的深度错误依赖于提前展开所有成员，按需实例化时没有这样的展开链。

### 类型扩展

`jiang.syntax.extend` 将目标类型和形参放在独立作用域中。语义方言先登记名义类型，再绑定扩展目标。
[扩展查询](../../src/compiler/dialect/jiang/sema/extensions.jiang)按调用模块检查可见性，
通过类型模式捕获扩展形参，随后检查方法自己的实参。每个形参归所属声明，
[重复形参](../../test/rebuild/fail/extension_repeated.jiang)必须绑定到同一类型。
[重载](../../test/rebuild/run/direct_ir_extend_priority.jiang)在能接受实参的候选里依次优先选择
固有方法、具体扩展和泛型扩展。同级候选按普通重载规则选择。
[依赖接收者的扩展选择](../../test/rebuild/run/specialization_extension_float.jiang)按实例和调用位置重选。
函数体检查成功后，`jiang.sema.extension_call` 在解析图中保存扩展签名、参数绑定、实参标签和裸字面量。
[重建调用索引](../../test/compiler/ir/framework/run/high_level.jiang)只保留操作句柄和所属函数。先由形参和已定型实参确定期望类型，
再按目标精度处理字面量。没有约束的直接类型参数使用[字面量默认类型](../../test/rebuild/run/direct_ir_extension_expected.jiang)，
不沿用模板候选的精度。[已定型的数值](../../test/rebuild/fail/direct_ir_numeric_binding.jiang)需要显式转换。
[浮点初始化与算术](../../test/rebuild/run/direct_ir_float_context.jiang)沿用期望类型。
0.6.1 对 `Float f = 2` 报 `initializer_type_mismatch`，对文档中 `2 + f` 和 `2 + 0.5` 的示例报
`binary_operand_type_mismatch`。重建入口接受这三种写法。
重选时按[实参标签](../../test/rebuild/fail/direct_ir_extension_life_labels.jiang)重排输入，同时更新调用契约。
同一调用者实例中的[契约变化](../../test/rebuild/fail/direct_ir_extension_life_chain.jiang)一起交给所有权方言复查，
不修改共享模板。调用者[允许新的来源](../../test/rebuild/run/direct_ir_extension_life.jiang)时可以正常返回。
[新增默认实参](../../test/rebuild/run/direct_ir_default_return.jiang)可以作为返回借用来源。

[数组类型调用与下标调用](../../test/rebuild/run/direct_ir_static_array.jiang)共用下标语法，语义方言先查值绑定。
匹配扩展目标时连同类型一起捕获[长度](../../test/rebuild/run/pattern_length.jiang)和
[哨兵值](../../test/rebuild/run/pattern_sentinel.jiang)。方法在自己的作用域中绑定这些形参，
实例键保留所有实参，避免同长度、不同哨兵的数组共用错误的函数体。

从引用中按值取出泛型字段时，默认契约保留引用根和内部对应形参携带的借用。
[局部容器的默认借用](../../test/rebuild/fail/direct_ir_extend_implicit.jiang)不能逃逸，
[显式指定内部区域](../../test/rebuild/run/direct_ir_extend_borrow.jiang)可以独立转发外部引用。
实例化时，引用根覆盖返回类型展开后的[每个借用位置](../../test/rebuild/run/direct_ir_extend_pair.jiang)。

对照 0.6.1 检查和 LLVM 发射，旧版允许使用[未公开的扩展组](../../test/rebuild/fail/direct_ir_extend_hidden.jiang)
和[私有导入的间接扩展](../../test/rebuild/fail/direct_ir_extend_transitive.jiang)，
却拒绝了[公开转发](../../test/rebuild/run/direct_ir_extend_reexport.jiang)。
新入口依照[语言设计](../language-design.md)要求扩展组与成员分别公开，首跳之后只沿公开导入传播。

### 扩展提供的 Trait 实现

[实现选择](../../src/compiler/dialect/jiang/sema/providers.jiang)按调用模块查询可见的扩展，
优先选择具体实现，同级冲突报歧义。条件扩展递归验证前提，正负约束均不能用自身完成证明。
对尚未绑定的类型参数，[负约束](../../test/rebuild/fail/direct_ir_provider_deferred.jiang)推迟到具体调用点检查。

选中的类型、Trait 和扩展作用域作为 Jiang 属性进入 `core.generic` 实例键。
[两个模块](../../test/rebuild/run/direct_ir_provider_modules.jiang)可对相同类型绑定不同的私有实现。
检查和发射共用同一份绑定，嵌套调用在替换类型参数时合并转发的实现。
[默认实参](../../test/rebuild/run/direct_ir_provider_argument.jiang)沿用被调函数的绑定。
[固有方法与扩展同名](../../test/rebuild/run/direct_ir_provider_default.jiang)时，
普通调用选择固有方法，Trait 默认体内部调用使用该 Trait 的实现。

对照 0.6.1，旧版在默认实参中留下未绑定类型，无法解析上述默认方法和跨模块条件扩展中的成员，
拒绝[具体扩展以外的负约束调用](../../test/rebuild/run/direct_ir_provider_negative.jiang)，
却允许经泛型转发绕过负约束。隐藏扩展反例在旧版还多报了一处成员解析错误。
常量模式和核心源码的无成员扩展仍待接入。

### 类型等式

`jiang.syntax` 保留等式左侧的形参名和右侧的类型表达式。语义绑定生成
[类型模式](../../src/compiler/dialect/jiang/sema/patterns.jiang)，名义模式只引用声明和有序实参，
无需构造具体布局。匹配检查类型构造器、引用权限和名义声明身份，支持嵌套通配与数组长度通配。
[普通函数](../../test/rebuild/fail/direct_ir_equation_function.jiang)先确定实参，再检查等式。
扩展从接收者出发，反复应用正向等式直到没有新增绑定。[负向等式](../../test/rebuild/fail/direct_ir_equation_negative.jiang)
只筛选候选。直接调用和 [Trait 分派](../../test/rebuild/run/direct_ir_equation_dispatch.jiang)共享匹配结果。

0.6.1 仅在[链式等式](../../test/rebuild/run/direct_ir_equation_chain.jiang)按推导顺序书写时找到方法。
新入口允许改换顺序。[实现方法额外要求 U == Int](../../test/rebuild/fail/direct_ir_equation_stronger.jiang)
时，0.6.1 允许泛型调用方传入 Bool 并发射 LLVM。新入口按 Trait 的签名检查，拒绝实现擅自缩小可用范围。
[等价签名](../../test/rebuild/run/direct_ir_equation_method.jiang)仍允许重命名形参、调整条件次序。

泛型候选重新绑定时清除上一候选的实现选择。
[已选函数的默认实参](../../test/rebuild/run/direct_ir_provider_argument.jiang)沿用该调用点的选择。

[常量谓词](../../src/compiler/dialect/jiang/sema/requirements.jiang)与类型等式按声明共同保存。
名义模式支持[常量通配](../../test/rebuild/run/where_shape_constant.jiang)和
[数组长度捕获](../../test/lang/generic/check/const_generic_array_where_pattern.jiang)。
未定型整数按实际类型检查范围，[超出位宽](../../test/rebuild/fail/const_param_truncate.jiang)时不能截断匹配。
[同名类型和值](../../test/rebuild/run/generic_domain_extension.jiang)分开绑定，Trait 约束查类型，
等式优先查常量。方法只遮蔽[同一名字空间](../../test/rebuild/run/generic_domain_owner.jiang)中的外层形参。
[具名常量](../../test/rebuild/run/direct_ir_predicate_named.jiang)按声明作用域请求初值并比较类型和值。
条件依赖外层形参时，沿已登记的调用关系替换两端。
[递归](../../test/rebuild/run/direct_ir_predicate_cycle.jiang)按调用方与条件去重，
[不同实例](../../test/rebuild/fail/direct_ir_predicate_cycle.jiang)分别验证。
0.6.1 接受了[具名常量类型不同](../../test/rebuild/fail/const_param_equal.jiang)、
[转发后违反等式](../../test/rebuild/fail/const_param_relay.jiang)和
[初值违反不等条件](../../test/rebuild/fail/direct_ir_predicate_named.jiang)的调用。
新入口遵循[语言设计](../language-design.md)的常量绑定规则，在调用处报告 `generic_constraint_not_satisfied`。
未定型模式在实际常量上匹配。[浮点](../../test/lang/generic/fail/where_dependent_const_pattern_float.jiang)
按实参位宽舍入，[字节串](../../test/rebuild/run/where_shape_named_string.jiang)比较解码内容，
[空值](../../test/rebuild/run/sentinel_variant_pattern.jiang)检查可选值的活动分支。

### Trait 默认方法

`Self` 的约束包含当前 Trait 和所有父项。默认方法以参数化定义检查，未使用的
[非法方法](../../test/rebuild/fail/trait_invalid_default.jiang)也会报错。
具体调用和约束调用按同一个需求符号选择实现。显式实现优先，缺少匹配实现时才采用默认体。
[通过默认体调用其他需求](../../test/rebuild/run/direct_ir_tdefault_override.jiang)仍按具体记录分派，
被覆盖的函数体不会引入链接依赖。[默认实参](../../test/rebuild/run/direct_ir_tdefault_args.jiang)
继承方法的 `Self` 和类型形参，生成的私有函数不计入需求列表。

[泛型方法](../../test/rebuild/run/direct_ir_tdefault_generic.jiang)在需求中依次绑定 `Self` 和方法实参。
转到记录实现时，将 `Self` 展开成记录的类型实参，保留方法实参。检查约束与发射代码共用这套绑定。
[借用返回值](../../test/rebuild/fail/direct_ir_tdefault_escape.jiang)沿方法契约传递到调用点。

13 个新增用例与 0.6.1 对照有 4 项接受或拒绝结果不同。旧版拒绝在默认方法中
[调用父项需求](../../test/rebuild/run/direct_ir_tdefault_parent.jiang)，新入口按继承闭包解析。
旧版放行了[经默认方法转发的负约束冲突](../../test/rebuild/fail/direct_ir_tdefault_constraint.jiang)。
两个 Trait 提供同签名不同默认体时，旧版接受[具体调用](../../test/rebuild/fail/direct_ir_tdefault_ambiguous.jiang)
和[约束调用](../../test/rebuild/fail/direct_ir_tdefault_generic_ambiguous.jiang)。
新入口报告歧义，避免按声明次序选择函数体。同签名的纯需求仍可共享实现。

### 调用与重载

同名声明沿[符号链](../../src/compiler/dialect/jiang/sema/symbols.jiang)保留各自的身份和可见性。
自由函数、结构体方法与 Trait 需求共用实参槽位和候选评分。已知实参可为
[后续构造表达式](../../test/rebuild/run/direct_ir_overload_context.jiang)选择上下文。
同等条件优先非泛型方法，记录自身的类型参数不计作方法形参。签名比较忽略返回值、借用写权限和生命期来源。
[同一 Trait 的重载](../../test/rebuild/run/direct_ir_overload_witness.jiang)分别按需求符号绑定实现。

试配只检查类型及约束。选定后才登记调用边、[延迟约束](../../test/rebuild/run/direct_ir_overload_exclude.jiang)
和分派需求。[按需发射](../../test/rebuild/run/overload_demand.jiang)验证未选模板不发射，
同一绑定的显式调用和推导调用共用实例。数值字面量打分和依赖后续未知实参的上下文推导仍待补齐。

新增 8 项对照中有 3 项与 0.6.1 不同。旧版拒绝[泛型记录上的方法重载](../../test/rebuild/run/direct_ir_overload_receiver.jiang)，
新入口分开绑定外层和方法参数。旧版接受[只改名形参并更换返回值](../../test/rebuild/fail/direct_ir_overload_generic_duplicate.jiang)
以及[返回独占借用后写入原位置](../../test/rebuild/fail/direct_ir_overload_borrow.jiang)，
新入口按形参替换后的相同输入签名和仍活跃的独占借用拒绝。
另有[实参未解析](../../test/rebuild/fail/overload_unknown_value.jiang)两版定位相同，
新入口报 `unknown_name`，与原断言 `unresolved_value` 不同，未计入通过项。

### 默认实参

默认表达式保存在声明模块的私有 `jiang.syntax.function` 中，形参通过 `default_expr` 引用它。
完整检查会验证[未使用的默认值](../../test/rebuild/fail/direct_ir_default_unused.jiang)。
重载检查比较可共同接受的位置参数前缀。具名实参按标签落位，显式实参按源码顺序求值一次，
省略的实参在调用点按形参顺序补齐。[跨模块调用](../../test/rebuild/run/direct_ir_default_module.jiang)
仍在声明模块解析默认表达式。`jiang.sema.default_use` 记录调用方、使用的初值、是否处于默认表达式内及是否需要借用复核。
[默认值依赖图](../../src/compiler/dialect/jiang/sema/calls.jiang)只对初值间的依赖检查递归。
提交 `default_use` 时同时更新出边和借用边的反向索引。复核计划只保留调用方和目标的符号列表。
[整图恢复和局部撤回](../../test/compiler/ir/framework/run/high_level.jiang)共用同一组索引，多个调用方可以共享同一个加载目标。
显式提供实参可以[终止依赖链](../../test/rebuild/run/direct_ir_default_no_cycle.jiang)。

泛型定义另行记录默认表达式的验证依赖。每个具体实例用自己的类型、常量和实现选择绑定这些声明。
即使[显式提供参数](../../test/rebuild/fail/specialization_defaults_unused.jiang)，也会验证默认表达式中的
[编译期断言](../../test/rebuild/fail/specialization_default_regions.jiang)。这条依赖参与
[实例增长检查](../../test/rebuild/fail/direct_ir_default_check_growing.jiang)。
先处理实际调用，再验证尚未访问的默认表达式。两者共享实例去重表，
[仅需验证的定义](../../test/rebuild/run/direct_ir_default_check_explicit.jiang)不进入运行期可达集，
[同时省略和显式传参](../../test/rebuild/run/direct_ir_default_check_mixed.jiang)时仍保留省略处的调用。

默认表达式带有借用时，先检查声明，拒绝[局部地址逃逸](../../test/rebuild/fail/direct_ir_default_local_escape.jiang)。
在调用者的分析副本中展开已检查的默认表达式，沿 SSA 使用链复查全局位置和字段。
[未实例化的模板](../../test/rebuild/fail/specialization_extension_default_unused.jiang)检查原始实参。
重选后使用同一份调用计划，覆盖[新增形参](../../test/rebuild/fail/direct_ir_default_added.jiang)及
[记录内的引用](../../test/rebuild/fail/specialization_extension_default_alias.jiang)。
[同一字段](../../test/rebuild/fail/direct_ir_default_projection.jiang)的重复独占借用被拒绝，
[不同字段](../../test/rebuild/run/direct_ir_default_sources.jiang)可以分开借用。分析副本不参与发射。

选定目标后，默认表达式复用该目标的泛型绑定和常规调用下降。
[显式提供实参](../../test/rebuild/run/direct_ir_default_omit.jiang)时，默认函数及其外部调用不进入可达集。
7 个新增用例中，[泛型默认表达式](../../test/rebuild/run/direct_ir_default_generic.jiang)在 0.6.1 的
JIL 验证阶段残留未绑定的 `T`，新入口返回 42。其余 6 项的检查结果一致。
[跨模块默认实参](../../test/rebuild/run/specialization_extension_effects.jiang)用全局计数验证重选后的求值次数和顺序。

### 默认构造与字段默认值

`.(...)` 在语法 IR 中保留空调用路径。语义方言从返回值、声明、赋值或调用参数请求期望类型，
随后与显式构造共享字段检查。字段默认值和参数默认值共用私有函数及依赖图。
[省略字段](../../test/rebuild/run/direct_ir_field_module.jiang)按声明顺序补齐，在记录所属模块解析名字。
[显式赋值](../../test/rebuild/run/direct_ir_field_default.jiang)仍检查默认表达式，但不会将它带入可达集。
[泛型默认值](../../test/rebuild/run/direct_ir_field_generic.jiang)沿用记录的类型实参，在使用点选择 Trait 实现。

0.6.1 无法从普通调用形参推断上述简写构造，改用显式类型后通过。泛型字段默认值在旧版发射时
残留未绑定类型。旧版还拒绝从[临时记录](../../test/rebuild/run/direct_ir_field_nested.jiang)移出非
`Copyable` 的字段，仅为字段类型增加 `Copyable` 后通过。当前按拥有整个临时值处理，
字段默认值类型错误与循环的诊断沿用重建用例
`field_initializer_type_mismatch`、`recursive_field_initializer`，旧版分别报告
`field_default_type_mismatch`、`cyclic_expression_type`。

### 显式构造与借用来源

[具名与无名构造](../../test/rebuild/run/direct_ir_init_basic.jiang)共享方法签名与参数绑定。
声明了构造器的记录不再自动提供按字段构造。重载按声明顺序匹配位置和标签，再检查可见性与类型。
字段默认值先于构造器正文执行。初始化分析检查每条正常返回路径上的必填字段、读取和重复写入。

`jiang.sema.init` 的首个操作数是目标位置。所有权检查完成后，局部初始化将该位置直接绑定到
[最终存储](../../test/rebuild/run/direct_ir_init_pin.jiang)，LLVM 通过指针传入目标，避免整值搬移。

[来源表](../../src/compiler/dialect/jiang/ownership/initializers.jiang)按声明符号记录各字段在正常出口
可能借用的参数位置。只有构造结果携带借用且来源尚未就绪时，调用方才进入等待队列。
[单函数检查](../../test/rebuild/run/direct_ir_init_forward.jiang)按需加载嵌套构造器，普通函数调用沿用签名契约。
[泛型字段](../../test/rebuild/run/direct_ir_init_tuple.jiang)在调用点展开到具体借用位置，
[第二个元素逃逸](../../test/rebuild/fail/direct_ir_init_tuple_escape.jiang)时报告 `borrowed_value_escape`。
源码不可见的构造器仍需可导出的来源摘要。

### 运行期断言与静态字节串

[断言位置符号](../../src/compiler/rebuild/emit.jiang)由定义的发射序号和函数内操作编号组成。
静态数据和调用点使用同一序号。后端按可达定义顺序收取并发结果，属性驻留顺序不参与断言位置命名。
[发射器](../../src/compiler/rebuild/emit.jiang)在每份 LLVM 输出中按第一次写出私有符号的顺序编号。
函数、全局量和静态字节串共用一张局部映射，前向调用、取址、定义和入口引用同一编号。
外部链接名保持原样。映射随本次输出释放，无需跨域同步，也不写回 Context。
[回归测试](../../script/test_direct_ir.sh)在入口前插入不可达声明，比较两份完整的 LLVM 文本。

`assert` 通过普通调用语法进入 IR。[语义方言](../../src/compiler/dialect/jiang/sema/builtins.jiang)
在当前作用域不存在同名声明时绑定内建断言。具名和位置实参共用调用绑定，消息表达式在条件分支前
[按书写顺序求值](../../test/rebuild/run/direct_ir_assert_order.jiang)。失败块保留原调用点，下降到
`core.cf.cond_br` 和 `core.func.trap`。声明位置由实例化前的 IR 携带，泛型实例可定位到模板内的断言。

字符串默认借用零结尾静态存储，类型为 `UInt8[:0]&`。期望 `UInt8[]&` 时可直接生成普通切片。
[同内容字面量](../../test/rebuild/run/direct_ir_assert_bytes.jiang)共享只读全局符号，长度为解码后的
UTF-8 字节数，不含尾零。仅为可达代码发射数据和报告函数。可写零结尾消息通过共享重借用传入。
显式期望同长度的零哨兵字节数组时读取数组值。字符串到裸指针仍待接入。

[常量数据转换](../../src/compiler/rebuild/constant_data.jiang)只在绑定泛型实参时将静态切片转成字节内容。
普通初值保留原地址。读取实参时，实例计划按需生成只读存储和切片借用，随后继续处理剩余调用。
[静态投影](../../test/rebuild/run/direct_ir_bytes_projection.jiang)先定位根下的数组，再截取逻辑区间。
[实例键](../../test/rebuild/run/direct_ir_bytes_identity.jiang)区分空串、内嵌零和实际长度，
相同类型和内容的切片可以来自不同存储。[可写切片](../../test/rebuild/fail/direct_ir_bytes_mutable.jiang)
不能声明为常量形参。0.6.1 放行了将字符串字面量绑定到可写切片的例子。
新入口遵循[字符串存储规则](../jiang.md)，只为静态字节提供只读视图。

### 接收者与旧版的差异

0.6.1 拒绝显式调用 `Box<Bool>.pick<Int>(b$.ref(), true, 22)`，点调用通过。
新入口按[显式接收者规则](../language-design.md)让两者共享一个实例。
0.6.1 放行了[互斥条件](../../test/rebuild/fail/direct_ir_gmethod_conflict.jiang)、
[跨函数负约束冲突](../../test/rebuild/fail/direct_ir_gmethod_deferred.jiang)、
通过 Trait 转发的负约束冲突和收紧实现条件的用例。新入口均拒绝。

[临时值借用逃逸](../../test/rebuild/fail/direct_ir_receiver_escape.jiang)两版都拒绝。
0.6.1 报告 `return_lifetime_source_not_allowed`，新入口报告 `borrowed_value_escape`。
[活跃借用时移动接收者](../../test/lang/ownership/fail/self_move_receiver_live_ref.jiang)
两版都报告 `move_borrow_conflict`，0.6.1 还报告原测试指定的 `mutable_borrow_conflict`。
新入口只报告前者，该项仍计为回归未通过。

[泛型结构体](../../src/compiler/dialect/jiang/sema/type_names.jiang)在声明作用域绑定字段，保存参数化记录类型。
`core.aggregate` 以声明符号和有序实参标识实例，类型和常量保留[声明顺序](../../test/rebuild/run/direct_ir_nominal_constants.jiang)。
即使[空记录](../../test/rebuild/fail/direct_ir_nominal_constant_identity.jiang)也按实参区分。
`jiang.sema` 先绑定类型，再按形参要求解析整数、布尔值和转发的常量。
[数组字段](../../test/rebuild/run/direct_ir_nominal_array_slots.jiang)按实例长度展开，各元素沿用元素形参的公开区域。
[嵌套实例](../../test/rebuild/run/direct_ir_nominal_nested.jiang)直接替换类型图。
省略构造器实参时，沿语法 IR 使用边查询局部标注、赋值目标、返回类型、调用参数或外层字段。
[没有期望类型](../../test/rebuild/fail/direct_ir_nominal_context_missing.jiang)时报告 `generic_initializer_requires_context`。
0.6.1 对[显式构造](../../test/rebuild/fail/direct_ir_nominal_bound.jiang)放行了不满足 `Copyable` 的实参，
在相同类型出现在函数签名时拒绝它。新入口在两处都检查约束。

[文件加载](../../src/compiler/rebuild/inputs.jiang)按导入边遍历源码，规范路径对应唯一文件身份。
[包图](../../src/compiler/rebuild/package_graph.jiang)优先查清单声明的依赖，再按工具链资源根定位 `std` 和 `build`。
`core` 仅供工具链内部源码导入。内部跨包文件引用同时检查规范路径和词法路径。
`alias dep = import "lib.jiang";` 和 `import dep = "lib.jiang";` 产生相同的语法操作。
`import "lib.jiang";` 默认绑定模块名 `lib`，`public` 可再导出模块、通配名字和显式别名。
[条件别名](../../test/lang/import/run/alias_import_selected.jiang)用 `jiang.syntax.computed_alias` 保存初始化区域。
模块发现先登记普通声明和成员别名，再传播已知名字。只依赖内建约束的非泛型记录和枚举可提前参与
[目标选择](../../test/rebuild/run/build_conditional.jiang)和[枚举条件](../../test/rebuild/run/enum_conditional.jiang)求值，之后复用布局。
语义方言检查每个分支及
[提前返回](../../test/rebuild/fail/direct_ir_alias_unselected_return.jiang)的命名空间结果。
路径在当前初始化区域中用操作编号表示。普通编译期求值负责
[局部循环与前向调用](../../test/lang/import/check/alias_import_forward.jiang)，
只有最终选中的路径会成为导入边。未执行的 `import` 不读取文件。
[前向依赖](../../test/rebuild/run/module_conditional_forward.jiang)在发现新绑定后重试。
当一轮没有新增绑定时，报告未决请求的诊断。

[嵌套声明](../../test/rebuild/run/direct_ir_nested_scope.jiang)在语法方言中保留路径，语义方言为每一层建立符号。
成员别名使用所属作用域内的声明符号作为查询身份，前向引用和公开路径复用别名依赖队列。
[跨包路径](../../test/lang/package/check/nested_nominal_app/main.jiang)逐段检查公开性，
[词法查找](../../test/rebuild/fail/direct_ir_member_import_boundary.jiang)止于当前文件作用域。
[具体记录的扩展别名](../../test/rebuild/run/direct_ir_member_extension.jiang)按调用模块可见的扩展筛选，
[私有导入](../../test/rebuild/fail/direct_ir_member_extension.jiang)不会向下游公开扩展。
[类型别名](../../test/rebuild/run/direct_ir_alias_layers.jiang)保留数组、引用和可选后缀。
[裸路径别名](../../test/rebuild/run/param_alias.jiang)转发记录、枚举或 Trait 的声明键。
不同使用点独立绑定类型实参，[已固定实参的别名](../../test/rebuild/fail/param_alias_closed.jiang)不能再次绑定。
[导入解析](../../src/compiler/dialect/jiang/sema/imports.jiang)按名称和导出集唤醒依赖。
每条通配边只消费新增导出，重复路径共享原声明。函数和模块名字稳定后，类型别名仍按需绑定。
每个文件有独立的函数和类型名字空间，跨文件访问逐段检查公开性。别名目标与函数签名在声明文件中解析。
`--dump-syntax` 只解析入口文件。`--function` 选择入口文件中的函数，跨文件调用只请求签名。
文档块和单行文档与原 Provider 共用[文档扫描器](../../src/lang/doc/scan.jiang)，当前只验证边界，尚未附着到声明。

目录输入的字面量清单直接生成 `jiang.syntax.package_field`，由[语义方言](../../src/compiler/dialect/jiang/sema/package_info.jiang)检查。
[包图](../../src/compiler/rebuild/package_graph.jiang)按规范化清单路径区分包，依赖别名只在声明包内有效。
清单和普通源码共用诊断位置表，模块身份单独分配。包依赖环报错，文件导入环允许。
清单内的计算表达式、`package.info` 和隐式标准库仍待接入。

[包接口检查](../../src/compiler/dialect/jiang/sema/surface.jiang)从每个包的入口沿公开模块边收集路径。
显式别名和通配重导出复用原声明身份。全部声明解析完成后，直接读取语义图中的别名、布局、Trait 和函数签名。
检查公开字段、方法、类型实参、Trait 继承、正负约束和类型等式。私有字段和函数体不会扩大接口。
单函数检查保留按需解析，完整包检查负责报告 `public_api_unexported_type`。

对照 0.6.1，旧版接受[公开别名指向的记录](../../test/rebuild/fail/direct_ir_api_method/main.jiang)
在公开方法中暴露私有类型。按[公开路径规则](../language-design.md)拒绝此例。
旧版还接受[元组别名扩展](../../test/rebuild/fail/direct_ir_tuple_extension.jiang)，调用该方法时却报
`member_base_has_no_members`。元组无法提供扩展命名空间，新入口在目标解析后即报 `unsupported_extend_target`。
语句位置只允许最外层调用或其他明确的语句形式，尾表达式仍保留其值。

[函数转换](../../src/compiler/dialect/jiang/sema/functions.jiang)支持 `Bool`、`Int`、`UInt` 和 8、16、32、64 位整数，
支持局部绑定、赋值、整数常量、算术与位运算、括号、位置实参、显式返回和尾表达式。
[入口选择](../../src/compiler/dialect/jiang/sema/entries.jiang)按模块分别登记 `@entry(main)`、
`@entry(generate)` 和 `@entry(lang)`。声明收集结束后，根模块没有显式程序入口时才选择直接声明的 `main`。
函数入口候选与构造器索引可从声明图的函数头恢复，语言入口直接检查解析图中已登记的角色。
解析图中的 `jiang.sema.entry` 记录模块和实际符号，支持[选定同名重载](../../test/rebuild/run/direct_ir_entry_overload.jiang)。
转换流程只读取根模块的程序入口，导入、公开转发和其他入口角色不产生额外的运行期根。
程序入口不接收参数，返回整数或 `Void`。运行时输出从已检查签名读取返回类型，宿主入口统一返回 i32，
窄整数按符号性扩展，宽整数截断，`Void` 返回零。

[生成入口](../../test/rebuild/run/direct_ir_entry_roles.jiang)检查同步非泛型函数的
`Void (reflect.Module)` 签名，类型别名解析后核对 `!jiang.sema.reflect_module`。
普通用户模块中的同名记录不具备该身份。语言入口登记具体结构体，生成任务的执行与 Provider 契约仍待接入。
外部声明与函数定义可用 `@link_symbol` 绑定不同于源码的链接名。首次通过目标平台检查时，
解析图在 `jiang.sema.linkage` 作用域内发布 `jiang.sema.external`，后续声明按链接名核对签名和生命周期契约。
源码名称和调用权限仍由各自的函数声明决定。[索引重建测试](../../test/compiler/ir/framework/run/high_level.jiang)
检查清空分析缓存后仍可区分同名源码作用域与外部符号。
`core.func.declaration` 表示函数没有实现。链接名独立于该标记，兼容的声明和定义共享一个链接绑定。
[导出函数](../../test/rebuild/run/foreign_function_export.jiang)始终是发射根，
[宿主代码](../../test/rebuild/run/foreign_function_host.c)可直接调用。编译期调用仍要求有可用的定义。

[数值转换规则](../../src/compiler/dialect/jiang/sema/numeric.jiang)在类型确定后直接生成
`core.arith` 和 `core.cf`。普通运算和复合赋值共用检查，左侧位置只求值一次，写回发生在成功路径。
除余拒绝零除数以及有符号最小值与负一的组合。移位量可以有不同位宽，先用原位宽作无符号比较，
通过后才转成左值类型。短路跳过右侧时也跳过这些检查。
0.6.1 拒绝部分跨位宽的复合移位和 `UInt8 all = ~0`。新入口沿用[语言文档](../jiang.md)的整数位运算规则，
普通移位和复合移位都保留左值类型。

[浮点字面量](../../test/rebuild/run/direct_ir_numeric_context.jiang)无上下文时默认双精度。
重载试配优先单精度，显式标注按目标精度舍入。浮点负号和 `to_bits()` 保留负零。
[浮点转整数](../../test/rebuild/run/float_casts.jiang)在生成转换指令前检查向零截断的有效域。
[字符常量](../../test/rebuild/run/const_param_character.jiang)使用独立标签和 UInt32 存储。
[字节上下文](../../test/rebuild/run/literal_byte.jiang)只接受 ASCII 字符字面量。

元组字段名保留在类型注解中，供生命周期契约使用。单元素类型与元素共用类型和存储，
多元素按字段顺序生成 `core.aggregate.tuple`。解构与常量下标共用字段提取，忽略的字段不生成提取操作。
`_` 按右值推导局部类型，绑定自身的 `!` 决定是否可以重新赋值。
[结构体](../../src/compiler/dialect/jiang/sema/records.jiang)以声明符号区分名义身份，与函数分开查找。
布局请求与类型别名共用求值栈，只在需要时解析字段类型。默认构造和函数调用按源顺序求值，再按标签重排。
字段读取从值中提取。赋值沿左侧路径生成 `jiang.place.field`，逐层检查访问权限和可变性，初始化检查后降为 `core.mem.field`。
可写和延迟初始化的变量使用 `jiang.place` 表示存储位置，读取产生 `jiang.ownership.copy`。
`if`、`else if` 和 `while` 在语法层保留条件区域和各分支的词法作用域。
条件支持布尔值、整数比较、布尔相等比较和逻辑取反。转换为 `core.cf` 时只汇合仍可继续执行的路径。
普通块和 `unsafe` 块的尾表达式产生区域结果，只有最外层尾表达式返回函数值。
[分支合流](../../src/compiler/dialect/jiang/sema/flow.jiang)按正常出口数处理。
没有正常出口时终止路径，只有一个时沿用其值，两个出口的非 Void 结果通过块参数传递。
缺少 `else` 时结果为 Void。两侧引用权限不同时先重借用为只读，所有权检查保留两侧可能来源。
[泛型分支](../../test/rebuild/run/direct_ir_join_generic.jiang)实例化后分别生成 `phi i1` 和 `phi i64`。
[固定地址构造](../../test/rebuild/run/direct_ir_join_pin.jiang)的两个分支共用一个目标地址。
`&&` 和 `||` 在语法层将右操作数保存在独立区域。两个操作数都经过类型检查，
运行时按左值决定是否执行右侧，汇合块参数接收实际结果。
循环回边重新计算条件，`break` 和 `continue` 使用最近一层循环的目标。
[内建遍历](../../src/compiler/dialect/jiang/sema/iteration.jiang)将 `jiang.syntax.for_range` 和
`jiang.syntax.for_in` 转换为带索引块参数的循环。半开区间边界、数组位置或切片句柄在进入循环前取得。
每轮绑定独立于下一轮索引。集合按值绑定要求元素可复制，`_` 跳过读取，`ref` 和 `ref!` 借用元素位置。
[临时数组](../../test/rebuild/fail/direct_ir_for_temp_escape.jiang)属于表达式所在的词法块，
范围的借用绑定只在本轮拥有存储。共享切片禁止独占遍历。裸指针诊断待补。
[序列遍历](../../test/rebuild/run/iteration_generic.jiang)通过核心声明选择实现，入口建立游标，循环头调用 `next`。
关联类型约束在声明模块的扩展可见后检查。泛型实例沿用已选中的[游标实现](../../test/rebuild/run/specialization_iterator.jiang)，
同名固有方法不能替换协议方法。[返回借用元素](../../test/rebuild/run/iteration_stored.jiang)时，
所有权检查区分集合携带的借用与游标自身的地址。
与 0.6.1 对照，旧版允许通过 `ref!` 修改只读切片，也允许临时数组的元素引用离开创建它的块。
新入口分别报告 `immutable_borrow_source` 和 `borrowed_value_escape`，并支持遍历时的元组解构。
循环外使用绑定时，新入口与其他词法块统一报告 `unknown_name`，旧用例 `range_scope` 期望 `unresolved_value`。
[可选值](../../src/compiler/dialect/jiang/sema/optionals.jiang)用 `core.aggregate.sum` 表示，
空负载和单元素负载分别对应 `.none` 与 `.some`。每层 `?` 保留自己的判别位和负载的借用来源。
赋值、实参、返回和分支合流按期望类型补齐外层。与 `null` 比较只读判别位，
两个可选整数或布尔值都存在时才比较负载。`??` 将右侧放在独立区域，`$.some()` 在空值路径触发陷阱。
[条件绑定](../../test/rebuild/run/direct_ir_optional_chain.jiang)沿 `&&` 和逗号合取的成功边生效，
失败边共用出口。`ref` 与 `ref!` 投影到原负载，`guard` 成功后绑定延续到外层块末尾。
0.6.1 允许在[借用仍活跃时清空负载](../../test/rebuild/fail/direct_ir_optional_conflict.jiang)。
新入口报告 `mutable_borrow_conflict`，因为清空后该候选已经失效。另有两处整数定型差异，
`UInt8?` 的缺省表达式和左侧字面量比较采用 `UInt8`。分支外使用绑定统一报告 `unknown_name`。
`jiang.syntax.chain` 的区域用块参数接收非空负载。接收者只求值一次，
[方法实参](../../test/rebuild/run/optional_chain_receiver.jiang)和[下标](../../test/rebuild/run/array_optional.jiang)
只在有值路径求值。普通结果装入一层，已有的可选结果保留原层数，Void 调用只合并控制流。
`T?.method()` 的名称绑定到类型时按静态方法解析。

[名义枚举](../../src/compiler/dialect/jiang/sema/enums.jiang)沿类型依赖发起 `enum_layout` 请求。
无载荷时使用 `core.aggregate.tag`，有载荷时使用 `core.aggregate.sum`。每个候选对应一条记录。
构造和匹配共享成员表，按声明顺序定位载荷，按底层整数值比较判别值。默认存储为 `Int32`，
显式整数标签保留符号和位宽。[判别值表达式](../../test/lang/nominal/run/enum_comptime_discriminant.jiang)
在声明作用域内进入共享编译期求值流程。引用成员时只请求该成员依赖的初值，
支持[前向引用](../../test/lang/nominal/run/enum_comptime_forward.jiang)，
由求值任务检测[循环](../../test/lang/nominal/fail/enum_comptime_implicit_cycle.jiang)。
枚举声明还会检查所有未引用成员的范围和重复值。
[跨模块的常量实参](../../test/rebuild/run/direct_ir_enum_module_arg.jiang)沿用值路径解析，
[清理分支](../../test/rebuild/run/direct_ir_enum_computed_drop.jiang)按实例读取判别值。
依赖泛型类型布局的表达式和枚举内方法仍待接入。
[依赖整数常量形参的判别值](../../test/rebuild/run/specialization_enum_layout.jiang)保留实参位置和递增量。
沿调用边替换实参时，先求出[具名常量](../../test/rebuild/run/direct_ir_enum_forward_negative.jiang)，
再按底层类型检查[溢出](../../test/rebuild/fail/specialization_enum_range.jiang)
和[重复值](../../test/rebuild/fail/direct_ir_enum_forward_duplicate.jiang)。
构造、匹配和[析构](../../test/rebuild/run/direct_ir_enum_named_drop.jiang)使用同一成员表。
[限定模式](../../test/rebuild/run/generic_sum_context.jiang)先解析限定路径，再用成员名检查穷尽性。
[具名实例别名](../../test/rebuild/fail/direct_ir_enum_pattern_alias.jiang)还须与被匹配类型的实参一致。
[泛型枚举](../../test/rebuild/run/direct_ir_enum_generic.jiang)在标签上保留与结构体相同的实例键，
重复使用同一形参的载荷共享公开生命周期位置。实例化和跨包调用均沿用泛型函数的处理流程。
整数枚举默认可复制，带载荷的枚举需声明 `Copyable`，不可复制的载荷须用借用模式访问。

0.6.1 接受[缺少其他整数的分支](../../test/rebuild/fail/direct_ir_enum_partial.jiang)和
[借用仍活跃时更换候选](../../test/rebuild/fail/direct_ir_enum_conflict.jiang)，新入口分别报告
`non_exhaustive_enum_switch` 和 `mutable_borrow_conflict`。新入口接受全宽无符号标签、
按期望类型绑定泛型枚举成员、显式类型实参和无载荷成员取值。不同枚举比较沿用 `binary_type_mismatch`。

[模式匹配](../../src/compiler/dialect/jiang/sema/cases.jiang)由 `is` 和 `switch` 共享，
支持布尔值、整数、元组、名义枚举和嵌套可选值。判别位匹配后再投影，子模式失败时尝试下一个模式。
同一分支的替代模式分别校验绑定，在各自的成功路径建立借用，再按名称将值传给公共分支的块参数。
`else` 总在显式模式之后执行，提前退出不参与结果合流。标量匹配未命中且没有默认分支时触发陷阱。
[可选值和枚举穷尽检查](../../src/compiler/dialect/jiang/sema/coverage.jiang)保留同一行内各字段的组合约束。
`.some(1)` 与 `.some(2)` 可以共存，二者和 `.none` 仍未覆盖其他整数。
与 0.6.1 对照，新入口拒绝两处未穷尽匹配和一处通过替代绑定借用后清空原值的程序，
并接受模式里的负整数字面量。

[布尔条件 guard](../../test/rebuild/run/direct_ir_ops_guard.jiang)在语法层保留条件和失败区域。
失败块须显式以 `return`、`break` 或 `continue` 结束。成功路径将模式绑定带入后续语句。`throw` 待接入。
初始化和借用检查先于向 `core.mem` 的转换。当前支持按值结构体和元组的字段读写。显式构造器支持默认参数与逐字段初始化。

直接引用支持 `T&`、`T&!`、`$.ref()`、`$.mut_ref()`、`$.get()` 和 `$.set()`。取址时为局部值保留存储。
[生命周期布局](../../src/compiler/dialect/jiang/sema/shapes.jiang)在类型完成时组合子项。结构体和带载荷的枚举
共用 `@region` 的公开位置、覆盖关系与泛型替换。覆盖允许传递和成环。枚举按候选声明顺序保留物理位置，
各候选的 `@life` 可以重新排列位置或共享来源。无借用字段不占位置。对含两个位置的记录和一个引用，
`@life((a, b), c)` 分别指定三个来源，`@life(a, c)` 将记录的两个位置都绑定到 `a`。
[泛型区域](../../test/rebuild/run/direct_ir_enum_life_default.jiang)按实际类型展开宽度。
`@region(anchor, value: T = anchor)` 允许位置绑定省略末尾的 `value`，由 `anchor` 填充各位置。
具名绑定仍要求完整。空位置用 `()` 显式保序。字段来源的交集表达式尚未完整接入。

与 0.6.1 有两处差异。可选值的空候选不携带借用，故允许通过
[`input.b`](../../test/rebuild/run/direct_ir_enum_life_named.jiang)选择内层枚举公开位置，
声明 [`b: a`](../../test/rebuild/fail/direct_ir_enum_life_dependent.jiang) 时仍检查来自 `a` 的借用。
数组变量作为切片载荷实参时沿用显式切片借用规则，在最后一次读取前
[改写原数组](../../test/rebuild/fail/direct_ir_enum_life_slice_write.jiang)会报告 `mutable_borrow_conflict`。
[签名契约](../../src/compiler/dialect/jiang/sema/life.jiang)把公开位置转换成物理借用位置之间的边。
省略 `@life` 且返回值携带借用时，按非空输入根计数。一个多 region 的结构体只算一个根。
显式 `@life()` 不推断返回来源。同一契约内的目标位置不能重叠。来源 `(a, b)` 按顺序拼接，
`a & b` 逐位合并等宽来源。例如 [`(a, b) & (c, d)`](../../test/rebuild/run/direct_ir_life_meet.jiang)
只把 `a`、`c` 连接到第一项，第二项中短寿命的借用只限制第二项。
语法方言保留组合结构，语义方言在生成签名时去重并固定来源顺序。
[所有权方言](../../src/compiler/dialect/jiang/ownership/regions.jiang)从签名读取来源，调用方无需查看被调函数体。
[共享引用](../../test/rebuild/run/direct_ir_loan_shared.jiang)能观察到原位置被写入的新值。
当 `@life(return: left)` 指定可变引用来源，返回引用仍在使用期间，
[写左参数的来源](../../test/rebuild/fail/direct_ir_loan_source.jiang)报 `mutable_borrow_conflict`，
[写右参数的来源](../../test/rebuild/run/direct_ir_loan_source.jiang)通过。0.6.1 对这两个用例均放行。

`jiang.syntax.scope` 保留词法块。转换时 `jiang.place` 记录存储的有效范围和声明顺序，借用检查在首次改写前消费。
从存储读取字段时先投影再加载，SSA 聚合值的提取只使用所选字段和它的覆盖来源。
[跨文件写回](../../test/rebuild/fixtures/modules/direct/links.jiang)使用 `@life(b.a: v)`，其中 `a` 是字段的公开 region。
这条边允许写回，调用方不能假定所有控制流路径都执行了覆盖。
若新来源比原来源晚声明，[调用](../../test/rebuild/fail/direct_ir_region_order.jiang)报 `lifetime_constraint_not_satisfied`。
满足声明顺序后，在字段仍活跃时写[原来源](../../test/rebuild/fail/direct_ir_region_write_x.jiang)
或[新来源](../../test/rebuild/fail/direct_ir_region_write_y.jiang)均报 `mutable_borrow_conflict`。
函数体写回未声明来源时，缺省契约报 `implicit_lifetime_contract_requires_attribute`，
显式空契约或仅约束外层地址则报 `writeback_lifetime_source_not_allowed`。

0.6.1 允许上述写新来源的情况，也允许写[经结构体返回的活跃可变引用来源](../../test/rebuild/fail/direct_ir_region_project.jiang)。
[覆盖链](../../test/rebuild/fail/direct_ir_region_linked.jiang)和[环](../../test/rebuild/fail/direct_ir_region_cycle.jiang)
在 0.6.1 的传递函数中报返回来源错误。新入口将覆盖来源一并写入签名，在调用方检查实际冲突。
[具名元组路径](../../test/lang/lifetime/check/tuple_named_lifetime_contract.jiang)按每次类型标注单独解析，
[相同类型的不同标签](../../test/rebuild/run/direct_ir_life_tuple_names.jiang)不会改变类型身份。
引用字段可用 [`@life(r, (y, x))`](../../test/rebuild/run/direct_ir_life_reference.jiang) 绑定外层和内部位置。
同类型引用整体转发会携带内部来源。显式指定 `return.a` 时单独核对内部来源。
0.6.1 放行[交换了两个声明来源却原样返回引用](../../test/rebuild/fail/direct_ir_life_reference.jiang)的实现。
新入口按独立投影检查，报告 `return_lifetime_source_not_allowed`，此项行为差异仍需复核。
[泛型记录的公开位置](../../test/lang/lifetime/check/structural_generic_composition.jiang)按类型形参区分，
相同类型实参可以保留不同的借用来源。显式 `@region(a)` 始终保留一个公开位置，
[`@region(a: T)`](../../test/lang/lifetime/check/generic_region_shape_substitution.jiang)随实参展开。
函数契约和记录字段共用物理位置展开规则。参数化区域的默认来源、字段位置的多来源绑定和任意嵌套
Shape 的结构兼容性仍待完善。

[数组和切片](../../src/compiler/dialect/jiang/sema/arrays.jiang)支持固定长度、局部绑定 `T[_]`、
数组字面量、切片长度和半开区间。合法的字面量下标在借用检查前形成精确投影。
[固定数组字段](../../test/rebuild/run/array_field_region.jiang)按元素形状声明一次区域，映射到各下标的实际借用位置。
[动态下标](../../test/lang/lifetime/fail/fixed_array_runtime_index_lifetime.jiang)保留全部可能来源，
即使变量当前绑定到常量。索引检查上下界，区间检查起止顺序及长度，失败进入 trap。
哨兵、拥有型切片和隐式数组到切片的转换仍待补齐。

[位置与借用转换](../../src/compiler/dialect/jiang/sema/access.jiang)区分切片的按值移动和临时重借用。
独占实参单独生成重借用，调用返回后，签名允许写回的来源可以通过目标字段继续活跃。
[依赖包](../../test/rebuild/fixtures/direct_packages/borrow/lib.jiang)公开 `@life(b.a: v)` 后，
只检查[调用方](../../test/rebuild/fail/direct_ir_slice_package/main.jiang)即可拒绝写入新数组。
[原数组](../../test/rebuild/fail/bound_field_direct.jiang)同样保留到最后使用。
[仅有外部声明的包](../../test/rebuild/fixtures/packages/borrow_contract/lib.jiang)与普通函数共享同一套签名检查。
单独检查 [exercise](../../test/rebuild/fail/bound_field_package/main.jiang) 时，调用后的写入同样触发
`mutable_borrow_conflict`。`unsafe` 限定调用权限，保留所有权检查。

无函数体声明使用空区域。普通原型保留 `core.func.declaration`，可达调用缺少定义时报告
`missing_definition`。普通单条 `extern` 声明按显式 `unsafe` 判断调用权限。
[`extern [C]`](../../test/lang/type/fail/extern_c_requires_unsafe_context.jiang) 和
[`extern` 块](../../test/rebuild/fail/direct_ir_extern_block.jiang)中的函数默认要求不安全上下文。
同一外部符号的声明需满足参数、返回值和生命周期契约一致，各自保留调用权限。
[跨模块调用](../../test/rebuild/run/direct_ir_extern.jiang)只发射一份可达的 LLVM 声明。
[反引号标识符](../../test/rebuild/run/extern_block.jiang)保留原始链接名，Jiang 代码可通过别名引用。
发布签名前，目标端检查保留符号、[堆分配签名](../../test/rebuild/fail/direct_ir_link_runtime.jiang)和按值传递的布局。
当前直接 ABI 接受至多两个机器字，拒绝需要析构或间接传递的值。外部全局变量、可变参数和完整 C ABI 仍待接入。

0.6.1 在带实现的跨包调用和仅有签名的跨文件、跨包调用中都放行了写入新数组的用例。
0.6.1 的 `--check` 也放行了[外部函数签名冲突](../../test/rebuild/fail/direct_ir_extern_conflict.jiang)，
新入口在语义检查阶段即报告 `conflicting_link_symbol`。
负下标、切片下标等于长度和反向区间在旧版运行时未触发 trap。
新入口保留显式检查，并允许从可写数组取得[可写子区间](../../test/rebuild/run/direct_ir_slice_ranges.jiang)，
0.6.1 在这个用例中报 `initializer_type_mismatch`。这些差异仍需结合语言规范复核。

按[一元组规则](../jiang.md#一元组)，[具名一元组](../../test/rebuild/run/direct_ir_tuple_unary.jiang)与元素等价，
0.6.1 会报返回类型和解构类型不匹配。[解构中的元组类型](../../test/rebuild/run/direct_ir_tuple_alias.jiang)
可以直接写 `((Int, Int) row, _)`，0.6.1 接受 `(Pair row, _)`，直接展开时解析失败。

与 0.6.1 对照时，[循环内赋值](../../test/rebuild/fail/direct_ir_loop_uninit.jiang)在旧版通过检查。
新入口保留循环执行零次的路径，读取时报告 `local_maybe_uninitialized`。
循环外的 `continue` 在语义阶段报告 `loop_control_outside_loop`，旧版在生成 JIL 时报错。
跨模块访问[未再导出的通配函数](../../test/rebuild/fail/direct_ir_wildcard_hidden.jiang)时，
新入口保留私有绑定并报告 `private_access`，0.6.1 报告 `unresolved_value`。两者都拒绝访问。
分支外引用局部名字仍报告 `unknown_name`，旧版为 `unresolved_value`。

运行期目标先检查全部函数，再从 `main` 沿公共 IR 的引用请求转换，按声明顺序发射可达定义。
`--dump-core` 和 `--dump-llvm` 默认仍显示所有函数，可用 `--function` 限定单个函数。
[PassManager](../../src/compiler/ir/pass.jiang) 按根操作检查流程衔接，依次运行转换目标与自定义回调。
[跨包测试](../../test/compiler/ir/framework/run/passes.jiang)在几何到向量、向量到标量的转换之间插入向量包的检查。
目前由宿主显式注册操作和组装流程，尚未接入包依赖自动加载。

```sh
BOOTSTRAP_RELEASE_VERSION=0.7.0-bootstrap bash script/build_rebuild.sh
python3 script/scan_rebuild_syntax.py
BOOTSTRAP_RELEASE_VERSION=0.7.0-bootstrap bash script/test_direct_ir.sh
build/rebuild-0.7/dev/bin/jiangc --dump-syntax test/rebuild/run/direct_ir_forward.jiang
```

批量迁移语法时先用 `script/scan_rebuild_syntax.py` 并行导出当前平台的 check、emit 和 run 源文件。
它跳过包清单，逐文件验证，结果写入 `$BUILD_DIR/syntax.log`。传入 `--baseline 上一批目录/syntax.log`
可比较通过集合。原已通过的文件丢失、超时、异常退出和 IR 验证错误都会让命令失败。
当前尚未支持的语法记录为 FAIL。语义、诊断和运行结果由 `script/test.sh` 另行验证。

独立测试在移除旧语法目录和集中查询实现的源码副本上检查依赖，再验证分阶段输出、诊断和运行结果。
`script/test_rebuild.sh` 仍保留完整回归要求。下文为切换前的实现与验证记录，用于恢复功能时对照。

## 旧前端对照记录（2a8aaa99）

[重建入口](../../src/compiler/rebuild.jiang) 复用词法、语法、源码位置和诊断存储。[解析器](../../src/compiler/syntax/parser.jiang)在正常编译时直接生成泛型形参的语法属性，
声明直接携带 `jiang.syntax.parameters` 和列表位置。形参列表、形参及其名字不生成 AST 节点。
行内形参与 `@where(T: Trait, N: const Int)` 共用语法属性和约束检查。声明属性列表暂存约束引用，
等式与限定投影通过 `jiang.syntax` 表示主体、路径和右侧值。名义类型模式只构造匹配条件，
不会创建具体实例。尚不能编码为语法属性的复杂实参仍通过 AST 读取。
方法、构造器和析构器共用 `jiang.syntax.Method`。[签名表](../../src/compiler/rebuild/signatures.jiang)在声明时分离字段组和方法。
顶层函数、Trait 默认实现与扩展按索引复用未绑定的签名，接收者和类型实参在各自作用域内绑定。
签名类型与生命周期投影只读取语法属性。方法体、约束和非字面量默认表达式暂由源码引用定位。
函数和构造器通过 `jiang.syntax.inputs` 共享参数属性。词法绑定和闭包环境直接使用语法属性。
`jiang.sema` 从形参属性判定构造目标和接收者。形参与返回类型的名称路径、后缀、元组、泛型和回调签名
直接携带语法类型。`@life` 从声明上的类型属性读取契约名，名称不参与值类型的身份。
语法属性保留回调的 `unsafe`、`send` 和 `async` 前缀。当前只支持 `unsafe` 的语义转换。
同一声明内的字段名、绑定权限和默认值按源码顺序进入 `jiang.syntax.fields`。字段类型复用签名的语法属性。
`jiang.sema` 从外向内分解存储类型，元组、数组和可选值传递复制要求，裸指针只要求目标的类型身份。
字段的 `@life` 与签名共用元组和回调契约名查询。一元组的契约名在解引用前匹配，指向元素的全部借用位置。
字段与形参共用字面量和负数默认值的语法属性，检查与展开使用声明处的目标类型和源码位置。
`jiang.syntax.variant` 保存枚举成员名、载荷类型和整数判别值。复杂判别表达式保留在声明作用域内按需求值。
`jiang.sema` 消除载荷列表外层的匿名一元组，保留具名元素，载荷和字段共用存储类型检查。
字段和载荷仅从语法属性读取类型。错误联合保留两侧类型，异步回调保留域与上下文名称路径。
这两种类型的完整语义检查仍待补齐。非字面量默认表达式仍引用 AST。
[泛型约束](../../src/compiler/dialect/jiang/sema/requirements.jiang)由 `jiang.sema` 查询和比较。
[Driver](../../src/compiler/rebuild/driver.jiang) 选择转换目标，持有 IR 上下文和可达程序。
Driver 按目标请求签名、指定函数或完整模块。完整模块持续处理函数体与枚举判别式，直到不再产生新请求。
声明索引、函数体、泛型登记表与求值缓存分别创建。语义查询（旧版 `1e91ba84:queries.jiang`）借用这些数据。
声明收集和函数体构造仍集中在查询实现中，尚未完全迁入方言。
[LLVM 转换和校验](../../src/compiler/rebuild/stages.jiang)由方言转储和运行期发射共用。
调用通过签名引用被调函数，函数体拥有各自的 SSA 值。操作按目标逐级转换，
通过验证后由 LLVM 方言发射器生成 LLVM IR，再交给 Clang 链接。用户函数体不经过旧语义分析、
旧借用检查或 JIL。不支持的输入直接诊断。下文涉及 JIL 的实现记录描述对照编译器。

[驱动](../../src/compiler/rebuild/driver.jiang)创建独立的 [syntax.session.Session](../../src/compiler/syntax/session.jiang)。
它持有源码、符号、诊断和语言对象，保留语法回调需要的 IR 上下文。启动时只预登记关键字和内建语言名，
不创建 `CompilerStore`，也不向旧语义模型登记类型。各文件在本次解析期间借用 `Inputs`，
语言对象初始化时的驻留回调只访问符号表。见[会话隔离测试](../../test/compiler/syntax/run/session.jiang)。

对照编译器把自己的资源借给同一解析器，另外提供[只读的包数据](../../src/compiler/lang/provider_data.jiang)
供已加载的语言扩展查询。缓存仍由对照编译器的上下文管理。共享语法模块仍引用旧包索引和常量表的类型。
新入口能解析内建文档、汇编和包配置，尚未接入动态语言包的构建与加载。

### 局部存储消除

所有权与借用检查结束后，[公共存储方言](../../src/compiler/dialect/core/mem/mem.jiang)在 SSA 控制流中检查初始化地址的全部使用。
位置仅用于读取和移出时，每条控制流路径上的移出都必须是该位置的最后一次使用，才能转发初值。互斥分支可以分别移出，循环中重新分配会产生新位置。保留初值生产者及其副作用，保留地址逃逸、投影、写回或析构的位置。
同一区域内的别名可以逐层追踪到读取。若还有移出、写回或其他用途，保留原位置。
[IR 框架](../../src/compiler/ir/body.jiang)负责同类型使用替换和批量删除，先拒绝悬空使用，再原地压缩操作和值表。
压缩后更新函数体身份，重建反向使用链并重新验证。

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
`jiang.sema.comptime` 表示独立的强制求值请求，下降到匿名的 `core.func.initializer` 后执行。
普通函数不必再生成一套编译期专用指令。

当前语义查询（旧版 `1e91ba84:queries.jiang`）处理常量依赖、按需加载被调函数、静态地址与诊断。
[求值 Pass](../../src/compiler/rebuild/evaluate.jiang)内部按基本块执行操作。每次调用有独立的
SSA 值表和续接位置，一次求值共享逻辑地址空间、字段池和步数额度。帧仅记录被调函数体的索引，
查询可能扩容的缓存时重新取得借用。返回到静态常量池的内容必须可以重新物化。
[框架测试](../../test/compiler/ir/framework/run/rebuild.jiang)展示了外部方言降到公共操作后复用求值 Pass 和 LLVM 转换的路径。

#### 常量与显式编译期求值

0.6.1 的 `const` 初始化由 `ComptimeEvaluator.ensure_const_value` 发起，按声明查询并缓存结果。
最外层 `comptime` 块在类型就绪后由 `check_comptime_block_value` 发起。
两者通过 `analysis.evaluate_checked_expression` 请求表达式 JIL，准备实例、借用和析构，
经验证后由 JIL 解释器执行。依赖形参的表达式推迟到实例就绪。具名常量可以供后续类型检查查询，
实例内的求值结果可以重新物化到调用点。

重建入口在需要值的位置构造独立的 `jiang.sema.comptime` 区域，用普通表达式规则生成内部操作。
通过类型、初始化和借用检查后，区域与内部操作一起下降。转换前后都检查入口无参数、正常出口
的返回值类型一致，陷阱出口无需返回值。求值 Pass 按实际控制流请求被调函数体。
显式块嵌入已经执行的求值区域时，
它使用当前帧的局部绑定。单独发起的请求只能捕获外部常量，运行时名字仍保留遮蔽关系。
字面量实参直接按目标类型解码，具名常量读取已求出的值，未绑定的泛型常量保留符号。
例如[局部常量与显式块](../../test/rebuild/run/const_param_evaluate.jiang)在实例确定后才执行。

局部常量和独立编译期块按具体函数或记录的符号、表达式、预期类型和安全上下文复用结果。
同一编译会话内，实例符号确定外层常量的词法绑定。只缓存成功导出的常量，每个使用点重新物化 SSA 值。
[泛型默认参数](../../test/rebuild/run/comptime_cache_env.jiang)按实例分别求值，
[嵌套块](../../test/rebuild/run/comptime_cache_frame.jiang)仍在当前帧逐次执行。

在可直接特化的模板中，局部常量和显式块使用 `jiang.sema.comptime_read` 引用独立区域。
区域出口确定推断类型，`--dump-sema` 按请求编号列出这些区域。标量直接改写为算术常量。
可复制且无析构的[记录、元组和数组](../../test/rebuild/run/comptime_template_product.jiang)按字段展开，
[可选值和带载荷枚举](../../test/rebuild/run/comptime_template_variant.jiang)只展开活动成员，
由成员序号选择载荷布局，独立传递判别值。[无载荷枚举](../../test/rebuild/run/comptime_template_tag.jiang)
将判别值按声明位宽还原为名义类型。每步分别验证属性，最外层的构造操作保留原读取结果的 SSA 身份。
局部常量一经绑定即可作为后续泛型调用的实参。
[链式常量](../../test/rebuild/run/comptime_template_chain.jiang)在实例绑定后依次替换形参、调用和布局查询，
后续区域只读取前序区域已经导出的值。即使结果无使用者，特化时仍执行强制求值。
`--check` 也检查实例中的断言，未实例化的声明只检查区域是否合法。

使用[调用示例](../../test/rebuild/run/comptime_pass_call.jiang)检查各阶段。普通的 `--dump-sema`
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
| 求值请求 | `jiang.sema.comptime` | `core.func.initializer` |
| 已定型的 20 和 22 | `core.arith.constant` | 沿用相同常量 |
| 对 add 的调用 | `jiang.sema.call` | `core.func.call` |
| add 中的加法 | `jiang.sema.add` | `core.arith.addi` |
| 正常返回 | `jiang.sema.return` | `core.func.return` |

求值后 main 只需返回常量 42。当前请求使用独立的 IR Body，通过返回值将计算结果写回调用方。
实际执行到无实现的声明时，在调用点报告 `comptime_call_not_supported`。跳过的分支只检查签名。
无实现的内部声明在各级转储中保留签名和 `#core.func.declaration` 标记，函数区域为空。
生成可执行程序时，[运行期可达性分析](../../src/compiler/rebuild/reachability.jiang)先索引已检查的定义头，
从 `main`、外部符号和已物化的静态存储出发。每个可达定义按需降到公共方言，再追踪直接调用和函数取址。
未被调用的源函数仍须通过语义检查。若模板检查结果可以复用，且实例无需重查借用、析构或生命周期契约，
前端先解析替换计划中的依赖，等运行期请求该实例时才构造函数体。完整方言转储仍展开所有请求的实例。
当类型形参只用作 `Contiguous` 的隐式只读接收者，且绑定到元素不含借用的[只读切片](../../test/rebuild/run/specialization_shared_receiver.jiang)时，
读取长度和元素沿用切片来源。其他借用仍独立检查，独占切片和自定义协议实现仍需复核。
特化成功后直接返回独立的函数体，失败时保留原模板。调用方无需预建空函数体。
模板记录形参是否出现在块参数、操作类型与属性中。只参与布局的类型不引入存储，绑定后保留布局结果。
独立求值区域也要检查类型依赖。涉及实际存储、借用或析构变化时，部分实例仍从 AST 重新构造。
运行期只在同一模板内合并直接调用。签名中的类型和调用效果，以及块参数、操作和属性实际引用的替换项，
共同决定能否共享。函数取址保留原实例，调用点位置不变。
编译期求值结束后，运行期接管已求值函数和匿名函数的存储，直接在原函数体上转换，按定义顺序发射。
[共享函数示例](../../test/rebuild/run/comptime_reachable.jiang)的 `twice` 在两个阶段共用，
仅参与求值的 `compute` 及其堆分配和断言不会引入运行期依赖。此筛选不影响全模块检查与方言转储。

后续继续迁移以下职责。

- `jiang.sema` 在声明和显式块上记录必须求值的位置、预期类型和可捕获的绑定。模板保留待求值区域。
  普通表达式可以由优化器折叠。强制求值失败必须在源位置诊断。
- 查询层按声明或表达式、泛型实例、编译期环境和目标布局区分请求，跟踪依赖和循环。
  缺少实例绑定时等待实际请求，已有诊断的失败不再重复执行。
- 反射等依赖宿主的操作通过语言方言请求，按需响应。沿用已有的结果导出规则，
  并扩展可生成的常量、聚合或静态路径。

### 构建与验证

按[开发流程](../develop.md#07-独立入口)构建过渡编译器后，在仓库根目录验证独立入口。

```bash
BOOTSTRAP_RELEASE_VERSION=0.7.0-bootstrap bash script/build_rebuild.sh
bash script/test_rebuild.sh
c=build/rebuild-0.7/dev/bin/jiangc
"$c" --dump-signatures test/rebuild/run/range.jiang
"$c" --function sum --dump-core test/rebuild/run/range.jiang
for stage in syntax sema core llvm; do
  "$c" "--dump-$stage" test/rebuild/run/calls.jiang
done
"$c" --emit-llvm test/rebuild/run/scalars.jiang
"$c" --function api.left.value --dump-core test/rebuild/run/module_calls.jiang
"$c" --function Box.update --dump-sema test/rebuild/run/method_update.jiang
"$c" --function bridge.read --dump-core test/rebuild/run/package_versions
```

`--dump-llvm` 输出方言操作，`--emit-llvm` 输出 LLVM 文本。独立入口目前处理多文件函数、
标量和记录值、字面量、算术、比较、位置实参直接调用和返回。仅做 `--check` 时可检查无入口的库文件。

- `--dump-signatures` 输出已登记的签名属性，仅在计算条件导入时按需构造函数体。`--function 名称` 可限定签名打印、
  `--check` 或方言打印的范围。仍会解析整个文件、收集全部声明。检查调用时只取被调函数的签名。
  发射 LLVM 文本和生成可执行文件时必须检查所有函数。
- 普通路径别名和通配导入先生成 `jiang.syntax.alias`。模块加载器提供作用域和已加载的导入目标，
  [转换](../../src/compiler/dialect/jiang/sema/lowering.jiang)在原位置将语法操作改写为 `jiang.sema.alias_path`。
  重试、内建类型匹配与冲突诊断无需再读语法树。带类型实参的别名和条件选取表达式仍由前端处理。
- `--dump-resolution` 输出本次检查产生的名称查询图。模块别名按路径订阅缺失的名称，
  声明或可见性变化会唤醒相关操作。通配导入订阅模块的导出集。解析成功后，
  `jiang.sema.alias_path` 变为 `jiang.sema.alias_bound`。接收者、发起模块和作用域随查询保存。
  `jiang.sema.member` 找到可见重载组后原位改写为 `jiang.sema.member_set`，保留结果身份和源码位置。
  方法查询记录限定名、本次匹配的特化和外层提供的实现。方言按接收者展开扩展作用域，
  直接导入后只沿公开导入传播。导入变化后可重查同一操作。前端仍同步发起查询并收集实参类型。
  结构体、枚举布局与签名共享声明队列。缺少名称时按模块和拼写等待，缺少布局或泛型原型时按符号等待。
  记录布局只处理存储。方法签名通过 `member_signature` 请求，原型和实例共享方法声明，按接收者符号独立绑定。
  原型在声明阶段检查。泛型实例按原型和方法名查询同名重载，析构、协议实现和相等比较按类型要求查找。
  函数体中依赖已就绪的布局和签名直接完成相同的声明操作，无需重启模块声明队列。
  `jiang.sema.declaration` 完成后变为 `jiang.sema.declared`，保存已解析的布局或函数签名。
  `jiang.sema.implements` 记录具体实现、泛型模式和特化实例。声明可同时等待多个依赖，
  具体实现按接收者和 Trait 唤醒，泛型模式按 Trait 唤醒，再核对约束和模块可见性。
  `Sendable` 按核心 Trait 的符号识别。[结构类型](../../test/rebuild/run/sendable_parts.jiang)分解到组成项，
  名义类型要求声明实现或可见扩展。普通实现验证全部字段和枚举载荷，
  [条件扩展](../../test/rebuild/run/sendable_nested.jiang)使用声明上的泛型约束。
  `unsafe extend` 只免除对应名义类型的字段验证，原有移动、复制和寿命规则仍适用。
  条件导入以 `module_selection` 加入同一队列。优先处理就绪的布局和签名，每次选定一个模块后，
  用 `selected_module` 记录目标，登记新增声明并更新扩展可见范围。队列停滞时直接报告挂起的诊断。
  常量求值和字段布局的递归检查继续由前端驱动。
  `convert_partial` 可以暂留没有规则的原始操作，规则生成的操作必须合法化。进入 Core 和 LLVM 仍用完整转换。
- 文件加载器（旧版 `1e91ba84:modules.jiang`）按导入方所在目录解析文件，按规范路径去重。
  每批先收集静态导入图，再登记新增模块的声明和签名，因此文件导入环可以调用彼此的函数。
  模块名称空间（旧版 `1e91ba84:names.jiang`）使用 IR 符号作用域。限定路径逐段检查可见性，
  支持默认文件名、显式别名、声明别名、公开转导出和通配导入。转导出保留原声明身份，
  通配路径重复引用同一声明时去重，同名不同声明报错。见[模块调用](../../test/rebuild/run/module_calls.jiang)
  和[文件环](../../test/rebuild/run/module_cycle.jiang)。
- [公开接口](../../src/compiler/dialect/jiang/sema/symbols.jiang)从每个包入口沿公开模块边计算可达名字。
  别名按声明身份合并。检查公开字段、枚举载荷和函数签名时，遇到名义类型只检查公开路径与类型实参。
  [依赖包重导出](../../test/rebuild/fail/package_export_alias/main.jiang)也遵循这项规则。
- [条件导入](../../test/rebuild/run/module_conditional.jiang)复用常量求值的控制流、局部存储和函数调用。
  `jiang.sema.module_candidate` 产生 `!jiang.sema.namespace`，记录当前文件里的候选表达式。
  两侧分支均须通过类型检查。编译期求值器返回选中的候选后，加载器才解析对应路径或展开已有模块。
  该操作没有 LLVM 转换规则。新增模块可以继续选择依赖，具名和通配转导出沿用相同的可见性检查。
  [前向依赖](../../test/rebuild/run/module_conditional_forward.jiang)在其他选择完成后重试，
  整轮没有进展则报告缺失的名字。
- `--function` 可以从入口按公开路径选择函数。
  每次重新加载所有可达文件，签名变化会重新检查调用方。尚未接入持久化缓存。
  `main` 必须直接声明在入口文件内。
- 传入目录时，配置读取（旧版 `1e91ba84:manifest.jiang`）遍历内置 `#package` 或
  `#jiang.package` 生成的 AST，读取静态包名、版本、类型、入口及具名依赖。
  包加载器（旧版 `1e91ba84:packages.jiang`）按规范目录登记包，在加载配置时检查依赖环，
  源码使用依赖时才读取其入口。裸名字仅查所属包显式声明的依赖。不同目录里的同名包可以用别名区分，
  多个别名指向同一目录时共享声明及存储。版本字段用于记录和校验，依赖由本地路径指定。
  见[多版本共存测试](../../test/rebuild/run/package_versions/main.jiang)。
- 字符串目录导入要求相对路径和 `.module` 配置。[目录模块](../../test/rebuild/run/package_directory.jiang)
  可以引用宿主包的普通文件。外部文件只能通过入口访问目录模块，不能越过中间包直接导入内部源码。
  同时检查规范化的书写路径与符号链接指向的实际路径。配置和入口不能互相替代。
  尚未支持计算配置字段、读取 `package.info`、加载语言提供器及生成任务。
- 结构体声明（旧版 `1e91ba84:records.jiang`）先登记符号再按值解析字段，拒绝递归布局。
  条件导入可以提供签名和字段所需的类型。每轮先发布已知签名供条件求值，导入后再补齐其余声明。
  [公共聚合方言](../../src/compiler/dialect/core/aggregate/aggregate.jiang)以声明符号和有序字段类型
  标识记录，验证构造实参、字段索引和结果类型。字段名、默认值及可见性由 Jiang 解析。
- [元组](../../test/rebuild/run/tuple_storage.jiang)按元素类型和顺序得到 `!core.aggregate.tuple<元素类型...>`。
  `jiang.sema` 将空元组归入单元类型，单元素括号沿用内部类型。构造元组时按位置传递类型提示。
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
  布局需要的常量复用公共方言求值器，由 `jiang.sema` 检查整数范围。函数签名与布局可能相互依赖，
  每轮发布可用的声明，再重试缺失名字的项。签名查询只执行布局依赖的函数体和常量。
  `$.size()`、`$.align()` 和 `$.max_align()` 使用当前宿主目标布局。
- [整数和布尔哨兵](../../test/rebuild/run/extent_sentinel.jiang)作为第三个类型参数参与数组身份。
  `pack`、下标和遍历只处理逻辑元素，LLVM 发射时为 `[N + 1 x T]` 写入末尾常量。
  [静态枚举载荷](../../test/rebuild/run/extent_payload.jiang)与直接构造的数组使用相同布局。
  [字符哨兵](../../test/rebuild/run/literal_sentinel.jiang)复用同一存储规则。
- [聚合哨兵](../../test/rebuild/run/sentinel_product_relay.jiang)与常量形参共用 `#core.aggregate.product`。
  数组和切片按完整类型及逻辑字段值比较哨兵。叶子必须能用标量位模式表示。
  [求值时](../../test/rebuild/run/sentinel_product_field.jiang)可继续投影末项字段。
  [嵌套数组](../../test/rebuild/run/sentinel_product_nested.jiang)在生成 LLVM 时逐层补上物理末项。
- [带载荷枚举](../../test/rebuild/run/sentinel_variant_global.jiang)和[可选值](../../test/rebuild/run/sentinel_variant_direct.jiang)
  共用 `#core.aggregate.variant`。成员序号选择载荷类型，判别值按声明的整数位宽存储。
  常量只保留活动成员的字段，[静态初值](../../test/rebuild/run/sentinel_variant_aligned.jiang)按目标布局补齐对齐和填充。
- [Char](../../test/rebuild/run/literal_scalar.jiang) 使用 `core.aggregate.tag` 保留名义类型和 UInt32 表示。
  语法层检查转义及 Unicode 标量个数，Jiang 前端约束字节上下文、比较、模式与转换。
  `core.aggregate` 和 `core.mem` 只按底层整数位宽验证标签哨兵。
- `core.aggregate.record` 的可选布局属性只指定字段是否紧凑排列、记录的最低对齐。
  [紧凑记录](../../test/rebuild/run/packed_access.jiang)的逻辑字段序号和借用位置保持不变。
  LLVM 布局计算与发射共用字段顺序，按整体对齐补齐数组步长。高对齐联合载荷的对齐独立于存储字宽。
  [紧凑字段中的静态切片](../../test/rebuild/check/packed_view.jiang)保留完整的指针重定位。
  在 macOS 上直接链接这类 LLVM 文件时需传 `-Wl,-no_fixup_chains`，编译驱动会自动传入。
- [字符串字面量](../../test/rebuild/run/literal_pool.jiang)按解码后的驻留符号共享只读静态字节数组。
  数组布局补一个末尾零，内容中原有的零仍计入长度。切片和裸指针复用该数组的地址。
  [推断长度](../../test/rebuild/run/literal_infer.jiang)和[显式零哨兵](../../test/rebuild/run/literal_terminated.jiang)
  两种按值初始化通过常量池构造独立的数组值。
- [可选值](../../test/rebuild/run/slice_optional.jiang)和[枚举载荷](../../test/rebuild/run/slice_sum.jiang)
  中的只读切片沿用静态数组的投影路径、偏移和长度。求值器只为活动成员转换地址。
  LLVM 全局初值在载荷的指针位置保留符号重定位，动态分配的地址不能随常量导出。
- [借用切片](../../test/rebuild/run/view_values.jiang)用 `!core.mem.slice<元素类型, 写权限[, 哨兵]>` 表示。
  `jiang.ownership` 在数组位置上生成 `borrow_slice`，用 `reborrow_slice` 表示同一视图的重借用。
  直接绑定已有可写切片用 `move_slice` 转移能力。所有权检查通过后，它和重借用共享运行时表示。
  `subslice` 生成普通切片。`suffix` 只接收起点，保留[原末尾的哨兵](../../test/rebuild/run/owned_slice_tail.jiang)。
  [指定终点的截取](../../test/rebuild/fail/owned_slice_cut.jiang)不能凭原序列的哨兵为新末尾作保证。
  `slice_length` 取逻辑长度，`slice_index` 返回元素位置。各操作依次转为
  `core.mem` 和 `llvm` 的同名操作。宿主 LLVM 使用 `{ ptr, i64 }`，编译期求值保存存储单元、偏移和长度。
  编译会话的常量池（旧版 `1e91ba84:constants.jiang`）在导出只读切片时把求值器地址换成静态路径。
  再次构图复用取址、数组借用和截取操作。[元素借用](ownership.md#切片元素中的借用)的来源关系由所有权方言保存。
  对区间按无符号数检查 `起点 ≤ 终点 ≤ 长度`。数组与切片允许在下标等于长度时读取已声明的哨兵。
  写入、安全借用和遍历只涉及逻辑元素。取裸地址可以到达尾后。
- [显式切片转换](../../test/rebuild/run/slice_cast_middle.jiang)在 `unsafe` 中用 `$.as` 添加、更换或移除哨兵。
  `cast_slice` 保留元素类型、借用来源、偏移和长度，允许收窄写权限。调用方保证新哨兵实际存在。
  LLVM 直接复用输入值。常量求值读取原存储，[越界读取](../../test/rebuild/fail/slice_cast_no_tail.jiang)会报错。
  与 0.6.1 相比，重建路径拒绝更换元素类型和提升写权限，避免沿用错误的元素步长或绕过共享借用。
- [裸指针下标](../../test/rebuild/run/literal_offset.jiang)在 `unsafe` 中通过 `core.mem.pointer_index`
  得到元素位置，沿用指针的写权限。LLVM 按元素步长发射 `getelementptr`。编译期求值保留分配根、
  偏移和只读位，从类型读取末尾哨兵，拒绝越界、失效地址和对静态字符串的写入。
  运行时裸指针不携带边界。与旧版的差异见[字面量兼容性](literals.md)。
- [按程序点检查借用](ownership.md)使用 SSA 使用链和控制流计算活跃集合，规则归属 `jiang.ownership`。
- [借用分析](../../src/compiler/dialect/jiang/ownership/loans.jiang)对普通引用和切片共用一张来源图。
  直接调用按签名查找返回来源，普通函数可推断唯一的借用参数，方法优先关联引用接收者。
  多个来源可用 `@life(return: left & right)` 指定。局部存储不能随借用返回给调用方。
  默认接收者契约对单个借用位置保留接收者地址和内部借用。非泛型方法的
  [直接调用](../../test/rebuild/run/receiver_source_relay.jiang)可按需检查接收者方法体。所有返回路径都能追溯到
  接收者内部保存的借用时，结果无需依赖接收者的存储地址。取字段地址、混合来源和无法证明的路径保留原约束。
  [函数指针](../../test/rebuild/fail/receiver_source_indirect.jiang)、动态派发和递归检查中的回边使用声明契约。
- [普通引用](../../test/rebuild/run/loan_call.jiang)使用 `jiang.ownership.shared` 和
  `jiang.ownership.exclusive`，借用和解引用沿用方法接收者的操作。已有独占引用直接绑定到另一个局部名时，
  `move_ref` 转移访问权限。传参可临时重借用。编译期返回的字段引用跟随底层根存储的寿命。
  共享引用允许通过原位置直接更新值，但仍会阻止新的独占借用。经父引用写入需等待子引用的最后一次使用。
- [共享引用位置](../../test/rebuild/run/loan_slot.jiang)和[独占引用位置](../../test/rebuild/run/origin_exclusive.jiang)
  按控制流连接读取点可达的写入版本。`reborrow_slot` 临时使用独占权限，转交绑定用 `move`。
  初始化检查前，沿单次使用的块参数追踪 [if](../../test/rebuild/fail/origin_branch_move.jiang) 和
  [switch](../../test/rebuild/fail/origin_switch_move.jiang) 的结果。若最终转移独占引用或切片，
  在对应分支将源位置的读取改为移动。临时传参结束后仍可继续使用原句柄。
  整值覆盖截断旧来源，循环重新执行定义也结束上一轮的值。来源唯一时可区分不同静态字段，动态下标与切片区间按可能重叠处理。
- [词法作用域](../../test/rebuild/run/capture_scope.jiang)在首次转换前检查。前端记录每个块构图时产生的操作范围
  和所属存储。不可变绑定需要取址时，物化位置跟随原绑定。借用分析沿使用链检查来源是否已离开作用域。
  引用槽的版本活跃性检查是否越过作用域边界，避免[下一轮循环](../../test/rebuild/fail/capture_iteration.jiang)
  继续读取上一轮的局部借用。
- 契约解析（旧版 `1e91ba84:lifetimes.jiang`）在声明上查找[元组位置名](../../test/rebuild/run/product_named.jiang)，
  输出按公开位置绑定的来源。定长数组对外使用元素的生命周期形状，函数体内为各个下标分别跟踪写入。
  泛型数组的下标操作保留源码中的字面量位置。变量下标即使被常量传播也按动态访问处理。
  当未定长度使写入可能保留旧借用，且该借用可能逃逸时，沿调用边取得具体长度并复核。
  [单元素数组](../../test/rebuild/run/direct_ir_array_update_forward.jiang)上的合法写入会覆盖唯一元素，
  [双元素数组](../../test/rebuild/fail/direct_ir_array_update_forward.jiang)仍需考虑旧借用。没有可用的具体长度时保留诊断。
  [多维下标](../../test/rebuild/run/product_grid.jiang)只合并动态维度对应的候选来源。
- [结构体借用契约](../../src/compiler/dialect/jiang/ownership/regions.jiang)将公开 region 解析为借用字段间的关系。
  直接调用根据签名逐位置传播来源，记录的打包、投影和整值移动沿用同一组字段编号。
  [嵌套记录](../../test/rebuild/run/region_nested.jiang)可以按名称重排公开位置。
- [引用与所指对象](ownership.md#引用与所指对象)分别记录地址和内部来源。独占字段传参时临时重借用，
  经共享路径访问时限制为只读。直接调用与间接调用共用[字段写回](ownership.md#经独占引用写回字段)规则。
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
  编译期分配独立于调用帧。原生分配遇到空指针时终止。通过拥有指针递归的记录仍需处理析构和借用布局。
- [拥有型切片](../../test/rebuild/run/owned_slice_transfer.jiang)对应 `!core.mem.owned_slice<元素类型, 写权限[, 哨兵]>`。
  从数组或字符串字面量构造时，`heap_alloc` 接收完整数组并返回地址与逻辑长度。堆上只保存一份元素和可选哨兵。
  借用操作从持有位置读取视图，移动交接清理义务。源方言通过 `cleanup_slice` 在存活分支取回视图，
  按[逆序循环](../../test/rebuild/run/owned_slice_nested.jiang)递归析构各元素，最后释放缓冲区。
  [临时迭代源](../../test/rebuild/run/owned_slice_loop_drop.jiang)由整个循环持有，单次迭代退出不会释放它。
  正常退出和 `break` 共享出口，[提前返回](../../test/rebuild/run/direct_ir_owned_slice_exit.jiang)也只清理一次。
  [动态下标](../../test/rebuild/run/owned_slice_index.jiang)先求值，再从持有位置借出元素。
  [局部哨兵](../../test/rebuild/run/slice_param_owner.jiang)在类型中保留符号，
  实例化后初值数组、拥有者和视图使用同一个求值结果。
  拥有者和视图不能互相冒充，只有全局静态地址才能导出为常量。暂限可移动且不携带借用来源的元素。
  0.6.1 的 `x$.mut_ref()` 对拥有型切片尝试借用句柄，不能直接得到可写元素视图。
  新入口与单对象拥有者保持一致，可写位置可借出 [`T[]&!`](../../test/rebuild/run/owned_slice_mutable.jiang)。
  使用共享视图期间禁止[覆盖所有者](../../test/rebuild/fail/owned_slice_replace.jiang)或[原地写入](../../test/rebuild/fail/owned_slice_read.jiang)，
  [移动拥有者](../../test/rebuild/fail/owned_slice_live.jiang)沿用当前单对象拥有者的保守检查。
- [带标签的默认构造](../../test/rebuild/run/record_order.jiang)按源码顺序求值一次，再按声明顺序组装。
  这与对照编译器按字段顺序求值的行为有差异。写作 `Pair(y = visit(2), x = visit(1))` 时，
  新入口依次调用 `visit(2)`、`visit(1)`。省略的字段按声明顺序在声明模块的名字作用域中求值。
  允许有预期类型时写 `.(...)`。构造和读取由 `jiang.sema.pack/extract` 转为
  `core.aggregate.pack/extract`，再由 `llvm.pack/extract` 发射 `insertvalue`、`extractvalue`。
- [嵌套记录](../../test/rebuild/run/record_values.jiang)可按值传参、返回和合流。
  [局部与全局存储](../../test/rebuild/run/record_storage.jiang)支持整值读写。全局记录需要显式初值。
  检查 `Copyable` 字段约束及常量、全局和临时值的字段移出限制。可失败构造器和完整借用检查尚未接入。
- [无载荷枚举](../../test/rebuild/run/enum_storage.jiang)使用 `!core.aggregate.tag<声明符号, 整数类型>`。
  `jiang.sema.tag/discriminant` 经 `core.aggregate` 降到 `llvm`。各层验证底层整数的宽度与符号性，
  发射时只使用该整数。默认底层类型为 `Int32`，支持显式整数类型、成员简写、相等比较和 `is .case`。
  [泛型类型实参](../../test/rebuild/run/specialization_enum_tag.jiang)保留标签类型。绑定依赖该类型的常量时，按底层整数宽度验证位模式，再构造原标签。
  [模块别名](../../test/rebuild/run/enum_modules.jiang)保留原枚举的身份，判别值在声明模块中求值。
- 查询成员时从最近的显式值或已缓存值开始，按声明顺序填充连续隐式值。显式表达式复用编译期求值器，
  `jiang.sema` 按原值的符号和位宽检查[目标范围](../../test/rebuild/run/enum_limits.jiang)及递增溢出。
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
  `jiang.sema.init` 验证第一个参数是所属记录的位置且结果为单元，构造完成后由 `jiang.ownership.move`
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
  原生调用以指针传递接收者。直接调用检查接收者与其余实参的借用冲突。按值接收者待接入。
- [嵌套字段写入](../../test/rebuild/run/field_update.jiang)要求绑定和路径中每个字段都可写。
  有存储的字段使用 `jiang.place.field → core.mem.field → llvm.field`，最终发射 `getelementptr`。
  纯值字段仍使用 `extract`。两条路径由公共聚合方言验证相同的布局、字段索引及结果类型。
  [复合赋值](../../test/rebuild/run/field_order.jiang)只解析一次左侧位置，`jiang.syntax.update_read` 在右侧求值前读取旧值。
  `jiang.syntax.update` 接收原位置、旧值和右侧结果，验证旧值只用于该位置的这次写回。普通赋值直接使用 `jiang.syntax.assign`。
  取标量字段的裸指针也沿用这条位置链。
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
- 普通运算与复合赋值在操作数定型后共用 [jiang.sema 运算规则](../../src/compiler/dialect/jiang/sema/operators.jiang)。
  前端处理求值顺序和字面量上下文。方言判断类型兼容性，选择整数、浮点、指针或标签操作。
  整数加减乘在特化后再次校验输入与结果类型。判空和重载匹配共享裸指针及可选值规则。
- 普通运算和复合赋值共用整数运算检查（旧版 `1e91ba84:integer.jiang`）。移位量可与左值
  不同宽，检查原始值后才转换。当前新入口对除零、有符号最小值除以或取余于 -1、负位移和
  超出位宽的移位生成显式陷阱。检查位于实际求值路径，短路跳过的操作数不会触发检查。
  这一运行时策略仍待语言层确认。
- [借用型 Trait 对象](../../test/rebuild/run/dynamic_view_dispatch.jiang)保存接收者借用和只读方法表地址。
  泛型模板以 `jiang.sema.method_table` 记录需求。实例化后，同一 Trait、具体类型和实现共用一张表。
  表头保存本次编译内的类型标识，随后是方法适配函数，表尾是析构入口。方法适配函数先核对
  [独立接收者](../../test/lang/constant/fail/global_const_trait_wrong_receiver.jiang)的类型标识，再恢复具体借用。
  `jiang.ownership.retype` 保留读写权限和[内部借用来源](../../test/rebuild/fail/dynamic_view_nested.jiang)，
  经 `core.mem.retype` 下降。编译期和运行时都通过 `call_indirect` 调用目标。
  当前支持显式借用接收者和固定签名，方法重载按名称与参数个数区分。方法泛型待接入。
- [拥有型 Trait 对象](../../test/rebuild/run/dynamic_owner_reuse.jiang)保存擦除类型的堆句柄和同一张方法表的地址。
  从拥有者借用时，来源沿堆投影回到原位置。内部借用合并为一个公开位置，检查冲突时仍区分[各来源的权限](../../test/rebuild/run/dynamic_owner_mixed.jiang)。
  移动和覆盖沿用原有清理标记。析构入口通过表尾的函数恢复具体堆句柄，
  复用[字段析构与释放](../../test/rebuild/run/dynamic_owner_nested.jiang)路径。
- [方法指针](../../test/rebuild/run/dynamic_return_method.jiang)用 `#core.func.contract` 携带 `#jiang.sema.life`。
  `jiang.ownership` 按形参和借用位置追踪返回来源、验证参数间的寿命约束。接收者内部来源合并到擦除借用，
  其余形参保留[字段精度](../../test/rebuild/run/dynamic_return_field.jiang)。契约参与类型匹配，不占 ABI 参数。
- [同步 `RawFn`](../../test/rebuild/run/raw_fn_eval.jiang) 用 `!core.func.pointer` 表示结果、有序形参和调用效果。
  [函数值选择](../../src/compiler/dialect/jiang/sema/overload.jiang)将查询图中的 `jiang.sema.function_ref`
  按有序形参、结果、调用效果和声明契约解析为 `jiang.sema.selected_ref`。试探不登记借用来源，未命中时保留请求。
  实际取值只有一个声明时沿用其类型，在使用点检查不匹配。选中后登记声明契约。
  函数体中的 `jiang.sema.address` 取得函数地址，`call_indirect` 将函数值作为首个操作数。
  两者沿用 `core.func` 与 LLVM 的转换路径。编译期按签名找到同一份函数体，函数地址不能随常量离开求值区域。
  [独占实参](../../test/rebuild/fail/raw_fn_overlap.jiang)和直接调用共用冲突检查。
- [同步闭包](closures.md)由 `jiang.sema` 按显式列表和首次使用顺序分配捕获槽。普通值隐式借用原位置，
  裸指针按值保存。[同步 Fn](../../test/rebuild/run/closure_abi.jiang) 用擦除借用与只读函数表统一调用。
  `Fn(raw)` 将动态函数指针放入环境。适配入口恢复具体环境，原 lambda 保留有类型的隐藏形参。
  [回调契约](../../test/rebuild/run/closure_contract.jiang)在构造入口时统一调整参数位置，具体入口与表中入口共用映射。
  [裸函数适配](../../test/rebuild/fail/bound_field_closure.jiang)按同一签名保护可能写入的来源。
  [堆上的 Fn](../../test/rebuild/run/closure_heap.jiang) 直接拥有环境，借用调用，按函数表清理捕获值并释放存储。
  [FnOnce](../../test/rebuild/run/closure_once.jiang) 调用时消费环境，捕获字段复用局部清理。未调用时沿函数表清理。
  异步和 send 保证尚未接入。
- [具名回调](../../test/rebuild/run/named_callback_apply.jiang)的 `@life(cb.r: cb.b, return: y)` 分别约束回调和外层函数。
  [返回函数值](../../test/rebuild/run/named_callback_returned.jiang)使用 `return.r` 选择回调结果。
  声明名解析为参数与借用位置，普通函数指针保留首参数的[内部区域](../../test/rebuild/run/named_callback_field.jiang)。
  契约与方法指针共用同一表示。传递函数值时检查契约，声明重载时忽略契约。
  裸 `RawFn` 的默认返回契约为空，推导的函数指针保留原契约。
- 声明了[独占参数内部区域约束](ownership.md#形参之间的寿命约束)时，调用方按签名保留新旧借用。
  函数体逐个检查正常出口，拒绝未声明的参数来源。
  LLVM 仍只传函数地址和原有实参。
- [内联函数](../../test/rebuild/run/inline_callback.jiang)的 `@inline` 与 `@inline(always)` 在定义上保留
  `#core.func.alwaysinline`，发射 LLVM 时写为 `alwaysinline`。取址、调用和函数指针类型只携带原签名。
- [不安全回调](../../test/rebuild/run/fn_effect_eval.jiang)的签名和指针类型都带有 `#core.func.unsafe`。
  效果参与重载选择和取址验证，不占用 ABI 参数。直接和间接调用都检查当前上下文，
  [匿名函数](../../test/rebuild/fail/fn_effect_scope.jiang)的调用效果由预期类型决定。
- [外部声明](../../test/rebuild/run/extern_shared.jiang)用空区域表示。签名分别记录源码符号和链接符号，
  `jiang.sema.func` 经 `core.func.func` 下降到 `llvm.func`。取址只保留类型和调用效果，
  [跨模块声明](../../test/rebuild/run/extern_modules.jiang)可共享同一链接符号，签名冲突会报错。
  当前支持直接传参和返回，超过两个机器字的聚合仍需间接 ABI。编译期只在实际执行到
  [外部调用](../../test/lang/constant/fail/global_const_indirect_external.jiang)时拒绝求值。
- [非捕获 lambda](../../test/rebuild/run/lambda_eval.jiang) 从目标 `RawFn` 取得签名，生成独立的
  `jiang.sema.func`。函数体沿用普通函数的初始化、借用和析构检查。外层局部名只用于识别非法捕获。
  默认实参重复取址时复用函数体，[不同泛型实例](../../test/rebuild/run/lambda_template.jiang)分别生成。
- `Void` 和 `()` 在方言中使用 `core.func.unit` 类型。LLVM 发射时略去零大小实参及结果，
  保留具有副作用的调用。`Void main()` 执行后宿主入口返回 0。
- 带值的 `if/else`、`&&` 和 `||` 使用 `core.cf` 分支，操作数按源码顺序求值。
  短路时只进入所选分支。嵌套分支从实际出口传值，LLVM 发射器按前驱将块参数写成 `phi`。
- [模式匹配](../../src/compiler/dialect/jiang/sema/control.jiang)复用 `core.cf` 分支。被匹配值只求一次，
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
  相等比较（旧版 `1e91ba84:equality.jiang`）沿只读位置访问记录、元组、定长数组和可选值。
  两个可选值先比较判别位，再逐层比较活动载荷。`T?` 与 `T` 比较时，有值分支可调用 `T` 的 `equal`。
  已有位置保留所有权，独立临时值在比较后逆序清理。
  若共享借用只用于[内建标量比较](../../test/rebuild/run/specialization_scalar_equal.jiang)，实例可复用模板证明。
  `jiang.sema.equal` 保留分派方式和原始运算符，绑定为浮点时用[有序不等](../../test/rebuild/run/specialization_ordered_float.jiang)实现 `!=`。
  两个相邻的借用只供本次标量比较使用时，在原位置改写为读取和比较，保留结果身份。共享操作数仍走普通展开。
  左侧借用覆盖[右侧求值](../../test/rebuild/fail/specialization_scalar_equal_borrow.jiang)，用户方法和结构比较仍按实际类型展开检查。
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
- [延迟清理](../../test/rebuild/run/defer_order.jiang)按登记时的可见名字和 unsafe 权限解析，在退出时读取值。
  先求出返回值，再逆序执行本次退出涉及的 defer，最后运行自动析构。循环跳转与嵌套 comptime 各自限定清理范围。
- [内建连续存储](../../test/rebuild/run/contiguous_array.jiang)按类型结构提供核心 `Contiguous.Element`。
  裸切片允许作为函数类型实参，按值存储仍须有确定布局。取址沿用原存储，长度不含哨兵。
  [模板选中的协议](../../test/rebuild/run/contiguous_dispatch.jiang)在实例化时优先于同名普通扩展。
  [定长数组](../../test/rebuild/run/specialization_contiguous_array.jiang)的协议调用通过借用检查后展开为逻辑长度和首地址。
  [显式调用与循环](../../test/rebuild/run/specialization_contiguous_dispatch.jiang)按接收者合并依赖。
  只有循环需要检查优先级更高的 `Sequence` 实现。元素类型相同且游标可移动、不携带借用、无需析构时，
  实例绑定用 `make_iterator` 和 `next` 替换索引遍历，复用[循环体及其出口](../../test/rebuild/run/specialization_contiguous_control.jiang)。
  其他协议切换仍需重查。
  [内建遍历](../../test/rebuild/run/specialization_contiguous_indexed.jiang)沿用模板的循环控制流。
  在初始化和借用检查前，循环生成的裸指针索引改为数组位置或切片索引。显式指针访问和用户协议调用保持原语义。
  [入口借用](../../test/rebuild/run/specialization_signature_view.jiang)、[借用切片](../../test/rebuild/run/specialization_contiguous_slice.jiang)和回调共用签名检查。
  布局请求在绑定后逐项验证，查询[裸切片自身的布局](../../test/rebuild/fail/specialization_callback_layout.jiang)时在查询处报错。
  显式句柄和推导出的裸切片仅在模板不读取整个形参值时共用视图。按值传入的切片可通过仅取址的参数槽提供协议接收者。
  重借用允许收窄权限，
  保留哨兵与[来源](../../test/rebuild/fail/specialization_contiguous_conflict.jiang)。
  [元素类型](../../test/rebuild/run/specialization_contiguous_element.jiang)由实参绑定。
  [拥有型切片](../../test/rebuild/run/specialization_contiguous_owner.jiang)可以在参数槽和局部槽间移动，也可以通过直接调用和返回值转交。
  [回调和记录字段](../../test/rebuild/run/specialization_contiguous_callback.jiang)先绑定拥有者，再确定记录布局。
  间接调用按函数指针的实际签名核对参数和结果，包含闭包环境。字段仅沿本函数管理的槽追溯。
  每个拥有值只转交一次，按绑定后的签名核对生命周期。沿用模板的存活标记和释放分支，在释放前补齐元素析构。
- [协议遍历](../../test/rebuild/run/iteration_generic.jiang)从核心 Trait 选择实现，沿用普通方法调用和关联类型绑定。
  `Sequence` 的入口调用一次 `make_iterator`，循环头每轮调用一次 `next`，沿成功边解包同一个可选结果。
  [游标和临时源](../../test/rebuild/run/iteration_temporary.jiang)由整个循环持有，每次跳转先清理本轮的元素。
  [连续存储](../../test/rebuild/run/iteration_continuous.jiang)在循环前取得基址和长度，复用索引循环。
  标准库 [SliceIterator](../../src/std/collection/iterator.jiang) 的元素位置按实参展开，空载荷没有借用来源。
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
  裸指针自身不占用所指元素的借用槽。字段指向可能含借用的类型时必须声明存储策略。
  普通裸指针读写和分配在定义处拒绝[已知含借用的元素](../../test/rebuild/fail/specialization_raw_record_known.jiang)。
  仅由形参决定的借用随调用关系检查，检查过程保留原操作的位置。
  [泛型复合值取址](../../test/rebuild/run/specialization_raw_address.jiang)按操作复核存储类型。数组取址保留投影前的[数组约束](../../test/rebuild/fail/specialization_raw_array_borrow.jiang)。
  元素类型绑定后，整数组取址与[缓冲区分配](../../test/rebuild/fail/specialization_raw_buffer_borrow.jiang)直接在模板操作处报告借用冲突，保留定义中的检查顺序。
  [显式取首元素地址](../../test/rebuild/run/specialization_raw_first.jiang)只检查该位置，[按值读取](../../test/rebuild/fail/specialization_raw_first_read.jiang)还需验证复制能力和借用来源。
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
  尚未接入编译期反射。
- [断言](../../test/rebuild/run/assertion_order.jiang)读取核心库的 `assert` 声明，实参按源码顺序求值。
  失败边的 `trap` 保留调用位置和可选的零结尾字节视图。编译期报告 `comptime_assertion_failed`，
  原生程序只在失败时向标准错误输出位置和消息，再执行 `llvm.trap`。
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
- [外部全局变量](../../test/rebuild/run/foreign_global_paths.jiang)用带链接符号的 `core.mem.binding` 和空区域表示。
  同一链接名的声明共享存储和[借用来源](../../test/rebuild/fail/foreign_global_write_alias.jiang)，类型和写权限必须一致。
  Jiang 侧只读的变量仍可由宿主更新。静态引用可以保存[外部字段地址](../../test/rebuild/run/foreign_global_record.jiang)，
  编译期不能读写宿主内容。用 `--link-arg` 将提供定义的目标文件传给链接驱动。
- 非 `const` 的内部文件级标量在编译期计算初值，省略初值时使用零值。全局定义和取址操作共享
  `core.mem.binding`，记录符号、地址类型和写权限。初始化区域只返回物化后的值。
  文件级常量按需建立只读存储。普通全局共享引用的初值可以保存全局符号与字段、数组下标路径，
  由 LLVM 常量表达式计算地址。编译期不能读取或修改普通全局的内容，未选中的分支不触发访问。
  静态存储的生命周期和编译期地址边界见[静态引用](ownership.md#静态引用)。
  见[静态初值和写入](../../test/rebuild/run/static_init.jiang)及[前向引用](../../test/rebuild/run/static_forward.jiang)。
  多个源文件合并发射为同一 LLVM 模块，内部定义使用唯一符号。尚未支持分包链接。
- 宿主入口把整数结果转成 32 位退出码，较窄的结果按符号性扩展，较宽的结果截断。

## 模块与分析

### 模块边界

[`src/compiler/ir/`](../../src/compiler/ir/package.jiang) 声明为 `.module`，随编译器一起构建。
[公开入口](../../src/compiler/ir/ir.jiang) 显式列出方言可用的类型和函数。
宿主内的普通源码可以按目录导入。外部代码不能直接导入入口文件或实现文件。
模块内部可以共享辅助函数，新增辅助函数不会自动扩大公开接口。

### 方言命名空间

操作名的最后一段是操作，其余部分是方言的完整名称。例如 `core.arith.addi` 属于
`core.arith`。类型和属性沿用同一限定名，例如 `!jiang.place.ref<T>` 和 `#jiang.sema.life`。
`builtin` 用于框架基础构造，`core.*` 用于语言无关的公共方言，`jiang.*` 用于 Jiang 语义。
命名空间只组织名称和导入路径，身份仍由包和完整方言名共同确定，无需额外的命名空间对象。
IR 框架不依赖任何预置方言。

每个方言均为独立的 `.module`。`core.arith`、`core.aggregate`、`core.cf`、`jiang.sema`、`jiang.place` 和
`jiang.ownership` 都依赖 `ir`。`jiang.sema` 通过 `core.cf`、`core.func`、`core.aggregate` 和 `jiang.place`
验证控制流和构造调用。`core.aggregate` 与 `jiang.sema` 均依赖 `core.arith` 提供的整数类型。
`jiang.place`、`jiang.ownership` 和 `core.mem` 依赖 `core.aggregate`。
`jiang.ownership` 通过 `jiang.sema` 识别类型形参和常量读取。模板检查为类型形参保留一个抽象借用位置，
实例绑定后按实参展开或消去该位置。[泛型区域](../../test/rebuild/run/receiver_source_projection.jiang)
`@region(v: T)` 按实参的公开位置逐项映射，空区间仍保留在声明顺序中。固定区域可以填充整组位置。
[具名引用返回](../../test/rebuild/run/receiver_source_scope.jiang)中，`return` 约束地址，
`return.inner` 约束所指对象的借用，复制对象后仍逐项检查来源。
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
  类型、符号或已驻留的属性。[符号驻留](../../test/compiler/ir/framework/run/symbol_table.jiang)按直接作用域和名称分配身份。
  [作用域索引](../../test/compiler/ir/framework/run/symbol_scopes.jiang)由 `AnalysisManager` 管理。
  声明发布时更新当前块，查名只读已发布的索引。重名、可见性和重载顺序以当前 IR 为准。
  [生成符号](../../test/compiler/ir/framework/run/derived_symbols.jiang)通过 `derived_symbol` 在独立表中驻留，
  泛型实例、静态字节、嵌套区域和内部字符标签不会遮蔽同名声明。两表共享会话编号，
  [跨域符号登记](../../test/compiler/ir/framework/run/symbol_concurrency.jiang)只需借用 `SymbolInterner&`。
  每张表用各自的互斥锁保护查重、插入和读取，跨表编号使用原子计数器。名称字节由表独占且永不替换，
  已返回的名称切片在表扩容后仍有效。
  [跨域类型与属性驻留](../../test/compiler/ir/framework/run/interner_concurrency.jiang)通过 `Interner&` 访问，
  两张表的写入各自加锁，按句柄读已发布的名字和参数无需加锁。`Context&` 可跨域共享，
  移交方言与操作记录以及回退操作仍需独占访问。
  类型、属性和操作签名各自按结构哈希筛选候选项，完整比较后复用编号。撤销操作时按登记的逆序恢复索引，
  已发布的类型和属性仍可复用。见[驻留与回滚测试](../../test/compiler/ir/framework/run/core.jiang)。
- **方言约束**。同一操作可以登记不同的具体输入输出类型，保留原定义的效果和验证入口。
  通用结构检查通过后，回调读取签名及属性并返回方言诊断编号。
  [流方言示例](../../test/compiler/ir/framework/stream.jiang) 通过类型参数标识时钟，
  自行验证延迟步数。框架只验证图的结构和边。
- **转换**。转换目标按具体操作签名索引规则。每次转换只为当前函数及其规则展开涉及的签名规划路径，
  追加规则或临时放行操作后重新规划。`ConversionTarget.replace` 在操作签名、效果和区域结构一致时保留属性、SSA 身份、
  嵌套区域和后继边，转换前逐步验证每个目标能接受现有属性。一对多展开支持无属性、单结果、
  无嵌套区域的纯操作。规则选择失败时调用方
  可取得从源操作到失败点的操作名序列。副作用操作可以保留为输入值的定义。

### 生命周期契约与借用范围

[可选引用](../../test/rebuild/run/optional_reference_region.jiang)的标签不增加借用位置。
`return` 约束地址，`return.v` 单独约束载荷的具名位置。重复指定同一路径仍会报错。

[裸指针字段](../../test/lang/lifetime/check/raw_pointer_logical_storage.jiang)的空 `@life()` 表示只保存地址。
非空绑定通过 `jiang.ownership.storage` 标记元素的逻辑存储，按元素展开借用位置。
写入字段时通过指针视图传递元素来源，保留原指针的写权限限制。

生命周期涉及函数接口和函数体两个层面。以返回某个参数的字段引用为例，调用方通过签名就能
知道引用可能来自哪个参数，函数体检查还需要证明每条返回路径都满足该约定。

- **接口契约**由语言方言解释。Jiang 的 `@region`、`@life` 和签名默认规则描述参数、字段与
  返回值的来源关系。宿主按声明准备契约，`jiang.sema` 方言用结构化属性表示查询结果。
  其他语言可用自己的语法提供等价事实。
- **借用来源与权限**由 `jiang.place` 和 `jiang.ownership` 表达。`jiang.ownership.borrow` 接收一个位置，
  返回 `!jiang.ownership.shared<T>` 或 `!jiang.ownership.exclusive<T>`。输入可沿投影追溯到根存储。
  重借用还需保留父借用关系，跨调用时依据签名传播。扩展提供的借用结束点也必须经过验证。
- **有效范围**由[借用检查](../compiler/borrow-check.md)结合控制流、后续使用和逃逸关系计算。最后一次使用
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

0.7 以[已检查的参数化 IR](ir-framework.md#已检查的中层-ir) 表达泛型函数体。
`generics.Declaration` 记录声明范围和已登记的形参。`jiang.syntax.type_param` 与 `jiang.syntax.const_param` 保留行内写法。
合并前置常量约束后先登记类型、再登记常量，按源码顺序保存符号。重试直接读取已登记的符号，
不重新扫描形参列表。行内 Trait 约束由 `jiang.syntax.bounds` 按顺序保存路径、正负和源码位置。
行内关联项的名称和位置保存在 `jiang.syntax.arguments` 中。先合并所有 Trait，再按各自的作用域查找关联项。
独立的字面量直接保存在实参属性中，数字保留原文，字符和普通字符串保存解码内容。
字面量转换（旧版 `1e91ba84:literals.jiang`）按关联常量的目标类型检查取值范围。
其余关联项右值、常量类型和独立的 `where` 子句仍由前端解析。
`generics.Checked`（旧版 `1e91ba84:generics.jiang`） 保存已检查的定义及借用、字段和名义布局等检查结果。
其中 `definition` 字段的类型是 [`sema.specialization.Definition`](../../src/compiler/dialect/jiang/sema/specialization.jiang)。
通过 `checked.definition.body` 取得特化前的 `ir.Body`。每个实例在副本上进行替换。
[`core.generic.Elaboration`](../../src/compiler/dialect/core/generic/elaboration.jiang) 按实例保存绑定和待答复的请求。
[自定义方言](../../test/compiler/ir/framework/run/generic.jiang)与 [Jiang](../../test/compiler/ir/framework/run/specialization.jiang) 共用布局绑定和答复校验。
带键的答复替换本区域内对应的属性，局部答复只推进当前操作。目标平台提供具体布局。
[Jiang 实例化调度](../../src/compiler/rebuild/elaboration.jiang)复核捕获，按操作顺序处理布局与外部请求，
在独立求值返回后绑定依赖的存储。解析请求可递归登记定义，调度过程通过索引[重新取得定义](../../test/compiler/ir/framework/run/elaboration.jiang)。
签名绑定从原型读取输入、结果和 unsafe 效果，沿用参数名与默认值标记。类型不变时复用契约，
直接形参替换后按实际位置重算隐式来源。`jiang.ownership` 绑定 `T&` 和 `T&!`，保留切片哨兵并禁止提升已有借用权限。
依赖布局和需重投影的显式契约仍回读声明。
前端仍提供调用、闭包和独立求值的解析。闭包环境仍保存部分 AST 标识，某些特化失败时前端仍会重建函数体。
[前端查询](../../src/compiler/dialect/jiang/sema/members.jiang)属于 `jiang.sema`。
[`core.generic`](../../src/compiler/dialect/core/generic/generic.jiang)按声明符号区分类型形参，
记录模板对类型和属性的依赖，区分仅用于布局查询的形参与实际参与计算的形参。
Jiang 的函数、调用、常量读取和 Trait 选择目前仍使用 `jiang.sema`，尚未完成分离。
发布函数体前，检查成员查询、重载候选、声明任务等操作是否留在查询图内。声明和调用目标用符号引用，
计算结果用 SSA 值，未替换的类型参数保持其声明身份。两个调用点可以引用同一函数，
同时携带不同的类型或常量实参。

1. 请求签名或悬停信息时，按需解析声明及约束。已能确定返回类型时无需实例化函数体。
2. 请求函数体时，把涉及存储和所有权的操作展开到可检查的控制流，在声明约束下完成
   [借用检查](ownership.md)。泛型体只记录逻辑字段，具体布局留到实例使用点。
3. 调用点以声明、实参和选中的实现请求实例。特化计划解析具体类型、常量和被调函数，
   补齐依赖实例的检查、析构与布局。可复用模板在求值或运行期可达时按需物化。
   编译期执行和运行期发射都要满足相同的所有权义务。

[语义方言的模板转换](../../src/compiler/dialect/jiang/sema/specialization.jiang)记录调用和查询的操作编号。
函数体和编译期区域使用同一实例化流程。方言按操作顺序直接解析已绑定常量，
遇到调用、布局和编译期求值时等待宿主答复。依赖未就绪时保留当前请求，不发布部分改写的函数体。
各区域共享当前实例的类型和常量绑定，分别收集调用、布局与求值答案。
[嵌套区域](../../test/rebuild/run/specialization_region_inputs.jiang)只复制克隆所需的绑定，包括前序求值确定的数组布局。
运行期计划[裁剪](../../test/compiler/ir/framework/run/generic.jiang)仅用于查询或求值的类型，保留函数身份和本区域的查询答案。
在模板副本上按结果类型将查询改写为 `core.arith.constant` 或 `core.arith.fconstant`，保留操作位置和 SSA 使用链。
[浮点实参](../../test/rebuild/run/specialization_float.jiang)与普通常量共用位模式编码，转发时不再舍入。
[缺少查询结果](../../test/compiler/ir/framework/run/specialization.jiang)时不发布副本。
[混合实例用例](../../test/rebuild/run/specialization_cleanup_order.jiang)覆盖嵌套调用、类型与常量参数和重复使用。
方言按实例实参判断值表示能否直接替换。标量和仅含数值的记录、元组、数组、可选值与枚举可复用模板。
数组常量绑定后，嵌套的依赖数组类型替换为已经匹配的具体布局。下标检查留在模板中，
[逻辑长度和哨兵](../../test/rebuild/run/const_shape_bounds.jiang)由实例决定。
含静态切片的常量保留地址构造路径。

[所有权方言](../../src/compiler/dialect/jiang/ownership/ownership.jiang)判断原操作和检查结果能否复用。
[共享引用和含借用的聚合值](../../test/rebuild/run/specialization_loans.jiang)可以沿用模板的位置和移动操作。
绑定后按具体签名和原作用域复核每个来源，区分[字段逃逸](../../test/rebuild/fail/specialization_escape.jiang)
和[缺省契约](../../test/rebuild/fail/specialization_missing.jiang)。同一调用点只推导一次。
对需要析构的实参，按形参缓存[整值转移证明](../../test/rebuild/run/specialization_cleanup.jiang)。
从入口沿未移出该值的路径检查能否到达出口，另查临时值的唯一使用者。全部转移时复用模板，
[被调函数](../../test/rebuild/run/where_negative_owner.jiang)可以接手清理。
[独占引用与切片](../../test/rebuild/run/specialization_exclusive.jiang)共用转移分析，允许部分路径未移出。
模板中的隐式传递以带 `#jiang.ownership.implicit` 的移动检查，保留未声明可复制的形参只能消费一次的约束。
绑定独占类型后，按值调用与返回通过 `reborrow_slot` 读取。显式移动和转交新局部变量仍消费原位置。
具体操作消去标记，再按签名复核[借用冲突](../../test/rebuild/fail/specialization_exclusive.jiang)。
[条件移动](../../test/rebuild/run/specialization_exits.jiang)按模板中的存储位置与词法作用域出口记录清理责任。
具体析构和待绑定的清理点按同一顺序登记，退出时逆序执行。实例在对应操作前分裂块，保留 SSA 使用链。
确定存活时直接清理，分支合流后状态不唯一时才插入标志和条件分支。
实例沿用具体析构计划并重新验证控制流、初始化与借用。
[整值覆盖](../../test/rebuild/run/specialization_write.jiang)按块入口的持有状态决定是否清理第一次写入前的旧值。
一旦发生移动或写入，后续清理只取决于最近的操作。移出前清零标志，写回后恢复。
[记录参数](../../test/rebuild/run/specialization_fields.jiang)按实例键绑定签名和内层字段用到的记录符号。
[局部记录](../../test/rebuild/run/specialization_local_record.jiang)与签名共享依赖顺序，先绑定内层实参，再处理外层布局。
[数组与普通裸指针字段](../../test/rebuild/run/specialization_field_layout.jiang)沿元素追踪名义类型，数组长度与哨兵由存储绑定验证。
仅在函数体内引用的实例保留首次使用位置，缺少布局时通过声明宿主检查[实例约束](../../test/rebuild/fail/specialization_local_record.jiang)。
普通函数和编译期区域从模板的调用点收集[返回记录](../../test/rebuild/run/specialization_record_result.jiang)。
直接转交的临时值由所有权方言验证唯一使用者和交付路径。写入存储时还需跟踪字段，返回引用仍须验证[来源契约](../../test/rebuild/fail/specialization_record_result.jiang)。
[堆上记录](../../test/rebuild/run/specialization_box_cleanup.jiang)的拥有者句柄独立于所指对象的字段。
模板保留记录自身的 `deinit` 调用。字段清理依赖实参时，`jiang.sema.destroy` 与释放操作共用存活分支。
实例化后在借用检查前展开字段析构，整个句柄已移出时跳过该分支。
[字段覆盖](../../test/rebuild/run/specialization_heap_fields.jiang)在写入前清理旧值。构造器首参初始化临时位置，
其他实参按值转移。[混合字段](../../test/rebuild/run/specialization_mixed_fields.jiang)共用一个析构位置。
定义阶段在检查副本中展开已知字段，保留[固定字段析构的借用检查](../../test/rebuild/fail/specialization_mixed_fields_conflict.jiang)。
实例阶段从同一位置按声明逆序展开全部字段，避免重复析构。

[借用切片](../../test/rebuild/run/specialization_sentinel.jiang)与[拥有型切片](../../test/rebuild/run/specialization_storage.jiang)按常量声明和元素类型绑定哨兵。
`core.generic` 记录引用符号或属性的类型，先登记内部类型。仅用于解析调用的实参参与查询，运行期可裁剪。
`jiang.sema` 合并模板与求值区域的存储依赖，验证拥有者和初值数组使用同一哨兵，保留[借用来源](../../test/rebuild/fail/specialization_sentinel.jiang)。
[局部常量](../../test/rebuild/run/specialization_local_layout.jiang)按声明符号关联求值点，直接转发沿用原符号。
模板按最后一个依赖就绪的时机对存储类型和构造点分组。后续求值区域继承已绑定的类型，独立解析调用和布局。
[依赖数组](../../test/rebuild/run/specialization_extent.jiang)绑定后检查实际存储大小，按[构造点](../../test/rebuild/fail/specialization_extent.jiang)核对逻辑元素数。
模板用 `jiang.sema.check_index` 区分读取、元素访问和裸地址。通过所有权检查后，
[常量下标](../../test/rebuild/run/specialization_bounds.jiang)在逻辑范围内时直接投影字段。
允许的尾后地址和哨兵读取保留下标投影，动态下标及[越界写入](../../test/rebuild/fail/specialization_bounds.jiang)保留检查。
元素需要按长度展开借用位置或清理时仍按实例重建。
[字段路径](../../src/compiler/dialect/jiang/ownership/fields.jiang)归并同一根位置下的重复投影。
清理分支重新取得字段地址，未被读取的字段也按声明逆序清理。
[混合字段](../../test/rebuild/run/specialization_cleanup_order.jiang)按父路径传播整值移动与覆盖。
覆盖点关联右值求值结束的块和实际写入操作，保留中间的条件析构。实例替换外层析构签名。
不可移动值或模板无法确定清理顺序时仍可能从 AST 重建。
仅用于布局的类型实参不引入上述值传递义务。

0.7 重建入口已支持独立泛型函数（旧版 `1e91ba84:generics.jiang`）的显式类型与常量实参、
从值实参和返回上下文推导、内建移动与复制约束。形参符号隶属于声明。
[参数绑定](../../src/compiler/dialect/core/generic/application.jiang)使用 `#core.generic.declaration` 记录定义身份和形参。
类型形参引用声明下的符号，值形参携带类型和符号。`#core.generic.arguments` 按声明顺序记录类型和带类型的值。
`#core.generic.instance` 将两者与可选的语言属性组合成实例键。替换外层实参和改绑声明都会清除原来的实现选择。
[自定义方言](../../test/compiler/ir/framework/run/generic.jiang)直接复用槽位检查、实例键和替换。
[Jiang](../../src/compiler/dialect/jiang/sema/generics.jiang) 检查方法接收者捕获、常量类型和 Trait 实现，
并在依赖数组具体化时补充布局替换。
跨模块别名、编译期调用和运行期调用共享实例身份。
查询图中的 `jiang.sema.nominal_instance` 将结构体或枚举的实例符号关联到完整实例键。
布局就绪后，原操作补充 `layout` 属性。筛选重载时从内向外替换实参，只查询已发布的布局。
目标实例尚未就绪时保留原类型，避免把新字段与旧实例符号混用。
Trait 需求签名沿用同一替换顺序，允许按需创建实例。参数和返回值中的 `Self` 与关联项一起替换，
共享的嵌套实例只处理一次。
[类型匹配](../../src/compiler/dialect/jiang/sema/inference.jiang)按声明与有序实参递归推导。
扩展和构造器的精确匹配还检查重复捕获、数组长度与哨兵。
[形参绑定](../../src/compiler/dialect/jiang/sema/calls.jiang)在声明时保存形参名称与默认值标记。
绑定跳过隐式接收者或构造目标，按标签选择具名形参，尾随闭包绑定最后一个位置。
重载筛选、类型推断和评分共享候选的绑定结果。实际调用按源码顺序求值，再按声明顺序传参和补默认值。
[泛型默认实参](../../test/rebuild/run/specialization_defaults.jiang)在被调声明的词法作用域解析，
布局查询和编译期区域由调用方模板绑定。编译期结果按调用方实例、被调声明的符号绑定和表达式位置区分。
每次省略参数都保留运行期求值，显式传参仍要[检查声明的默认表达式](../../test/rebuild/fail/specialization_defaults_unused.jiang)。
[嵌套默认表达式](../../test/rebuild/run/specialization_default_borrow.jiang)在同一 IR 函数体内展开。
借用和消费它的调用按新增 SSA 编号登记，局部存储沿用原作用域边界。
[方法表](../../test/rebuild/run/specialization_default_table.jiang)以调用方的操作编号登记，保留被调模块和源码节点。
[匿名函数](../../test/rebuild/run/specialization_default_lambda.jiang)按被调声明绑定后的实参区分实例。
[连续存储协议](../../test/rebuild/run/specialization_default_contiguous.jiang)沿用形参初始化区域的选择，
全局常量提前触发具体调用时也先检查声明。
[声明的默认表达式](../../test/rebuild/run/specialization_default_regions.jiang)按形参位置保留独立的初始化区域。
实例化时按声明顺序绑定并检查这些区域，不执行运行期副作用。即使显式传参，仍要检查
[各实例的编译期断言](../../test/rebuild/fail/specialization_default_regions.jiang)。
同一声明的验证和直接调用按具体实例共用求值结果。[推导类型](../../test/rebuild/run/comptime_cache_inferred.jiang)
的请求保留空的预期类型。嵌套展开时还要区分被调声明的符号绑定。
独立检查声明时也要拒绝[越过块边界的引用](../../test/rebuild/fail/specialization_default_escape.jiang)。
涉及独立作用域内的捕获或协议来源时，暂时回到具体函数体复核。

调用推导以每个候选的 `jiang.sema.infer_call` 为输入。
已定型实参、结果上下文和字面量默认类型依次填充未绑定的槽。具名参数按形参位置匹配，保留源码顺序。
绑定完整后原地转为 `jiang.sema.inferred_call` 并附上实例键。信息不足时保留请求。
推导本身不执行实参，也不决定重载胜者。
[上下文匹配](../../src/compiler/dialect/jiang/sema/matching.jiang)确定数组元素、函数引用和枚举成员的目标。
[重载决议](../../src/compiler/dialect/jiang/sema/overload.jiang)从 `jiang.sema.overload` 读取可行候选。
每项记录声明符号、成员优先级、实例键和按源码顺序排列的匹配分数。普通函数用 0 表示无实例。
唯一胜者将原操作改写为 `jiang.sema.selected_call`，验证器从候选集复算结果。歧义保留原请求。
[泛型方法](../../test/rebuild/run/generic_method_demand.jiang)的声明位于接收者符号下。
方法实参只绑定方法自己的形参，接收者绑定提供外层类型与常量。`value.method(args...)` 自动传入 `self`，
[`Type.method(receiver, args...)`](../../test/rebuild/run/generic_method_explicit.jiang) 从首个实参绑定 `self`。
两种写法复用相同的签名和实例。
检查[模板](../../test/rebuild/run/generic_function_demand.jiang)时只查询被调函数签名。
具体调用第一次到达某个实例时才把函数体加入队列，[互递归](../../test/rebuild/run/generic_function_recursive.jiang)
只引用已有签名。当前限制为连续 64 层新实例，用于终止实参类型不断增长的递归。

`--function left --dump-sema` 可查看形参仍为 `!core.generic.type` 的声明体。
依赖形参的[布局查询](../../test/rebuild/run/generic_function_layout.jiang)保留为 `core.generic.layout`。
声明体在 Jiang 层验证后缓存。读取实例时用绑定替换每个调用的有序实参，重新查询被调声明。
即使值参数和结果完全相同，[不同类型的布局查询](../../test/rebuild/run/where_nested_layout.jiang)
也能绑定到不同实例。模板中的移动语义由声明约束决定，整数实例保留相同的移动操作。

泛型函数、构造器和扩展共享 `jiang.sema` 的实参推导。部分标注先固定已知槽位，再从签名匹配
[嵌套类型和常量](../../test/rebuild/run/init_infer_constrained.jiang)。具名参数按标签对应，
字面量优先使用已有类型。只有完整绑定才能建立实例并检查声明约束。
[泛型函数内的部分标注](../../test/rebuild/run/specialization_inferred_record.jiang)在模板中完成推导。
绑定后的局部记录沿用显式标注的类型依赖，实例化时按实参重绑定成员和清理操作。
`jiang.sema.init` 与直接调用共用签名绑定。构造器按声明身份选择重载，并校验目标位置的类型与构造器归属一致。
[具名构造器](../../test/rebuild/run/init_infer_module.jiang)在目标实例内查找，别名沿用原声明的成员可见性。
查询阶段只读取类型信息，[实参表达式](../../test/rebuild/run/init_infer_labels.jiang)在调用处按源码顺序求值一次。

[模块别名](../../test/rebuild/run/type_alias_module.jiang)转发已有声明或类型，允许前向引用。
函数的 [`@alias`](../../test/rebuild/run/type_alias_chain.jiang) 在泛型参数声明后按顺序绑定。
后续约束、签名、默认实参和函数体共享这些名字。每个实例使用实际类型，别名本身不进入实例键或公共 IR。

内联类型约束和 `@where` 共用 [`jiang.sema` 的约束表示](../../src/compiler/dialect/jiang/sema/constraints.jiang)。
`Movable` 为默认能力，`Copyable` 蕴含 `Movable`。`Mutable` 查询实参类型的顶层写入权限，
局部变量是否可以重新赋值不影响结果。已知相反的能力在声明时报告。
无约束形参转发给 `!Copyable` 时保留检查义务，绑定为[拥有者](../../test/rebuild/run/where_negative_owner.jiang)
可通过，绑定为[整数](../../test/rebuild/fail/where_negative_int.jiang)拒绝。

`N: const Int` 与 `@where(N: const Int)` 共用 `#jiang.sema.const_param`。常量只进入值名字空间。
[同名形参](../../test/rebuild/run/generic_domain_order.jiang)共享源码拼写，按类型和值分开查找。
类型形参保留原名，重名的常量形参使用独立的 IR 符号。声明、调用和实例键保持源码顺序。
[Trait 方法签名](../../test/rebuild/run/generic_domain_require_array.jiang)先按位置配对全部符号，
再比较常量类型、签名和约束，因此数组的元素和长度可以引用后面的形参。

形参类型还可以来自[同一声明的类型槽](../../test/rebuild/run/const_param_order.jiang)。
先绑定类型，再按相应类型检查字面量或解析具名常量。模板内的 `jiang.sema.const_read` 保留形参符号，
在[嵌套转发](../../test/lang/generic/run/const_generic_forwarding.jiang)的每个调用点同时代入全部实参。
具体实例把读取操作改写为 `core.arith.constant`，字符和无载荷枚举保留标签类型。
枚举常量在模块和别名解析后绑定，判别值使用声明的整数位宽。
[同一枚举的具名常量与限定成员](../../test/rebuild/run/enum_arg_identity.jiang)共用实例，
[其他枚举的同值成员](../../test/rebuild/fail/enum_arg_wrong.jiang)不能代入。
显式实参写作 `Kind.high`，约束右侧也可以从左侧推导 `.high` 的枚举类型。
常量等式和不等式在绑定后检查，
[具名量](../../test/rebuild/fail/const_param_equal.jiang)保留原始类型，
[整数字面量](../../test/rebuild/fail/const_param_truncate.jiang)须能由实际类型表示。

[数组常量形参](../../test/rebuild/run/const_shape_relay.jiang)可以同时依赖类型、长度和哨兵。
行内声明与 `@where` 共用形参作用域。实参收齐后，`jiang.sema` 逐层核对元素类型、逻辑长度和哨兵。
[模板转发](../../test/rebuild/fail/const_shape_proof.jiang)要求绑定到同一符号，具体实例则检查实际值。

长度或哨兵依赖未绑定常量时，`!jiang.sema.array` 保留元素类型及常量符号。
[模板下标](../../test/rebuild/run/const_param_array.jiang)用 `jiang.place.index` 记录容器和元素的关系。
实例化后重新计算长度、哨兵及布局，检查目标地址空间上限，构造 `!core.aggregate.array`，
再按实际长度生成边界检查、投影和清理。符号长度目前要求 `Int`，部分标注可从构造器的数组实参推导长度。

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
[清理](../../test/rebuild/run/generic_sum_drop.jiang)通过 `jiang.sema.const_read` 读取成员符号。
[函数模板](../../test/rebuild/run/specialization_enum_layout.jiang)按声明顺序同时替换枚举、标签和载荷记录，
[退出清理](../../test/rebuild/run/specialization_enum_drop.jiang)按具体判别值选择活动成员。
绑定后重新检查范围与重复值，包含仅在函数体中出现的实例。具体操作复用公共方言的整数和聚合表示。
引用载荷按实际借用位置绑定，类型形参实例化为[无借用的值](../../test/rebuild/run/generic_sum_region.jiang)
时可以保留声明上的来源约束。

当前读取视图用于不改变借用位置、析构责任和地址稳定性的类型替换。无借用的 `--check` 查询只需核对
依赖实例与布局。需要重新检查借用或改写操作时，物化副本并保留基本块、值编号和词法作用域顺序。
[位置和转移证明](ownership.md#泛型位置和所有权)按模板和形参缓存。仅经地址访问时允许绑定不可移动类型，
普通函数和编译期区域分别验证。按值操作缺少转移证明、裸指针读写依赖元素约束或需要补齐默认实参时，
仍可能从共享 AST 构造具体操作。

常量实参支持整数、浮点数、布尔、字符、枚举、只读字节串和可选值。
[记录、元组和定长数组](../../test/rebuild/run/const_product_nested.jiang)保留完整类型，按声明顺序保存字段值。
[实例复用](../../test/rebuild/run/const_product_identity.jiang)与常量等式使用同一表示，忽略常量名、
初始化顺序和常量池位置。模板中的读取保留形参符号，绑定后再构造具体值。
[静态字节串](../../test/rebuild/run/specialization_static_bytes.jiang)按内容参与实例键。特化时在读取点展开只读全局取址和切片借用，
嵌套记录和可选值沿用同一规则，随后验证借用来源。

[条件方法](../../test/rebuild/run/equality_scope.jiang)可在 `@where` 中同时约束接收者和方法的类型形参。
调用时分别检查两组实参，方法体内的额外约束不改变接收者声明。
[Equatable](../../test/rebuild/run/equality_dispatch.jiang) 的 `T.equal` 和直接比较共用 `jiang.sema.equal`，两个共享借用持续到比较结束。
[实例化](../../test/rebuild/run/specialization_equality.jiang)时先按模板编号检查借用，再展开比较。
标量使用内建操作，显式实现的记录调用用户方法。
聚合内部按存储结构比较，普通记录的结构比较能力不会自动满足 `Equatable` 约束。

用户声明的 Trait（旧版 `1e91ba84:traits.jiang`） 以声明符号标识。类型和形参的正向约束
包含所有父项，[菱形继承](../../test/rebuild/run/trait_diamond.jiang)只保留一份共同需求。
负约束排除指定的 Trait，允许单独实现它的父项。模块别名不创建新身份。
类型必须显式声明实现，方法签名、接收者权限和返回借用契约在替换 `Self` 后比较。
实现可以[减少返回来源](../../test/rebuild/run/iteration_narrow.jiang)，不能增加调用者必须保证的寿命关系。
动态派发遵守需求声明的契约。
[默认方法](../../test/rebuild/run/trait_defaults.jiang)可调用其他需求，类型自己的同签名实现优先。

[泛型调用](../../test/rebuild/run/trait_dispatch.jiang)在高层 IR 引用形参约束提供的需求，
实例化后静态绑定实现符号。约束内的同名方法与普通成员共用重载决议。
[泛型需求](../../test/rebuild/run/require_dispatch.jiang)按形参位置比较签名、约束和返回借用来源。
派发先选择接收者的实现，再将方法的类型和常量实参绑定到实现声明，复用普通方法实例。
[Hasher 和 Hashable](../../src/compiler/core/traits.jiang)作为公开 Trait 参与名称查找，局部同名声明优先。
[基础类型的扩展](../../src/compiler/core/primitives.jiang)按 IR 类型提供成员，复用普通泛型方法的签名与派发。
[整数哈希](../../test/rebuild/run/hash_dispatch.jiang)只请求实际调用的默认重载。

普通声明和扩展在 `jiang.sema` 共享[类型模式](../../src/compiler/dialect/jiang/sema/patterns.jiang)。
名义模式保留声明符号和有序实参，匹配时读取已有实例，通配符不需要布局。
[普通声明](../../test/rebuild/run/where_shape_mixed.jiang)先固定实参，再检查正负等式。
依赖类型未知时，字面量按匹配到的类型检查范围和精度。只读字节串按内容、可选值按分支与载荷
参与实例身份，[同内容的静态后缀](../../test/rebuild/run/where_shape_suffix.jiang)可复用字面量实例。
裸数组和错误联合可供类型匹配。裸指针保留目标类型身份，传递地址可用，读写、下标和切片要求元素具有布局。

用户扩展（旧版 `1e91ba84:extensions.jiang`）各自拥有成员作用域。普通扩展仅在声明模块中可见，
公开扩展可由[公开导入转发](../../test/rebuild/run/extension_transitive.jiang)，成员另行检查访问权限。
泛型扩展从接收者推导类型实参，核对完整目标类型和约束后，再绑定[方法自己的形参](../../test/rebuild/run/extension_generic.jiang)。
[适用的候选](../../test/rebuild/run/extension_priority.jiang)依次优先选固有成员、具体扩展、泛型扩展。
模板中的扩展调用在接收者绑定后[重新查询可见成员](../../test/rebuild/run/specialization_extension_priority.jiang)。
[重载方法](../../test/rebuild/run/specialization_extension_overloads.jiang)在调用点保留转换前的类型、字面量种类及字符串长度。实例按形参映射重放[匹配和排序](../../test/rebuild/run/specialization_extension_ranks.jiang)，再复核选中目标的调用效果和来源契约。
[定义时只有一个候选](../../test/rebuild/run/specialization_extension_method_single.jiang)也保留线索，绑定后仍是同一方法时直接沿用原绑定。
[裸整数字面量](../../test/rebuild/run/specialization_extension_integer.jiang)随获选形参重新定型，按目标范围检查后在克隆时只替换对应的单用 SSA 结果及其使用位置。
[具名实参与默认值](../../test/rebuild/run/specialization_extension_integer_layout.jiang)仍按形参映射绑定，[越界](../../test/rebuild/fail/specialization_extension_integer_overflow.jiang)指向原始字面量。
[浮点字面量](../../test/rebuild/run/specialization_extension_float.jiang)复用类型模式的多精度表示，按目标精度直接舍入。
跨声明重绑显式实参时，先代入[常量依赖的类型槽](../../test/rebuild/run/specialization_extension_explicit_float.jiang)，再检查[整数范围和具名常量的类型](../../test/rebuild/run/specialization_extension_explicit_integer.jiang)。越界只排除当前候选。
[泛型方法](../../test/rebuild/run/specialization_extension_method_overload.jiang)先按可见性、约束和实参布局过滤候选。
调用点单独记录[显式泛型实参数量](../../test/rebuild/run/specialization_extension_method_explicit.jiang)，区分显式指定和推导。有多个候选时，用独立实参类型和字面量默认类型发起同一套推导查询。显式类型实参按候选声明重新绑定。
[普通与泛型方法](../../test/rebuild/run/specialization_extension_method_mixed.jiang)先检查[约束](../../test/rebuild/run/specialization_extension_method_constraint.jiang)和实参匹配，再比较[扩展优先级](../../test/rebuild/run/specialization_extension_method_priority.jiang)、是否泛型和匹配代价。只有选中的方法才请求实例。
[方法自己的实参](../../test/rebuild/run/specialization_extension_method.jiang)按原声明重新绑定。
复用前核对参数、结果、调用效果和公开借用来源。[结果不再携带借用](../../test/rebuild/run/specialization_extension_result.jiang)时仍检查参数之间的约束。
[具名实参](../../test/rebuild/run/specialization_extension_labels.jiang)已按形参排列，换目标后按调用点[重排操作数](../../test/rebuild/run/specialization_extension_cycle.jiang)，保持源码求值顺序和尾随闭包位置，再复核借用。
候选按模板记录的位置前缀、标签和尾随闭包筛选。[形参数量或顺序变化](../../test/rebuild/run/specialization_extension_shape.jiang)时，按映射核对显式实参类型，取消旧默认值，按新签名改写输入并保留调用结果。
[同一签名的不同调用](../../test/rebuild/run/specialization_extension_selection.jiang)可分别选择扩展，目标和默认区域只绑定到各自的调用点。
[混用具名与默认实参](../../test/rebuild/run/specialization_extension_mixed.jiang)时，先按源码顺序求值显式实参，再按选中声明的形参顺序求值缺省项。
接收者仍待绑定时，类型已确定、可移动的[按值默认实参](../../test/rebuild/run/specialization_extension_aggregate.jiang)以 `jiang.sema.default_argument` 保留求值位置。
[原声明仍做类型检查](../../test/rebuild/fail/specialization_extension_invalid_default.jiang)。选定具体目标后，按声明签名和形参位置[共享已检查的区域](../../test/rebuild/run/specialization_extension_deferred.jiang)，每次调用独立执行。
直线表达式可原位替换。含[借用和析构](../../test/rebuild/run/specialization_extension_cleanup.jiang)或[循环](../../test/rebuild/run/specialization_extension_loop.jiang)的区域接回调用方后复核借用，清理展开结束时删除插入点。
展开前检查结果仅由选中的形参使用一次。[局部对象](../../test/rebuild/run/specialization_extension_transfer.jiang)在默认区域内析构，移交的值由形参接管，包括[堆所有者](../../test/rebuild/run/specialization_extension_owner.jiang)。编译期常量的复制限制不适用于这种移交。
[带借用的默认实参](../../test/rebuild/run/specialization_extension_loans.jiang)在模板副本上按原声明检查，实例中按实际目标展开。借用检查沿取址和投影重新连接来源，按块内执行顺序定位[冲突](../../test/rebuild/fail/specialization_extension_default_alias.jiang)。
换声明后需传递裸指针、闭包环境或改变实参转换时仍重新检查函数体。
扩展可从[数组](../../test/rebuild/run/pattern_length.jiang)、切片和名义类型捕获带类型的常量。
正等式可继续推导内层参数，负等式只过滤已绑定的候选。目标上的每个类型通配符独立参与实例身份。

[裸切片扩展](../../test/rebuild/run/slice_self_generic_mut.jiang)以只读视图查找方法，`Self` 保留裸切片的元素类型和哨兵。
`Self&`、`Self&!` 和 [`Self^`](../../test/rebuild/run/slice_self_owner.jiang) 分别构造共享视图、可写视图和拥有者。
可写视图优先查找自身扩展，调用只读方法时收窄权限。[已借出的可写视图](../../test/rebuild/run/slice_self_order.jiang)
作为接收者时遵循显式首参的求值与借用规则。显式扩展 `T[]&!` 的 `Self self` 消耗句柄。
泛型定义先检查抽象位置。所有权方言记录写入值中仍依赖形参的类型，沿实际调用边绑定后，
仅对携带借用的位置复核来源。[切片元素](../../test/rebuild/fail/slice_self_hidden.jiang)、
[记录字段](../../test/rebuild/fail/specialization_projected_contract.jiang)和
[跨层转发](../../test/rebuild/fail/direct_ir_view_write_forward.jiang)均须满足写回契约。
对共享句柄调用 [`$.mut_ref()`](../../test/rebuild/fail/direct_ir_view_exclusive_forward.jiang)
会在绑定后报告 `immutable_borrow_source`，即使变量本身允许重新赋值。

[值调用](../../test/rebuild/run/pattern_layers.jiang)先查接收者自身的扩展，再查引用或拥有者所指类型。
`extend Type: Trait` 检查需求签名和公开性，可复用固有方法或采用默认方法。
泛型实例键记录[调用方选中的扩展](../../test/rebuild/run/conformance_modules.jiang)，
转发与编译期求值沿用该实现。同名的普通扩展不能满足约束。

[关联类型](../../test/rebuild/run/assoc_qualified.jiang)由所属 Trait 的声明符号区分。
`T: Source<Item = Int>` 与 `T.[Source].Item == Int` 提供相同的类型等式。
没有等式时，模板只记录实际使用的关联类型，按接收者、协议和成员声明区分。
实例化时先绑定[嵌套投影的接收者](../../test/rebuild/run/specialization_projection.jiang)，
再按协议实现确定成员类型，和显式类型参数一起检查布局、清理与[借用来源](../../test/rebuild/fail/specialization_projection_escape.jiang)。
[泛型遍历](../../test/rebuild/run/specialization_iterator.jiang)中的关联游标也按此规则选择 `Iterator.next`。
源和游标与局部变量共用[按作用域清理](../../test/rebuild/run/specialization_iterator_drop.jiang)的规则。
[嵌套名义类型](../../test/lang/generic/check/associated_type_nested_signature.jiang)按替换后的完整实参重新绑定。
核心 `Iterator`、`Sequence`、`Collection` 和 `Contiguous` 复用这些规则。
[关联常量](../../test/rebuild/run/associated_const_dispatch.jiang)与关联类型共用投影等式。
常量沿用泛型实参的类型和值，实例化只替换[等式右侧](../../test/rebuild/run/associated_const_generic.jiang)。
子 Trait 的默认值在声明模块解析，接收者显式绑定优先。[父项等式](../../test/rebuild/run/refine_forward.jiang)
随约束传给调用方。子 Trait 追加的要求只作用于相应的接收者，[嵌套投影](../../test/rebuild/run/refine_nested.jiang)
按同级绑定替换后再合并。Trait 自身的泛型参数和动态派发仍待接入。

[函数与方法重载](../../src/compiler/dialect/jiang/sema/overload.jiang)共享名称，每个候选保留独立的签名和可见性。
调用先检查标签、默认参数和约束，再按实参类型匹配。返回类型和返回借用契约不参与选择。
[普通与泛型重载](../../test/rebuild/run/overload_mixed.jiang)并存时优先使用匹配的普通函数，
显式泛型实参只匹配模板。同级最高分并列时报告歧义。构造器仍按参数形状与声明顺序选择。
[实参](../../test/rebuild/run/overload_labels.jiang)只在选定目标后按源码顺序求值，
[落选模板](../../test/rebuild/run/overload_demand.jiang)不生成具体函数体。

同一函数可混合以上方言。只要某项改写改变了访问位置、控制流或所有权效果，就要重新验证
相关事实。不同实例可以共享已验证的只读泛型体，各自持有替换环境和局部改写结果。

需要改写类型参数化的 `jiang.sema.func` 时，`Instance.materialize` 核对模板的声明和验证结果，
在独立的 Body 上把根属性改为 `#core.generic.instance`，再次验证后交给转换目标。
实例根不能再次当作模板。查询签名只需绑定有序实参，无需克隆函数体。

框架层的 `Body.clone_with` 接收同时生效的类型和属性替换。直接命中的目标不做二次替换，
其他结构化参数递归重建。克隆只替换[有效属性区间](storage.md#操作属性的空间边界)，跳过历史改写留下的空槽。操作保留原型、验证规则和源码位置，签名与值使用同一组替换。
局部编号保留，句柄改用新函数体身份，使用链、控制流后继和 Graph 反馈边只指向新存储。
直接使用此接口的方言应在发布结果前调用 `ir.verify`，检查具体类型和属性是否仍满足操作约束。

## 对照编译器

**原有编译入口默认启用方言下降。** 编译器从 Jiang AST 和已检查的语义事实构造高层操作，
按目标下降到 JIL。词法块、整数运算、条件分支、循环、字段与索引投影以及调用契约已接入。
借用检查、单态化、析构、编译期求值和后端继续消费 JIL。未接管的部分保留宿主语义。
[Language Provider](../compiler/dsl.md) 的 `parse` 仍可返回宿主管理的 Jiang AST。
成员访问和生命周期签名已接入宿主语义查询。几何示例通过标准语法工厂向宿主提交跨包的
纯整数操作和转换规则。下文区分已实现的整数表达式接口和仍在设计中的通用方言接口。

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
将一个 Semantic Model 成员节点与源级 `jiang.sema.member` 操作关联。操作保留接收者、拼写和源码位置，
结果类型可以暂为 `!jiang.sema.pending`。不同作用域的同名访问可以共享拼写，选择结果以各自的语义节点为准。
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
入口的最后一个参数代表延迟求值的右侧。普通赋值由 `jiang.sema.assigned_value` 生成新值。
复合赋值先用 `jiang.ownership.copy` 读取目标，再由 `jiang.sema.update_value` 结合旧值和右侧计算新值。
两者最终都用 `jiang.place.store` 写回原位置。验证时同时检查位置、旧值、右侧输入和写回值的身份，
即使替换后的类型相同也不能绕过计算或写入另一个字段。运算、隐式转换和提前退出仍沿用宿主语义。

对有析构义务的局部值或按值形参的静态字段，右侧成功后才替换旧值。
借用检查之后由 [JIL 析构处理](../compiler/jil.md#drop-elaboration) 根据字段是否已经移出决定是否析构。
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

同步访问器复用普通方法的 `jiang.sema.call`、实例请求和生命周期契约。独占接收者携带原始位置，
返回的借用沿调用契约追溯到接收者。访问器不会产生内建的 `jiang.place.index`。
[下标用例](../../test/lang/control_flow/run/custom_subscript.jiang)检查两种接收者类型与求值顺序，
[调用测试](../../test/compiler/ir/framework/run/call.jiang)检查重复访问复用同一实例。

### 从声明契约到调用点

[签名查询](../../src/compiler/analysis.jiang)只推进所需声明。名义类型的 `#jiang.sema.regions`
按声明顺序列出区域参数、字段绑定和区域之间的约束。函数的 `#jiang.sema.life` 包含从来源到目标的
路径对，覆盖参数、返回值和高阶参数的内部签名。字段通过有作用域的符号与 `jiang.place.field`
共享身份，元组索引和解引用按投影顺序保留。空契约与尚未查询的签名可以区分。

例如，`@life(return: right)` 规定结果来自第二个形参。即便调用写作
`select(right = stable, left = temporary$.ref())`，来源仍是形参 1 绑定的 `stable`。
契约的逻辑表示如下。

```text
#jiang.sema.life<#jiang.sema.flow<#jiang.sema.param<1>, #jiang.sema.result>>
```

[待解析调用](../../src/compiler/analysis/call.jiang)用 `jiang.sema.call` 保存被调用者、显式泛型实参和
普通实参，结果类型为 `!jiang.sema.pending`。`#jiang.sema.unresolved` 记录显式泛型实参数量、参数标签
和尾随闭包标记。查询首先检查 SSA 输入是否仍与绑定时一致，然后读取宿主的语义事实。缺少事实时
检查调用所在函数体。查询保留源操作，返回重载目标、实例签名、表达式类型和形参顺序的实参，
无需生成被调函数的 JIL。常规编译仍由宿主驱动类型检查。待解析调用和整函数转换共用
[已检查的调用选择](../../src/compiler/analysis/signature.jiang)。整函数构图只读语义事实，
不能递归触发另一个函数的类型检查或发射。

[同步直接调用](../../src/compiler/jil/lower/source_call.jiang)使用宿主选定的声明和代入泛型实参后的
签名。实参求值完成后，按形参顺序绑定 SSA 输入。独占引用或切片可以通过 `jiang.ownership.share`
收窄为共享视图，保留元素类型、内层契约与切片哨兵。其他隐式转换仍由宿主处理。
`jiang.sema.call` 验证路径和参数索引，宿主再核对声明、完整契约与输入身份。验证通过后，
借用检查沿 SSA 输入对应的 JIL 实参传播来源。追溯时穿过 `share`，保留原有存储身份。

函数指针、闭包、动态分派和异步调用使用 `jiang.sema.call_contract` 绑定逻辑签名，无需指定静态目标。
同步闭包的环境占用块参数零，契约的第一个用户参数对应块参数一。异步调用保留独立的逻辑参数表，
不把续体算作用户参数。JIL 验证器和借用检查先选择逻辑参数表，再按索引读取来源和目标。
间接调用按逻辑形参复用直接调用的重借用规则。已有的可变引用或切片传给共享形参时，
后续调用仍能复用原位置，显式移动继续消费来源。见[连续调用测试](../../test/lang/lifetime/run/indirect_shared_reborrow.jiang)。
方言比较已求值实参与形参的外层权限。即使没有返回生命周期关系，独占引用或切片
传给共享形参时也会构造并验证 `jiang.ownership.share`。如果宿主已经生成了共享视图，就不再
重复收窄。合成的函数指针适配器同类型转发参数，其局部编号属于适配器自身。其他实参转换
和物理 ABI 的生成仍由宿主负责。见[调用与借用样例](../../test/compiler/ir/framework/ownership_program.jiang)。

查询和 JIL 下降共用[实参选择与签名替换](../../src/compiler/analysis/signature.jiang)。
对于实参已经具体化、无需动态分派的泛型直接调用，`#jiang.sema.callee` 同时携带声明符号和
当前编译会话的实例编号。编号沿用 JIL 的实例表，键包含声明与完整实参，区分嵌套类型、
常量值和具名常量绑定。登记编号不标记可达性。JIL 调用终结指令保存经过验证的编号，析构调度
改写后继边时保留它。运行期工作队列沿这个编号请求 `JilInstanceQuery`，编译期求值用同一编号
准备依赖，后端只引用已标记可达的实例。

调用依赖外层泛型参数时，模板保存 `CallInstance.dependent`。例如 `plus<N>()` 的函数体中
有 `leaf<N>() + leaf<3>()`。读取 `plus<4>` 时，左侧按当前实例绑定到 4，右侧直接使用
已选定的编号。读取 `plus<3>` 时，两次调用指向同一实例，各执行一次。转发常量时同时替换值和
来源，字面量不携带外层形参的声明身份，具名常量保留实际声明。整个过程只改变本次收集的依赖，
不会把某个调用者的实参写回共享模板。见[调用集成测试](../../test/compiler/ir/framework/run/call.jiang)。

## 编译器中的方言下降

从 [Semantic Model](../compiler/semantic-model.md) 到 [JIL](../compiler/jil.md) 的边界开始迁移。
先沿用类型检查和目标布局信息，验证方言下降后生成的 JIL 能直接交给现有的借用检查、
析构处理、编译期执行和 LLVM 后端。当前可以从同一份源码快照的 AST 构造首批整数函数。

编译器先尝试整数函数级下降，其余函数按词法块和表达式分别转换。
两条路径都转换同类型内建整数加、减、乘和比较。函数级路径还支持简单条件分支和 `while`。
`Int` 和 `UInt` 使用目标指针位宽。
已接管的操作转换失败时报告错误，保留可用的源位置。

### 整数与布尔函数

[函数级下降](../../src/compiler/jil/lower/integer_function.jiang) 从当前会话的函数体来源映射
找到对应 AST，按语法树的语句与表达式顺序构造 `jiang.sema.func`。编译器仍先完成名称解析和类型检查。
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
两个参数对应入口块参数，`jiang.sema.bind` 的同一个结果供两次 `jiang.sema.read` 使用。
转换目标允许保留函数、绑定、读取、直接调用和 `jiang.sema.return` 终结操作，要求算术操作转换为 `core.arith`。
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

`jiang.sema.call` 通过符号引用类型检查最终选中的声明。可变输入原型按实参列表生成固定签名，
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
`jiang.sema.return` 的输入签名按函数的返回类型特化。验证器检查所有出口，包括提前返回，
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
正常结束时，`jiang.sema.end_if` 指向无参数的汇合块。省略 `else` 时，假分支只有这一条边。
`jiang.sema.return`、`jiang.sema.break` 和 `jiang.sema.continue` 直接离开当前路径，不再参与汇合。
验证器沿后继边检查存活路径是否汇合到同一块，并区分语句出口与循环回边。
发射器分别清理两侧的局部存储，恢复外层的活跃局部变量。带有资源析构义务的局部变量
由通用词法块定义清理边界，继续接受借用检查。

整函数中的条件语句、值分支和 `while` 允许用 `&&` 连接这些布尔条件。
各条件的 `core.cf.cond_br` 共享失败目标，成功边指向下一个条件或真分支。
验证器检查右侧各块只求值一棵布尔表达式树，拒绝重复经过同一测试块的路径。
发射器按条件的语法嵌套顺序预留 JIL 块，沿成功边求值，只有前面的条件全部为真才执行右侧调用。

### 整函数内的整数循环

条件为上述布尔表达式或其合取的 `while` 可以直接进入 `jiang.sema.func` 的控制流图。
入口的 `core.cf.br` 跳至循环头，在那里重新求值条件及其输入。`core.cf.cond_br` 的成功边进入循环体，
失败边继续执行循环后的语句。正常结束沿 `core.cf.br` 返回循环头，形参和外层变量的位置跨迭代保持不变。
循环体中的局部绑定在每轮进入时重新初始化。

循环体支持嵌套循环、提前返回以及 `if condition { break; }` 等提前退出。
`jiang.sema.break` 和 `jiang.sema.continue` 各有一条显式后继边，验证器核对它是否指向最内层循环的
出口或测试块。发射时先清理本轮局部存储，再转移控制。验证器还检查每个测试的求值顺序、
完整的块覆盖和回边归属。`ir_integer_loops` 统计整函数内的循环，不重复计入 `ir_while_loops`。

遇到未初始化的绑定、默认实参补齐、值分支内声明、两侧都提前退出的条件语句、
模式测试或含 `||` 的条件时，编译器在写入 JIL 前放弃构造整函数，分别处理控制流和表达式片段。

### 通用词法块

[作用域方言](../../src/compiler/dialect/jiang/sema/scope.jiang) 用 `jiang.sema.scope` 表示一个词法块。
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

- `jiang.sema.local` 建立存储，`jiang.sema.initialize` 通过前者的 SSA 结果指定初始化目标。
  `jiang.sema.reserve` 只建立存储。初始化期间也可能提前退出，已生效的存储须参与清理。
- `jiang.sema.defer` 消费上一条清理链和延迟执行的输入，返回新链。`jiang.sema.yield_value` 先取得块值，
  再沿链逆序执行本层清理。`jiang.sema.end_scope` 对应没有尾表达式的正常出口。宿主随后按声明顺序
  请求取消作用域内的任务，逆序等待并结束存储。析构处理根据初始化和移动状态插入实际析构。
- `jiang.sema.scope_return`、`jiang.sema.scope_throw`、`jiang.sema.scope_break` 和 `jiang.sema.scope_continue`
  终结当前路径。跨块出口由宿主根据函数、编译期求值或循环目标选择清理深度。
  内层表达式也能退出，发射时同步维护活动的局部变量与延迟清理，兄弟分支共享外层状态。
- `jiang.sema.assign`、`jiang.sema.destructure`、`jiang.sema.guard` 和 `jiang.sema.eval` 保留语句的求值顺序。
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
[`jiang.sema.branch` 或 `jiang.sema.while`](../../src/compiler/dialect/jiang/sema/control.jiang)。
入口块参数代表待求值的条件和可选的循环体。每个 `jiang.sema.test` 在到达时才求值，
保留调用副作用。其布尔结果供 `core.cf.cond_br` 使用。`&&` 的成功边建立模式绑定后进入
下一测试，任意失败边直接进入失败块。`||` 仍由宿主作为单个条件内部的表达式处理。

循环的成功块用 `jiang.sema.run_body` 消费循环体参数，随后由 `core.cf.br` 回到测试入口。
通用验证检查 SSA 和控制流。方言进一步检查每个槽位恰好使用一次、顺序与源程序一致、
失败边和回边指向正确的块。[JIL 发射器](../../src/compiler/jil/lower/condition.jiang)
沿验证后的边选择目标。模式解构由宿主处理，循环体按通用词法块转换，跳转目标由最内层循环提供。

`--jil-stats` 的 `ir_condition_tests` 和 `ir_while_loops` 统计这些片段中的静态测试数和循环数。
整函数中的测试和循环分别计入 `ir_integer_branches` 和 `ir_integer_loops`。
`ir_short_circuit_edges` 统计两条路径中连接相邻合取测试的成功边数。以上统计不包含 `for` 的迭代协议。

### 迭代协议

宿主根据语义分析选中的协议，求值一次区间边界、连续存储的基址和长度，或调用一次
`make_iterator`。`jiang.sema.for` 接收循环体和初始化后的迭代状态。五个块分别负责入口、
测试、访问当前项、推进和退出。三类协议共用 `core.cf.cond_br` 的成功边与退出边。

| 输入 | 循环头 | 成功边 | 下一轮 |
| --- | --- | --- | --- |
| 区间 | `jiang.sema.in_bounds` 比较当前索引与上界 | `jiang.sema.range_item` 使用当前索引 | `jiang.sema.advance` 的结果沿回边传给循环头参数 |
| 连续存储 | 同样比较索引与长度 | `jiang.sema.index_item` 按索引投影基址 | 同样沿回边传递索引 |
| 序列 | `jiang.sema.next` 调用一次，`jiang.sema.has_item` 判空 | `jiang.sema.unwrap_item` 使用同一结果 | 直接跳回循环头 |

`jiang.sema.visit` 消费当前项和待执行的循环体。方言验证器检查比较、取项和推进使用同一个归纳变量，
回边传递新索引，序列的判空和解包共享一次调用。即使 SSA 类型正确，交换起点和上界或传回旧索引也会被拒绝。
[宿主](../../src/compiler/jil/lower/control_flow.jiang) 读取验证后的入口实参和跳转目标，
负责具体的元素类型、模式绑定和析构。`continue` 先清理当前项再进入推进块，`break` 直接退出，
不会预取下一项。隐藏迭代器的存储跨越整个循环。

`ir_range_loops`、`ir_contiguous_loops`、`ir_sequence_loops` 分别统计三类通过验证的循环。
这些 `for` 片段仍从语义节点建立，整函数 AST 转换尚未覆盖迭代协议。

### 局部表达式

[二元表达式下降](../../src/compiler/jil/lower/control_flow.jiang) 使用
[转换规则](../../src/compiler/jil/lower/arithmetic.jiang) 把相邻的同类型整数运算放入同一 SSA 片段，
将 `jiang.sema.add/sub/mul` 一起转为 [`core.arith.addi/subi/muli`](../../src/compiler/dialect/core/arith/arith.jiang)。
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
统计其中由独占收窄为共享的实参数。`ir_abi_lifetime_flows` 单独统计经 `jiang.sema.call_contract`
传递的关系数，`ir_async_lifetime_flows` 为其中使用异步签名的子集。`ir_abi_shared_arguments`
单独统计通过调用契约验证的权限收窄次数，包含没有返回生命周期关系的调用。`ir_reborrows` 合计
两条路径显式记录的重借用关系数。一次调用可以有多条关系。
`ir_instance_requests` 和 `ir_dependent_requests` 分别统计运行期可达性分析对已绑定调用和
需要外层替换的调用发出的实例请求。包入口和协程派生后都可能扫描同一条边，计数含缓存命中。
统计实际可达实例时读取 `Program.source_instance_count()`。
统计包含标准库等依赖，直接复用产物时不会重新统计。
