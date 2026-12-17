# 0.7 借用与存储寿命

## 目标与边界

`jiang.ownership` 在位置身份被擦除前检查函数体。IR 框架提供 SSA 定义、使用、块参数和后继边。
哪些操作创建借用、哪些写入会使地址失效、哪些返回来源可见，由语言方言解释。
检查结果不引入运行时借用计数。清理分支中的存活标志只控制析构和释放。

[旧入口](../compiler/borrow-check.md) 已在 JIL 上使用移动路径、活跃借用、未来使用和签名约束。
新入口沿用最后一次使用、临时重借用和生命周期契约的语义，直接分析方言操作。
设计参考 [Polonius 的借用规则](https://rust-lang.github.io/polonius/rules/loans.html)，
将来源传播、活跃性和使借用失效的访问分开。以下实现只覆盖其中一部分。

## 泛型位置和所有权

中层保留位置的逻辑路径及每步投影的类型。以字段 `pair.left: T` 为例，
字段符号由声明决定。绑定 `T` 可以改变存储大小和借用来源数量，字段身份保持不变。

| 实参或用途 | 模板可确定 | 绑定后核对 |
| --- | --- | --- |
| 只读取 `T$.size()` | 查询不借用或销毁 `T` | 类型允许查询布局，替换为目标大小 |
| 从字段读取 `T` | 按形参约束选择复制或移动，检查之后的使用 | 所选操作适用于具体类型，清理路径不重复析构 |
| `T` 包含多个引用 | 保留字段路径与公开生命周期关系 | 展开每个借用来源，重查读写冲突和逃逸 |
| `T` 需要析构 | 记录清理时机和被移动的路径 | 选择具体析构，检查所有退出路径 |

泛型调用先匹配显式类型和实参，缺少绑定时再查询[结果的期望类型](../../test/rebuild/run/direct_ir_result_context.jiang)。
对 [`R? absent<U, R>(U& x)`](../../test/rebuild/run/specialization_narrow.jiang)，可选值的标签不携带借用。
默认契约以唯一引用根 `x` 为来源，随 `R` 展开。绑定为 `Int` 时返回值没有借用位置，
绑定为引用时仍须拒绝[局部来源逃逸](../../test/rebuild/fail/direct_ir_result_escape.jiang)。
若 `U&` 绑定为切片，首位表示切片地址，之后的位置属于元素内部的借用。

[取址表达式](../../test/rebuild/run/specialization_reborrow.jiang)在实参绑定后可能变成重借用或堆对象投影。
已有引用执行 `x$.ref()` 不再增加引用层。定义检查按符号借用类型归组，沿 SSA 使用链检查同型值的用途。
`jiang.ownership` 绑定目标，`jiang.sema` 按调用位置区分推导和显式实参。
[混用同一模板签名](../../test/rebuild/run/specialization_reborrow_mixed.jiang)时，仅推导调用重新选择目标。
[局部绑定](../../test/rebuild/run/shared_reborrow.jiang)以共享权限读取 `$.ref()` 时，直接建立共享借用。
显式标注 `T&` 与推导 `_` 得到相同权限。直接使用表达式或[显式绑定独占引用](../../test/lang/type/check/ref_intrinsic_handle_identity.jiang)时保留已有句柄。
多个共享借用可以共存，存活期间禁止[通过父引用写入](../../test/rebuild/fail/specialization_narrow_conflict.jiang)。
[重新推导](../../test/rebuild/run/specialization_narrow.jiang)时同时使用绑定后的操作数与 SSA 结果类型，保留仅由返回位置决定的形参。
[混合权限](../../test/rebuild/run/specialization_permissions.jiang)按 SSA 值绑定。局部共享绑定沿用共享类型，
直接推导实参可保留原独占权限。克隆时同步结果和使用者签名，按声明绑定及操作签名复用推导答案。
已有共享借用仍存活时，[独占调用](../../test/rebuild/fail/specialization_permissions_conflict.jiang)报冲突。
若入口参数槽的每次使用都是已登记的取址，绑定普通独占引用时可[共用一次解引用](../../test/rebuild/run/specialization_permissions_pair.jiang)。
[捕获和普通取址](../../test/rebuild/run/specialization_closure_slot.jiang)共享该投影，每次借用仍保留自己的权限和最后使用点。
闭包仍将使用共享借用时，[独占访问](../../test/rebuild/fail/specialization_closure_slot.jiang)仍报冲突。遇到[分支写回](../../test/rebuild/run/specialization_parameter_rebind.jiang)、
移动或其他访问时保留原槽。
[隐式捕获](../../test/rebuild/run/specialization_closure_view.jiang)只用于共享取址并参与调用推导时，
闭包模板按环境中的共享视图绑定位置。独占引用和堆对象借用其目标，可写切片收窄为只读切片。
同一类型的普通形参仍按自身权限传递。[显式捕获](../../test/rebuild/run/specialization_closure_explicit.jiang)
沿同权限的解引用和取址追踪到调用，每次调用独立重借用。可写切片保留长度与哨兵，父句柄留在环境中。
[回调签名](../../test/rebuild/run/specialization_closure_callback.jiang)中的借用与实参一起归一化，
[共享形参](../../test/rebuild/run/specialization_closure_shared.jiang)只取得只读权限。
裸数组形参只通过这些借用和已验证的重借用位置传递时可复用模板。
[查询裸数组布局](../../test/rebuild/fail/specialization_callback_layout.jiang)时仍需报错。
显式生命周期契约和无法证明的槽访问保留具体实例复核。
[重复调用](../../test/rebuild/run/specialization_reborrow_calls.jiang)共享类型推导结果，各调用仍按原顺序执行。
[语言设计](../language-design.md)区分源码拼写和泛型归一化。源码禁止直接写出 `&&`、`^^`、`^&` 或 `&^`。
[别名展开](../../test/rebuild/fail/direct_ir_handle_alias_owner.jiang)也遵守源码限制。
泛型替换产生的重复同类句柄可以合并，混合的 `^` 和 `&` 必须报错。
独立入口在重载试配时检查已给定的实参。选定调用后，[显式实参](../../test/rebuild/fail/direct_ir_handle_forward.jiang)
和[局部类型标注](../../test/rebuild/fail/direct_ir_handle_local_box.jiang)中的外层约束沿调用链传递，
即使调用点不发射也会检查。
重借用改变实参类型时，推导调用按绑定后的输入重新推导，显式调用保留给定类型。
两者可以[按任意顺序使用同一实参](../../test/rebuild/run/direct_ir_rebind_order.jiang)。
若绑定后按值传递的句柄具有独占权限，须复核[跨层转发时仍然存活的借用](../../test/rebuild/fail/direct_ir_rebind_conflict.jiang)。
例如 `T = Int&` 时，`T&` 可以归一化为 `Int&`，与 `x$.ref()` 的[重借用](../closure-design.md)结果一致。
合并须保留已检查操作的结果类型。[泛型读取](../../test/rebuild/run/specialization_slot_read.jiang)中，
`T& v = x$.ref()` 或 `_ v = x$.ref()` 后的 `v$.get()` 读出一个完整的 `T`。
代入共享引用、只读切片或裸指针时，取址折叠为读取句柄，解引用改为将该句柄存入临时位置。
调用和读取可以共享同一个值。结果仍是原句柄，实例继续检查[返回值的实际来源](../../test/rebuild/fail/specialization_slot_escape.jiang)。
若折叠会改变读取的类型或复制独占权限，交由前端复核。
[显式标注和实参](../../test/rebuild/run/specialization_fold_handle.jiang)保留已绑定的类型实参，只归一化代入后的类型。
显式标注为共享引用时允许收窄独占权限。
[反向转换](../../test/rebuild/fail/specialization_fold_handle_write.jiang)会报错。
[类型别名展开](../../test/rebuild/fail/specialization_fold_handle_alias.jiang)和
[混合句柄](../../test/rebuild/fail/specialization_reborrow_explicit.jiang)不适用折叠规则。

[泛型拥有指针](../../test/rebuild/run/specialization_box_payload.jiang)在原清理点记录整个载荷的析构义务。
记录本身的析构已发射时只补齐字段清理。移动后由接收者负责清理，
[显式释放](../../test/rebuild/run/specialization_owner_dealloc.jiang)跳过析构，不能从释放操作倒推析构义务。
即使没有隐式清理，替换后也要检查[混合句柄](../../test/rebuild/fail/specialization_box_mixed.jiang)。
[记录字段和函数参数](../../test/rebuild/run/direct_ir_owner_fold.jiang)中的 `T^` 绑定 `T = U^` 后合并为 `U^`，
实例键仍保留 `T = U^`。[仅查询记录布局](../../test/rebuild/fail/direct_ir_owner_fold_late.jiang)也检查字段约束。
在 `T^ value = new x` 中，若 `x` 的类型 `T` 已是拥有指针，0.7 按同类句柄合并规则转移已有分配，
[只析构一次](../../test/rebuild/run/direct_ir_owner_fold_cleanup.jiang)。0.6.1 在这个例子中会再次分配并存入原指针。

目标是把依赖实参的检查保留在已检查定义中。布局变化只要求更新相关投影和布局查询。
借用来源、移动或清理发生变化时，要沿数据流复核受影响的使用。控制流改变时可以重查整个函数。
当前实现把未绑定形参视为一个抽象借用位置。共享引用及携带借用的可移动聚合值在无需析构、
操作不变时复用模板，按实例展开借用来源并复核函数体。[整值转移](../../test/rebuild/run/specialization_cleanup.jiang)要求每个正常出口都移出该值，
且临时结果唯一交给返回值、按值调用或另一个已验证位置。可证明时清理责任随值转移。
[间接调用](../../test/rebuild/run/specialization_closure_indirect.jiang)的函数指针只描述签名。
检查实际传入的值时跳过被调对象，返回的临时值沿用直接调用的转移证明。闭包环境中真正捕获的字段仍按各自类型检查。
[固定地址实参](../../test/rebuild/run/specialization_address.jiang)只通过普通裸指针或借用访问时，
可复用模板。证明覆盖所有基本块的参数和操作结果。整值即使在所有出口前都已交付，
仍发生了按值转移。[求值区域](../../test/rebuild/run/specialization_address_region.jiang)独立检查自己的位置和清理责任。
独占引用和切片可以在部分路径上未使用。定义检查时登记隐式移动的位置，绑定时只复核这些操作，
按使用点区分临时访问和唯一权限转移。只读的临时重借用槽由 Core 的局部存储提升消除。
参数和局部绑定在离开作用域时按声明逆序清理。模板把形参类型的清理点与具体析构操作交错记录，
所有权方言沿控制流传播到对应清理点。移出后跳过清理，同一出口可达两种状态时才使用存活标志。
[循环重入](../../test/rebuild/run/specialization_exits.jiang)重新初始化本轮标志。[整值覆盖](../../test/rebuild/run/specialization_write.jiang)
在右值求值后、写入前清理存活的旧值。未初始化或已移出的位置跳过析构，写入后重新持有。
同一块内的多次操作按程序顺序处理。[按值记录参数](../../test/rebuild/run/specialization_fields.jiang)
按根位置和静态字段路径区分清理责任。重复投影共用状态，写回不能恢复[其他路径](../../test/rebuild/fail/specialization_fields.jiang)。
[父级移动或覆盖](../../test/rebuild/run/specialization_cleanup_order.jiang)同时更新其下所有字段。
整值移出再写回后，清理沿当前根位置重新取字段地址，写回前的旧指针仍然失效。
[仅长度待绑定的数组](../../test/rebuild/run/specialization_array_drop.jiang)共用一个存活标志，
按逻辑长度逆序析构元素。数组自身没有单独的堆分配，无需释放。
[元素类型待绑定的数组](../../test/rebuild/run/specialization_array_element.jiang)保留整值转移与清理点。
数组作为记录字段时，转移证明仍按字段路径区分。绑定后仅对需要析构且仍存活的数组生成逆序循环。
[借用和取址](../../test/rebuild/run/specialization_borrowed_array.jiang)保留原位置的清理责任，实例复核借用冲突。
数组元素、借用切片元素和引用目标被覆盖时，在右值求值后、写入前清理旧值。
[借用记录的嵌套字段](../../test/rebuild/run/specialization_projected_fields.jiang)沿投影路径定位。
调用者保留记录和其他字段的清理责任，写入方只清理被覆盖的叶子。
实例化后仍需核对[跨参数写回](../../test/rebuild/fail/specialization_projected_contract.jiang)的生命周期。
[切片元素的间接写回](../../test/rebuild/fail/specialization_projected_slice.jiang)同样要求声明跨参数的生命周期约束。
长度尚未绑定时，通过引用写入数组元素的目标留待实例展开。合流时还有待展开的路径，
就不能按唯一位置清除旧来源。[动态下标写入的短借用](../../test/rebuild/fail/specialization_borrowed_array_escape.jiang)
在绑定后按所有可能的元素检查。
[定长数组部分移动](../../test/rebuild/run/specialization_partial_array.jiang)复用初始化检查记录的静态路径。
移出的元素独立跟踪，其他连续区间按父位置的状态逆序清理。写回某个下标不能恢复相邻元素。
元素类型待绑定时，局部数组与嵌套数组也要在绑定后核对目标平台上的存储大小。
[复合元素](../../test/rebuild/run/specialization_array_composite.jiang)的记录、元组和可选值先绑定，
数组由内到外核对[总大小](../../test/rebuild/fail/specialization_array_composite_layout.jiang)。
布局可用后仍需验证[字段借用来源](../../test/rebuild/fail/specialization_array_composite_escape.jiang)和
[元素析构](../../test/rebuild/run/specialization_array_composite_drop.jiang)。定长数组部分移动时，未拆分的连续区间按实际元素整体清理，
多个形参共享的区间在同一出口只析构一次。长度未知时不能提前划分区间。
外层自定义析构先于字段清理，禁止[单独移出字段](../../test/rebuild/fail/specialization_cleanup_order.jiang)。
见[泛型与按需下降](ir-framework.md#泛型与按需下降)。

## 已接入的分析

1. **来源**。从借用结果沿字段、下标、载荷、堆位置、重借用和调用返回契约追溯来源。
   共享引用、独占引用和借用切片存入位置时，每次初始化或赋值都产生一个版本。
   沿控制流正向传播可达版本，块入口合并所有前驱的输出，循环迭代到集合稳定。
   读取只连接该槽在此处可达的版本。覆盖和重新执行声明截断同一槽的旧版本，跨批次也生效。
2. **存活**。按函数收集引用、切片及其使用中的堆地址。[活跃分析](../../src/compiler/dialect/jiang/ownership/liveness.jiang)
   每批处理至多 64 个 SSA 值或写入版本。后继入口取并集，沿块内操作逆序计算
   `before = uses ∪ (after − defs)`。块参数在入口重新定义，传入值在相应跳转处使用。
   槽内版本还要与该点可达的写入取交集。由此可以区分下一轮先覆盖再读和先读再覆盖。
   构建来源图和检查活跃性时各求解一次可达版本，避免长期保存每个操作和所有写入的组合。
3. **冲突**。只对仍活跃的来源检查路径重叠、权限和存储寿命。同一调用的实参在调用点同时生效。
   同一次合流的两个块参数，或每个直接前驱都写入且合流后读取前未覆盖的两个槽，按前驱边配对。
   例如两个分支分别传入
   `(x.a, x.b)` 和 `(x.b, x.a)`，每条边上的实参都互不重叠。来源无法配对时作保守判断。
4. **失效**。共享引用允许观察原位置的值更新。替换拥有者、改变活动载荷或释放存储可能让地址失效。
   例如 `p$.set({ p = new 4; 42 })` 在右值求值前已取得写入地址，检查必须覆盖这个没有源码名称的地址。
   句柄槽和所指对象是两个位置。当前覆盖句柄会清理旧分配，因此检查的是旧对象的存储寿命。
   移动和初始化另按位置树求解，清理时只访问存活的分支和字段。
5. **权限转移**。独占引用和可写切片槽通过 `reborrow_slot` 临时传参或访问，禁止用 `copy` 复制权限。
   绑定到新名字或重新赋值时沿各分支移动权限。读取原槽之前须重新初始化。
   返回契约关联调用时的来源，之后改变槽的绑定不会改变已经返回的子引用。

## 静态引用

文件级常量按值读取时可以直接构造值。取地址时按声明符号复用只读静态位置，
[导入方和定义模块](../../test/rebuild/run/static_ref_module.jiang)使用相同符号。
编译期求值把常量只读存储保留到整次求值结束，函数返回只结束该帧的局部存储。
[复制到局部](../../test/rebuild/fail/static_ref_copy.jiang)会产生独立存储，不能把它的地址当作全局地址。
全局常量的只读限制沿字段、数组下标和指针视图传递。

普通全局的不可重绑定共享引用可以保存静态地址。求值器只为普通全局提供地址身份，
[通过调用读取](../../test/rebuild/fail/static_ref_runtime_read.jiang)和写入仍然报错。
求值完成后仅导出全局声明与确定的字段、下标路径。构图时用 `address_of`、位置投影和借用操作重建，
[嵌套投影](../../test/rebuild/run/static_ref_nested.jiang)发射为 LLVM 常量表达式。
目标位置的内容可以在运行时改变，[整体赋值](../../test/rebuild/run/static_ref_root_swap.jiang)仍保留字段位置。

目前仅支持不带内部借用的目标。全局独占引用、可重绑定的全局引用和变体载荷的静态投影尚不支持。
`const` initializer 可以在求值中使用只读静态引用，但不能把引用作为常量结果导出。
见[与旧版的对照](ownership-compatibility.md#文件级常量和全局引用)。

## 结构体携带的借用

一个记录可以同时保存长短不同的共享引用和只读切片。前端按声明模块解析 `@region`、字段 `@life`
和返回契约。嵌套记录的字段按位置或公开名称绑定。没有显式 region 的记录按物理借用字段顺序传播。
检查时使用两种编号。

- **公开位置**决定签名中可以选择的来源。例如 `@life(return: pair.a)` 只允许返回来自 `a` 的借用。
  `@life(return: (x, y))` 将两个返回位置分别关联到 `x` 和 `y`，交换两者会改变调用方得到的来源。
- **字段编号**按声明顺序递归展开，跳过没有借用的字段。相同根位置和编号代表同一个存储槽，
  即使两次取址产生不同 SSA 值。整值赋值同时建立多个版本，字段赋值只截断被覆盖的版本。

[契约表](../../src/compiler/dialect/jiang/ownership/regions.jiang)保存同一类型内的依赖和各个签名的返回来源。
若 `@region(a, b: a)`，使用 `b` 时也要求 `a` 存活。从 `x`、`y` 构造这两个位置时，
返回契约需写作 `@life(return: (x, x & y))`，覆盖第二个位置的全部来源。
布局确定后计算传递闭包，可以处理环。
[来源图](../../src/compiler/dialect/jiang/ownership/loans.jiang)沿打包、字段提取、块实参、槽读写和调用逐位置连边。
[位置索引](../../src/compiler/dialect/jiang/ownership/sources.jiang)只登记有边的位置，保留同一块各参数的前驱次序。
追踪时同一位置只入队一次，跨越[多批写入和循环](../../test/rebuild/run/slice_write_wide.jiang)也要保留[所有可达来源](../../test/rebuild/fail/slice_write_wide_escape.jiang)。
读取单个字段只要求该字段及其依赖仍有效。复制或移动整个记录会使用全部字段。
记录整体仍被借用时，改写其中携带借用的字段可能改变来源，当前保守拒绝。
这些编号和关系只用于检查，不占用运行时记录空间。

## 泛型来源与裸指针字段

[具名类型实参](../../test/lang/lifetime/check/structural_generic_composition.jiang)按模板的形参符号定位。
实例的具体类型决定各个位置的宽度，嵌套投影逐层进入对应实参。没有借用的实参不占物理位置。
同一形参的多次出现目前需要形成连续区间。

[泛型闭包](../../test/rebuild/run/specialization_closure_capture.jiang)和外围函数共享泛型实参，各自记录控制流、调用和清理责任。
定义检查按操作编号记录[借用与捕获位置](../../test/compiler/ir/framework/run/specialization.jiang)。
相同类型的多次捕获各有一个取址位置。独立求值区域继承类型绑定，只改写区域内的操作。
绑定时按具体签名重建环境接口及调用、析构入口。按值捕获必须重新检查栈闭包逃逸。
[捕获环境](../../test/rebuild/run/specialization_closure_cleanup.jiang)与局部元组共享字段路径，按捕获顺序析构。
普通栈闭包借用环境，创建者负责清理。堆闭包和栈上一次性闭包通过方法表接管环境。
调用一次性闭包时，入口逐字段接收环境，按参数绑定的逆序清理。未调用时仍按环境顺序析构。
[隐式捕获](closures.md)的类型形参绑定到共享句柄或裸指针时，直接保存句柄或指针。
模板内直接隐式捕获类型形参的局部绑定时，抽象位置参与来源传播，覆盖检查留到实例绑定。
显式借用和数组、字段投影仍在模板中检查。[覆盖含引用的记录](../../test/rebuild/fail/specialization_closure_implicit_record.jiang)
会使原借用携带的来源失效，未发射的实例也必须拒绝。
[一次性闭包](../../test/rebuild/run/specialization_closure_transfer.jiang)调用后由入口消费环境，未调用时由持有者析构。
堆上的环境由拥有者释放分配。

[泛型 Trait 视图](../../test/rebuild/run/specialization_vtable_view.jiang)以 `jiang.sema.method_table` 请求实现。
绑定后按 Trait、接收者类型和实现作用域选择只读方法表，返回借用仍受原契约约束。
[拥有对象](../../test/rebuild/run/specialization_vtable_owner.jiang)在同一块内将堆句柄唯一地交给对应的擦除对象后，
由方法表中的析构入口清理具体值。

[延迟物化](../../test/rebuild/run/specialization_delayed.jiang)时，借用检查区分显式借用与类型携带的借用位置。
参数、取址和调用结果中的抽象位置按绑定后的类型复核。位置消失、延迟析构为空且无需其他复查时，
运行期只为可达实例生成函数体。[未发射实例](../../test/rebuild/fail/specialization_delayed_unused.jiang)仍须通过布局和约束检查。

[已有裸指针](../../test/rebuild/run/extern_projection.jiang)上的 `$.ptr()` 和 `$.mut_ptr()` 保留所指地址，
`$.addr()` 取得指针槽的地址。指针变量可重新赋值不代表[目标可写](../../test/rebuild/fail/extern_readonly.jiang)。
裸指针的 `$.get()` 会复制元素，因此重建版要求 [`Copyable`](../../test/rebuild/run/direct_ir_link_pointer.jiang)。
0.6.1 的 `--check` 放行了[未声明可复制的记录](../../test/rebuild/fail/extern_opaque.jiang)，此处保留重建版的限制。

普通裸指针的[泛型读写](../../test/rebuild/run/specialization_raw_combined.jiang)以 `core.mem.read` 和
`core.mem.write` 保留在模板里。`jiang.sema` 按元素类型和用途分别记录首次操作，绑定后核对可复制性和借用位置。
[嵌套记录](../../test/rebuild/run/specialization_raw_composite.jiang)按值展开成员，普通裸指针本身不持有所指记录。
[已知引用字段](../../test/rebuild/fail/specialization_raw_record_known.jiang)在定义时检查，
只有形参代表的抽象位置等到绑定后再验证。通过普通指针按值读取时不从地址推导字段来源，
带逻辑存储标注的指针仍按契约追踪字段。
[分配和取址](../../test/rebuild/run/specialization_raw_buffer.jiang)从结果指针取得元素类型，读写从输入指针取得。
分配不授予读写权限，例如 `Void` 可以分配和释放，但不能解引用。
抽象位置在检查模板时不视为一次具体的借用写出。[未发射实例](../../test/rebuild/fail/specialization_raw_unused.jiang)
和[独立求值区域](../../test/rebuild/fail/specialization_raw_region_bad.jiang)同样接受验证。
[下标](../../test/rebuild/run/specialization_projection_index.jiang)和[区间](../../test/rebuild/run/specialization_projection_range.jiang)
共享元素约束，保留地址投影和视图。普通裸指针无法证明元素内部的借用来源，目前仍拒绝读写含借用的元素。

[泛型拥有切片](../../test/rebuild/run/specialization_projection_drop.jiang)在绑定后检查元素的可移动性和借用位置。
模板在存活分支内的释放操作前记录 `jiang.sema.destroy`，按具体元素类型展开为逆序析构或消去。
[裸指针区间](../../test/rebuild/fail/direct_ir_range_forward.jiang)与
[拥有切片初始化](../../test/rebuild/fail/direct_ir_owner_forward.jiang)
沿泛型调用链复核元素类型，未发射的调用点也要检查。两者目前都不能保存元素内部的借用来源。
移动后由新位置负责清理。显式 `$.dealloc()` 需要 `unsafe`，消费拥有者并跳过元素析构。
[元素仍被借用](../../test/rebuild/fail/direct_ir_buffer_live.jiang)时不能释放。

[逻辑存储](../../test/rebuild/run/raw_storage_project.jiang)用 `#jiang.ownership.storage` 标记指针字段。
检查器按元素类型展开内部来源，地址本身不增加借用位置。取址读取当前槽版本，连续指针视图转换
和独立的指针局部槽可转发来源。写入带标记的字段后，元素借用随记录传播。清空指针会截断旧版本，
[条件写入](../../test/rebuild/fail/raw_storage_branch.jiang)保留所有可达来源。
通过下标借用元素时，地址依赖提供存储的接收者。元素里的各个借用仍按各自的区域投影。

裸地址的有效性由 `unsafe` 代码保证。检查器无法从任意整数地址、跨函数返回的裸地址或已丢失类型的
外部存储恢复来源。空 `@life()` 字段也不会保存用于后续恢复的额外借用位置。

## 显式构造器

`init(self, ...)` 的第一个实参是调用方提供的未初始化位置。先检查必填字段、只读字段和提前返回，
然后在每个正常返回点对所有借用字段各登记一次分析用的读取。这些读取复用槽版本的可达性和活跃性，
无需为构造器再生成一份返回值，也不产生额外的运行时读取。

对 `!Movable` 记录，构造器看到的地址必须保持到析构。所有权检查后，转换按具体类型识别独占的构造临时槽。
直接初始化局部变量时复用该槽，只读变量延迟初始化时改用已声明的目标槽。
`new` 在实参求值完成后以 `core.mem.heap_reserve` 预留对象空间，再将堆地址交给构造器。
这个操作只产生单对象句柄，编译期求值和原生执行都不读取未初始化的对象。
见[地址验证](../../test/rebuild/run/specialization_pinned.jiang)和[析构验证](../../test/rebuild/run/specialization_pinned_drop.jiang)。

局部初始化沿单一使用链合并记录、元组和无哨兵数组的字段，以及表达式分支的合流参数。
每条入边分别写入目标，未选分支不执行。可变槽直接覆盖时先求实参，再清理旧对象，最后在原地址执行构造器。
见[分支与投影](../../test/rebuild/run/specialization_destination.jiang)、
[常量求值](../../test/rebuild/run/specialization_destination_const.jiang)和
[覆盖顺序](../../test/rebuild/run/specialization_destination_replace.jiang)。
可移动对象先在临时位置完成构造，再析构并覆盖旧对象。固定地址对象在旧位置重建，
要求构造器实参的借用来源与旧对象分离，避免析构后再读取旧字段。
[借用旧字段](../../test/rebuild/fail/specialization_destination_alias.jiang)会报 `mutable_borrow_conflict`，
[借用独立对象](../../test/rebuild/run/specialization_destination_independent.jiang)仍然合法。

堆上聚合在第一个字段构造器前分配一次。多个字段分别来自分支时，只在所有路径都到达初始化点的
无环区域内提前分配。若单个字段的求值可能[提前返回](../../test/rebuild/run/specialization_variant_place_exit.jiang)，
各条到达合流点的路径分别初始化，退出路径跳过分配。

[枚举和可选值](../../test/rebuild/run/specialization_variant_place.jiang)通过 `core.mem.init_variant`
写入声明位宽的判别值并取得活动载荷地址。[编译期求值](../../test/rebuild/run/specialization_variant_place_const.jiang)
和原生代码沿同一字段路径构造和清理。直线聚合覆盖先求实参，再清理旧值并在原位置构造。

[条件覆盖](../../test/rebuild/run/specialization_dropwrite_direct.jiang)的各条入边直接交付构造结果时，
改为传递构造实参，在原写入点完成构造。仅转发结果的嵌套合流块同步更新参数。相同构造器使用普通块参数，
[不同构造器](../../test/rebuild/run/specialization_dropwrite_different.jiang)以和类型保留所选分支及实参元组。
清理完整初始化的[堆字段](../../test/rebuild/run/specialization_dropwrite_mixed.jiang)沿用已经求出的左值地址。
各分支仍须分别检查构造实参与旧值是否存在借用冲突。

函数边界按操作签名检查实际传入和返回的类型。即使没有从旧位置读取，直接构造的固定地址值也不能按值交付。
间接调用跳过函数指针，构造调用跳过接收地址。[常量初始化区域](../../test/rebuild/run/direct_ir_pin_constant.jiang)的结果仍按初始化处理。
[泛型回调](../../test/rebuild/fail/direct_ir_pin_forward.jiang)的按值传递约束沿调用链复核，无需发射调用者。
借用、裸指针和[拥有型指针](../../test/rebuild/run/specialization_pinned_owner.jiang)可以跨越函数边界，所指对象的地址保持不变。
析构器可以更新可变字段，不能重新初始化[不可变字段](../../test/rebuild/fail/direct_ir_deinit_field.jiang)。

- 对每个出口可达的写入，沿来源图追踪到形参和物理位置。局部存储、按值参数自身的地址及构造目标自身的地址不能逃逸。
- 多个出口、分支合流和循环的候选来源按字段合并。后续确定写入截断同一位置的旧来源，
  不影响其他字段。调用方没有分支条件信息时须满足所有候选来源。
- 调用时按签名把形参位置换成实际输入，为目标槽建立写入版本。后续投影、移动和返回检查沿用普通记录的规则。
  见[交换字段](../../test/rebuild/run/initlife_swap.jiang)和[覆盖旧来源](../../test/rebuild/run/initlife_overwrite.jiang)。
- 只检查调用方时，按需检查含借用字段的构造器，停在 Jiang 方言。普通函数仍使用声明契约。
  递归依赖尚未求解，遇到循环推导时报 `recursive_init_lifetime`。每个构造器重载独立推导，
  候选选择不执行实参，详见[版本对照](ownership-compatibility.md#构造器)。

## 经独占引用写回字段

`T&!` 参数携带的地址占位置零。函数入口为所指记录的每个借用位置建立一个初始版本，
来源为形参对应的内部位置。通过解引用、字段投影、移动和临时重借用回到同一存储。
独占引用的地址与内部来源分开传递，移动、传参和返回时读取当前字段版本。

函数定义端对每个正常出口检查传出字段的可能来源。保留原字段允许，写入其他参数的借用则必须有
覆盖对应区域的约束。未声明契约时在函数名报告 `implicit_lifetime_contract_requires_attribute`，
[显式空契约](../../test/rebuild/fail/bound_field_missing_empty.jiang)或不匹配的契约报
`writeback_lifetime_source_not_allowed`。仅在函数体内暂存且返回前已覆盖的来源不传播到调用方。

调用方只读取签名。函数指针和闭包沿用声明的参数约束，隐藏环境参数只改变入口的参数编号。
[跨包调用](../../test/rebuild/fail/bound_field_package/main.jiang)不要求访问实现。调用可能保留原字段，
即使函数体清空或替换字段，调用方也不能借此提前解除原借用。

### 重新绑定后的目标

`Link&! r!` 中的两个 `!` 分别允许写入所指记录和重新绑定引用。
[重绑定前后的两次调用](../../test/rebuild/run/rebound_before_after.jiang)修改两个不同的记录。
引用槽的地址版本先于所指字段求解，复用同一套可达写入分析。初始化、直接赋值和读取的地址只登记一次，
保留在图中用于后续的活跃性检查。若槽的地址也能经其他方式修改，就不能仅凭直接赋值推断目标。

沿移动、重借用和块参数回溯，按引用及字段偏移去重。[循环回边](../../test/rebuild/run/rebound_back.jiang)
也参与求解。到达同一字段的多条路径可以[确定覆盖](../../test/rebuild/run/rebound_dedup.jiang)。
可能写到多个目标时，每个目标都加入新来源并[保留旧版本](../../test/rebuild/fail/rebound_weak.jiang)。
这会保守地合并不同路径的来源。若某个地址无法解析，读取要同时保留[已知目标的当前来源](../../test/rebuild/fail/rebound_mixed_read.jiang)
和未知路径携带的字段来源，写入则报错。寿命来源契约本身不能证明函数返回引用的具体地址。

## 形参之间的寿命约束

`@life(left.a: right)` 要求调用时 `right` 的来源覆盖 `left.a` 的来源。
即使被调函数没有修改字段，调用方也必须满足这条前提。约束按物理位置展开并求传递闭包。
`@life(left: right, return: left)` 允许函数返回 `right`，调用方必须同时保留两个来源。
循环依赖按已登记的位置对去重。重复或重叠的目标报 `duplicate_life_target`。

对独占参数的内部区域，[声明 `@life(b.a: v)`](../../test/rebuild/fail/reference_bound_field.jiang)
要求 `v` 覆盖调用前 `b.a` 的来源，并允许该区域在调用后持有 `v`。调用方保留原来源，加入可能的新来源。
[跨模块外部声明](../../test/rebuild/fixtures/modules/bound_field.jiang)即使没有函数体，也能保护
[原数组](../../test/rebuild/fail/bound_field_extern_x.jiang)和[新数组](../../test/rebuild/fail/bound_field_extern_y.jiang)。
所有可写借用位置都已声明时，[递归调用](../../test/rebuild/run/bound_field_recursive.jiang)无需等待函数体。
实现的正常出口逐一检查来源，[未声明的来源](../../test/rebuild/fail/bound_field_source.jiang)报
`writeback_lifetime_source_not_allowed`。

`@life(b: v)`只要求覆盖 `b` 的外层地址。
如果唯一声明的约束只覆盖外层地址，[将 v 写进区域 a](../../test/rebuild/fail/bound_field_missing_wrong.jiang)
仍不合法。只读、未跨参数传播借用或写入静态来源的函数可以省略写回约束。

- 比较局部存储时，外层作用域覆盖内层，同一作用域中先声明的绑定覆盖后声明的绑定。
  不可变值取址时才分配槽，仍使用原绑定的声明顺序。[具名实参](../../test/rebuild/run/writeback_scope.jiang)
  的求值顺序不影响这个判断。
- 形参来源可以覆盖局部存储。不同形参之间需要调用方自身的契约提供依据。
  全局存储的地址覆盖局部和形参来源。
- 调用时通过声明验证参数和可能的写回，编译期执行和生成函数定义才需要函数体。
  经函数返回的独占引用和可间接改写的引用槽仍可能无法确定写回目标，此时报错。

## 裸指针原地析构

在 `unsafe` 中，`p$.destroy()` 根据裸指针的静态元素类型析构一个对象。
[泛型指针](../../test/rebuild/run/destroy_generic.jiang)在实例化后使用具体类型的析构器和字段清理顺序。
模板通过 `jiang.sema.destroy` 保留接收者和析构位置。[绑定后](../../test/rebuild/run/specialization_destroy.jiang)
只展开该位置的清理动作。保存普通裸指针不转移所指对象，带存储约束的指针仍按约束检查。
无需析构的类型仍会[求值一次接收者](../../test/rebuild/run/destroy_receiver.jiang)。
调用者负责保证对象可以安全析构，避免原槽再次清理，并在需要时另行释放存储。

## 显式读取与按值转交

`$.get()` 读取所指的值。0.7 允许显式读取可移动、无需析构且不含独占权限的记录，
包括[未声明 Copyable 的记录](../../test/rebuild/run/intent_read.jiang)。普通赋值仍按声明决定复制或移动。
独占字段直接用于返回值时需要移动权限。经借用访问的记录可通过 `$.ref()` 或 `$.mut_ref()` 显式重借用，
调用实参按参数类型临时重借用。详见[与 0.6.1 的对照](ownership-compatibility.md)。

## 引用与所指对象

对一个包含两个共享引用的 `Pair`，分析 `Pair&` 时先记录地址，再记录两个字段的来源。
`@life(return: input.a)` 可以返回第一个字段中的借用。只要被引用的值仍存活，
[局部记录离开作用域](../../test/rebuild/run/referent_through.jiang)不会让这份借用失效。
[指向记录本身的引用](../../test/rebuild/fail/referent_outer.jiang)仍受记录存储期限制。
`@life(return: input)` 或隐式推断以整个引用为来源。原样转发时逐位置传递，收窄为单个借用时保留全部约束。

[引用字段](../../test/rebuild/run/referent_nestedref.jiang)用 `@life(r, (a, b))` 分别绑定地址和内部来源。
只写 `@life(r)` 会让所有位置共享同一来源。所指对象声明的依赖在引用内部继续生效。
函数签名中 `(Pair p)& input` 的 `input.p` 选中整个所指对象，括号名称只用于契约解析。

[独占引用字段](../../test/rebuild/run/referent_direct.jiang)只能由不可复制的记录持有。
初始化和按值绑定转交权限，直接传参时临时重借用。通过共享接收者或只读切片只获得共享权限。
调用检查逐个比较可写位置及其余参数，允许[互不相交的字段](../../test/rebuild/run/referent_sibling.jiang)同时使用，
拒绝[同一独占字段的重复实参](../../test/rebuild/fail/referent_duparg.jiang)。

## 独占切片字段

记录可以持有 `T[]&!`，该记录不能声明为 `Copyable`。以下几种操作产生不同的来源和使用区间。

| 写法 | 效果 |
| --- | --- |
| [`Int[]&! v = b.data`](../../test/rebuild/run/view_field_reassign.jiang) | 移动字段。重新初始化之前不能再次使用该字段或完整记录 |
| [`Int[]& v = b.data`](../../test/rebuild/fail/view_field_narrow.jiang) | 先按值移动，再收窄为只读切片 |
| [`Int[]& v = b.data[..]`](../../test/rebuild/run/view_field_shared_range.jiang) | 借用子区间。最后一次使用后可以继续写入父字段 |
| [`bump(b.data)`](../../test/rebuild/run/view_field_via.jiang) | 临时重借用。普通调用结束后即可再次传参 |
| [`reset(b$.mut_ref(), v)`](../../test/rebuild/run/view_field_release.jiang) | 将实参写回字段的调用会让子借用延续到字段最后一次使用 |

直接写入 `b.data[i]` 要求持有者路径可写，切片本身也必须有写权限。
[替换字段](../../test/rebuild/fail/view_field_assign.jiang)另需字段名带 `!`。
共享接收者和只读外层切片限制内部句柄的权限，不能通过下标、截取或
[`for ref!`](../../test/rebuild/fail/view_field_loop_shared.jiang)获得可写元素。

对可能写回字段的调用，传入已有独占句柄时单独生成子借用。写回版本引用子借用，
因此父句柄在此期间不能写入同一位置。实参表达式自身已创建的新借用可直接使用。
[普通引用](../../test/rebuild/fail/view_field_ref_writeback.jiang)和
[可写切片](../../test/rebuild/fail/view_field_parent.jiang)遵循同一条规则。

## 元组与定长数组

[契约解析器](../../src/compiler/rebuild/lifetimes.jiang)在参数的类型语法上解析 `input.pair.x`。
名称不参与 IR 类型身份，因此两个相同布局的元组可以使用不同的名字。没有借用的元素不占公开位置。
选中子元组时，整个区间按声明顺序对应返回位置。记录的约束随布局平移到所在元素，兄弟元素互不影响。

定长数组在签名中沿用元素的公开位置。只依据签名检查调用方时，任一下标的借用都可能成为返回来源。
例如返回 `input[0]` 的函数若只声明了整个数组的来源，调用方也必须保证第二项仍然有效。
这项保守规则可能拒绝需要按下标表达返回来源的程序。
返回数组时，[每个结果下标](../../test/rebuild/fail/direct_ir_array_return_fixed.jiang)都继承声明的元素来源。
当字面量已确定泛型数组长度时，定义检查会逐项跟踪[分支合流](../../test/rebuild/fail/direct_ir_array_return_branch.jiang)
后的来源，按元素内的借用位置核对契约。

函数体内按各维下标分别编号。例如 `grid[i][1]` 只需要合并每行的第二列。
[写入版本](../../src/compiler/dialect/jiang/ownership/liveness.jiang)只有在目标唯一时才截断旧来源。
写入 `items[i]` 通常需要同时保留原来源和新来源，随后给 `items[0]` 赋值即可清除第零项的旧版本。
数组长度为一时，合法下标只能命中唯一元素。切片借用整个数组时保守地要求其中的借用仍然有效。

[泛型数组](../../test/rebuild/run/specialization_array_loans.jiang)的字面量限制了合法实例的长度。
模板可据此区分局部元素，检查[尚未实例化的逃逸](../../test/rebuild/fail/specialization_array_escape.jiang)。
长度未知时保留下标投影，实例化后按实际元素数重查读写、返回来源和跨调用约束。
源码中的字面量下标可以定位唯一元素。即使常量传播算出[变量下标](../../test/rebuild/fail/specialization_array_dynamic.jiang)的值，
借用检查仍按动态下标合并来源。具体实例只有一个候选时，[写入](../../test/rebuild/fail/specialization_array_write.jiang)才会覆盖旧版本。

## 切片元素中的借用

`Pair[]&` 的第一个位置表示数组存储，后续位置表示单个元素里携带的借用。
若 `Pair` 公开 `a`、`b`，切片字段按 `@life(r, a, b)` 平铺，或用
[`@life(r, b: b, a: a)`](../../test/rebuild/run/slice_leaf_via.jiang) 具名绑定。
具名写法仍需为数组存储保留一个匿名位置。

从数组借用时，所有元素的同一字段合并来源。截取子区间、重借用和移动保留这些来源。
例如 [`@life(return: list.a)`](../../test/rebuild/run/slice_leaf_returned.jiang) 允许返回 `list[0].x`
里保存的引用，即使数组先结束，引用指向的值仍可存活。对[元素内的普通字段取地址](../../test/rebuild/fail/slice_leaf_address.jiang)
则依赖数组存储。当前不按区间缩小候选元素，切片之外的短借用也可能使检查失败。

可写切片按元素的公开区域声明写回，例如 [`@life(row.a: next)`](../../test/rebuild/run/slice_write_fields.jiang)。
调用时将新来源合入所有候选元素的对应字段，保留原来源和其他字段。即使[只有外部签名](../../test/rebuild/fail/slice_write_new.jiang)
也要同时保护[原来源](../../test/rebuild/fail/slice_write_old.jiang)。
移动、重借用和[再次截取](../../test/rebuild/fail/slice_write_range.jiang)从当前存储读取内部来源，
避免把创建视图时的字段当成当前值。[空数组](../../test/rebuild/run/slice_write_empty.jiang)没有元素写回目标。

[常量池](../../src/compiler/rebuild/constants.jiang)允许导出只读切片以及含有此类切片的记录、元组和数组。
常量保存声明、字段与下标路径、起点和长度。下次求值按路径恢复只读地址，静态初值直接生成 LLVM 常量表达式。
[嵌套视图](../../test/rebuild/run/slice_leaf_nested.jiang)每一层的偏移都以自己的元素为单位。
运行期全局数组、局部数组和变体载荷的地址不能作为常量切片的根。

## 可选值与枚举载荷

`T?` 对外沿用 `T` 的公开位置。枚举按声明中的 `@region` 和每个变体的 `@life` 绑定来源。
[同一个变体](../../test/rebuild/run/sum_mixed.jiang)可以同时携带一个有多个公开位置的记录和一个引用。
按位置绑定时，每个携带借用的参数对应一条子句。一个名字可绑定参数内的全部位置，具名绑定可以改变顺序。

分析时为每个变体分配独立的编号区间。构造只连接当前载荷的来源，读标签不会产生借用，
提取载荷只连接相应区间。整值赋为 `null` 或[切换变体](../../test/rebuild/run/sum_change.jiang)会覆盖旧来源。
[分支合流](../../test/rebuild/fail/sum_change_escape.jiang)保留各条路径上可达的版本。
复制整个值仍要求所有可能的活动借用有效。调用方仅根据签名推导来源，可能合并不同变体的同名公开位置。

这些编号独立于目标内存布局。运行时各变体共享一块按最大大小和对齐要求分配的载荷空间。
[地址表示](../../src/compiler/rebuild/representation.jiang)同时用于布局查询、全局初值和 LLVM 类型发射。
例如带 `UInt8, Int&, UInt8` 的变体在当前 64 位目标上需要 24 字节载荷，含标签和填充共 32 字节。

## 堆所有者中的借用

`Resource^` 拥有分配，公开的生命周期位置与 `Resource` 相同。`new` 把实参的借用逐项转给所有者。
例如 `p.value` 存放外部整数的引用，复制出的引用可以在[替换所有者](../../test/rebuild/run/owner_loan_replace.jiang)
后继续使用。`p$.ref()` 和堆内普通字段的地址依赖该分配，[替换](../../test/rebuild/fail/owner_loan_replace_addr.jiang)
或移动时仍须检查它们的后续使用。

沿堆投影读取或写入字段时，分析器回到拥有者所在的槽，按字段偏移跟踪写入版本。
[公开位置的依赖](../../test/rebuild/fail/owner_loan_linked.jiang)随包装传递。
通过共享接收者读取独占句柄时，访问权限沿堆投影继续收窄。

清理时分开检查两类操作。

- `drop` 按字段权限检查析构可能读取或改写的引用。即使用户代码没有再次读字段，
  [逆序清理](../../test/rebuild/fail/owner_loan_drop_order.jiang)也必须保证其来源仍有效。
  目前保守地考虑全部字段，尚未按析构函数体缩小访问范围。
- `heap_free` 使该分配上的地址失效。释放本身无需读取字段中的借用。
  唯一确定的槽被整体移出后，旧版本止于移动点，避免[提前析构](../../test/rebuild/run/owner_loan_drop_move.jiang)
  后仍被原槽的条件清理阻止写入。

## 后续设计与验收

- 继续处理函数返回引用的写回和动态方法的字段写回。
- 细化跨多个块的前驱配对和循环中不同迭代的存储身份。未知下标和无法证明互斥的分支保守处理。
- 诊断保留创建借用、越过失效点和后续使用的证据。对小型控制流图用逐路径检查交叉验证，
  覆盖提前返回、前驱交换、循环覆盖、部分移动和多层重借用。不能用少报错换取速度。
- 分别度量普通程序、连续短借用、同时活跃的借用、分支与循环。记录检查时间及峰值内存，
  比较同一编译器中仅替换分析策略的结果。单一压力样例无法证明对其他语言或其他编译器的性能优势。
