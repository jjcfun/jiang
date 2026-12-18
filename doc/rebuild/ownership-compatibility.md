# Jiang 0.6.1 与 0.7 的借用语义对照

对照基准为 Git 标签 `0.6.1`、同版本安装包和重建入口 `6547eeea`。下文区分已有设计、复现实验和本次选择。
原语言用例保持原文。可用 `git show 0.6.1:路径` 查看旧实现，提交号用于追踪规则的来源。

## 显式读取

[语言设计](../language-design.md)把 `Copyable` 用于普通按值传播。
旧类型检查的 `check_pointer_get_builtin` 直接取得元素类型，旧 [JIL 下降](../../src/compiler/jil/lower/intrinsic.jiang)
的 `lower_pointer_get` 使用 `copy_operand_value`。提交 `3e2f59a5` 和 `893829ce` 先后加入了
`wrap_pair` 和 `copy_pair`，两者都在未声明 `Copyable` 的 `Pair` 上使用 `input$.get()`。
[原测试](../../test/lang/lifetime/check/reference_public_region_projection.jiang)明确要求这种读取能保留内部借用。

0.7 恢复了这个用法。对同一记录，`p$.get()` 可显式取值，`b = a` 仍会移动 `a`。
旧实现对[拥有指针](../../test/rebuild/fail/intent_owner.jiang)、[自定义析构](../../test/rebuild/fail/intent_drop.jiang)、
[固定地址](../../test/rebuild/fail/intent_fixed.jiang)和[独占字段](../../test/rebuild/fail/referent_noncopy.jiang)
也没有区分。这些探针在旧入口只做静态检查。没有找到允许复制析构责任或独占权限的设计依据。
0.7 对这四类仍拒绝显式复制，这是重建时采用的限制。

提交 `56937326` 收紧低层操作时，专门在[裸指针原用例](../../test/lang/type/check/raw_pointer_low_level_ops.jiang)
中把地址转换放入 `unsafe`，并在普通函数中保留了 `ptr$.get()` 和 `ptr$.set(7)`。
[运行用例](../../test/lang/runtime/run/raw_pointer_null_compare.jiang)也把取地址和下标访问放在
`unsafe` 中，在块外读取单个值。这两处比语言设计里对裸指针访问的概述更具体。

[五类接收者](../../test/rebuild/run/intent_get.jiang)均可在普通函数中使用 `$.get()`。
取得裸指针需要 `unsafe`，裸指针的有效性由调用方保证。`Void*`、`Void*!` 没有可读取的元素类型。
裸指针下标是单独的语言功能，0.6.1 要求 `unsafe`，本次重建入口尚未支持该下标语法。

## 指针值和指针变量

