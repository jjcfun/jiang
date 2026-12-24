# DSL / Lang Package

用户语法入口通过 `std.jiang.Syntax` 实现 `std.ir.Conversion`。宿主按块调用可选的扫描方法和必需的转换方法，
验证返回句柄后构造 `jiang.syntax`。

## 调用形式

```jiang
User user = #sql {
    select * from User where id == \(id)
};
```

`sql` 来自当前 package manifest 的 lang dependency alias：

```jiang
#package { root = "main.jiang"; dependencies { sql = "../sql-lang"; } }
```

依赖包声明 `type = .lang`。默认入口用 `@entry(syntax)`，具名入口用 `@entry(syntax, name)`。
两者可以指向同一私有类型，分别通过 `#sql` 和 `#sql.name` 选择。

编译器内建 inline asm 语言包 支持 `#asm { ... }` 和 `#jiang.asm { ... }`；内建文档
语言包 支持 `#doc` / `#doc(module)` 以及完整路径 `#jiang.doc`。短名允许被用户
dependency alias 覆盖，完整路径始终指向内建 语言包。`doc` 的 line/terminated-block header
由 doc 语言包 自己扫描；普通 lang package 当前仍只使用 block invocation envelope。

## Public API

`.lang` 在宿主运行，通过 [std.ir](../../src/std/ir.jiang) 定义转换，
通过 [std.jiang](../../src/std/jiang/jiang.jiang) 使用语法句柄与解析工具。
`std.jiang` 由 [jiang.jiang](../../src/std/jiang/jiang.jiang) 导出。宿主检查根类别、位置和有效期，写入内部方言 `jiang.syntax`。
`std.jiang.Syntax<S = EmptyState>` 继承 `std.ir.Conversion`。它固定 `Input`、`Ast`、`Target`、
`Context<S>` 和 `Builder` 五个类型。宿主仍按 `Conversion` 检查和调用，直接实现该协议也可以。
`@entry(syntax)` 决定语法名称和默认入口。
`Context = Context<S>` 是父 Trait 的固定约束。若把它写成 Trait 体内的 `associated Context = j.Context<S>;`，
具体实现就能覆盖上下文类型，宿主将无法仅凭 `Syntax<S>` 确定调用签名。
诊断分类使用 `std.jiang.DiagnosticKind`。
编译器生成的入口通过 `std.jiang.host` 使用 `SyntaxCallbacks`、`scan_default` 和 `finish_ast`。

语言包使用 `std.jiang`。
通过 `Builder` 构造标识符引用、十进制整数和声明序列，也可以委托宿主解析原生片段。
语言包随宿主从源码重建，内部操作编号和跨库回调布局不作为兼容契约。

可用的类型包括

- `Input`：当前 `Source`、语言包 名字 span、body 起点和外层 delimiter。
- `Session`：语言上下文初始化时的编译会话能力，提供宿主 symbol intern。
- `Context<L>`：单次调用借用的上下文，`lang` 引用共享语言对象，通过方法使用当前块的能力。
- `Token<K>`、`Tokenizer<K>`：可选的通用词法 cursor、token storage、trivia 和 checkpoint。
- `Parser<K>`：读取 token、诊断、回溯、委托原生片段和嵌套块。
- `api.Builder` 构造类型化节点并将选定结果包装为根。
- `Ast`：单次 invocation 的 opaque AST 根句柄。

转换返回一个根句柄，宿主负责提交。下表列出常见操作。

| 需求 | 0.7 语言包 |
| --- | --- |
| 默认扫描与解析 | `ctx.scan_default(input)`、`ctx.default_parser(input)` |
| 自定义 token | `ctx.tokenizer<K>(input.source, bounds)`、`ctx.parser<K>(input.source, tokens$.move(), eof)` |
| 读取已扫描 token、报告诊断 | `ctx.take_scanned_tokens()`、`ctx.report(kind, span, message)` |
| 名称引用和整数表达式 | `builder.name(span, text)`、`builder.int_literal(span, text)` |
| 交付表达式或声明序列 | `builder.ast(expr)`、`builder.declarations(span, items.slice())` |

