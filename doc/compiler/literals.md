# 0.7 重建入口的字符与字符串

以 [语言设计](../language-design.md) 的字面量和类型规则、[原语言用例](../../test/lang/literal)、
0.6.1 的实现和原生输出交叉核对。重建入口的[表示与下降](ir-framework.md)独立于旧语义分析。

| 输入 | 0.6.1 对照 | 重建入口 |
| --- | --- | --- |
| `UInt8 x = '中'` 和 `UInt8 y = 'é'` | 接受，返回字节的原生程序分别得到 45 和 233 | 遵循设计文档的 ASCII 限制，报告 [invalid_char_literal](../../test/rebuild/fail/literal_non_ascii.jiang) |
| `UInt8[1:'é']` | 按常量参数检查哨兵 | 保留[数值 233](../../test/rebuild/run/literal_byte_end.jiang)，超过 255 报 [sentinel_value_out_of_range](../../test/rebuild/fail/literal_range.jiang) |
| `UInt8[_] a = "江*"` 和 `UInt8[4:0] b = "江*"` | 分别拒绝长度推断和初值类型 | 按文档接受，逻辑长度均为 4，后者另带一个零 |
| `UInt8[5] text = "hello"` | 拒绝 | 保留[原负例](../../test/lang/literal/fail/string_literal_to_array.jiang) |
| `UInt8[1:0] a = [42]` 后读取 `a[1]` | 常量求值接受，原生代码读取末尾零 | [允许读取](../../test/rebuild/run/literal_terminated.jiang)，拒绝[借用](../../test/rebuild/fail/literal_end_borrow.jiang)、[赋值](../../test/rebuild/fail/literal_end_write.jiang)和[越过哨兵](../../test/rebuild/fail/extent_sentinel_bounds.jiang) |
| 字符串初始化可写视图或非零哨兵切片 | 旧类型匹配按字节元素放行 | 静态字节只读，实际哨兵为零，拒绝无法兑现的权限和哨兵 |

旧版的字符初值匹配见 `src/compiler/sema/type_check/type_ops.jiang`，哨兵单独调用
`src/compiler/sema/generic/extension.jiang` 的 `const_generic_char_literal`。这里保留两个上下文的区别。
`Char` 自身允许单个 Unicode 标量，字节初值限制不影响字符串中的 UTF-8 字节。

## 尚未恢复的行为

- 0.6.1 为 `"hi" == "hi"` 生成两处静态数据，逐字段比较切片地址和长度。
  重建入口合并相同的字节存储，暂未恢复切片相等比较。后续须核对地址可观察性和切片比较约定。
- 全局裸指针初值、未初始化的全局切片、字符串插值和外部 C 函数调用尚未接入。
  编译期裸指针可以在同一分配内步进。[分配来源检查](ir-implementation.md#方言与编译期解释执行)
  会拒绝[误释放静态字符串](../../test/lang/constant/fail/global_const_string_free.jiang)。