[语言设计](../language-design.md#可变性)将目标写权限和绑定重赋值分开。`Int*! p` 允许写入目标，
`Int* p!` 允许更换指针。0.6.1 对 `p$.mut_ref()` 和 `[ref! p]` 同时接受这两种权限，
还会拒绝通过第二种绑定的独占引用写入同型只读指针。0.7 按变量槽的实际类型检查写入，
要求[可重赋值绑定](../../test/rebuild/fail/capture_slot_immutable.jiang)，并保留[元素类型](../../test/rebuild/fail/capture_slot_store.jiang)。

[`[ref p]` 保存创建时的指针值，`[ref! p]` 借用指针槽](../../test/rebuild/run/specialization_closure_pointer.jiang)。
泛型 `T&!` 可以代入指针类型，源码仍禁止[直接叠写](../../test/lang/type/fail/raw_pointer_ref_handle.jiang)。
[栈闭包](../../test/rebuild/fail/capture_slot_conflict.jiang)隐藏了环境布局，冲突检查仍追溯相交位置上的独占来源。
同一环境内[不相交的共享字段](../../test/rebuild/run/capture_slot_disjoint.jiang)保持共享权限。
[含借用的泛型写回](../../test/rebuild/fail/capture_slot_generic.jiang)在无法确定目标来源时仍报 `unsupported_syntax`。

## 独占字段

提交 `279c5f6e` 明确按值转交和实参重借用。提交 `479645ab` 加入了
[字段传参用例](../../test/lang/ownership/check/mutable_reference_field_call_reborrow.jiang)。
提交 `f99c3ba5` 限定只有拥有父值时才能部分移动。
旧类型检查 `call_argument_reborrows_reference` 对调用实参有专门分支。

| 表达式与上下文 | 0.6.1 证据 | 0.7 处理 |
| --- | --- | --- |
| 从借来的记录直接 `return h.value`，字段为 `T&!` | 返回 `T&` 或 `T&!` 均报 `projection_move_not_allowed` | 恢复按值检查，覆盖显式返回与尾表达式 |
| `return h.value$.ref()` 或在可写路径上 `return h.value$.mut_ref()` | 可通过检查 | 明确建立派生借用，保留来源与活跃区间 |
| 连续 `increment(h.value)` | 原用例要求允许 | 每次调用临时重借用 |
| 共享接收者或只读切片上的 `h.value$.set(...)` | 旧入口接受直接写，但拒绝经同一共享接收者 `$.mut_ref()` 或传给独占形参 | 共享访问路径不授予写能力。旧实现仅检查内部句柄的写能力，操作间存在差异 |
| 共享子借用仍活跃时写回独占字段 | 旧入口在投影路径上接受。提交 `4359436f` 和[父引用反例](../../test/lang/lifetime/fail/copied_shared_reference_parent_write.jiang)要求冻结父借用 | 拒绝重叠写，最后一次使用后恢复 |
| `Holder(value = first.value)` 之后再次使用 `first.value` | 旧入口接受。语言设计规定字段按值转交独占能力 | 按移动处理，避免两个持有者同时取得独占能力 |

共享访问限制针对派生路径。Jiang 允许普通共享引用观察原位置更新，见[原位置更新](../../test/rebuild/run/heap_observe.jiang)。
已经取得的独占权限与共享子借用之间另有冻结规则。这两种情况需分别测试。

## 来源和存储

- `893829ce` 明确区分 `@life(r, (a, b))` 的地址和内部来源。`@life(return: h.r)` 单独返回整个 `Pair&`
  时，旧入口可以接受只覆盖地址的契约，包括调用方在字段来源过期后继续读取该字段的程序。
  0.7 暂时要求[覆盖全部来源](../../test/rebuild/run/referent_both.jiang)。这也可能拒绝只使用地址的调用方，
  后续可在保留所指字段来源的前提下细化。
- 可选值的[原字段用例](../../test/lang/lifetime/check/wrapped_field_region_binding.jiang)要求传递内层位置。
  旧入口拒绝部分可选引用具名投影和分组绑定。0.7 让可选包装沿用内层公开名称，这属于扩展。
- [固定下标](../../test/lang/lifetime/check/fixed_array_constant_index_lifetime.jiang)在函数体内独立追踪。
  在跨调用用例中 0.6.1 对[第一项](../../test/rebuild/fail/product_contract.jiang)和[第二项](../../test/rebuild/fail/product_call.jiang)
  都接受。后者会返回即将离开作用域的引用。当前签名没有区分下标，0.7 保守拒绝两者，第一项仍有改进空间。
- 拥有者的句柄槽与堆对象是不同位置。替换句柄时仍须确定旧分配的销毁时间。
  析构计数对照中，先后创建 1 和 2，0.6.1 仅记录 2，重建入口记录 12。
  只观察到旧入口没有在覆盖点执行旧值析构，不能据此推出支持延迟释放。
  0.7 目前在覆盖点析构旧值，拒绝其元素借用仍活跃时的覆盖。

## 构造器

[原用例](../../test/lang/lifetime/check/init_lifetime_paths.jiang)要求同名构造器能分别建立直传和交换字段的契约。
[反例](../../test/lang/lifetime/fail/init_lifetime_target_path_mismatch.jiang)要求按返回位置检查来源。
旧版 `matching_init_def` 按声明次序匹配实参数量、标签与默认值，选中后才检查参数类型。
旧版 `check_callable_pair_ambiguity` 还拒绝具有相同位置参数前缀且可省略其余参数的重载，
即使标签不同。0.7 保留这些规则。见[默认参数歧义](../../test/rebuild/fail/initlife_defaults.jiang)
和[选中后的类型检查](../../test/rebuild/fail/initlife_ambiguous.jiang)。

0.6.1 的 `record_init_assignment_sources` 在赋值点记录可追溯到参数的来源。实测先写入参数 `b`，
再用 `a` 无条件覆盖，旧入口仍要求返回契约覆盖 `b`。反过来，旧入口接受部分将局部地址
留在构造目标中的程序。没有找到要求保留已失效写入或允许局部借用逃逸的设计依据。
0.7 使用正常出口处仍然可达的写入。[局部逃逸](../../test/rebuild/fail/initlife_escape.jiang)和
[条件覆盖](../../test/rebuild/fail/initlife_local.jiang)会被拒绝，已完全覆盖的旧值不会进入调用方契约。

## 独占引用写回与参数约束

提交 `b19df0ff` 加入了参数间的寿命覆盖检查。[直接调用](../../test/lang/lifetime/fail/parameter_lifetime_constraint_reference_call_violation.jiang)
与[字段写回](../../test/lang/lifetime/fail/parameter_lifetime_constraint_call_violation.jiang)要求
`lifetime_constraint_not_satisfied`。对照 0.6.1 发现，同一代码块中的局部存储按声明的逆序结束，
调换具名实参的求值顺序不会改变结果。0.7 保留该规则，也检查调用方转发的约束方向。

旧入口拒绝方法体将自身局部地址写入接收者，但[调用方传入短借用](../../test/rebuild/fail/writeback_after.jiang)
或[经第二个方法转发](../../test/rebuild/fail/writeback_escape.jiang)时仍可能通过检查。
另一个差异是确定覆盖之后再读取该字段，旧入口可能仍将它归到初始参数。
0.7 在调用点应用被调函数的实际出口来源，允许[返回新来源](../../test/rebuild/run/writeback_forward.jiang)，
拒绝[继续只声明旧来源](../../test/rebuild/fail/writeback_forwardwrong.jiang)。
显式参数约束仍独立检查，不会被覆盖操作取消。

## 独占引用的重新绑定

0.6.1 允许引用槽重新赋值，也允许重绑定前后分别调用写回方法。
旧版 `place_may_write_outside_current_body` 将经过普通引用解引用的赋值视为可能写到函数外。
`field_lifetime_allows_borrow_store` 只接受同一局部根或满足特定形参条件的来源。
所以两个记录和被引用的整数均在本地时，[直接赋值](../../test/rebuild/run/rebound_direct.jiang)
会报 `borrowed_value_escape`，而同样的赋值放入方法后可以通过检查。

0.7 在使用点解析实际目标。上例中整数先于两个记录声明，覆盖记录的存活范围，允许这两种写法。
反过来，0.6.1 接受[在内部作用域调用方法，离开后再读目标](../../test/rebuild/fail/rebound_escape.jiang)。
[旧聚合反例](../../test/lang/lifetime/fail/use_struct_with_dead_field_borrow.jiang)已经明确要求检查仍在使用的字段借用。
0.7 对方法调用、直接赋值以及[经形参重绑定](../../test/rebuild/fail/rebound_param_bad.jiang)统一检查这一点。

旧版 `borrow_ref_result_type` 保留已有普通引用的句柄类型，`lower_borrow_ref_from_place` 有专门的重借用分支。
显式绑定 `Int&! child = parent$.mut_ref()` 后，两个版本都允许在子引用最后使用后[继续使用父引用](../../test/rebuild/run/rebound_explicit.jiang)。
`Int&! child = parent$.ref()` 在这两个版本中也保留[独占句柄类型](../../test/rebuild/run/rebound_handle.jiang)。
[直接传参与局部推导](../../test/rebuild/run/shared_reborrow.jiang)需要分开处理。0.6.1 的 `check_inferred_binding_let`
调用 `read_value_type` 去掉外层写权限。因此 `_ child = parent$.ref()` 得到共享引用，
与 `Int& child = parent$.ref()` 一致，不能[传给独占形参](../../test/rebuild/fail/shared_reborrow.jiang)。
直接用 `_ child = parent` 绑定仍会移动原独占引用，读取共享视图不撤销移动。

可写切片作为返回值时，[推导绑定](../../test/rebuild/fail/shared_reborrow_slice.jiang)只读，
[显式绑定](../../test/rebuild/run/slice_self_borrow.jiang)可以保留写权限。
对已有 `Int[]&!` 直接调用 `$.mut_ref()` 时，0.6.1 拒绝把结果用作 `Int[]&!`。
0.7 对[可写切片](../../test/rebuild/run/specialization_reborrow.jiang)与普通独占引用统一采用同权限重借用。

0.6.1 还接受独占子引用最后使用前通过父引用写入。0.7 按[父引用写入反例](../../test/lang/lifetime/fail/reborrow_parent_write.jiang)
冻结这段时间的父写权限。直接按值绑定则沿用[独占权限移动](../../test/lang/ownership/fail/mutable_reference_binding_use_after_move.jiang)规则。

## 文件级常量和全局引用

[语言设计](../language-design.md)明确允许常量的引用跨越函数调用，并区分局部副本。
[原执行用例](../../test/lang/constant/run/global_const_reference.jiang)同时检查编译期与运行期行为。
0.6.1 的 `jil/eval.jiang` 在首次访问已发布的常量时导入并冻结存储，拒绝普通全局访问。
`export_result` 无法导出求值过程中的地址。0.7 继续拒绝把引用作为 `const` 的结果发布。

[参数约束原用例](../../test/lang/lifetime/check/parameter_lifetime_constraint.jiang)没有入口函数。
0.6.1 的 `--check` 接受它。追加一个读取 `selected` 的 `main` 后，同一编译器在第一个全局引用初值处报
`comptime_global_not_supported`。将目标改为文件级常量后，直接用地址初始化普通全局引用仍可能报
`comptime_value_not_materializable`。原用例只验证了声明和契约，不能据此断言旧版已实现全局引用的运行时语义。

0.7 在[全局初始化规则](../jiang.md)的基础上扩展普通全局共享引用初值。允许记录静态符号及其投影，
不读取运行期全局状态，也不保留求值器地址。这样[前向引用](../../test/rebuild/run/static_ref_late_write.jiang)
能观察后续写入，依赖运行期值的[下标](../../test/rebuild/fail/static_ref_rt_index.jiang)仍会被拒绝。

## 切片元素与数组存储

0.6.1 的 `check_slice_field_binding` 明确要求一个匿名的存储位置以及元素的所有公开区域。
[元素区域绑定](../../test/lang/lifetime/check/slice_element_region_field_binding.jiang)允许几个位置共用同一个名字。
[扁平契约](../../test/lang/lifetime/check/flat_lifetime_position_shape.jiang)也把切片存储和元素来源分开计数。
0.7 保留这两条规则和[全局投影](../../test/lang/lifetime/run/global_slice_projection.jiang)的执行结果。

在 `@life(return: list.a)` 下，0.6.1 对 `list[0].x` 报 `return_lifetime_source_not_allowed`，
却接受 [`list[1..][0].x`](../../test/rebuild/run/slice_leaf_sub.jiang)，即使调用方
[在局部来源失效后继续读取](../../test/rebuild/fail/slice_leaf_range.jiang)也通过静态检查。
这些结果无法说明两种写法需要不同的契约。0.7 按元素字段的公开区域选择来源，
两种写法都允许返回长期有效的引用，都拒绝[错误区域](../../test/rebuild/fail/slice_leaf_wrong_sub.jiang)和局部逃逸。
这是重建时采用的语义选择。对静态数组的借用仍保留原有的常量限制，
普通全局共享引用可进一步指向[切片中的元素](../../test/rebuild/run/slice_leaf_index.jiang)。

## 独占切片字段

[语言设计](../language-design.md#可变性)区分句柄能力和字段绑定。0.6.1 的 `place_path_is_writable`
遇到有写能力的句柄字段会继续检查外层路径。重建入口沿用这个判定。
例如持有者为 `Buffer b!` 时可以通过 `Int[]&! data` 写入元素，换成
[`Buffer b`](../../test/rebuild/fail/view_field_fixed.jiang)则不能直接写下标。
已有句柄作为[调用实参](../../test/rebuild/run/view_field_sentinel.jiang)时沿用临时重借用。

0.6.1 拒绝直接从借来的记录返回独占字段，即使返回类型是只读切片。
普通绑定把该字段转换成只读切片后再次使用原字段也会报 `use_after_move`。
重建入口保留这两个行为，需要保留父权限时显式截取子区间。

以下差异按独占权限和共享访问限制处理。

- 0.6.1 接受共享路径上的可写循环，也接受同一个字段同时作为[共享与独占实参](../../test/rebuild/fail/view_field_mixed.jiang)。
  0.7 要求可写循环能够借到可写元素，并在调用点检查实参是否重叠。
- 0.6.1 对可写切片的 `$.mut_ref()` 在部分绑定和返回位置报类型不匹配。0.7 允许在可写路径上
  [显式重借用](../../test/rebuild/run/view_field_addr.jiang)，保留元素、哨兵与写权限，单独计算最后一次使用。
- 0.6.1 接受从[可写接收者返回子切片后抢先写父字段](../../test/rebuild/fail/view_field_second.jiang)。
  0.7 沿用[父切片冲突原用例](../../test/lang/lifetime/fail/shared_slice_parent_write.jiang)的规则，
  让返回值或写回字段的实际使用决定借用何时结束。

## 堆所有者中的借用

[语言指南](../jiang.md#所有权implicit-copy-和析构)规定 `T^` 保留 `T` 内部引用的生命周期要求。
0.6.1 的 [handle_lifetime_shape](../../src/compiler/sema/lifetime_shape_query.jiang)
对拥有指针直接沿用元素形状。重建入口保留此规则，并通过原有的
[返回局部地址](../../test/lang/ownership/fail/owner_default_init_borrow_escape.jiang)和
[写入外部对象](../../test/lang/ownership/fail/owner_borrow_external_store.jiang)两项负例。

对照中发现以下差异。

- 0.6.1 拒绝从按值传入的拥有者按 `@life(return: input.a)` 返回其存放的外部引用，
  也会拒绝先复制该引用再替换拥有者。0.7 沿用元素形状，允许[返回字段来源](../../test/rebuild/run/owner_loan_call.jiang)
  和[独立位置的读取](../../test/rebuild/run/owner_loan_independent.jiang)，禁止返回堆内普通字段的地址。
- 0.6.1 的静态检查允许部分经调用写入的短借用逃逸，也接受尚有元素引用时替换拥有者。
  0.7 检查[调用写回](../../test/rebuild/fail/owner_loan_bad_param.jiang)、分配失效和析构顺序。
  [替换计数测试](../../test/rebuild/run/owner_loan_drop.jiang)中旧入口在编译期断言失败，
  新入口在替换时和退出时分别执行一次析构。
- 0.6.1 允许通过共享外层记录写入堆内的独占引用。0.7 延续[独占字段](#独占字段)规则，
  拒绝[共享路径](../../test/rebuild/fail/owner_loan_shared.jiang)上的写入。
  对直接改写堆对象与堆数组下标，0.7 沿用重建入口已有的可写位置和数组投影规则。
  旧入口在这些探针中先报 `immutable_pointer_pointee`、`pointer_set_type_mismatch` 或 `not_indexable`，
  这些差异不用于推断旧版对内部借用的判断。

## 临时接收者的析构记录

验证布局恢复时发现一处待确认的差异。令 `Guard(n)` 的析构器执行 `log = log * 10 + self.n`，
`read(self)` 返回字段引用。依次声明局部对象 1、通过临时对象 2 的 `read()` 取得的引用、局部对象 3。
在两个布局请求之间使用引用。退出函数前各入口均读到 0，退出后 0.6.1 安装版与过渡编译器读到 31，
重建入口 `ae91ac69` 和增加函数体恢复点后都读到 312。用字面长度替换布局请求后重建入口仍为 312。

[语言设计](../language-design.md)规定了字段析构顺序，尚需确认临时接收者的析构责任及其与局部变量的相对顺序。
本次保留重建入口的行为。以上结果用于排查差异，不作为语言规范。