节点集合使用数组或 `std.Vector` 的切片。构造器在调用时检查句柄的上下文和代次。
回退会使之后构造的节点失效，调用方自行撤回临时容器的修改。

```jiang
import std;
alias api = std.jiang;

@entry(syntax)
@entry(syntax, query)
struct Query: Movable, api.Syntax {
    public Output convert(Self&! self, Context& ctx, Input&! input, Construction&! builder) {
        return builder.integer(input.name_span, "42");
    }
}
```

上例忽略内容并构造整数 42。需要原生 Jiang 片段时，用 `ctx.default_parser(input$.get())`
创建解析器。自定义 `scan` 可在块实例里保存词法状态，随后在 `convert` 中使用。
当前宿主接收表达式、顶层声明和声明序列。完整范围见[扩展设计](../rebuild/language-extensions.md#当前实现范围)。

[最小语言包](../../test/rebuild/fixtures/calc/calc.jiang) 只接受关键字 `value` 后跟一个 Jiang 表达式。
[调用方](../../test/rebuild/run/language_calc/main.jiang) 写 `#calc { value 40 + 2 }`，运行结果为 42。
转换先用 `expect_keyword` 识别自定义部分，再用 `parse_expression` 读取原生表达式，最后检查输入是否耗尽。
[错误关键字](../../test/rebuild/fail/language_calc/main.jiang) 触发 `expected_keyword`。

## Source、Token 与诊断

`Span` 是单个 `Source` 内的 byte range，只保存 `start/length`。custom token 文本按 `Source + Span`
取得，不要求 语言包 复制文本。默认 Jiang `TokenKind` 是扁平 enum；identifier/literal case 直接携带
compiler symbol store 管理的 identity，custom `K` 完全归 语言包 所有。

判断默认 token case 直接写 `token.kind is .ident`；需要 identity 时写
`guard token.kind is .ident(symbol) else { ... }`。`is_identifier()` 和 `is_literal()` 用于类别判断，
不存在第二套 `TokenTag`。

`Tokenizer<K>` 不解释 `K`。语言包 决定何时 `emit(kind)`，并用 `finish(eof_kind)` 一次性交出
连续 storage。`checkpoint/rewind` 同时恢复 byte cursor、token storage 和 staged diagnostics；不会
恢复 语言包 自己的 mode、nesting 或 side table。

诊断入口是 `Tokenizer.error*`、`Parser.expect*` 和 `Parser.error`。语言包 通常不提供 diagnostic
code；compiler 根据内建 diagnostic kind 生成 stable code。raw message 是可选补充，不进入 Jiang
message catalog。

identifier 判定使用 ASCII fast path 和 Unicode `XID_Start` / `XID_Continue`。压缩表由
`script/gen_unicode_xid.js` 生成到 `src/std/jiang/text/generated/xid.jiang`。

## 语言共享状态

`Syntax` 的 `@life() S create_context(Session& session)` 要求返回值不借用会话。
`extend Syntax<EmptyState>` 为默认状态提供实现。共享状态入口只需在
`Syntax<Keywords>` 的实现中提供 `@life() public Keywords create_context(Session& session)`。
迁移时删除额外的上下文 Trait 与关联类型 State 声明，保留初始化方法。
同一实现的别名共享语言状态，块实例相互独立。结束时先释放块，
再释放语言状态并关闭库。编辑时按源文件和传递输入的修订检查缓存。

## 宿主边界

`Ast`、`Expr`、`Decl` 保存调用身份、节点编号和代际。标准库通过回调请求构造节点。
宿主决定具体操作和插入位置。生成的整数与名称直接写入语法 IR。只有显式委托的原始 Jiang 片段进入原生解析器。
回退撤销候选节点、子项与诊断。用户转换无法直接写入编译器的可变 Body。

## 独立文件

语言包在 `#package` 里用 `lang { extensions = ["schema"]; }` 声明扩展名。使用方可覆盖整组映射。
独立文件选择默认入口，`Input.delimiter` 为 `.none`。扫描须覆盖整个文件，输出须为声明或声明序列。
参见[真实语言包](../../test/rebuild/fixtures/language/model.jiang)和[独立文件根](../../test/rebuild/run/language_root/package.jiang)。
